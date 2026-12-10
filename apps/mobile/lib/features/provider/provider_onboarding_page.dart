import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/labels.dart';
import '../../app/providers.dart';
import '../../app/router.dart';
import '../shared/business_registration_form.dart';
import '../shared/service_picker.dart';

/// Provider onboarding (step 1 of provider KYC): account kind, services,
/// service areas and vehicle. Saves via the KYC repository, then continues
/// to the checklist.
class ProviderOnboardingPage extends ConsumerStatefulWidget {
  const ProviderOnboardingPage({super.key});

  @override
  ConsumerState<ProviderOnboardingPage> createState() =>
      _ProviderOnboardingPageState();
}

class _ProviderOnboardingPageState
    extends ConsumerState<ProviderOnboardingPage> {
  final BusinessFormState _business = BusinessFormState();

  ProviderKind _kind = ProviderKind.individual;
  final Set<String> _categoryIds = <String>{};
  final Set<String> _areaIds = <String>{};
  VehicleType _vehicleType = VehicleType.walking;
  bool _busy = false;
  Object? _error;

  /// The business the person already owns, if any. Owned and registered to
  /// provide: nothing is asked again. Owned but registered only to order:
  /// the form is prefilled and the number is asked once more, because the
  /// server never returns it and needs it to add the provider purpose.
  BusinessAccount? _owned;
  bool _prefilled = false;

  /// One key per registration intent, dropped when the form changes.
  String? _registerKey;

  @override
  void initState() {
    super.initState();
    _business.revision.addListener(_onBusinessEdit);
  }

  void _onBusinessEdit() {
    _registerKey = null;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _business.dispose();
    super.dispose();
  }

  bool get _businessReady => (_owned?.isProvider ?? false) || _business.valid;

  bool get _canSave =>
      _categoryIds.isNotEmpty &&
      _areaIds.isNotEmpty &&
      (_kind == ProviderKind.individual || _businessReady);

  void _applyOwned(List<BusinessAccount> accounts) {
    if (_prefilled) return;
    final owned = accounts.where((a) => a.isOwner).firstOrNull;
    if (owned == null) return;
    _prefilled = true;
    _owned = owned;
    _kind = ProviderKind.business;
    if (!owned.isProvider) _business.prefill(owned);
  }

  /// One key per save intent (M3.14): kept on failure so a retry replays
  /// instead of writing a second onboarding record.
  String? _saveKey;

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      String? businessName;
      if (_kind == ProviderKind.business) {
        final owned = _owned;
        if (owned != null && owned.isProvider) {
          businessName = owned.legalName;
        } else {
          // Registered first: it is what makes this a business provider,
          // and a refusal (number taken, already in a business) should stop
          // the flow before services are saved against the wrong account.
          _registerKey ??= newIdempotencyKey();
          await ref
              .read(organizationRepositoryProvider)
              .registerBusiness(
                _business.toInput(BusinessPurpose.provider),
                idempotencyKey: _registerKey!,
              );
          ref
            ..invalidate(myBusinessAccountsProvider)
            ..invalidate(myOrganizationProvider);
          businessName = _business.legalName.text.trim();
        }
      }
      _saveKey ??= newIdempotencyKey();
      await ref
          .read(providerKycRepositoryProvider)
          .saveOnboarding(
            ProviderOnboardingInput(
              kind: _kind,
              serviceCategoryIds: _categoryIds.toList(),
              serviceAreaIds: _areaIds.toList(),
              vehicleType: _vehicleType,
              businessName: businessName,
            ),
            idempotencyKey: _saveKey!,
          );
      _saveKey = null;
      if (mounted) context.go('${AppRoutes.providerKyc}?firstRun=1');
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
    final categories = ref.watch(categoriesProvider);
    final pack = ref.watch(bootstrapProvider).value?.countryPack;
    final accounts = ref.watch(myBusinessAccountsProvider).value;
    if (accounts != null) _applyOwned(accounts);
    // States (Nigeria's service areas), by code for the server and name for
    // people; a pack without them falls back to its launch cities.
    final areas = (pack?.serviceAreas.isNotEmpty ?? false)
        ? pack!.serviceAreas
        : <ServiceArea>[
            for (final city in pack?.launchCities ?? const <String>[])
              ServiceArea(code: city, name: city),
          ];

    return Scaffold(
      appBar: AppBar(title: Text(l10n.providerOnboardingTitle)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(SSpacing.xl),
          children: <Widget>[
            Text(l10n.providerKindLabel, style: theme.textTheme.titleMedium),
            const SizedBox(height: SSpacing.sm),
            SegmentedButton<ProviderKind>(
              segments: <ButtonSegment<ProviderKind>>[
                ButtonSegment<ProviderKind>(
                  value: ProviderKind.individual,
                  label: Text(l10n.providerKindIndividual),
                  icon: const Icon(Icons.person_outline),
                ),
                ButtonSegment<ProviderKind>(
                  value: ProviderKind.business,
                  label: Text(l10n.providerKindBusiness),
                  icon: const Icon(Icons.business_outlined),
                ),
              ],
              selected: <ProviderKind>{_kind},
              onSelectionChanged: (Set<ProviderKind> selection) =>
                  setState(() => _kind = selection.first),
            ),
            if (_kind == ProviderKind.business) ...<Widget>[
              const SizedBox(height: SSpacing.lg),
              if (_owned case final BusinessAccount owned when owned.isProvider)
                BusinessSummaryCard(account: owned)
              else
                BusinessFormFields(
                  form: _business,
                  states: <String>[for (final area in areas) area.name],
                  confirmNumber: _owned != null,
                ),
              const SizedBox(height: SSpacing.sm),
              Text(
                l10n.businessVerificationNote,
                style: theme.textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: SSpacing.xl),
            Text(
              l10n.providerServicesLabel,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: SSpacing.sm),
            categories.when(
              loading: () => const SSkeletonListTile(),
              error: (Object error, _) => SErrorState(
                title: l10n.stateErrorGeneric,
                message: localizedError(l10n, error),
                retryLabel: l10n.actionRetry,
                onRetry: () => ref.invalidate(categoriesProvider),
              ),
              // The customer's picker, choosing several: one catalogue, so a
              // provider is matched to exactly what customers can ask for.
              data: (List<ServiceCategory> data) => ServiceMultiPickerField(
                categories: data,
                selectedIds: _categoryIds,
                onChanged: (Set<String> ids) => setState(() {
                  _categoryIds
                    ..clear()
                    ..addAll(ids);
                }),
              ),
            ),
            const SizedBox(height: SSpacing.xl),
            Text(l10n.providerAreasLabel, style: theme.textTheme.titleMedium),
            const SizedBox(height: SSpacing.sm),
            LayoutBuilder(
              builder: (context, constraints) => DropdownMenu<String>(
                key: const ValueKey<String>('onboarding.state'),
                width: constraints.maxWidth,
                menuHeight: 360,
                enableFilter: true,
                requestFocusOnTap: true,
                hintText: l10n.providerStateHint,
                leadingIcon: const Icon(Icons.place_outlined),
                initialSelection: _areaIds.isEmpty ? null : _areaIds.first,
                dropdownMenuEntries: <DropdownMenuEntry<String>>[
                  for (final area in areas)
                    DropdownMenuEntry<String>(
                      value: area.code,
                      label: area.name,
                    ),
                ],
                onSelected: (String? code) => setState(() {
                  _areaIds
                    ..clear()
                    ..addAll(<String>[if (code != null) code]);
                }),
              ),
            ),
            const SizedBox(height: SSpacing.xl),
            Text(l10n.providerVehicleLabel, style: theme.textTheme.titleMedium),
            const SizedBox(height: SSpacing.sm),
            DropdownMenu<VehicleType>(
              initialSelection: _vehicleType,
              expandedInsets: EdgeInsets.zero,
              dropdownMenuEntries: <DropdownMenuEntry<VehicleType>>[
                for (final VehicleType type in VehicleType.values)
                  DropdownMenuEntry<VehicleType>(
                    value: type,
                    label: vehicleTypeLabel(l10n, type),
                  ),
              ],
              onSelected: (VehicleType? value) {
                if (value != null) setState(() => _vehicleType = value);
              },
            ),
            if (_error != null) ...<Widget>[
              const SizedBox(height: SSpacing.lg),
              Text(
                localizedError(l10n, _error!),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            const SizedBox(height: SSpacing.xxl),
            SButton(
              label: l10n.actionContinue,
              loading: _busy,
              onPressed: _canSave ? () => unawaited(_save()) : null,
            ),
          ],
        ),
      ),
    );
  }
}
