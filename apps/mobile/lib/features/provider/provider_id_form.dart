import 'dart:async';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/external_links.dart';
import '../../app/feature_switches.dart';
import '../../app/id_labels.dart';
import '../../app/media_capture.dart';
import '../../app/provider_kyc.dart';
import '../../app/providers.dart';
import '../../app/secure_screen.dart';
import 'issuing_country_page.dart';

/// The ID in one form: which one it is, its number, and a photo of it. It asks
/// only for what is still wanted ([IdState.sending]) and answers with how
/// everything stands once that is sent.
///
/// A page of its own over the list, not a sheet: with the keyboard open a
/// small phone has no room for a sheet with a picture in it.
class ProviderIdForm extends ConsumerStatefulWidget {
  const ProviderIdForm({required this.id, super.key});

  final IdState id;

  static Future<ProviderKycProfile?> open(BuildContext context, IdState id) =>
      Navigator.of(context).push<ProviderKycProfile>(
        MaterialPageRoute<ProviderKycProfile>(
          // It shows the number, the names and the picture.
          builder: (BuildContext context) =>
              SecureScreen(child: ProviderIdForm(id: id)),
        ),
      );

  @override
  ConsumerState<ProviderIdForm> createState() => _ProviderIdFormState();
}

class _ProviderIdFormState extends ConsumerState<ProviderIdForm> {
  final TextEditingController _number = TextEditingController();
  final TextEditingController _firstName = TextEditingController();
  final TextEditingController _lastName = TextEditingController();

  /// What is asked for. Not only [ProviderIdForm.id]: the person may take
  /// another ID instead, and the server may have heard of a half meanwhile.
  late IdState _id;
  String? _kind;

  /// The country chosen by hand, else the account's own.
  String? _country;
  DateTime? _birthDate;

  CapturedMedia? _photo;
  Uint8List? _photoBytes;

  /// Where the server has [_photo]. Kept for every further try: a second
  /// upload would be another form to the server, and it takes ten a day.
  String? _photoPath;

  /// One key for one set of answers (M3.14), kept until they have arrived.
  final IntentKey _key = IntentKey();

  /// What the server asked for although the form did not show it.
  bool _photoWanted = false;
  bool _detailsWanted = false;

  final Map<IdentityField, String> _problems = <IdentityField, String>{};
  String? _failure;
  bool _busy = false;

  /// Counts the times the form began anew, so that its menu does too.
  int _round = 0;

  final Map<IdentityField, GlobalKey> _places = <IdentityField, GlobalKey>{
    for (final field in IdentityField.values) field: GlobalKey(),
  };

  @override
  void initState() {
    super.initState();
    _begin(widget.id);
  }

  @override
  void dispose() {
    _number.dispose();
    _firstName.dispose();
    _lastName.dispose();
    super.dispose();
  }

  void _begin(IdState id) {
    _id = id;
    // Asked for: null, also after a number that was refused.
    _kind = id.idType;
  }

  bool get _asksNumber => _id.sending != IdSending.photoOnly;

  /// The kind the form is about: the one on file, or the one chosen while the
  /// country still offers it.
  String? _kindIn(CountryPack? pack) {
    final kind = _kind;
    if (kind == null || _id.kindRule == IdKindRule.fixed) return kind;
    return _offered(pack).contains(kind) ? kind : null;
  }

  static List<String> _offered(CountryPack? pack) =>
      pack?.offeredIdTypes ?? fallbackIdTypes;

  bool _asksDetails(AppBootstrap? start) =>
      _asksNumber && (_detailsWanted || (start?.idDetailsOn ?? false));

  bool _asksPhoto(CountryPack? pack) {
    if (_photoWanted) return true;
    final kind = _kindIn(pack);
    return switch (_id.sending) {
      IdSending.photoOnly => true,
      IdSending.numberOnly || IdSending.nothing => false,
      IdSending.numberAndPhoto =>
        kind == null || (pack?.idTypeNeedsPhoto(kind) ?? true),
    };
  }

  /// The country a passport or a licence was issued by, as the form shows it.
  /// Null for the other kinds, which have none to show.
  String? _countryFor(AppBootstrap? start) =>
      _asksNumber &&
          idTypesWithIssuingCountry.contains(_kindIn(start?.countryPack))
      ? _country ?? start?.user?.countryCode ?? start?.countryPack.countryCode
      : null;

  void _clear() {
    _kind = null;
    _country = null;
    _number.clear();
    _dropPhoto();
    _problems.clear();
    _failure = null;
  }

  void _dropPhoto() {
    _photo = null;
    _photoBytes = null;
    _photoPath = null;
  }

  /// Another kind is another ID: its number and its picture are new.
  void _choose(String? kind) {
    if (kind == null || kind == _kind) return;
    setState(() {
      _clear();
      _kind = kind;
    });
  }

  void _useAnother() => setState(() {
    _clear();
    _photoWanted = false;
    _begin(
      const IdState(
        stage: IdStage.notStarted,
        sending: IdSending.numberAndPhoto,
        kindRule: IdKindRule.ask,
      ),
    );
    _round++;
  });

  void _typed(IdentityField field) {
    if (_problems.containsKey(field) || _failure != null) {
      setState(() {
        _problems.remove(field);
        _failure = null;
      });
    }
  }

  Future<void> _changeCountry(String? shown) async {
    final chosen = await IssuingCountryPage.open(context, selected: shown);
    if (chosen == null || !mounted) return;
    setState(() {
      _country = chosen;
      _problems.remove(IdentityField.issuingCountry);
    });
  }

  Future<void> _takePhoto() async {
    final taken = await captureImage(context);
    if (taken == null || !mounted) return;
    setState(() {
      _photo = taken;
      _photoBytes = Uint8List.fromList(taken.bytes);
      _photoPath = null;
      _problems.remove(IdentityField.photoPath);
      _failure = null;
    });
  }

  Future<void> _pickBirthDate() async {
    final now = clock.now();
    final picked = await showDatePicker(
      context: context,
      // Nothing is chosen until the person chooses, so OK alone does not give
      // somebody else's birthday. The years open where most people's are.
      initialDate: _birthDate,
      currentDate: DateTime(now.year - 25, DateTime.december),
      firstDate: DateTime(now.year - 100),
      lastDate: now,
      initialEntryMode: DatePickerEntryMode.calendarOnly,
      initialDatePickerMode: DatePickerMode.year,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _birthDate = picked;
      _problems.remove(IdentityField.dateOfBirth);
    });
  }

  /// What can be said without the server: something is empty, or a NIN has
  /// too few digits. It judges the rest.
  Map<IdentityField, String> _missing(
    AppLocalizations l10n,
    AppBootstrap? start,
  ) {
    final pack = start?.countryPack;
    final kind = _kindIn(pack);
    return <IdentityField, String>{
      if (_asksNumber && kind == null) IdentityField.idType: l10n.idKindHint,
      if (_asksNumber)
        if (cleanIdNumber(_number.text).isEmpty)
          IdentityField.idNumber: l10n.idNumberEmpty
        else if (kind != null &&
            !(pack?.idNumberFits(kind, _number.text) ?? true))
          IdentityField.idNumber: l10n.verifyIdElevenDigits,
      if (_asksDetails(start)) ...<IdentityField, String>{
        if (_firstName.text.trim().isEmpty)
          IdentityField.firstName: l10n.idNameRefused,
        if (_lastName.text.trim().isEmpty)
          IdentityField.lastName: l10n.idNameRefused,
        if (_birthDate == null)
          IdentityField.dateOfBirth: l10n.idBirthDateEmpty,
      },
      if (_asksPhoto(pack) && _photo == null)
        IdentityField.photoPath: l10n.idPhotoNeeded,
    };
  }

  /// What goes to the server with the picture at [photoPath].
  Object _input(AppBootstrap? start, String? photoPath) {
    if (!_asksNumber) return IdPhotoInput(uploadRef: photoPath!);
    final details = _asksDetails(start);
    return IdentityInput(
      idType: _kindIn(start?.countryPack)!,
      idNumber: cleanIdNumber(_number.text),
      photoPath: photoPath,
      issuingCountry: _countryFor(start),
      firstName: details ? _firstName.text.trim() : null,
      lastName: details ? _lastName.text.trim() : null,
      dateOfBirth: details ? _birthDate : null,
    );
  }

  Future<void> _send() async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final l10n = AppLocalizations.of(context);
    final start = ref.read(bootstrapProvider).value;
    final pack = start?.countryPack;
    final missing = _missing(l10n, start);
    setState(() {
      _failure = null;
      _problems
        ..clear()
        ..addAll(missing);
      _busy = missing.isEmpty;
    });
    if (missing.isNotEmpty) {
      _showFirstProblem();
      return;
    }

    // All of it taken now: the form may be left while it sends, and what is on
    // its way is finished all the same.
    final container = ProviderScope.containerOf(context, listen: false);
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    final kyc = container.read(providerKycRepositoryProvider);
    final photo = _asksPhoto(pack) ? _photo : null;
    void at(IdTrip? trip) => container.read(idTripProvider.notifier).at(trip);

    ProviderKycProfile? answer;
    Object? failure;
    var uploaded = photo == null;
    try {
      if (photo != null) {
        if (_photoPath == null) {
          at(IdTrip.uploading);
          _photoPath = await container
              .read(mediaUploadRepositoryProvider)
              .upload(
                bucket: UploadBucket.kycDocuments,
                bytes: photo.bytes,
                contentType: photo.contentType,
              );
        }
        uploaded = true;
      }
      at(IdTrip.sending);
      final input = _input(start, photo == null ? null : _photoPath);
      final key = _key.of(input);
      answer = input is IdentityInput
          ? await kyc.submitIdentity(input, idempotencyKey: key)
          : await kyc.submitStep(
              KycStepKind.idDocumentCapture,
              input,
              idempotencyKey: key,
            );
    } on Object catch (error) {
      failure = error;
    }

    if (failure != null && uploaded && _mayHaveArrived(failure)) {
      final now = await _readAgain(kyc);
      final wanted = now?.idState(pack)?.sending;
      if (wanted == IdSending.nothing) {
        // It did arrive; only the answer got lost.
        answer = now;
        failure = null;
      } else if (wanted != null &&
          wanted != widget.id.sending &&
          _codeOf(failure) == ErrorCodes.kycStepInvalid) {
        // Sent or decided elsewhere meanwhile. This form asks for the wrong
        // thing now, and the list says for the right one.
        answer = now;
      }
    }

    // On its way out already when the person went back while it sent.
    final here = mounted && (route?.isActive ?? true);
    if (answer == null) {
      at(null);
      if (here) {
        setState(() {
          _busy = false;
          _tell(l10n, start, failure!, uploaded: uploaded);
        });
        _showFirstProblem();
      } else if (navigator.mounted) {
        showSToast(navigator.context, l10n.idNotSent, isError: true);
      }
      return;
    }

    _key.done();
    if (!here) {
      container.invalidate(providerKycProfileProvider);
    } else if (route == null || route.isCurrent) {
      navigator.pop(answer);
    } else {
      // Something was opened over it, by a notice that was tapped.
      navigator.removeRoute(route, answer);
    }
    at(null);
    if (failure != null && navigator.mounted) {
      showSToast(
        navigator.context,
        localizedError(l10n, failure),
        isError: true,
      );
    }
    await container.read(kycHandOverProvider).afterSending(answer);
  }

  static String? _codeOf(Object error) => error is AppError ? error.code : null;

  /// Whether the server may have taken the form although this is what came
  /// back. These four say that it did not.
  static bool _mayHaveArrived(Object error) => !const <String>{
    ErrorCodes.invalidArgument,
    ErrorCodes.uploadNotFound,
    ErrorCodes.rateLimited,
    ErrorCodes.identityAlreadyRegistered,
  }.contains(_codeOf(error));

  /// How everything stands now, or null when that cannot be told either.
  static Future<ProviderKycProfile?> _readAgain(
    ProviderKycRepository kyc,
  ) async {
    try {
      return await kyc.getKycProfile().timeout(const Duration(seconds: 10));
    } on Object {
      return null;
    }
  }

  /// Puts what [error] says where it belongs: at the answer the server names,
  /// else above the button.
  void _tell(
    AppLocalizations l10n,
    AppBootstrap? start,
    Object error, {
    required bool uploaded,
  }) {
    final code = _codeOf(error);
    var field = IdentityField.of(error);
    if (code == ErrorCodes.uploadNotFound) {
      // It never got there. The picture is still here and goes up again.
      _photoPath = null;
    } else if (code == ErrorCodes.invalidArgument && field == null) {
      // The picture itself was turned away, where nothing else was sent.
      if (!uploaded || !_asksNumber) field = IdentityField.photoPath;
      _photoPath = null;
    }
    switch (field) {
      case null:
        _failure = code == ErrorCodes.rateLimited
            ? l10n.idTooOften
            : localizedError(l10n, error);
      case IdentityField.idType:
        _problems[field] = l10n.idKindRefused;
      case IdentityField.issuingCountry when _countryFor(start) == null:
        // Asked for a kind of ID this version shows no country for.
        _failure = l10n.idCountryRefused;
      case IdentityField.issuingCountry:
        _problems[field] = l10n.idCountryRefused;
      case IdentityField.idNumber:
        _problems[field] = l10n.errIdNumberRefused;
      case IdentityField.firstName || IdentityField.lastName:
        _detailsWanted = true;
        _problems[field] = l10n.idNameRefused;
      case IdentityField.dateOfBirth:
        _detailsWanted = true;
        _problems[field] = _birthDate == null
            ? l10n.idBirthDateEmpty
            : l10n.idBirthDateRefused;
      case IdentityField.photoPath:
        // Without a picture from here it is the one on file that is no good.
        _problems[field] = _photo == null
            ? l10n.idPhotoNeeded
            : l10n.idPhotoRefused;
        _photoWanted = true;
        _dropPhoto();
    }
  }

  /// Brings the first answer that needs another look into view.
  void _showFirstProblem() {
    final first = IdentityField.values.where(_problems.containsKey).firstOrNull;
    if (first == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final place = _places[first]?.currentContext;
      if (!mounted || place == null || !place.mounted) return;
      unawaited(
        Scrollable.ensureVisible(
          place,
          alignment: 0.1,
          duration: SMotion.of(context, SMotion.normal),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final start = ref.watch(bootstrapProvider).value;
    final pack = start?.countryPack;
    final kind = _kindIn(pack);
    // Until a kind is chosen there is nothing to say about the rest.
    final open = kind != null || !_asksNumber;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.idTitle)),
      body: SafeArea(
        // All of it at once, not a list that builds what is in view: the
        // first problem has to be found also where it is not.
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(SSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _Intro(id: _id),
              _kindPart(l10n, pack, kind),
              if (open) ..._answers(l10n, start, kind),
              const SizedBox(height: SSpacing.xl),
              if (open) ...<Widget>[
                SInlineError(message: _failure),
                if (_busy) const _Working(),
                SButton(
                  key: const ValueKey<String>('id.send'),
                  label: l10n.idSend,
                  loading: _busy,
                  onPressed: () => unawaited(_send()),
                ),
              ],
              if (_id.anotherIdAllowed) ...<Widget>[
                const SizedBox(height: SSpacing.sm),
                SButton(
                  key: const ValueKey<String>('id.another'),
                  label: l10n.idUseAnother,
                  variant: SButtonVariant.ghost,
                  maxLines: 2,
                  onPressed: _busy ? null : _useAnother,
                ),
              ],
              const SizedBox(height: SSpacing.lg),
              const _WhoSeesIt(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _kindPart(AppLocalizations l10n, CountryPack? pack, String? kind) {
    final theme = Theme.of(context);
    if (_id.kindRule == IdKindRule.fixed) {
      // On file already, also a kind the country no longer offers. The server
      // does not always say which.
      if (kind == null) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(l10n.idKindLabel, style: theme.textTheme.labelLarge),
          const SizedBox(height: SSpacing.xs),
          Text(
            IdKindWords.of(l10n, kind, pack).label,
            style: theme.textTheme.bodyLarge,
          ),
        ],
      );
    }
    return Column(
      key: _places[IdentityField.idType],
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ExcludeSemantics(
          child: Text(l10n.idKindLabel, style: theme.textTheme.labelLarge),
        ),
        if (_id.sending == IdSending.numberOnly) ...<Widget>[
          const SizedBox(height: SSpacing.xs),
          Text(
            l10n.idKindOnPhoto,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: SSpacing.xs),
        Semantics(
          label: l10n.idKindLabel,
          child: DropdownMenu<String>(
            key: ValueKey<int>(_round),
            enabled: !_busy,
            initialSelection: kind,
            requestFocusOnTap: false,
            expandedInsets: EdgeInsets.zero,
            // The longest name takes two lines on a small phone.
            maxLines: null,
            // It does not take the look of the app's fields by itself.
            inputDecorationTheme: theme.inputDecorationTheme,
            decorationBuilder:
                (BuildContext context, MenuController controller) =>
                    InputDecoration(
                      hintText: l10n.idKindHint,
                      errorText: _problems[IdentityField.idType],
                      errorMaxLines: 5,
                    ),
            dropdownMenuEntries: <DropdownMenuEntry<String>>[
              for (final offered in _offered(pack))
                DropdownMenuEntry<String>(
                  value: offered,
                  label: IdKindWords.of(l10n, offered, pack).label,
                  // Names of several lines would run into each other.
                  style: MenuItemButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: SSpacing.md,
                      vertical: SSpacing.sm,
                    ),
                  ),
                ),
            ],
            onSelected: _choose,
          ),
        ),
      ],
    );
  }

  /// Everything below the kind of ID.
  List<Widget> _answers(
    AppLocalizations l10n,
    AppBootstrap? start,
    String? kind,
  ) {
    final pack = start?.countryPack;
    final words = kind == null ? null : IdKindWords.of(l10n, kind, pack);
    final country = _countryFor(start);
    final asksDetails = _asksDetails(start);
    return <Widget>[
      if (country != null) ...<Widget>[
        const SizedBox(height: SSpacing.xs),
        _IssuedBy(
          key: _places[IdentityField.issuingCountry],
          country: IssuingCountry.byCode(country)?.name ?? country,
          problem: _problems[IdentityField.issuingCountry],
          onChange: _busy ? null : () => unawaited(_changeCountry(country)),
        ),
      ],
      if (_asksNumber && words != null) ...<Widget>[
        const SizedBox(height: SSpacing.lg),
        STextField(
          key: _places[IdentityField.idNumber],
          label: words.numberLabel,
          semanticLabel: words.numberLabel,
          helper: words.numberHint,
          controller: _number,
          personal: true,
          enabled: !_busy,
          keyboardType: switch (words.keyboard) {
            IdKeyboard.digits => TextInputType.number,
            IdKeyboard.text => TextInputType.text,
          },
          textCapitalization: TextCapitalization.characters,
          textInputAction: asksDetails
              ? TextInputAction.next
              : TextInputAction.done,
          errorText: _problems[IdentityField.idNumber],
          onChanged: (_) => _typed(IdentityField.idNumber),
        ),
      ],
      if (asksDetails) ...<Widget>[
        const SizedBox(height: SSpacing.lg),
        STextField(
          key: _places[IdentityField.firstName],
          label: l10n.idFirstName,
          semanticLabel: l10n.idFirstName,
          helper: l10n.idAsPrinted,
          controller: _firstName,
          personal: true,
          enabled: !_busy,
          keyboardType: TextInputType.name,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.next,
          errorText: _problems[IdentityField.firstName],
          onChanged: (_) => _typed(IdentityField.firstName),
        ),
        const SizedBox(height: SSpacing.lg),
        STextField(
          key: _places[IdentityField.lastName],
          label: l10n.idSurname,
          semanticLabel: l10n.idSurname,
          helper: l10n.idAsPrinted,
          controller: _lastName,
          personal: true,
          enabled: !_busy,
          keyboardType: TextInputType.name,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.done,
          errorText: _problems[IdentityField.lastName],
          onChanged: (_) => _typed(IdentityField.lastName),
        ),
        const SizedBox(height: SSpacing.lg),
        _BirthDate(
          key: _places[IdentityField.dateOfBirth],
          date: _birthDate,
          problem: _problems[IdentityField.dateOfBirth],
          onPick: _busy ? null : () => unawaited(_pickBirthDate()),
        ),
      ],
      if (_asksPhoto(pack)) ...<Widget>[
        const SizedBox(height: SSpacing.lg),
        _Photo(
          key: _places[IdentityField.photoPath],
          hint: words?.photoHint ?? l10n.idPhotoOther,
          picture: _photoBytes,
          problem: _problems[IdentityField.photoPath],
          onTake: _busy ? null : () => unawaited(_takePhoto()),
        ),
      ],
    ];
  }
}

/// Why the form is open again, and which half stays.
class _Intro extends StatelessWidget {
  const _Intro({required this.id});

  final IdState id;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (:keeps, :why) = idFormIntro(AppLocalizations.of(context), id);
    if (keeps == null && why == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: SSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (keeps != null) Text(keeps, style: theme.textTheme.bodyLarge),
          if (keeps != null && why != null) const SizedBox(height: SSpacing.xs),
          if (why != null)
            Text(
              why,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
        ],
      ),
    );
  }
}

class _IssuedBy extends StatelessWidget {
  const _IssuedBy({
    required this.country,
    required this.onChange,
    this.problem,
    super.key,
  });

  final String country;
  final String? problem;
  final VoidCallback? onChange;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final problem = this.problem;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        // One thing to a screen reader: "Change" alone does not say what.
        MergeSemantics(
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(l10n.idIssuedBy(country), style: theme.textTheme.bodyMedium),
              TextButton(
                key: const ValueKey<String>('id.country'),
                onPressed: onChange,
                child: Text(l10n.idIssuedByChange),
              ),
            ],
          ),
        ),
        if (problem != null) _Problem(problem),
      ],
    );
  }
}

class _BirthDate extends StatelessWidget {
  const _BirthDate({
    required this.date,
    required this.onPick,
    this.problem,
    super.key,
  });

  final DateTime? date;
  final String? problem;
  final VoidCallback? onPick;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final date = this.date;
    final shown = date == null
        ? null
        : MaterialLocalizations.of(context).formatShortDate(date);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ExcludeSemantics(
          child: Text(l10n.idBirthDate, style: theme.textTheme.labelLarge),
        ),
        const SizedBox(height: SSpacing.xs),
        Semantics(
          button: true,
          label: l10n.idBirthDate,
          child: InkWell(
            key: const ValueKey<String>('id.birthDate'),
            onTap: onPick,
            borderRadius: SRadius.borderMd,
            child: InputDecorator(
              isEmpty: shown == null,
              decoration: InputDecoration(
                enabled: onPick != null,
                helperText: l10n.idAsPrinted,
                helperMaxLines: 5,
                errorText: problem,
                errorMaxLines: 5,
                suffixIcon: const Icon(Icons.calendar_today_outlined, size: 20),
              ),
              child: shown == null
                  ? null
                  : Text(shown, style: theme.textTheme.bodyLarge),
            ),
          ),
        ),
      ],
    );
  }
}

/// The picture, small, with the button that takes it, or takes it again.
class _Photo extends StatelessWidget {
  const _Photo({
    required this.hint,
    required this.picture,
    required this.onTake,
    this.problem,
    super.key,
  });

  /// What to photograph.
  final String hint;
  final Uint8List? picture;
  final String? problem;
  final VoidCallback? onTake;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final picture = this.picture;
    final problem = this.problem;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(l10n.idPhotoTitle, style: theme.textTheme.labelLarge),
        const SizedBox(height: SSpacing.xs),
        Text(
          hint,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: SSpacing.sm),
        if (picture != null) ...<Widget>[
          // From memory: the server's store cannot be read by any app, and
          // nothing of it stays on the phone.
          ClipRRect(
            borderRadius: SRadius.borderMd,
            child: Image.memory(
              picture,
              key: const ValueKey<String>('id.picture'),
              height: 140,
              cacheHeight: 420,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              semanticLabel: l10n.idPhotoTaken,
              errorBuilder: (BuildContext context, Object _, StackTrace? _) =>
                  Container(
                    width: 220,
                    height: 140,
                    color: theme.colorScheme.surfaceContainerHighest,
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.image_outlined,
                      size: 40,
                      color: theme.colorScheme.onSurfaceVariant,
                      semanticLabel: l10n.idPhotoTaken,
                    ),
                  ),
            ),
          ),
          const SizedBox(height: SSpacing.sm),
        ],
        if (problem != null) _Problem(problem),
        SButton(
          key: const ValueKey<String>('id.photo'),
          label: picture == null ? l10n.idPhotoAdd : l10n.idPhotoAgain,
          icon: Icons.photo_camera_outlined,
          variant: SButtonVariant.secondary,
          maxLines: 2,
          onPressed: onTake,
        ),
      ],
    );
  }
}

/// A message at the part of the form it belongs to, where that part is no
/// text field with a place of its own for one.
class _Problem extends StatelessWidget {
  const _Problem(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(bottom: SSpacing.sm),
        child: Text(
          text,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.error,
          ),
        ),
      ),
    );
  }
}

/// What is happening, above the button that spins.
class _Working extends ConsumerWidget {
  const _Working();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(bottom: SSpacing.md),
        child: Text(
          ref.watch(idTripProvider) == IdTrip.uploading
              ? l10n.idUploading
              : l10n.idSending,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      ),
    );
  }
}

class _WhoSeesIt extends ConsumerWidget {
  const _WhoSeesIt();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(
              Icons.lock_outline,
              size: 18,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: SSpacing.sm),
            Expanded(
              child: Text(
                l10n.idWhoSees,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
        Padding(
          // Under the sentence and not under its lock: what that takes, less
          // the space a button has of its own.
          padding: const EdgeInsetsDirectional.only(
            start: 18 + SSpacing.sm - SSpacing.md,
          ),
          child: TextButton(
            key: const ValueKey<String>('id.privacy'),
            onPressed: () => unawaited(
              ref.read(externalUrlProvider)(
                ref.read(appConfigProvider).privacyPolicyUrl,
              ),
            ),
            child: Text(l10n.legalPrivacy),
          ),
        ),
      ],
    );
  }
}
