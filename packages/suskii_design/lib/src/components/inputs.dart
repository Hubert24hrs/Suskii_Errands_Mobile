import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:suskii_domain/suskii_domain.dart';

import '../tokens/spacing.dart';

/// Labeled text field wired to the design-system input theme.
class STextField extends StatelessWidget {
  const STextField({
    required this.label,
    super.key,
    this.controller,
    this.hint,
    this.errorText,
    this.keyboardType,
    this.maxLines = 1,
    this.maxLength,
    this.textInputAction,
    this.onChanged,
    this.semanticLabel,
    this.helper,
    this.focusNode,
    this.enabled = true,
    this.personal = false,
    this.textCapitalization = TextCapitalization.none,
  });

  final String label;
  final TextEditingController? controller;
  final String? hint;

  /// A sentence under the field that stays while somebody types, where
  /// [errorText] takes its place.
  final String? helper;
  final String? errorText;
  final FocusNode? focusNode;
  final bool enabled;

  /// For numbers and names from an ID: the keyboard does not correct them,
  /// suggest them or learn them.
  final bool personal;
  final TextCapitalization textCapitalization;
  final TextInputType? keyboardType;
  final int maxLines;

  /// The most characters the field takes, with a count under it.
  final int? maxLength;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onChanged;

  /// Names the field itself for a screen reader, which otherwise hears
  /// [label] as a text of its own before it.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final field = TextField(
      controller: controller,
      focusNode: focusNode,
      enabled: enabled,
      keyboardType: keyboardType,
      maxLines: maxLines,
      maxLength: maxLength,
      textInputAction: textInputAction,
      textCapitalization: textCapitalization,
      autocorrect: !personal,
      enableSuggestions: !personal,
      enableIMEPersonalizedLearning: !personal,
      onChanged: onChanged,
      decoration: InputDecoration(
        hintText: hint,
        helperText: helper,
        helperMaxLines: 5,
        errorText: errorText,
        // A message that ends in an ellipsis helps nobody.
        errorMaxLines: 5,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ExcludeSemantics(
          excluding: semanticLabel != null,
          child: Text(label, style: Theme.of(context).textTheme.labelLarge),
        ),
        const SizedBox(height: SSpacing.xs),
        if (semanticLabel == null)
          field
        else
          Semantics(label: semanticLabel, child: field),
      ],
    );
  }
}

class SDialCode {
  const SDialCode({required this.countryCode, required this.dialCode});

  final String countryCode;
  final String dialCode;

  @override
  bool operator ==(Object other) =>
      other is SDialCode &&
      other.countryCode == countryCode &&
      other.dialCode == dialCode;

  @override
  int get hashCode => Object.hash(countryCode, dialCode);
}

/// Phone input with country dial-code picker. The field takes a number as
/// people write one, `+`, brackets, dots and dashes included; reading it as
/// E.164 is the caller's job (`mobileNumberToE164`).
class SPhoneField extends StatelessWidget {
  const SPhoneField({
    required this.label,
    required this.codes,
    required this.selectedCode,
    required this.onCodeChanged,
    super.key,
    this.fieldKey,
    this.controller,
    this.errorText,
    this.onChanged,
    this.onSubmitted,
  });

  final String label;
  final List<SDialCode> codes;
  final SDialCode selectedCode;
  final ValueChanged<SDialCode> onCodeChanged;

  /// Key for the number's own text field; the code picker is a text field
  /// too.
  final Key? fieldKey;
  final TextEditingController? controller;
  final String? errorText;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    // The picker beside the number has a fixed width, which the code itself
    // outgrows at large text sizes (Android's 1.5 and up): there it goes
    // above the number at full width, and the number gets the whole line.
    final stacked = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    final picker = DropdownMenu<SDialCode>(
      initialSelection: selectedCode,
      onSelected: (SDialCode? code) {
        if (code != null) onCodeChanged(code);
      },
      dropdownMenuEntries: codes
          .map(
            // The field shows the code alone; the list names the country.
            (SDialCode c) => DropdownMenuEntry<SDialCode>(
              value: c,
              label: c.dialCode,
              labelWidget: Text('${c.countryCode} ${c.dialCode}'),
            ),
          )
          .toList(),
      width: stacked ? null : 140,
      expandedInsets: stacked ? EdgeInsets.zero : null,
    );
    final number = TextField(
      key: fieldKey,
      controller: controller,
      keyboardType: TextInputType.phone,
      inputFormatters: <TextInputFormatter>[
        FilteringTextInputFormatter.allow(RegExp(r'[0-9 +().-]')),
      ],
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      // Beside the picker the field is narrow: let the error wrap rather than
      // end in an ellipsis.
      decoration: InputDecoration(errorText: errorText, errorMaxLines: 3),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: SSpacing.xs),
        if (stacked) ...<Widget>[
          picker,
          const SizedBox(height: SSpacing.sm),
          number,
        ] else
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SizedBox(height: SSpacing.minTouchTarget, child: picker),
              const SizedBox(width: SSpacing.sm),
              Expanded(child: number),
            ],
          ),
      ],
    );
  }
}

/// Currency amount input. Emits INTEGER MINOR UNITS only — the exponent comes
/// from the currency's ISO 4217 table (e.g. XOF has no decimal part).
class SMoneyField extends StatelessWidget {
  const SMoneyField({
    required this.label,
    required this.currencyCode,
    super.key,
    this.controller,
    this.errorText,
    this.onChangedMinorUnits,
  });

  final String label;
  final String currencyCode;
  final TextEditingController? controller;
  final String? errorText;
  final ValueChanged<int?>? onChangedMinorUnits;

  void _handle(String raw) {
    final callback = onChangedMinorUnits;
    if (callback == null) return;
    final cleaned = raw.replaceAll(RegExp('[^0-9.]'), '');
    if (cleaned.isEmpty) {
      callback(null);
      return;
    }
    final exponent = Money.exponentOf(currencyCode);
    final parts = cleaned.split('.');
    final whole = int.tryParse(parts.first.isEmpty ? '0' : parts.first) ?? 0;
    var minor = whole;
    for (var i = 0; i < exponent; i++) {
      minor *= 10;
    }
    if (exponent > 0 && parts.length > 1) {
      final fracRaw = parts[1].length > exponent
          ? parts[1].substring(0, exponent)
          : parts[1].padRight(exponent, '0');
      minor += int.tryParse(fracRaw) ?? 0;
    }
    callback(minor);
  }

  @override
  Widget build(BuildContext context) {
    final exponent = Money.exponentOf(currencyCode);
    final prefix = Money(0, currencyCode).symbol;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: SSpacing.xs),
        TextField(
          controller: controller,
          keyboardType: TextInputType.numberWithOptions(decimal: exponent > 0),
          inputFormatters: <TextInputFormatter>[
            FilteringTextInputFormatter.allow(
              RegExp(exponent > 0 ? r'[0-9.]' : '[0-9]'),
            ),
          ],
          onChanged: _handle,
          decoration: InputDecoration(prefixText: prefix, errorText: errorText),
        ),
      ],
    );
  }
}
