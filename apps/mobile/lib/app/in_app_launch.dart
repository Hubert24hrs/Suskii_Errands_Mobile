import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

/// A navigation the app made itself: a button, a list row, a notification
/// tap. A link from outside the app (an App Link, another app's intent) can
/// name any route but never carries an `extra`, so a screen that acts the
/// moment it opens (a call that rings with the microphone on, a visit
/// recorded on somebody's Meet profile) acts only when opened with this.
/// Opened from a link, it waits for the person's own tap.
class InAppLaunch {
  const InAppLaunch();
}

/// Whether [state] was opened by the app itself (see [InAppLaunch]).
bool launchedInApp(GoRouterState state) => state.extra is InAppLaunch;

/// The app's own navigation to a screen that acts on open (see
/// [InAppLaunch]).
extension InAppNavigation on BuildContext {
  Future<T?> pushInApp<T extends Object?>(String location) =>
      push<T>(location, extra: const InAppLaunch());
}

/// A screen behind a link from outside the app, held until the person asks
/// for it (see [InAppLaunch]): opening it tells somebody else something, so
/// a link alone does not open it.
class LinkOpenGate extends StatefulWidget {
  const LinkOpenGate({
    required this.open,
    required this.icon,
    required this.label,
    required this.fallback,
    required this.child,
    super.key,
  });

  /// Opened by the app itself: [child] straight away.
  final bool open;
  final IconData icon;

  /// The button that opens [child].
  final String Function(AppLocalizations l10n) label;

  /// Where back goes when there is nothing to go back to.
  final String fallback;
  final Widget child;

  @override
  State<LinkOpenGate> createState() => _LinkOpenGateState();
}

class _LinkOpenGateState extends State<LinkOpenGate> {
  late bool _open = widget.open;

  @override
  Widget build(BuildContext context) {
    if (_open) return widget.child;
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: BackButton(
          onPressed: () =>
              context.canPop() ? context.pop() : context.go(widget.fallback),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(SSpacing.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(widget.icon, size: 48),
                const SizedBox(height: SSpacing.lg),
                SButton(
                  key: const ValueKey<String>('link.open'),
                  label: widget.label(l10n),
                  onPressed: () => setState(() => _open = true),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
