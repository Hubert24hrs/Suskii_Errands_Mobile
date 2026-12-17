import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../../app/external_links.dart';
import '../../app/providers.dart';
import '../../app/secure_screen.dart';

/// What the in-app checkout does with a navigation the gateway's page asks
/// for.
enum CheckoutNavigation {
  /// Load it in the view.
  allow,

  /// The gateway sent the customer back to us: close, and let the server say
  /// how the payment went.
  finished,

  /// A `tel:` link (a USSD code to dial): hand it to the dialler.
  dial,

  /// Anything else: do nothing.
  block,
}

/// Our own return page, on the marketing site (`/pay/return`) or the
/// customer website (`/en/pay/return`).
final RegExp _returnPath = RegExp(
  r'^(/[a-z]{2}(-[A-Za-z]{2})?)?/pay/return/?$',
);

/// Decides a navigation inside the hosted checkout.
///
/// Only https loads, 3-D Secure pages included. The return page closes the
/// view without reading its query string: a `status=successful` there is the
/// browser's word, and only the server's verification with the gateway
/// counts. Every scheme other than `tel:` is refused, because a page we do
/// not control must not be able to launch apps on the phone.
CheckoutNavigation decideCheckoutNavigation(Uri uri, {bool mainFrame = true}) {
  switch (uri.scheme) {
    case 'https':
      if (uri.host.isEmpty) return CheckoutNavigation.block;
      return mainFrame && _returnPath.hasMatch(uri.path)
          ? CheckoutNavigation.finished
          : CheckoutNavigation.allow;
    case 'tel':
      return mainFrame ? CheckoutNavigation.dial : CheckoutNavigation.block;
    case 'about' || 'blob' || 'data':
      // Frames a gateway builds for itself; never a page of their own.
      return mainFrame ? CheckoutNavigation.block : CheckoutNavigation.allow;
    default:
      return CheckoutNavigation.block;
  }
}

/// The narrowest screen, in logical pixels, that Flutterwave's hosted page
/// fits at 100%. Its payment column is 40.4rem on a 10px root, about 404px,
/// measured on the test checkout 2026-12-08; on a 360px-wide phone it ran
/// past the edge and hid the amount and the fourth PIN box.
/// VERIFY-IN-RESEARCH when Flutterwave changes the page.
const double checkoutFitWidth = 408;

/// The text zoom that fits the hosted page on a screen [width] logical pixels
/// wide. The page sizes its layout in rem, so the text zoom scales the layout
/// with the text. Never above 100 (the phone's own large-font setting is what
/// first pushed the page off the screen) and never below 75, past which the
/// text is too small to read.
int checkoutTextZoom(double width) {
  if (width <= 0 || width >= checkoutFitWidth) return 100;
  return (100 * width / checkoutFitWidth).floor().clamp(75, 100);
}

/// The gateway's hosted checkout inside the app.
///
/// In the phone's browser, a large system font scaled Flutterwave's page past
/// the right edge of the screen, hiding the amount and the fourth PIN box.
/// Here the page is laid out at its own text size and fitted to the width of
/// the screen, on every phone. The bar shows the host the customer is
/// typing into, so the padlock the browser gave them is not lost.
///
/// Pops when the gateway returns to us, or as soon as the payment stops being
/// pending. The page underneath asks the server to verify either way.
class CheckoutWebViewPage extends ConsumerStatefulWidget {
  const CheckoutWebViewPage({
    required this.url,
    required this.jobId,
    super.key,
  });

  /// The hosted checkout link the server returned (https; checked by the
  /// caller).
  final Uri url;

  final String jobId;

  @override
  ConsumerState<CheckoutWebViewPage> createState() =>
      _CheckoutWebViewPageState();
}

class _CheckoutWebViewPageState extends ConsumerState<CheckoutWebViewPage> {
  late final WebViewController _controller;
  late String _host = widget.url.host;
  int _progress = 0;
  bool _failed = false;
  bool _closing = false;
  DateTime? _lastDial;

  @override
  void initState() {
    super.initState();
    final params = WebViewPlatform.instance is AndroidWebViewPlatform
        ? AndroidWebViewControllerCreationParams()
        : const PlatformWebViewControllerCreationParams();
    _controller = WebViewController.fromPlatformCreationParams(
      params,
      // The checkout needs no camera or microphone; iOS would otherwise prompt.
      onPermissionRequest: (WebViewPermissionRequest request) =>
          unawaited(request.deny()),
    );
    unawaited(_controller.setJavaScriptMode(JavaScriptMode.unrestricted));
    unawaited(
      _controller.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: _onNavigationRequest,
          onPageStarted: _showHost,
          onUrlChange: (UrlChange change) {
            final url = change.url;
            if (url != null) _showHost(url);
          },
          onProgress: (int progress) {
            if (mounted) setState(() => _progress = progress);
          },
          onWebResourceError: (WebResourceError error) {
            // A load superseded by the next one (3-D Secure auto-submits, our
            // own prevent) is not a failure: NSURLErrorCancelled, WebKit's
            // frame-load-interrupted, Chromium's ERR_ABORTED.
            if (error.errorCode == -999 || error.errorCode == 102) return;
            if (error.errorType == WebResourceErrorType.unknown &&
                error.description.contains('ERR_ABORTED')) {
              return;
            }
            if ((error.isForMainFrame ?? true) && mounted) {
              setState(() => _failed = true);
            }
          },
        ),
      ),
    );
    final platform = _controller.platform;
    if (platform is AndroidWebViewController) {
      // The text zoom is set from the screen width in didChangeDependencies.
      unawaited(platform.setMixedContentMode(MixedContentMode.neverAllow));
      unawaited(platform.setAllowFileAccess(false));
      unawaited(platform.setAllowContentAccess(false));
      unawaited(platform.setGeolocationEnabled(false));
      unawaited(platform.setMediaPlaybackRequiresUserGesture(true));
    }
    unawaited(_controller.loadRequest(widget.url));
  }

  int? _textZoom;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Whatever the phone's font setting, and scaled down on a screen narrower
    // than the gateway's page (checkoutTextZoom).
    final zoom = checkoutTextZoom(MediaQuery.sizeOf(context).width);
    final platform = _controller.platform;
    if (zoom != _textZoom && platform is AndroidWebViewController) {
      _textZoom = zoom;
      unawaited(platform.setTextZoom(zoom));
    }
  }

  @override
  void dispose() {
    // Nothing of the payment page stays on the phone after it closes.
    unawaited(_controller.clearCache());
    unawaited(_controller.clearLocalStorage());
    unawaited(WebViewCookieManager().clearCookies());
    super.dispose();
  }

  void _showHost(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return;
    if (mounted && uri.host != _host) setState(() => _host = uri.host);
  }

  Future<NavigationDecision> _onNavigationRequest(
    NavigationRequest request,
  ) async {
    final uri = Uri.tryParse(request.url);
    if (uri == null) return NavigationDecision.prevent;
    switch (decideCheckoutNavigation(uri, mainFrame: request.isMainFrame)) {
      case CheckoutNavigation.allow:
        if (request.isMainFrame && mounted && _failed) {
          setState(() => _failed = false);
        }
        return NavigationDecision.navigate;
      case CheckoutNavigation.finished:
        _close();
        return NavigationDecision.prevent;
      case CheckoutNavigation.dial:
        // At most one dialler every few seconds: a page cannot loop the
        // customer out of the app.
        final now = DateTime.now();
        final last = _lastDial;
        if (last == null || now.difference(last) > const Duration(seconds: 3)) {
          _lastDial = now;
          unawaited(launchUrl(uri));
        }
        return NavigationDecision.prevent;
      case CheckoutNavigation.block:
        return NavigationDecision.prevent;
    }
  }

  void _close() {
    if (_closing || !mounted) return;
    _closing = true;
    Navigator.of(context).pop();
  }

  Future<void> _openInBrowser() async {
    final opened = await openExternalUrl(widget.url.toString());
    if (!mounted) return;
    if (opened) {
      _close();
    } else {
      showSToast(
        context,
        AppLocalizations.of(context).payCheckoutOpenFailed,
        isError: true,
      );
    }
  }

  void _retry() {
    setState(() => _failed = false);
    unawaited(_controller.reload());
  }

  // Card numbers and PINs are typed here: kept out of screenshots, screen
  // recordings and the recent-apps preview, whoever opens the page.
  @override
  Widget build(BuildContext context) => SecureScreen(child: _page(context));

  Widget _page(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    // Held or failed: the gateway has finished with the customer, whatever
    // its own page is still showing.
    ref.listen(paymentForJobProvider(widget.jobId), (
      AsyncValue<Payment?>? previous,
      AsyncValue<Payment?> next,
    ) {
      final status = next.value?.status;
      if (status != null &&
          status != PaymentStatus.pending &&
          status != PaymentStatus.unpaid) {
        _close();
      }
    });

    return PopScope(
      canPop: false,
      // Back steps back through the gateway's pages (3-D Secure included);
      // from the first page it closes, as the X does.
      onPopInvokedWithResult: (bool didPop, Object? _) async {
        if (didPop) return;
        if (await _controller.canGoBack()) {
          await _controller.goBack();
        } else {
          _close();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            key: const Key('checkout-close'),
            icon: const Icon(Icons.close),
            tooltip: l10n.checkoutClose,
            onPressed: _close,
          ),
          titleSpacing: 0,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(l10n.checkoutTitle),
              Row(
                children: <Widget>[
                  Icon(
                    Icons.lock_outline,
                    size: 14,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: SSpacing.xs),
                  Flexible(
                    // Elided from the start, as browsers do: the end of a host
                    // is the domain that says who the page belongs to.
                    child: Text(
                      _host,
                      key: const Key('checkout-host'),
                      maxLines: 1,
                      textDirection: TextDirection.rtl,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: <Widget>[
            IconButton(
              key: const Key('checkout-open-browser'),
              icon: const Icon(Icons.open_in_browser),
              tooltip: l10n.checkoutOpenInBrowser,
              onPressed: _openInBrowser,
            ),
          ],
          bottom: _progress < 100
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(2),
                  child: LinearProgressIndicator(
                    value: _progress == 0 ? null : _progress / 100,
                    minHeight: 2,
                  ),
                )
              : null,
        ),
        body: Stack(
          children: <Widget>[
            WebViewWidget(controller: _controller),
            if (_failed)
              Positioned.fill(
                child: ColoredBox(
                  color: theme.colorScheme.surface,
                  child: Padding(
                    padding: const EdgeInsets.all(SSpacing.lg),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Icon(
                          Icons.wifi_off_outlined,
                          size: 40,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: SSpacing.md),
                        Text(
                          l10n.checkoutLoadFailedTitle,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleMedium,
                        ),
                        const SizedBox(height: SSpacing.sm),
                        Text(
                          l10n.checkoutLoadFailedBody,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium,
                        ),
                        const SizedBox(height: SSpacing.lg),
                        SButton(
                          key: const Key('checkout-retry'),
                          label: l10n.payTryAgain,
                          onPressed: _retry,
                        ),
                        const SizedBox(height: SSpacing.sm),
                        SButton(
                          label: l10n.checkoutOpenInBrowser,
                          variant: SButtonVariant.secondary,
                          icon: Icons.open_in_browser,
                          onPressed: _openInBrowser,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
