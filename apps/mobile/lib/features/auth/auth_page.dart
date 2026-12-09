import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/device_country.dart';
import '../../app/error_l10n.dart';
import '../../app/external_links.dart';
import '../../app/providers.dart';
import '../../app/router.dart';
import '../../app/social_sign_in.dart';

/// Which part of signing in the page is showing.
enum AuthStep {
  /// Email and password, Google and Apple.
  signIn,

  /// A new account: email, password twice.
  create,

  /// The code GoTrue emailed to confirm a new account.
  confirm,

  /// "Forgot password": the email to send a reset code to.
  resetRequest,

  /// The reset code and the new password.
  resetVerify,
}

/// Email and password, Google and Apple (2026-12-01). Phone sign in has
/// ended in the app; the backend still answers the 1.4 builds that use it.
///
/// On success the router redirect takes over: this page never navigates
/// itself. Every message about an email is worded so it never says whether
/// the email has an account.
class AuthPage extends ConsumerStatefulWidget {
  const AuthPage({super.key, this.initialStep = AuthStep.signIn});

  final AuthStep initialStep;

  @override
  ConsumerState<AuthPage> createState() => _AuthPageState();
}

final RegExp _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

/// The password rule the server enforces (`supabase/config.toml`): 8 or
/// more characters with letters and digits. Checked here only to say so
/// before a round trip.
bool isStrongPassword(String value) =>
    value.length >= 8 &&
    RegExp('[A-Za-z]').hasMatch(value) &&
    RegExp('[0-9]').hasMatch(value);

class _AuthPageState extends ConsumerState<AuthPage> {
  static const Duration _resendCooldown = Duration(seconds: 30);

  final TextEditingController _email = TextEditingController();
  final TextEditingController _password = TextEditingController();
  final TextEditingController _passwordAgain = TextEditingController();
  final TextEditingController _code = TextEditingController();

  late AuthStep _step = widget.initialStep;
  bool _busy = false;
  bool _obscure = true;
  bool _emailInvalid = false;
  bool _passwordInvalid = false;
  bool _mismatch = false;
  Object? _error;
  Timer? _cooldownTimer;
  int _cooldownLeft = 0;

  /// The reset code was accepted (it signed the person in), so a retry only
  /// saves the password: the code is spent.
  bool _resetVerified = false;
  late final BoolFlag _recovery = ref.read(passwordRecoveryProvider.notifier);

  @override
  void dispose() {
    // Never leave the router held on this page once it is gone. Not now:
    // a provider cannot change while the tree is being torn down.
    if (_resetVerified) {
      unawaited(Future<void>.microtask(() => _recovery.set(false)));
    }
    _cooldownTimer?.cancel();
    _email.dispose();
    _password.dispose();
    _passwordAgain.dispose();
    _code.dispose();
    super.dispose();
  }

  /// The country a new account is created in: the one the server serves for
  /// this device, so the profile and the screens before sign in agree.
  String get _country =>
      ref.read(bootstrapProvider).value?.countryPack.countryCode ??
      ref.read(selectedCountryProvider) ??
      fallbackCountryCode;

  String get _language => Localizations.localeOf(context).languageCode;

  String? _validEmail() {
    final email = _email.text.trim();
    if (_emailPattern.hasMatch(email)) return email;
    setState(() => _emailInvalid = true);
    return null;
  }

  void _go(AuthStep step) {
    _cooldownTimer?.cancel();
    setState(() {
      _step = step;
      _error = null;
      _emailInvalid = false;
      _passwordInvalid = false;
      _mismatch = false;
      _cooldownLeft = 0;
      _code.clear();
      if (step == AuthStep.signIn || step == AuthStep.create) {
        _passwordAgain.clear();
      }
      if (step == AuthStep.resetVerify) _password.clear();
    });
  }

  void _startCooldown() {
    _cooldownTimer?.cancel();
    setState(() => _cooldownLeft = _resendCooldown.inSeconds);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) return timer.cancel();
      setState(() => _cooldownLeft--);
      if (_cooldownLeft <= 0) timer.cancel();
    });
  }

  /// Runs [action] with the page busy; an error stays on the page.
  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signIn() async {
    final email = _validEmail();
    if (email == null) return;
    if (_password.text.isEmpty) {
      setState(() => _passwordInvalid = true);
      return;
    }
    await _run(() async {
      final auth = ref.read(authRepositoryProvider);
      try {
        await auth.signInWithPassword(email, _password.text);
        unawaited(HapticFeedback.mediumImpact());
      } on AppError catch (error) {
        // The password was right and the email is not confirmed yet: ask for
        // the code first, then send it again. A failed resend (the mail
        // provider's rate limit) then shows on the code step, where a code
        // that already arrived can still be typed, rather than on sign-in.
        if (error.code != ErrorCodes.emailNotConfirmed) rethrow;
        if (!mounted) return;
        _go(AuthStep.confirm);
        await auth.resendSignUpCode(email);
        if (!mounted) return;
        _startCooldown();
      }
    });
  }

  Future<void> _create() async {
    final email = _validEmail();
    if (email == null) return;
    if (!isStrongPassword(_password.text)) {
      setState(() => _passwordInvalid = true);
      return;
    }
    if (_password.text != _passwordAgain.text) {
      setState(() => _mismatch = true);
      return;
    }
    await _run(() async {
      await ref
          .read(authRepositoryProvider)
          .signUpWithPassword(
            email,
            _password.text,
            countryCode: _country,
            language: _language,
          );
      if (!mounted) return;
      _go(AuthStep.confirm);
      _startCooldown();
    });
  }

  Future<void> _confirm() async {
    final email = _email.text.trim();
    await _run(() async {
      await ref.read(authRepositoryProvider).confirmSignUp(email, _code.text);
      unawaited(HapticFeedback.mediumImpact());
    });
  }

  Future<void> _resendConfirm() => _run(() async {
    await ref.read(authRepositoryProvider).resendSignUpCode(_email.text.trim());
    _startCooldown();
  });

  Future<void> _sendReset() async {
    final email = _validEmail();
    if (email == null) return;
    await _run(() async {
      await ref.read(authRepositoryProvider).requestPasswordReset(email);
      if (!mounted) return;
      _go(AuthStep.resetVerify);
      _startCooldown();
    });
  }

  Future<void> _resendReset() => _run(() async {
    await ref
        .read(authRepositoryProvider)
        .requestPasswordReset(_email.text.trim());
    _startCooldown();
  });

  /// Checks the code, which signs in, then sets the password. The router is
  /// held on this page ([passwordRecoveryProvider]) until the password is
  /// saved, so a failure to save it shows here and Save tries again.
  Future<void> _savePassword() async {
    if (!isStrongPassword(_password.text)) {
      setState(() => _passwordInvalid = true);
      return;
    }
    final l10n = AppLocalizations.of(context);
    await _run(() async {
      final auth = ref.read(authRepositoryProvider);
      if (!_resetVerified) {
        _recovery.set(true);
        try {
          await auth.verifyPasswordReset(_email.text.trim(), _code.text);
        } on Object {
          _recovery.set(false);
          rethrow;
        }
        _resetVerified = true;
      }
      await auth.updatePassword(_password.text);
      unawaited(HapticFeedback.mediumImpact());
      if (mounted) showSToast(context, l10n.authPasswordSaved);
      _resetVerified = false;
      _recovery.set(false);
    });
  }

  /// Back to sign in. Once a reset code has signed the person in, that means
  /// carrying on signed in without the new password, which is theirs to
  /// choose: the router then leaves this page.
  void _backToSignIn() {
    if (_resetVerified) {
      _resetVerified = false;
      _recovery.set(false);
      return;
    }
    _go(AuthStep.signIn);
  }

  /// Google or Apple: the device's SDK issues an ID token and the backend
  /// turns it into a session, taking the device's country for a new account.
  Future<void> _social(SocialProvider provider) => _run(() async {
    try {
      final credential = await ref.read(socialSignInProvider).obtain(provider);
      if (!mounted) return;
      await ref
          .read(authRepositoryProvider)
          .signInWithIdToken(
            credential.provider,
            idToken: credential.idToken,
            rawNonce: credential.rawNonce,
            countryCode: _country,
            language: _language,
          );
      unawaited(HapticFeedback.mediumImpact());
    } on SocialSignInCancelled {
      // Closing the sheet is a choice, not a failure.
    }
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final config = ref.watch(appConfigProvider);
    final muted = theme.textTheme.bodyLarge?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );

    final (String title, String subtitle) = switch (_step) {
      AuthStep.signIn => (l10n.authTitle, l10n.authPasswordSubtitle),
      AuthStep.create => (l10n.authCreateTitle, l10n.authCreateSubtitle),
      AuthStep.confirm => (
        l10n.authConfirmTitle,
        l10n.authConfirmSentNote(_email.text.trim()),
      ),
      AuthStep.resetRequest => (l10n.authResetTitle, l10n.authResetSubtitle),
      AuthStep.resetVerify => (
        l10n.authResetTitle,
        l10n.authResetSentNote(_email.text.trim()),
      ),
    };

    return PopScope(
      canPop: _step == AuthStep.signIn,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_busy) _go(AuthStep.signIn);
      },
      child: Scaffold(
        body: SAuroraBackground(
          intensity: 0.7,
          child: SafeArea(
            child: AutofillGroup(
              child: ListView(
                padding: const EdgeInsets.symmetric(
                  horizontal: SSpacing.gutter,
                  vertical: SSpacing.xl,
                ),
                children: <Widget>[
                  const SizedBox(height: SSpacing.lg),
                  const Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: SBrandMark(size: 96),
                  ),
                  const SizedBox(height: SSpacing.xl),
                  Text(title, style: theme.textTheme.displaySmall),
                  const SizedBox(height: SSpacing.sm),
                  Text(
                    subtitle,
                    key: const ValueKey<String>('auth.subtitle'),
                    style: muted,
                  ),
                  const SizedBox(height: SSpacing.xl),
                  ..._fields(l10n, theme),
                  if (_error != null) ...<Widget>[
                    const SizedBox(height: SSpacing.md),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        localizedError(l10n, _error!),
                        key: const ValueKey<String>('auth.error'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: SSpacing.xl),
                  ..._actions(l10n, theme),
                  if (config.usesMockBackend &&
                      (_step == AuthStep.confirm ||
                          _step == AuthStep.resetVerify)) ...<Widget>[
                    const SizedBox(height: SSpacing.sm),
                    Text(
                      l10n.authDemoHint,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: SSpacing.xl),
                  _LegalNotice(
                    privacyUrl: config.privacyPolicyUrl,
                    termsUrl: config.termsUrl,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _emailField(AppLocalizations l10n, {bool enabled = true}) => TextField(
    key: const ValueKey<String>('auth.email'),
    controller: _email,
    enabled: enabled && !_busy,
    keyboardType: TextInputType.emailAddress,
    autofillHints: const <String>[AutofillHints.email],
    textInputAction: TextInputAction.next,
    onChanged: (_) => setState(() {
      _error = null;
      _emailInvalid = false;
    }),
    decoration: InputDecoration(
      labelText: l10n.authEmailLabel,
      prefixIcon: const Icon(Icons.mail_outline),
      errorText: _emailInvalid ? l10n.authEmailInvalid : null,
    ),
  );

  Widget _passwordField(
    AppLocalizations l10n, {
    required Key key,
    required TextEditingController controller,
    required String label,
    required bool newPassword,
    String? helper,
    String? error,
    VoidCallback? onSubmitted,
  }) => TextField(
    key: key,
    controller: controller,
    enabled: !_busy,
    obscureText: _obscure,
    enableSuggestions: false,
    autocorrect: false,
    autofillHints: <String>[
      if (newPassword) AutofillHints.newPassword else AutofillHints.password,
    ],
    textInputAction: onSubmitted == null
        ? TextInputAction.next
        : TextInputAction.done,
    onSubmitted: onSubmitted == null ? null : (_) => onSubmitted(),
    onChanged: (_) => setState(() {
      _error = null;
      _passwordInvalid = false;
      _mismatch = false;
    }),
    decoration: InputDecoration(
      labelText: label,
      helperText: helper,
      helperMaxLines: 2,
      errorText: error,
      prefixIcon: const Icon(Icons.lock_outline),
      suffixIcon: IconButton(
        tooltip: _obscure ? l10n.authShowPassword : l10n.authHidePassword,
        icon: Icon(
          _obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
        ),
        onPressed: () => setState(() => _obscure = !_obscure),
      ),
    ),
  );

  Widget _codeField(AppLocalizations l10n, ThemeData theme) => TextField(
    key: const ValueKey<String>('auth.code'),
    controller: _code,
    autofocus: true,
    enabled: !_busy,
    keyboardType: TextInputType.number,
    textInputAction: TextInputAction.next,
    autofillHints: const <String>[AutofillHints.oneTimeCode],
    maxLength: 6,
    inputFormatters: <TextInputFormatter>[
      FilteringTextInputFormatter.digitsOnly,
    ],
    style: theme.textTheme.headlineSmall?.copyWith(letterSpacing: 8),
    onChanged: (_) => setState(() => _error = null),
    decoration: InputDecoration(labelText: l10n.authCodeLabel, counterText: ''),
  );

  List<Widget> _fields(AppLocalizations l10n, ThemeData theme) {
    final passwordRuleError = _passwordInvalid ? l10n.errWeakPassword : null;
    switch (_step) {
      case AuthStep.signIn:
        return <Widget>[
          _emailField(l10n),
          const SizedBox(height: SSpacing.md),
          _passwordField(
            l10n,
            key: const ValueKey<String>('auth.password'),
            controller: _password,
            label: l10n.authPasswordLabel,
            newPassword: false,
            error: _passwordInvalid ? l10n.authPasswordRule : null,
            onSubmitted: _busy ? null : _signIn,
          ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              key: const ValueKey<String>('auth.forgot'),
              onPressed: _busy ? null : () => _go(AuthStep.resetRequest),
              child: Text(l10n.authForgotPassword),
            ),
          ),
        ];
      case AuthStep.create:
        return <Widget>[
          _emailField(l10n),
          const SizedBox(height: SSpacing.md),
          _passwordField(
            l10n,
            key: const ValueKey<String>('auth.password'),
            controller: _password,
            label: l10n.authPasswordLabel,
            newPassword: true,
            helper: l10n.authPasswordRule,
            error: passwordRuleError,
          ),
          const SizedBox(height: SSpacing.md),
          _passwordField(
            l10n,
            key: const ValueKey<String>('auth.passwordAgain'),
            controller: _passwordAgain,
            label: l10n.authPasswordConfirmLabel,
            newPassword: true,
            error: _mismatch ? l10n.authPasswordMismatch : null,
            onSubmitted: _busy ? null : _create,
          ),
        ];
      case AuthStep.confirm:
        return <Widget>[_codeField(l10n, theme)];
      case AuthStep.resetRequest:
        return <Widget>[_emailField(l10n)];
      case AuthStep.resetVerify:
        return <Widget>[
          _codeField(l10n, theme),
          const SizedBox(height: SSpacing.md),
          _passwordField(
            l10n,
            key: const ValueKey<String>('auth.newPassword'),
            controller: _password,
            label: l10n.authNewPasswordLabel,
            newPassword: true,
            helper: l10n.authPasswordRule,
            error: passwordRuleError,
            onSubmitted: _busy ? null : _savePassword,
          ),
        ];
    }
  }

  Widget _resend(AppLocalizations l10n, Future<void> Function() resend) =>
      Align(
        alignment: AlignmentDirectional.centerEnd,
        child: TextButton(
          key: const ValueKey<String>('auth.resend'),
          onPressed: _busy || _cooldownLeft > 0 ? null : resend,
          child: Text(
            _cooldownLeft > 0
                ? l10n.authResendIn(_cooldownLeft)
                : l10n.authResendCode,
          ),
        ),
      );

  Widget _back(AppLocalizations l10n) => Center(
    child: TextButton(
      key: const ValueKey<String>('auth.back'),
      onPressed: _busy ? null : _backToSignIn,
      child: Text(l10n.authBackToSignIn),
    ),
  );

  List<Widget> _actions(AppLocalizations l10n, ThemeData theme) {
    final small = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final social = ref.watch(socialSignInProvider);
    switch (_step) {
      case AuthStep.signIn:
        return <Widget>[
          SButton(
            key: const ValueKey<String>('auth.signIn'),
            label: l10n.authSignIn,
            loading: _busy,
            onPressed: _busy ? null : _signIn,
          ),
          const SizedBox(height: SSpacing.sm),
          Center(
            child: TextButton(
              key: const ValueKey<String>('auth.toCreate'),
              onPressed: _busy ? null : () => _go(AuthStep.create),
              child: Text(l10n.authNoAccount),
            ),
          ),
          if (social.googleAvailable || social.appleAvailable) ...<Widget>[
            const SizedBox(height: SSpacing.md),
            Row(
              children: <Widget>[
                const Expanded(child: Divider()),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: SSpacing.md),
                  child: Text(l10n.authOrContinueWith, style: small),
                ),
                const Expanded(child: Divider()),
              ],
            ),
            const SizedBox(height: SSpacing.lg),
          ],
          if (social.googleAvailable)
            SButton(
              key: const ValueKey<String>('auth.google'),
              label: l10n.authContinueWithGoogle,
              icon: Icons.g_mobiledata_rounded,
              variant: SButtonVariant.secondary,
              onPressed: _busy ? null : () => _social(SocialProvider.google),
            ),
          if (social.appleAvailable) ...<Widget>[
            const SizedBox(height: SSpacing.sm),
            SButton(
              key: const ValueKey<String>('auth.apple'),
              label: l10n.authContinueWithApple,
              icon: Icons.apple_rounded,
              variant: SButtonVariant.secondary,
              onPressed: _busy ? null : () => _social(SocialProvider.apple),
            ),
          ],
          const SizedBox(height: SSpacing.lg),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                Icons.info_outline,
                size: 16,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: SSpacing.xs),
              Expanded(
                child: Text(
                  l10n.authPhoneEnded,
                  key: const ValueKey<String>('auth.phoneEnded'),
                  style: small,
                ),
              ),
            ],
          ),
        ];
      case AuthStep.create:
        return <Widget>[
          SButton(
            key: const ValueKey<String>('auth.create'),
            label: l10n.authCreateAccount,
            loading: _busy,
            onPressed: _busy ? null : _create,
          ),
          const SizedBox(height: SSpacing.sm),
          Center(
            child: TextButton(
              key: const ValueKey<String>('auth.toSignIn'),
              onPressed: _busy ? null : () => _go(AuthStep.signIn),
              child: Text(l10n.authHaveAccount),
            ),
          ),
        ];
      case AuthStep.confirm:
        return <Widget>[
          SButton(
            key: const ValueKey<String>('auth.confirm'),
            label: l10n.authVerify,
            loading: _busy,
            onPressed: _code.text.length == 6 && !_busy ? _confirm : null,
          ),
          _resend(l10n, _resendConfirm),
          _back(l10n),
        ];
      case AuthStep.resetRequest:
        return <Widget>[
          SButton(
            key: const ValueKey<String>('auth.sendReset'),
            label: l10n.authResetSendCode,
            loading: _busy,
            onPressed: _busy ? null : _sendReset,
          ),
          const SizedBox(height: SSpacing.sm),
          _back(l10n),
        ];
      case AuthStep.resetVerify:
        return <Widget>[
          SButton(
            key: const ValueKey<String>('auth.savePassword'),
            label: l10n.authSavePassword,
            loading: _busy,
            onPressed: _code.text.length == 6 && !_busy ? _savePassword : null,
          ),
          _resend(l10n, _resendReset),
          _back(l10n),
        ];
    }
  }
}

/// "By continuing you agree to the Terms and the Privacy Policy", with both
/// as links. Both stores require the privacy policy to be reachable in-app.
class _LegalNotice extends StatefulWidget {
  const _LegalNotice({required this.privacyUrl, required this.termsUrl});

  final String privacyUrl;
  final String termsUrl;

  @override
  State<_LegalNotice> createState() => _LegalNoticeState();
}

class _LegalNoticeState extends State<_LegalNotice> {
  late final TapGestureRecognizer _terms = TapGestureRecognizer()
    ..onTap = () => openExternalUrl(widget.termsUrl);
  late final TapGestureRecognizer _privacy = TapGestureRecognizer()
    ..onTap = () => openExternalUrl(widget.privacyUrl);

  @override
  void dispose() {
    _terms.dispose();
    _privacy.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final base = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final link = base?.copyWith(
      color: theme.colorScheme.primary,
      fontWeight: FontWeight.w600,
      decoration: TextDecoration.underline,
    );
    return Text.rich(
      TextSpan(
        style: base,
        children: <InlineSpan>[
          TextSpan(text: '${l10n.authLegalPrefix} '),
          TextSpan(text: l10n.legalTerms, style: link, recognizer: _terms),
          TextSpan(text: ' ${l10n.authLegalAnd} '),
          TextSpan(text: l10n.legalPrivacy, style: link, recognizer: _privacy),
          const TextSpan(text: '.'),
        ],
      ),
      textAlign: TextAlign.center,
    );
  }
}
