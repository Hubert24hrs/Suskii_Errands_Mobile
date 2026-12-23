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
/// service areas and vehicle. Starts from what is saved, saves via the KYC
/// repository, then continues to the checklist.
class ProviderOnboardingPage extends ConsumerStatefulWidget {
  const ProviderOnboardingPage({super.key});

  @override
  ConsumerState<ProviderOnboardingPage> createState() =>
      _ProviderOnboardingPageState();
}

class _ProviderOnboardingPageState
    extends ConsumerState<ProviderOnboardingPage> {
  final BusinessFormState _business = BusinessFormState();

  /// The person's own name, which customers read on every offer. Signing up
  /// with an email never asks for one (only Google brings it), so somebody who
  /// works on their own gives it here; a business is known by its own.
  final TextEditingController _name = TextEditingController();
  String _savedName = '';

  ProviderKind _kind = ProviderKind.individual;
  final Set<String> _categoryIds = <String>{};
  final Set<String> _areaIds = <String>{};
  VehicleType _vehicleType = VehicleType.walking;
  bool _busy = false;
  Object? _error;

  /// Whether the form shows what the server has, and why it could not.
  bool _loaded = false;
  Object? _loadError;

  /// Staff have approved this provider. What they approved is then fixed:
  /// the server refuses another vehicle or business name, and by that time
  /// the services and states of the same save have already been replaced.
  bool _approved = false;

  /// The business the person already owns, if any. Owned and registered to
  /// provide: nothing is asked again. Owned but registered only to order:
  /// the form is prefilled and the number is asked once more, because the
  /// server never returns it and needs it to add the provider purpose.
  BusinessAccount? _owned;

  /// One key per registration intent, dropped when the form changes.
  String? _registerKey;

  @override
  void initState() {
    super.initState();
    _business.revision.addListener(_onBusinessEdit);
    _savedName =
        ref.read(authStateProvider).value?.user?.displayName.trim() ?? '';
    _name.text = _savedName;
    unawaited(_load());
  }

  /// Saving writes the whole form over what is stored, so nothing can be
  /// saved before it has been read: a form that started blank took services,
  /// states and the vehicle away from whoever came back to it (V14).
  Future<void> _load() async {
    try {
      final team = ref.read(organizationRepositoryProvider);
      final saved = await ref
          .read(providerKycRepositoryProvider)
          .getKycProfile();
      final accounts = await team.getMyBusinessAccounts();
      if (!mounted) return;
      _startFrom(saved, accounts);
      setState(() => _loaded = true);
    } on Object catch (error) {
      if (mounted) setState(() => _loadError = error);
    }
  }

  void _startFrom(ProviderKycProfile saved, List<BusinessAccount> accounts) {
    final answered = saved.serviceCategoryIds.isNotEmpty;
    final owned = accounts.where((a) => a.isOwner).firstOrNull;
    _owned = owned;
    if (owned != null && !owned.isProvider) _business.prefill(owned);
    _kind = answered || owned == null ? saved.kind : ProviderKind.business;
    _categoryIds.addAll(saved.serviceCategoryIds);
    _areaIds.addAll(saved.serviceAreaIds);
    _vehicleType = saved.vehicleType ?? _vehicleType;
    _approved = saved.overallStatus == KycStepStatus.verified;
  }

  void _onBusinessEdit() {
    _registerKey = null;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _business.dispose();
    _name.dispose();
    super.dispose();
  }

  bool get _businessReady => (_owned?.isProvider ?? false) || _business.valid;

  bool _canSave(List<String> services, List<ServiceArea> areas) =>
      services.isNotEmpty &&
      areas.isNotEmpty &&
      (_kind == ProviderKind.individual
          ? _name.text.trim().isNotEmpty
          : _businessReady);

  /// One key per set of answers (M3.14): kept on failure so a retry replays
  /// instead of writing a second onboarding record.
  final IntentKey _saveKey = IntentKey();

  Future<void> _save(List<String> services, List<ServiceArea> areas) async {
    // Somebody may leave while it saves: the rest is saved all the same, and
    // the home has to hear of it.
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final name = _name.text.trim();
      if (_kind == ProviderKind.individual && name != _savedName) {
        await container.read(userRepositoryProvider).updateDisplayName(name);
        _savedName = name;
        container.invalidate(authStateProvider);
      }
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
          businessName = _business.legalName.text.trim();
          await container
              .read(organizationRepositoryProvider)
              .registerBusiness(
                _business.toInput(BusinessPurpose.provider),
                idempotencyKey: _registerKey!,
              );
          container
            ..invalidate(myBusinessAccountsProvider)
            ..invalidate(myOrganizationProvider);
        }
      }
      final input = ProviderOnboardingInput(
        kind: _kind,
        serviceCategoryIds: services,
        serviceAreaIds: <String>[for (final area in areas) area.code],
        vehicleType: _approved ? null : _vehicleType,
        businessName: _approved ? null : businessName,
      );
      await container
          .read(providerKycRepositoryProvider)
          .saveOnboarding(
            input,
            idempotencyKey: _saveKey.of((
              input.kind,
              input.serviceCategoryIds.join(','),
              input.serviceAreaIds.join(','),
              input.vehicleType,
              input.businessName,
            )),
          );
      _saveKey.done();
      // The home and Profile go by the start-up data, which still says that
      // this person has not registered.
      container
        ..invalidate(bootstrapProvider)
        ..invalidate(providerHomeProvider);
      if (!mounted) return;
      if (!_approved) {
        context.go('${AppRoutes.providerKyc}?firstRun=1');
        return;
      }
      // Nothing is left to check.
      showSToast(context, AppLocalizations.of(context).settingsSaved);
      if (context.canPop()) {
        context.pop();
      } else {
        context.go(AppRoutes.providerFeed);
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Straight after sign up this page is alone, with nothing to go back to.
  Widget? _notNow(AppLocalizations l10n) => context.canPop()
      ? null
      : IconButton(
          key: const ValueKey<String>('onboarding.notNow'),
          tooltip: l10n.actionNotNow,
          icon: const Icon(Icons.close_rounded),
          onPressed: () => context.go(AppRoutes.customerHome),
        );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    if (!_loaded) {
      return Scaffold(
        appBar: AppBar(
          leading: _notNow(l10n),
          title: Text(l10n.providerOnboardingTitle),
        ),
        body: SafeArea(
          child: switch (_loadError) {
            null => const Padding(
              padding: EdgeInsets.all(SSpacing.xl),
              child: Column(
                children: <Widget>[SSkeletonListTile(), SSkeletonListTile()],
              ),
            ),
            final error => SErrorState(
              title: l10n.stateErrorGeneric,
              message: localizedError(l10n, error),
              retryLabel: l10n.actionRetry,
              onRetry: () {
                setState(() => _loadError = null);
                unawaited(_load());
              },
            ),
          },
        ),
      );
    }
    final categories = ref.watch(categoriesProvider);
    final pack = ref.watch(bootstrapProvider).value?.countryPack;
    // States (Nigeria's service areas), by code for the server and name for
    // people; a pack without them falls back to its launch cities.
    final areas = (pack?.serviceAreas.isNotEmpty ?? false)
        ? pack!.serviceAreas
        : <ServiceArea>[
            for (final city in pack?.launchCities ?? const <String>[])
              ServiceArea(code: city, name: city),
          ];
    // Only what is still on offer: a service or state withdrawn since it was
    // saved is nowhere on this form, and the server would refuse the save.
    final services = <String>[
      for (final category in categories.value ?? const <ServiceCategory>[])
        if (_categoryIds.contains(category.id)) category.id,
    ];
    final chosenAreas = <ServiceArea>[
      for (final area in areas)
        if (_areaIds.contains(area.code)) area,
    ];

    return Scaffold(
      appBar: AppBar(
        leading: _notNow(l10n),
        title: Text(l10n.providerOnboardingTitle),
      ),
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
            ] else ...<Widget>[
              const SizedBox(height: SSpacing.xl),
              Text(l10n.profileNameTitle, style: theme.textTheme.titleMedium),
              const SizedBox(height: SSpacing.sm),
              TextField(
                key: const ValueKey<String>('onboarding.name'),
                controller: _name,
                maxLength: 80,
                textCapitalization: TextCapitalization.words,
                autofillHints: const <String>[AutofillHints.name],
                decoration: InputDecoration(
                  hintText: l10n.profileNameTitle,
                  helperText: l10n.providerNameHelp,
                  counterText: '',
                ),
                onChanged: (_) => setState(() {}),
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
                initialSelection: chosenAreas.firstOrNull?.code,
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
            // Older versions took several; the list above holds one.
            if (chosenAreas.length > 1) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              Text(
                l10n.providerStatesSaved(
                  chosenAreas.map((area) => area.name).join(', '),
                ),
                style: theme.textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: SSpacing.xl),
            Text(l10n.providerVehicleLabel, style: theme.textTheme.titleMedium),
            const SizedBox(height: SSpacing.sm),
            if (_approved) ...<Widget>[
              Text(
                vehicleTypeLabel(l10n, _vehicleType),
                style: theme.textTheme.bodyLarge,
              ),
              const SizedBox(height: SSpacing.xs),
              Text(l10n.providerVehicleFixed, style: theme.textTheme.bodySmall),
            ] else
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
              label: _approved ? l10n.actionSave : l10n.actionContinue,
              loading: _busy,
              onPressed: _canSave(services, chosenAreas)
                  ? () => unawaited(_save(services, chosenAreas))
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}
