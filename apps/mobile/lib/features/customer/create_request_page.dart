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
import '../../app/maps.dart';
import '../../app/providers.dart';
import '../../app/router.dart';
import '../shared/business_registration_form.dart';
import '../shared/rest_while.dart';
import '../shared/service_picker.dart';
import 'posted_errand.dart';
import 'request_photo_picker.dart';

/// Optional prefill when the concierge hands off to the form (A.3) or the
/// home category grid preselects a category. Money arrives as minor units
/// only: the currency is always the country's, never the link's, and the
/// form is the ONLY place price fields are set (A.2).
class CreateRequestPrefill {
  const CreateRequestPrefill({
    this.categoryId,
    this.customCategoryLabel,
    this.description,
    this.pickupLabel,
    this.pickupLandmark,
    this.destinationLabel,
    this.urgency,
    this.scheduledAt,
    this.preferredPriceMinor,
  });

  /// A service key, or `custom` with [customCategoryLabel].
  final String? categoryId;
  final String? customCategoryLabel;
  final String? description;
  final String? pickupLabel;
  final String? pickupLandmark;
  final String? destinationLabel;
  final Urgency? urgency;
  final DateTime? scheduledAt;

  /// In minor units of the country's currency.
  final int? preferredPriceMinor;
}

/// Create-request form. Creates a DRAFT first (free, verification not
/// required); publishing is a separate explicit action gated server-side by
/// customer verification (ERR_VERIFICATION_REQUIRED → /verify/customer).
class CreateRequestPage extends ConsumerStatefulWidget {
  const CreateRequestPage({super.key, this.prefill});

  final CreateRequestPrefill? prefill;

  @override
  ConsumerState<CreateRequestPage> createState() => _CreateRequestPageState();
}

class _CreateRequestPageState extends ConsumerState<CreateRequestPage> {
  final _descriptionController = TextEditingController();
  final _customCategoryController = TextEditingController();
  final _pickupController = TextEditingController();
  final _destinationController = TextEditingController();
  final _landmarkController = TextEditingController();
  final _priceController = TextEditingController();
  final _itemFloatController = TextEditingController();
  final _declaredValueController = TextEditingController();
  final _poController = TextEditingController();
  final _costCenterController = TextEditingController();
  final _contactNameController = TextEditingController();
  final _contactPhoneController = TextEditingController();

  String? _categoryId;

  /// Placed for a business rather than the person (2026-12-10).
  bool _forBusiness = false;

  /// The business picked; null means "the only one there is", if exactly
  /// one can order.
  String? _orgId;

  /// Where the pickup is on the map. Matching finds the nearest providers to
  /// this point; without it a request reaches nobody.
  GeoPoint? _pickupPoint;
  Urgency _urgency = Urgency.standard;
  DateTime? _scheduledAt;
  int? _priceMinor;
  int? _itemFloatMinor;
  int? _declaredValueMinor;
  bool _moreOpen = false;

  /// A tap on one of the two buttons is on its way, or went through.
  bool _busy = false;

  /// That tap has taken what the form says, so nothing on it changes any more.
  /// Not before: the form stays open while the tap waits for photos.
  bool _sending = false;

  /// One for both buttons: what one of them wrote, the other goes on with.
  late final PostedErrand _errand = PostedErrand(
    ref.read(requestRepositoryProvider),
  );
  late final RequestPhotoUploads _photos = RequestPhotoUploads(
    () => ref.read(mediaUploadRepositoryProvider),
  );

  @override
  void initState() {
    super.initState();
    final home = ref.read(homePlaceProvider);
    if (home.hasValue) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _applyHome(home.value);
      });
    }
    ref.listenManual<AsyncValue<HomePlace?>>(homePlaceProvider, (_, next) {
      if (next.hasValue && mounted) _applyHome(next.value);
    });
    final prefill = widget.prefill;
    if (prefill != null) {
      _categoryId = prefill.categoryId;
      _customCategoryController.text = prefill.customCategoryLabel ?? '';
      _descriptionController.text = prefill.description ?? '';
      _pickupController.text = prefill.pickupLabel ?? '';
      _landmarkController.text = prefill.pickupLandmark ?? '';
      _destinationController.text = prefill.destinationLabel ?? '';
      _urgency = prefill.urgency ?? _urgency;
      // Handed over in UTC; the form works on the phone's clock. A time that
      // has passed is left for the customer to choose again.
      final scheduledAt = prefill.scheduledAt?.toLocal();
      if (scheduledAt != null && scheduledAt.isAfter(DateTime.now())) {
        _urgency = Urgency.standard;
        _scheduledAt = scheduledAt;
      }
      final priceMinor = prefill.preferredPriceMinor;
      if (priceMinor != null && priceMinor > 0) {
        _priceMinor = priceMinor;
        _priceController.text = _majorText(Money(priceMinor, _currency));
      }
      // Drop-off and landmark live under "More details"; open it when they
      // arrive filled so nothing handed over is hidden.
      _moreOpen =
          _destinationController.text.isNotEmpty ||
          _landmarkController.text.isNotEmpty;
    }
  }

  /// [money] as the person would type it. The currency's exponent decides
  /// where the point goes; a hardcoded /100 shows 100x too little in a
  /// zero-exponent currency such as UGX, and the field would then submit
  /// that amount back.
  static String _majorText(Money money) {
    final exponent = Money.exponentOf(money.currencyCode);
    var factor = 1;
    for (var i = 0; i < exponent; i++) {
      factor *= 10;
    }
    final whole = money.minorUnits ~/ factor;
    final fraction = money.minorUnits % factor;
    return fraction == 0
        ? '$whole'
        : '$whole.${fraction.toString().padLeft(exponent, '0')}';
  }

  void _useBudget(Money money) => setState(() {
    _priceMinor = money.minorUnits;
    _priceController.text = _majorText(money);
  });

  /// Which "When" chip is on. Flexible reads as Now and emergency as Urgent;
  /// the request keeps the value it arrived with until a chip is tapped.
  _When get _when {
    if (_scheduledAt != null) return _When.schedule;
    return switch (_urgency) {
      Urgency.urgent || Urgency.emergency => _When.urgent,
      _ => _When.now,
    };
  }

  /// What the map or the saved home put in the pickup field for the spot the
  /// pin is on. The field is filled again only while it still says that (or
  /// nothing), so a typed address is never overwritten.
  String? _autoPickupLabel;

  /// The address of the spot the pin is on, from the saved home, a search or
  /// the map, when there is one. The field may say something else: what is
  /// typed stays.
  String? _pinAddress;

  /// The saved home address is the default pickup (2026-12-01): applied
  /// once, and only while the person has not set a pickup themselves. A
  /// pickup already named (Ask Suskii's, handed to the form) keeps its name
  /// and starts its pin at home, which is where the map starts anyway:
  /// without that the map sat on its default centre.
  void _applyHome(HomePlace? home) {
    if (home == null || _pickupPoint != null) return;
    final named = _pickupController.text.trim().isNotEmpty;
    setState(() {
      _pickupPoint = home.point;
      _pinAddress = home.label;
      _startedAt = home;
      if (!named) {
        _pickupController.text = home.label;
        _autoPickupLabel = home.label;
      }
    });
  }

  /// The saved home, when this form put the pin there by itself.
  HomePlace? _startedAt;

  /// Where the pin is, while the field names another place, or that it is for
  /// the customer to check where the map has no address for it. Matching and
  /// the provider's way there go by the pin, so they are told. At home is as
  /// near as [PinAddressLookup] takes for the same spot: a phone's map comes
  /// to rest a hair beside where it was put.
  String? _pinNotice(AppLocalizations l10n) {
    final pin = _pickupPoint;
    final text = _pickupController.text.trim();
    if (pin == null ||
        text.isEmpty ||
        text == _autoPickupLabel ||
        _pickupWaiting) {
      return null;
    }
    final at = _pinAddress;
    if (at != null && text.contains(at.trim())) return null;
    final home = _startedAt;
    if (home != null && metresBetween(pin, home.point) < 25) {
      return text.contains(home.label.trim())
          ? null
          : l10n.createPinStillAtHome;
    }
    return at == null ? l10n.createPinCheck : l10n.createPinIsAt(at);
  }

  /// An address the customer searched for by name is the pickup now,
  /// whatever the field said of the last pin.
  void _foundPickup(String label) => setState(() {
    _noPickupAddress = false;
    _pinAddress = streetAddress(label);
    _pickupController.text = label;
    _autoPickupLabel = label;
  });

  void _fillPickupLabel(String label) {
    final current = _pickupController.text.trim();
    final typed = current.isNotEmpty && current != _autoPickupLabel;
    setState(() {
      _noPickupAddress = false;
      _pinAddress = streetAddress(label);
      _autoPickupLabel = typed ? null : label;
      if (!typed && current != label) _pickupController.text = label;
    });
    // Said once, when the field first fills; a pin moved after that just
    // updates the address under it.
    if (current.isEmpty) {
      showSToast(context, AppLocalizations.of(context).mapAddressFilled);
    }
  }

  /// No address was found where the pin is, so it is for the customer to
  /// type; the home address, or one found before, is about another spot.
  bool _noPickupAddress = false;

  /// The address of the spot the pin has moved to, or the place searched for,
  /// is still on its way.
  bool _pickupWaiting = false;

  void _pickupHasNoAddress(bool left) {
    if (!mounted) return;
    setState(() {
      if (left) {
        _pinAddress = null;
        if (_pickupController.text.trim() == _autoPickupLabel) {
          _pickupController.clear();
        }
        _autoPickupLabel = null;
      }
      _noPickupAddress = true;
    });
  }

  @override
  void dispose() {
    _descriptionController.dispose();
    _customCategoryController.dispose();
    _pickupController.dispose();
    _destinationController.dispose();
    _landmarkController.dispose();
    _priceController.dispose();
    _itemFloatController.dispose();
    _declaredValueController.dispose();
    _poController.dispose();
    _costCenterController.dispose();
    _contactNameController.dispose();
    _contactPhoneController.dispose();
    _photos.dispose();
    _cover?.complete();
    super.dispose();
  }

  String get _currency =>
      ref.read(bootstrapProvider).value?.countryPack.currencyCode ?? 'NGN';

  bool get _isCustom => _categoryId == 'custom';

  bool get _valid =>
      _descriptionController.text.trim().isNotEmpty &&
      _pickupController.text.trim().isNotEmpty &&
      _pickupPoint != null &&
      // What it says of the pin comes with the pin's address.
      !_pickupWaiting &&
      _categoryId != null &&
      (!_isCustom || _customCategoryController.text.trim().isNotEmpty) &&
      (!_forBusiness || _selectedBusiness != null);

  /// Businesses the person can order for: owners and dispatchers of a
  /// business that is not suspended.
  List<BusinessAccount> get _orderable =>
      (ref.read(myBusinessAccountsProvider).value ?? const <BusinessAccount>[])
          .where((a) => a.canOrder)
          .toList(growable: false);

  BusinessAccount? get _selectedBusiness {
    final orderable = _orderable;
    final picked = _orgId;
    if (picked == null) return orderable.length == 1 ? orderable.first : null;
    return orderable.where((a) => a.organizationId == picked).firstOrNull;
  }

  /// `setState` for the business part below, which is an extension.
  void _edit(VoidCallback change) => setState(change);

  String? _text(TextEditingController c) {
    final value = c.text.trim();
    return value.isEmpty ? null : value;
  }

  /// The business the errand is for, or null for a personal one.
  RequestBusinessDetails? get _business => _forBusiness
      ? RequestBusinessDetails(
          organizationId: _selectedBusiness?.organizationId,
          poReference: _text(_poController),
          costCenter: _text(_costCenterController),
          onsiteContactName: _text(_contactNameController),
          onsiteContactPhone: _text(_contactPhoneController),
        )
      : null;

  /// A typed zero is no amount: the server refuses a budget, goods money or a
  /// declared value of nothing.
  Money? _money(int? minor) =>
      minor == null || minor == 0 ? null : Money(minor, _currency);

  CreateRequestInput _input() {
    final landmark = _landmarkController.text.trim();
    return CreateRequestInput(
      categoryId: _isCustom ? 'custom' : _categoryId!,
      isCustomCategory: _isCustom,
      customCategoryLabel: _isCustom
          ? _customCategoryController.text.trim()
          : null,
      description: _descriptionController.text.trim(),
      pickup: PlaceRef(
        label: _pickupController.text.trim(),
        point: _pickupPoint,
        landmarkNote: landmark.isEmpty ? null : landmark,
      ),
      destination: _destinationController.text.trim().isEmpty
          ? null
          : PlaceRef(label: _destinationController.text.trim()),
      urgency: _urgency,
      scheduledAt: _scheduledAt,
      preferredPrice: _money(_priceMinor),
      itemFloat: _money(_itemFloatMinor),
      declaredValue: _money(_declaredValueMinor),
      mediaPaths: _photos.paths,
    );
  }

  /// One tap on a button: [send] writes or posts the errand as the form says
  /// it, and its page takes the place of the form.
  Future<void> _tap(
    Future<SentErrand> Function(CreateRequestInput, RequestBusinessDetails?)
    send,
  ) async {
    // Pressed twice in one moment, before the button is off.
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (await _photosReady() && !_refusePastSchedule(_scheduledAt)) {
        setState(() => _sending = true);
        final sent = await send(_input(), _business);
        if (!mounted) return;
        final l10n = AppLocalizations.of(context);
        showSToast(
          context,
          sent.posted ? l10n.createPublishedToast : l10n.createDraftSavedToast,
        );
        // Replace, not push: the form's job is done, and Back should not land
        // on a filled-in copy of an errand that already exists. Until then its
        // buttons stay off: pressed again, they would make another.
        context.pushReplacement(AppRoutes.customerRequestDetailPath(sent.id));
        return;
      }
    } on Object catch (error) {
      if (mounted) {
        showSToast(
          context,
          localizedError(AppLocalizations.of(context), error),
          isError: true,
        );
        if (error is AppError &&
            error.code == ErrorCodes.verificationRequired) {
          unawaited(context.push(AppRoutes.verifyCustomer));
        }
      }
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _sending = false;
      });
    }
  }

  /// Waits for photos still on their way. When one does not arrive the
  /// customer is told first; pressing again posts without it. The form is
  /// open meanwhile: a pin moved since may not have its address yet.
  Future<bool> _photosReady() async {
    final arrived = await _photos.settled();
    if (!mounted) return false;
    if (!arrived) {
      showSToast(
        context,
        AppLocalizations.of(context).createPhotoNotSent,
        isError: true,
      );
      return false;
    }
    await _uncovered();
    return mounted && _valid;
  }

  /// Something has been opened over the form since: completes once it is
  /// closed.
  Completer<void>? _cover;

  /// Waits until the form is on top again. What is being picked on a sheet or
  /// in the calendar is not on it yet.
  Future<void> _uncovered() async {
    while (mounted && ModalRoute.isCurrentOf(context) == false) {
      await (_cover ??= Completer<void>()).future;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false) return;
    _cover?.complete();
    _cover = null;
  }

  /// The server refuses a schedule that is not ahead of it, in the same words
  /// as any other mistake; a form left open can reach that by itself. By the
  /// server's clock: with a time the errand before this one is cancelled first,
  /// and then it is too late to be refused.
  bool _refusePastSchedule(DateTime? at) {
    if (at == null || at.isAfter(ref.read(serverClockProvider).now())) {
      return false;
    }
    showSToast(
      context,
      AppLocalizations.of(context).createSchedulePast,
      isError: true,
    );
    return true;
  }

  Future<void> _pickSchedule() async {
    final now = DateTime.now();
    final last = now.add(const Duration(days: 90));
    // Open on the time already chosen (or handed over), where the picker can
    // show it.
    final chosen = _scheduledAt;
    final start = chosen != null && chosen.isAfter(now) && chosen.isBefore(last)
        ? chosen
        : now;
    final date = await showDatePicker(
      context: context,
      firstDate: now,
      lastDate: last,
      initialDate: start,
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(start),
    );
    if (time == null || !mounted) return;
    final at = DateTime(
      date.year,
      date.month,
      date.day,
      time.hour,
      time.minute,
    );
    if (_refusePastSchedule(at)) return;
    setState(() {
      _urgency = Urgency.standard;
      _scheduledAt = at;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final categories = ref.watch(categoriesProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.createTitle)),
      body: SafeArea(
        child: categories.when(
          // A list that cannot be read again is no reason to take a form
          // away that somebody is filling in.
          skipLoadingOnReload: true,
          skipError: true,
          loading: () => const Padding(
            padding: EdgeInsets.all(SSpacing.lg),
            child: Column(
              children: <Widget>[SSkeletonListTile(), SSkeletonListTile()],
            ),
          ),
          error: (Object error, _) => SErrorState(
            title: l10n.stateErrorGeneric,
            message: localizedError(l10n, error),
            retryLabel: l10n.actionRetry,
            onRetry: () => ref.invalidate(categoriesProvider),
          ),
          data: (List<ServiceCategory> cats) => _buildForm(l10n, cats),
        ),
      ),
      // Always in reach, so finishing never means scrolling to find it.
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            SSpacing.lg,
            SSpacing.sm,
            SSpacing.lg,
            SSpacing.sm,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              SButton(
                label: l10n.createPublish,
                onPressed: _valid && !_busy
                    ? () => unawaited(_tap(_errand.post))
                    : null,
                loading: _busy,
              ),
              TextButton(
                onPressed: _valid && !_busy
                    ? () => unawaited(_tap(_errand.write))
                    : null,
                child: Text(l10n.createSaveDraft),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Each part of the form rests by itself, so that it can still be scrolled.
  /// The key goes up with it, because the list finds the part by it.
  List<Widget> _restWhileSending(List<Widget> parts) => <Widget>[
    for (final part in parts)
      RestWhile(
        key: part.key == null ? null : ValueKey<Key>(part.key!),
        resting: _sending,
        child: part,
      ),
  ];

  /// The text fields stop where the server does (the checks on `requests`):
  /// its refusal names no field.
  Widget _buildForm(AppLocalizations l10n, List<ServiceCategory> cats) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(SSpacing.lg),
      children: _restWhileSending(<Widget>[
        SegmentedButton<bool>(
          key: const ValueKey<String>('create.account'),
          segments: <ButtonSegment<bool>>[
            ButtonSegment<bool>(
              value: false,
              label: Text(l10n.createAccountIndividual),
              icon: const Icon(Icons.person_outline),
            ),
            ButtonSegment<bool>(
              value: true,
              label: Text(l10n.createAccountBusiness),
              icon: const Icon(Icons.business_outlined),
            ),
          ],
          selected: <bool>{_forBusiness},
          onSelectionChanged: (Set<bool> selection) =>
              setState(() => _forBusiness = selection.first),
        ),
        if (_forBusiness) ...<Widget>[
          const SizedBox(height: SSpacing.md),
          _buildBusiness(l10n, theme),
        ],
        const SizedBox(height: SSpacing.lg),
        Text(l10n.servicesAllAvailable, style: theme.textTheme.titleSmall),
        const SizedBox(height: SSpacing.sm),
        ServicePickerField(
          categories: cats,
          selectedId: _categoryId,
          onChanged: (String? id) => setState(() => _categoryId = id),
        ),
        if (_isCustom) ...<Widget>[
          const SizedBox(height: SSpacing.md),
          STextField(
            label: l10n.createCustomCategoryLabel,
            controller: _customCategoryController,
            maxLength: 80,
            onChanged: (_) => setState(() {}),
          ),
        ],
        const SizedBox(height: SSpacing.lg),
        STextField(
          label: l10n.createDescriptionLabel,
          hint: l10n.createDescriptionHint,
          controller: _descriptionController,
          maxLines: 3,
          maxLength: 2000,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: SSpacing.md),
        RequestPhotoPicker(uploads: _photos, enabled: !_busy),
        const SizedBox(height: SSpacing.lg),
        STextField(
          label: l10n.createPickupLabel,
          hint: l10n.createPickupHint,
          controller: _pickupController,
          maxLength: 200,
          onChanged: (_) => setState(() {}),
        ),
        if (_noPickupAddress &&
            _pickupController.text.trim().isEmpty) ...<Widget>[
          const SizedBox(height: SSpacing.xs),
          Text(l10n.addressNoStreet, style: theme.textTheme.bodySmall),
        ],
        if (_pinNotice(l10n) case final String notice) ...<Widget>[
          const SizedBox(height: SSpacing.xs),
          Semantics(
            liveRegion: true,
            child: Text(
              notice,
              key: const ValueKey<String>('create.pinNotice'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
          ),
        ],
        const SizedBox(height: SSpacing.sm),
        Text(l10n.mapPickupTitle, style: theme.textTheme.titleSmall),
        const SizedBox(height: SSpacing.sm),
        _PickupWithNearby(
          // What comes and goes above it in this list must not load the map
          // again.
          key: const ValueKey<String>('create.pickupMap'),
          point: _pickupPoint,
          categoryId: _isCustom ? null : _categoryId,
          onWaiting: (bool waiting) {
            if (mounted) setState(() => _pickupWaiting = waiting);
          },
          onNoAddress: _pickupHasNoAddress,
          onAddress: _fillPickupLabel,
          onFound: _foundPickup,
          onChanged: (GeoPoint p) => setState(() => _pickupPoint = p),
        ),
        const SizedBox(height: SSpacing.lg),
        Text(l10n.createWhenLabel, style: theme.textTheme.titleSmall),
        const SizedBox(height: SSpacing.sm),
        Wrap(
          spacing: SSpacing.sm,
          runSpacing: SSpacing.sm,
          children: <Widget>[
            ChoiceChip(
              key: const ValueKey<String>('create.when.now'),
              label: Text(l10n.createWhenNow),
              selected: _when == _When.now,
              onSelected: (_) => setState(() {
                _urgency = Urgency.standard;
                _scheduledAt = null;
              }),
            ),
            ChoiceChip(
              key: const ValueKey<String>('create.when.urgent'),
              label: Text(l10n.urgencyUrgent),
              selected: _when == _When.urgent,
              onSelected: (_) => setState(() {
                _urgency = Urgency.urgent;
                _scheduledAt = null;
              }),
            ),
            ChoiceChip(
              key: const ValueKey<String>('create.when.schedule'),
              label: Text(
                _scheduledAt == null
                    ? l10n.createWhenSchedule
                    : localDateTime(context, _scheduledAt!),
              ),
              selected: _when == _When.schedule,
              onSelected: (_) => _pickSchedule(),
            ),
          ],
        ),
        const SizedBox(height: SSpacing.lg),
        SMoneyField(
          label: l10n.createBudgetLabel,
          currencyCode: _currency,
          controller: _priceController,
          onChangedMinorUnits: (int? minor) => _priceMinor = minor,
        ),
        if (_categoryId != null)
          _PriceBandHint(
            categoryId: _categoryId!,
            urgency: _urgency,
            onPick: _useBudget,
          ),
        const SizedBox(height: SSpacing.sm),
        Theme(
          // No divider lines: the tile sits inside the form, not a list.
          data: theme.copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            key: const ValueKey<String>('create.more'),
            initiallyExpanded: _moreOpen,
            onExpansionChanged: (bool open) => _moreOpen = open,
            tilePadding: EdgeInsets.zero,
            childrenPadding: EdgeInsets.zero,
            title: Text(
              l10n.createMoreDetails,
              style: theme.textTheme.titleSmall,
            ),
            subtitle: Text(
              l10n.createMoreDetailsHint,
              style: theme.textTheme.bodySmall,
            ),
            children: <Widget>[
              STextField(
                label: l10n.createDestinationLabel,
                controller: _destinationController,
                maxLength: 200,
              ),
              const SizedBox(height: SSpacing.md),
              STextField(
                label: l10n.createLandmarkLabel,
                controller: _landmarkController,
                maxLength: 300,
              ),
              const SizedBox(height: SSpacing.md),
              SMoneyField(
                label: l10n.createItemFloatLabel,
                currencyCode: _currency,
                controller: _itemFloatController,
                onChangedMinorUnits: (int? minor) => _itemFloatMinor = minor,
              ),
              Padding(
                padding: const EdgeInsets.only(top: SSpacing.xs),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    l10n.createItemFloatHint,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ),
              const SizedBox(height: SSpacing.md),
              SMoneyField(
                label: l10n.createDeclaredValueLabel,
                currencyCode: _currency,
                controller: _declaredValueController,
                onChangedMinorUnits: (int? minor) =>
                    _declaredValueMinor = minor,
              ),
              const SizedBox(height: SSpacing.md),
            ],
          ),
        ),
        const SizedBox(height: SSpacing.lg),
      ]),
    );
  }
}

extension on _CreateRequestPageState {
  Future<void> _registerBusiness() async {
    final id = await showBusinessRegistrationSheet(
      context,
      purpose: BusinessPurpose.customer,
    );
    if (id == null || !mounted) return;
    showSToast(context, AppLocalizations.of(context).businessRegistered);
    _edit(() => _orgId = id);
  }

  Widget _buildBusiness(AppLocalizations l10n, ThemeData theme) {
    final accounts = ref.watch(myBusinessAccountsProvider);
    return accounts.when(
      loading: () => const SSkeletonListTile(),
      error: (Object error, _) => SErrorState(
        title: l10n.stateErrorGeneric,
        message: localizedError(l10n, error),
        retryLabel: l10n.actionRetry,
        onRetry: () => ref.invalidate(myBusinessAccountsProvider),
      ),
      data: (List<BusinessAccount> all) {
        final mine = all
            .where((a) => a.role != BusinessRole.worker)
            .toList(growable: false);
        if (mine.isEmpty) {
          return Card(
            key: const ValueKey<String>('create.business.register'),
            child: Padding(
              padding: const EdgeInsets.all(SSpacing.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    l10n.businessRegisterTitle,
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: SSpacing.xs),
                  Text(
                    l10n.businessRegisterBody,
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: SSpacing.md),
                  SButton(
                    label: l10n.businessRegisterTitle,
                    variant: SButtonVariant.secondary,
                    onPressed: _registerBusiness,
                  ),
                ],
              ),
            ),
          );
        }
        final selected = _selectedBusiness;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            LayoutBuilder(
              builder: (context, constraints) => DropdownMenu<String>(
                key: ValueKey<String>(
                  'create.business.pick.${mine.length}.${selected?.organizationId}',
                ),
                width: constraints.maxWidth,
                label: Text(l10n.createBusinessPick),
                hintText: l10n.createBusinessPickHint,
                leadingIcon: const Icon(Icons.business_outlined),
                initialSelection: selected?.organizationId,
                dropdownMenuEntries: <DropdownMenuEntry<String>>[
                  for (final a in mine)
                    DropdownMenuEntry<String>(
                      value: a.organizationId,
                      // A suspended business is listed, so its absence is
                      // not a mystery, and cannot be chosen.
                      label: a.suspended
                          ? '${a.legalName}, ${l10n.businessSuspended}'
                          : a.legalName,
                      enabled: a.canOrder,
                    ),
                ],
                onSelected: (String? id) => _edit(() => _orgId = id),
              ),
            ),
            if (selected == null) ...<Widget>[
              const SizedBox(height: SSpacing.xs),
              Text(
                l10n.createBusinessRequired,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            Theme(
              data: theme.copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                key: const ValueKey<String>('create.business.more'),
                tilePadding: EdgeInsets.zero,
                childrenPadding: EdgeInsets.zero,
                title: Text(
                  l10n.createBusinessReference,
                  style: theme.textTheme.titleSmall,
                ),
                subtitle: Text(
                  l10n.createBusinessReferenceHint,
                  style: theme.textTheme.bodySmall,
                ),
                children: <Widget>[
                  STextField(
                    key: const ValueKey<String>('create.business.po'),
                    label: l10n.createBusinessPo,
                    controller: _poController,
                  ),
                  const SizedBox(height: SSpacing.md),
                  STextField(
                    label: l10n.createBusinessCostCenter,
                    controller: _costCenterController,
                  ),
                  const SizedBox(height: SSpacing.md),
                  STextField(
                    label: l10n.createBusinessContactName,
                    controller: _contactNameController,
                  ),
                  const SizedBox(height: SSpacing.md),
                  STextField(
                    label: l10n.createBusinessContactPhone,
                    controller: _contactPhoneController,
                    keyboardType: TextInputType.phone,
                  ),
                  const SizedBox(height: SSpacing.md),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Advisory price band under the budget field: three amounts the customer
/// can tap to use. Rules-based bands are labelled a rough guide
/// (ai-design §9); the customer still decides the price.
class _PriceBandHint extends ConsumerWidget {
  const _PriceBandHint({
    required this.categoryId,
    required this.urgency,
    required this.onPick,
  });

  final String categoryId;
  final Urgency urgency;
  final ValueChanged<Money> onPick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final band = ref.watch(priceBandProvider((categoryId, urgency)));
    final theme = Theme.of(context);
    return band.when(
      loading: () => const SizedBox.shrink(),
      error: (_, _) => const SizedBox.shrink(),
      // Null band: the server has no basis for this category, so no hint.
      data: (PriceBand? b) => b == null
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsets.only(top: SSpacing.sm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Wrap(
                    spacing: SSpacing.sm,
                    runSpacing: SSpacing.xs,
                    children: <Widget>[
                      for (final (String key, String label, Money amount)
                          in <(String, String, Money)>[
                            ('low', l10n.priceBandLow(b.p25.format()), b.p25),
                            (
                              'typical',
                              l10n.priceBandTypical(b.p50.format()),
                              b.p50,
                            ),
                            ('high', l10n.priceBandHigh(b.p75.format()), b.p75),
                          ])
                        ActionChip(
                          key: ValueKey<String>('create.band.$key'),
                          label: Text(label),
                          onPressed: () => onPick(amount),
                        ),
                    ],
                  ),
                  const SizedBox(height: SSpacing.xs),
                  Text(
                    b.basis == PriceBandBasis.rules
                        ? l10n.priceBandRoughGuide
                        : l10n.priceBandSample(b.sampleSize),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

enum _When { now, urgent, schedule }

/// The pickup map and, under it, how many providers are near that point.
class _PickupWithNearby extends ConsumerWidget {
  const _PickupWithNearby({
    required this.point,
    required this.categoryId,
    required this.onChanged,
    required this.onAddress,
    required this.onFound,
    required this.onNoAddress,
    required this.onWaiting,
    super.key,
  });

  final GeoPoint? point;
  final String? categoryId;
  final ValueChanged<GeoPoint> onChanged;
  final ValueChanged<String> onAddress;
  final ValueChanged<String> onFound;
  final ValueChanged<bool> onNoAddress;
  final ValueChanged<bool> onWaiting;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final p = point;
    // Rounded to ~100 m so dragging the map does not refetch on every frame.
    final nearby = p == null
        ? null
        : ref.watch(
            nearbyProvidersProvider((
              (p.latitude * 1000).roundToDouble() / 1000,
              (p.longitude * 1000).roundToDouble() / 1000,
              categoryId,
            )),
          );
    final summary = nearby?.value;
    final home = ref.watch(homePlaceProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        PickupMap(
          point: p,
          areas: summary?.areas ?? const <NearbyArea>[],
          showSearch: true,
          onChanged: onChanged,
          onAddress: onAddress,
          onFound: onFound,
          onNoAddress: onNoAddress,
          onWaiting: onWaiting,
          // The saved home comes first; without one, the phone's position
          // when location is already allowed.
          startFromLastKnown: home.hasValue && home.value == null,
        ),
        if (summary != null) ...<Widget>[
          const SizedBox(height: SSpacing.sm),
          Row(
            children: <Widget>[
              Icon(
                Icons.groups_2_outlined,
                size: 18,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: SSpacing.xs),
              Expanded(
                child: Text(
                  summary.total == 0
                      ? l10n.nearbyNone
                      : l10n.nearbyProviders(summary.total),
                  key: const ValueKey<String>('create.nearby'),
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
