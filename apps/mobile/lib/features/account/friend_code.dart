import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/idempotency_keys.dart';
import '../../app/providers.dart';

/// How long the person waits for an answer before they are told there was
/// none: at sign up everything else is behind this.
const Duration _answerWithin = Duration(seconds: 10);

/// Records who invited this person, by the code or link they [typed]. Null
/// once it is recorded, else what is wrong with it, in words.
Future<String?> claimFriendCode(
  WidgetRef ref,
  AppLocalizations l10n,
  String typed,
) async {
  final code = referralCodeFrom(typed);
  if (code == null) return l10n.referralCodeInvalid;
  // For the whole app, not one screen: when the answer at sign up is lost,
  // the same code on the Referrals page is the same request, and says "added"
  // rather than "already used".
  final keys = ref.read(idempotencyKeysProvider);
  final intent = 'referral.claim:$code';
  try {
    await ref
        .read(referralRepositoryProvider)
        .claimCode(code, idempotencyKey: keys.forIntent(intent))
        .timeout(_answerWithin);
  } on TimeoutException {
    return l10n.errNetwork;
  } on Object catch (error) {
    return localizedError(l10n, error);
  }
  keys.done(intent);
  return null;
}

/// Where a friend's code, or the whole invitation link, is typed or pasted.
class FriendCodeField extends StatelessWidget {
  const FriendCodeField({
    required this.fieldKey,
    required this.controller,
    required this.label,
    required this.onChanged,
    required this.onSubmitted,
    super.key,
    this.helper,
    this.error,
    this.enabled = true,
  });

  final Key fieldKey;
  final TextEditingController controller;
  final String label;
  final String? helper;
  final String? error;
  final bool enabled;
  final VoidCallback onChanged;
  final VoidCallback onSubmitted;

  @override
  Widget build(BuildContext context) => TextField(
    key: fieldKey,
    controller: controller,
    enabled: enabled,
    // No length limit: a pasted link is longer than a code.
    textCapitalization: TextCapitalization.characters,
    autocorrect: false,
    enableSuggestions: false,
    textInputAction: TextInputAction.done,
    onChanged: (_) => onChanged(),
    onSubmitted: (_) => onSubmitted(),
    decoration: InputDecoration(
      labelText: label,
      helperText: helper,
      helperMaxLines: 3,
      errorText: error,
      errorMaxLines: 3,
    ),
  );
}
