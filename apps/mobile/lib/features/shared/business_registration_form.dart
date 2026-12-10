import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/labels.dart';
import '../../app/providers.dart';

final RegExp _email = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
final RegExp _phone = RegExp(r'^\+?[0-9]{7,15}$');

String _digitsAndPlus(String value) => value.replaceAll(RegExp('[^0-9+]'), '');

/// The company details `register_business` takes, as editable state. Shared
/// by the provider onboarding page, the business console and the customer's
/// "Register your business" sheet so the three ask the same questions.
class BusinessFormState {
  BusinessFormState() {
    for (final c in _controllers) {
      c.addListener(_changed);
    }
  }

  final legalName = TextEditingController();
  final registrationNumber = TextEditingController();
  final taxId = TextEditingController();
  final industry = TextEditingController();
  final address = TextEditingController();
  final city = TextEditingController();
  final email = TextEditingController();
  final phone = TextEditingController();
  BusinessType? type;
  String? stateRegion;

  /// Bumped on every edit so the owner can drop a held idempotency key: a
  /// changed form is a different intent, not a retry.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  List<TextEditingController> get _controllers => <TextEditingController>[
    legalName,
    registrationNumber,
    taxId,
    industry,
    address,
    city,
    email,
    phone,
  ];

  void _changed() => revision.value++;

  void setType(BusinessType? value) {
    type = value;
    _changed();
  }

  void setStateRegion(String? value) {
    stateRegion = value;
    _changed();
  }

  /// Fills what the server already holds. The registration number is never
  /// returned in full, so it is left for the person to enter.
  void prefill(BusinessAccount account) {
    legalName.text = account.legalName;
    type = account.businessType;
    industry.text = account.industry ?? '';
    address.text = account.addressLine ?? '';
    city.text = account.city ?? '';
    stateRegion = account.stateRegion;
    email.text = account.contactEmail ?? '';
    phone.text = account.contactPhone ?? '';
    _changed();
  }

  String get _number =>
      registrationNumber.text.replaceAll(RegExp(r'[\s./-]'), '');

  bool get emailValid => _email.hasMatch(email.text.trim());
  bool get phoneValid => _phone.hasMatch(_digitsAndPlus(phone.text.trim()));

  bool get valid {
    final name = legalName.text.trim();
    return name.length >= 2 &&
        name.length <= 160 &&
        _number.length >= 3 &&
        _number.length <= 40 &&
        type != null &&
        address.text.trim().isNotEmpty &&
        city.text.trim().isNotEmpty &&
        (stateRegion?.trim().isNotEmpty ?? false) &&
        emailValid &&
        phoneValid;
  }

  BusinessRegistrationInput toInput(BusinessPurpose purpose) =>
      BusinessRegistrationInput(
        purpose: purpose,
        legalName: legalName.text.trim(),
        registrationNumber: registrationNumber.text.trim(),
        businessType: type!,
        taxId: taxId.text.trim(),
        industry: industry.text.trim(),
        addressLine: address.text.trim(),
        city: city.text.trim(),
        stateRegion: stateRegion?.trim(),
        contactEmail: email.text.trim(),
        contactPhone: _digitsAndPlus(phone.text.trim()),
      );

  void dispose() {
    for (final c in _controllers) {
      c.dispose();
    }
    revision.dispose();
  }
}

/// The company-details fields. [states] are the country's states or
/// regions by name; without them the state is typed.
class BusinessFormFields extends StatelessWidget {
  const BusinessFormFields({
    super.key,
    required this.form,
    this.states = const <String>[],
    this.confirmNumber = false,
  });

  final BusinessFormState form;
  final List<String> states;

  /// The business exists already: the number is asked again only to prove
  /// it is the same one.
  final bool confirmNumber;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ValueListenableBuilder<int>(
      valueListenable: form.revision,
      builder: (context, _, _) {
        final emailText = form.email.text.trim();
        final phoneText = form.phone.text.trim();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            STextField(
              key: const ValueKey<String>('business.legalName'),
              label: l10n.businessLegalName,
              controller: form.legalName,
            ),
            const SizedBox(height: SSpacing.md),
            STextField(
              key: const ValueKey<String>('business.number'),
              label: l10n.businessRegistrationNumber,
              hint: confirmNumber
                  ? l10n.businessRegistrationConfirmHint
                  : l10n.businessRegistrationNumberHint,
              controller: form.registrationNumber,
            ),
            const SizedBox(height: SSpacing.md),
            LayoutBuilder(
              builder: (context, constraints) => DropdownMenu<BusinessType>(
                key: const ValueKey<String>('business.type'),
                width: constraints.maxWidth,
                label: Text(l10n.businessTypeLabel),
                initialSelection: form.type,
                dropdownMenuEntries: <DropdownMenuEntry<BusinessType>>[
                  for (final type in BusinessType.values)
                    DropdownMenuEntry<BusinessType>(
                      value: type,
                      label: businessTypeLabel(l10n, type),
                    ),
                ],
                onSelected: form.setType,
              ),
            ),
            const SizedBox(height: SSpacing.md),
            STextField(
              key: const ValueKey<String>('business.taxId'),
              label: l10n.businessTaxId,
              controller: form.taxId,
            ),
            const SizedBox(height: SSpacing.md),
            STextField(
              key: const ValueKey<String>('business.industry'),
              label: l10n.businessIndustry,
              controller: form.industry,
            ),
            const SizedBox(height: SSpacing.md),
            STextField(
              key: const ValueKey<String>('business.address'),
              label: l10n.businessAddress,
              controller: form.address,
            ),
            const SizedBox(height: SSpacing.md),
            STextField(
              key: const ValueKey<String>('business.city'),
              label: l10n.businessCity,
              controller: form.city,
            ),
            const SizedBox(height: SSpacing.md),
            if (states.isNotEmpty)
              LayoutBuilder(
                builder: (context, constraints) => DropdownMenu<String>(
                  key: const ValueKey<String>('business.state'),
                  width: constraints.maxWidth,
                  menuHeight: 360,
                  enableFilter: true,
                  requestFocusOnTap: true,
                  label: Text(l10n.businessStateRegion),
                  initialSelection: states.contains(form.stateRegion)
                      ? form.stateRegion
                      : null,
                  dropdownMenuEntries: <DropdownMenuEntry<String>>[
                    for (final name in states)
                      DropdownMenuEntry<String>(value: name, label: name),
                  ],
                  onSelected: form.setStateRegion,
                ),
              )
            else
              STextField(
                key: const ValueKey<String>('business.state'),
                label: l10n.businessStateRegion,
                onChanged: form.setStateRegion,
              ),
            const SizedBox(height: SSpacing.md),
            STextField(
              key: const ValueKey<String>('business.email'),
              label: l10n.businessEmail,
              controller: form.email,
              keyboardType: TextInputType.emailAddress,
              errorText: emailText.isNotEmpty && !form.emailValid
                  ? l10n.errInvalidInput
                  : null,
            ),
            const SizedBox(height: SSpacing.md),
            STextField(
              key: const ValueKey<String>('business.phone'),
              label: l10n.businessPhone,
              controller: form.phone,
              keyboardType: TextInputType.phone,
              errorText: phoneText.isNotEmpty && !form.phoneValid
                  ? l10n.errInvalidInput
                  : null,
            ),
          ],
        );
      },
    );
  }
}

/// The state or region names of the signed-in user's country pack.
List<String> countryStateNames(WidgetRef ref) {
  final pack = ref.watch(bootstrapProvider).value?.countryPack;
  return <String>[
    for (final area in pack?.serviceAreas ?? const <ServiceArea>[]) area.name,
  ];
}

/// Registers a business in a bottom sheet and returns its id, or null when
/// the person closes it. Errors stay in the sheet so nothing typed is lost.
Future<String?> showBusinessRegistrationSheet(
  BuildContext context, {
  required BusinessPurpose purpose,
}) => showModalBottomSheet<String>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => _BusinessRegistrationSheet(purpose: purpose),
);

class _BusinessRegistrationSheet extends ConsumerStatefulWidget {
  const _BusinessRegistrationSheet({required this.purpose});

  final BusinessPurpose purpose;

  @override
  ConsumerState<_BusinessRegistrationSheet> createState() =>
      _BusinessRegistrationSheetState();
}

class _BusinessRegistrationSheetState
    extends ConsumerState<_BusinessRegistrationSheet> {
  final BusinessFormState _form = BusinessFormState();
  bool _busy = false;
  Object? _error;

  /// One key per registration intent (M3.14), dropped when the form changes.
  String? _key;

  @override
  void initState() {
    super.initState();
    _form.revision.addListener(_onEdit);
  }

  void _onEdit() {
    _key = null;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _form.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      _key ??= newIdempotencyKey();
      final id = await ref
          .read(organizationRepositoryProvider)
          .registerBusiness(
            _form.toInput(widget.purpose),
            idempotencyKey: _key!,
          );
      ref
        ..invalidate(myBusinessAccountsProvider)
        ..invalidate(myOrganizationProvider);
      if (mounted) Navigator.of(context).pop(id);
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            SSpacing.lg,
            0,
            SSpacing.lg,
            SSpacing.lg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                l10n.businessRegisterTitle,
                style: theme.textTheme.titleLarge,
              ),
              const SizedBox(height: SSpacing.lg),
              BusinessFormFields(form: _form, states: countryStateNames(ref)),
              if (widget.purpose == BusinessPurpose.provider) ...<Widget>[
                const SizedBox(height: SSpacing.md),
                Text(
                  l10n.businessVerificationNote,
                  style: theme.textTheme.bodySmall,
                ),
              ],
              if (_error != null) ...<Widget>[
                const SizedBox(height: SSpacing.md),
                Text(
                  localizedError(l10n, _error!),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
              const SizedBox(height: SSpacing.lg),
              SButton(
                key: const ValueKey<String>('business.submit'),
                label: l10n.businessRegisterSubmit,
                loading: _busy,
                onPressed: _form.valid && !_busy ? _submit : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A short card of a registered business: name, masked number, status.
class BusinessSummaryCard extends StatelessWidget {
  const BusinessSummaryCard({super.key, required this.account});

  final BusinessAccount account;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final place = <String>[
      ?account.city,
      ?account.stateRegion,
    ].where((s) => s.trim().isNotEmpty).join(', ');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(account.legalName, style: theme.textTheme.titleMedium),
            const SizedBox(height: SSpacing.xs),
            if (account.businessType != null)
              Text(
                businessTypeLabel(l10n, account.businessType!),
                style: muted,
              ),
            if (account.registrationMasked != null)
              Text(
                l10n.businessRegistrationMasked(account.registrationMasked!),
                style: muted,
              ),
            if (place.isNotEmpty) Text(place, style: muted),
            const SizedBox(height: SSpacing.sm),
            Wrap(
              spacing: SSpacing.sm,
              children: <Widget>[
                Chip(
                  label: Text(
                    l10n.businessStatusLine(
                      verificationStatusLabel(l10n, account.verificationStatus),
                    ),
                  ),
                ),
                if (account.suspended)
                  Chip(label: Text(l10n.businessSuspended)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
