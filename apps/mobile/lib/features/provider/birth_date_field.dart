import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

/// A birth date as somebody types it, part by part.
class BirthDateController {
  final TextEditingController day = TextEditingController();
  final TextEditingController year = TextEditingController();

  /// From 1 for January.
  int? month;

  /// What is wrong with it, or null for a day that there was or will be.
  /// Whether it can be this person's birthday is the server's to say.
  String? problem(AppLocalizations l10n) {
    if (day.text.isEmpty || month == null || year.text.isEmpty) {
      return l10n.idBirthDateEmpty;
    }
    // Also 0095, which is a year of its own.
    if (int.parse(year.text) < 1000) return l10n.idBirthYearShort;
    return date == null ? l10n.idBirthDateImpossible : null;
  }

  DateTime? get date {
    final day = int.tryParse(this.day.text);
    final month = this.month;
    final year = int.tryParse(this.year.text);
    if (day == null || month == null || year == null) return null;
    final date = DateTime(year, month, day);
    // 31 February would be a day in March.
    return date.day == day && date.month == month && date.year == year
        ? date
        : null;
  }

  void dispose() {
    day.dispose();
    year.dispose();
  }
}

/// Asks for a birth date: the day and the year are typed, and the month is
/// chosen by its name, because 4/5 is April to some people and May to others.
///
/// No calendar: nobody finds a day of thirty years ago in one, it cannot be
/// read with large text, and a tap on a year already is a date in it.
class BirthDateField extends StatelessWidget {
  const BirthDateField({
    required this.controller,
    required this.onChanged,
    super.key,
    this.problem,
    this.enabled = true,
  });

  final BirthDateController controller;
  final VoidCallback onChanged;

  /// Said above the three parts, which it is about together.
  final String? problem;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final problem = this.problem;
    final day = _Part(
      name: l10n.idBirthDay,
      child: _digits('id.birthDay', controller.day, 2, TextInputAction.next),
    );
    final month = _Part(
      name: l10n.idBirthMonth,
      child: DropdownMenu<int>(
        key: const ValueKey<String>('id.birthMonth'),
        enabled: enabled,
        initialSelection: controller.month,
        requestFocusOnTap: false,
        expandedInsets: EdgeInsets.zero,
        menuHeight: 320,
        // It does not take the look of the app's fields by itself.
        inputDecorationTheme: theme.inputDecorationTheme,
        dropdownMenuEntries: <DropdownMenuEntry<int>>[
          for (var month = 1; month <= DateTime.monthsPerYear; month++)
            DropdownMenuEntry<int>(
              value: month,
              label: l10n.idBirthMonthName(DateTime(2000, month)),
            ),
        ],
        onSelected: (int? month) {
          controller.month = month;
          onChanged();
        },
      ),
    );
    final year = _Part(
      name: l10n.idBirthYear,
      child: _digits('id.birthYear', controller.year, 4, TextInputAction.done),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(l10n.idBirthDate, style: theme.textTheme.labelLarge),
        const SizedBox(height: SSpacing.xs),
        Text(l10n.idAsPrinted, style: theme.textTheme.bodySmall),
        if (problem != null)
          Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.only(top: SSpacing.xs),
              child: Text(
                problem,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
          ),
        const SizedBox(height: SSpacing.sm),
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints space) {
            final scale = MediaQuery.textScalerOf(context).scale(1);
            // Room for the longest month between the two numbers.
            if (space.maxWidth >= 320 * scale) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SizedBox(width: 64 * scale, child: day),
                  const SizedBox(width: SSpacing.sm),
                  Expanded(child: month),
                  const SizedBox(width: SSpacing.sm),
                  SizedBox(width: 84 * scale, child: year),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                day,
                const SizedBox(height: SSpacing.sm),
                month,
                const SizedBox(height: SSpacing.sm),
                year,
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _digits(
    String key,
    TextEditingController controller,
    int most,
    TextInputAction action,
  ) => TextField(
    key: ValueKey<String>(key),
    controller: controller,
    enabled: enabled,
    keyboardType: TextInputType.number,
    textInputAction: action,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    inputFormatters: <TextInputFormatter>[
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(most),
    ],
    onChanged: (_) => onChanged(),
  );
}

/// One part under its [name]. A screen reader hears which date it belongs to.
class _Part extends StatelessWidget {
  const _Part({required this.name, required this.child});

  final String name;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ExcludeSemantics(
          child: Text(name, style: Theme.of(context).textTheme.labelMedium),
        ),
        const SizedBox(height: SSpacing.xs),
        Semantics(label: '${l10n.idBirthDate}: $name', child: child),
      ],
    );
  }
}
