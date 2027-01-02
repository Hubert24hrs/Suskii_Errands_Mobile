import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

/// What became of a tap: the errand, and whether it is posted. One that is
/// saved as a draft again may have been posted by a tap whose answer got lost,
/// or by its time, and the page says so.
typedef SentErrand = ({String id, bool posted});

/// The errand behind the request form, or behind one conversation with Ask
/// Suskii, until it is posted.
///
/// Posting writes a draft and then publishes it, and a written draft cannot be
/// changed. So it is kept while the customer asks for the same errand, and
/// when they correct something another one is written and the old one
/// cancelled. The old one may not stay: a draft with a time posts itself, and
/// one whose answer got lost may be posted already. Once a provider answered
/// to that one, or the customer went to see it and it is live, it does stay,
/// because the next errand in a conversation may be another one altogether.
///
/// The website has the same class (apps/web-customer/src/lib/postedErrand.ts).
/// A rule that changes here changes there, except for [opened]: there the
/// errand's own page takes the place of the conversation, which ends this. And
/// there an errand whose cancel was refused is forgotten, here it is not.
class PostedErrand {
  PostedErrand(this.requests);

  /// contracts/tools/check_screen_parity.py finds what the app calls by this
  /// name.
  final RequestRepository requests;

  /// The errand on the screen, and those before it that are not cancelled yet.
  List<_WrittenErrand> _written = <_WrittenErrand>[];

  /// What went out with [_createKey] and got no answer, the latest first. What
  /// is corrected goes out with the same key, so of all of them the server
  /// writes one at most.
  List<CreateRequestInput> _unanswered = <CreateRequestInput>[];
  String _createKey = newIdempotencyKey();
  Future<SentErrand>? _tap;

  /// See [opened]. Their ids, because the errand may not be known here yet: the
  /// answer that it is written can be the one that got lost.
  final Set<String> _opened = <String>{};

  /// Whether exactly this is written and only has to be posted.
  bool has(CreateRequestInput input) => _find(input) != null;

  /// The errand's own page opens over this one. Live there, it is posted for
  /// the customer, whatever became of the tap here, and it stays. A draft is
  /// still replaced.
  void opened(String id) => _opened.add(id);

  /// Writes it as a draft, for [business] or as a personal one.
  Future<SentErrand> write(
    CreateRequestInput input, [
    RequestBusinessDetails? business,
  ]) => _oneTap(() async {
    // Written by an earlier tap, it may have been cancelled on another page.
    final earlier = _find(input);
    if (earlier != null) {
      final job = await _active(earlier.id);
      if (job == null) {
        _forget(earlier);
      } else {
        earlier.posted = _isPosted(job);
      }
    }
    final errand = await _ready(input, business);
    return (id: errand.id, posted: errand.posted);
  });

  /// Posts it, for [business] or as a personal one.
  Future<SentErrand> post(
    CreateRequestInput input, [
    RequestBusinessDetails? business,
  ]) => _oneTap(() => _posted(input, business));

  /// Pressed again before its button is off, a tap is the one that is on its
  /// way.
  Future<SentErrand> _oneTap(Future<SentErrand> Function() run) =>
      _tap ??= run().whenComplete(() => _tap = null);

  Future<SentErrand> _posted(
    CreateRequestInput input,
    RequestBusinessDetails? business,
  ) async {
    final errand = await _ready(input, business);
    // What was a draft on its own page is posted from here now. Should the
    // answer get lost, the customer has not seen it live.
    if (_opened.contains(errand.id) &&
        (await _active(errand.id))?.status == JobStatus.draft) {
      _opened.remove(errand.id);
    }
    JobRequest? job;
    try {
      job = await errand.publish(requests);
    } on AppError catch (error) {
      if (error.code != ErrorCodes.invalidState) rethrow;
      // It is no draft any more. Its time may have come, or it was posted on
      // its own page.
      job = await _active(errand.id);
    }
    // Cancelled on another page: the next tap writes a new one. The key of an
    // earlier tap that posted it still answers, with the errand as it is now.
    if (job == null || _isGone(job)) {
      _forget(errand);
      throw const AppError(ErrorCodes.invalidState);
    }
    _written = <_WrittenErrand>[];
    return (id: errand.id, posted: true);
  }

  /// The draft that says exactly this, for exactly this business, the only one
  /// left to be posted.
  Future<_WrittenErrand> _ready(
    CreateRequestInput input,
    RequestBusinessDetails? business, {
    bool again = false,
  }) async {
    final earlier = _find(input);
    if (earlier != null) await _settle();
    final errand = earlier ?? await _create(input);
    try {
      await errand.nameBusiness(requests, business);
    } on AppError catch (error) {
      if (again || error.code != ErrorCodes.invalidState) rethrow;
      // It was posted before it could be told, and so for the wrong business.
      errand.says = null;
      return _ready(input, business, again: true);
    }
    // Not before: the old one may be live, and the server may refuse this one.
    await _takeBackAllBut(errand);
    return errand;
  }

  Future<_WrittenErrand> _create(CreateRequestInput input) async {
    while (true) {
      // With a time it posts itself. Were the cancel of the old one lost and
      // the customer gone, both would be posted, so here the old one goes
      // first.
      if (input.scheduledAt != null) await _takeBackAllBut(null);
      final others = _unanswered.where((sent) => sent != input).toList();
      final JobRequest job;
      try {
        job = await _send(input, others);
      } on AppError catch (error) {
        if (error.code != ErrorCodes.idempotencyKeyReused) rethrow;
        // One of the others is written.
        await _settle();
        _createKey = newIdempotencyKey();
        continue;
      }
      // An earlier tap wrote it, and it was cancelled on another page since.
      if (_isGone(job)) continue;
      final errand = _keep(job);
      // For a pin, a note, a photo or the name of a custom service the server
      // does not say that the key belongs to another errand. It answers with
      // that one.
      final isThis =
          others.isEmpty ||
          (_shows(job, input) &&
              others.every(
                (sent) => sent.customCategoryLabel == input.customCategoryLabel,
              ));
      if (isThis) {
        errand.says = input;
        return errand;
      }
    }
  }

  /// Finds out whether one of the unanswered is written, by sending them
  /// again.
  Future<void> _settle() async {
    while (_unanswered.isNotEmpty) {
      final [latest, ...others] = _unanswered;
      try {
        _keep(await _send(latest, others));
      } on Object catch (error) {
        if (_mayBeWritten(error)) rethrow;
        // Refused, so it never was.
      }
    }
  }

  /// Sends it with the key the unanswered [others] went out with.
  Future<JobRequest> _send(
    CreateRequestInput input,
    List<CreateRequestInput> others,
  ) async {
    try {
      final job = await requests.createRequest(
        input,
        idempotencyKey: _createKey,
      );
      _unanswered = <CreateRequestInput>[];
      _createKey = newIdempotencyKey();
      return job;
    } on Object catch (error) {
      _unanswered = <CreateRequestInput>[
        if (_mayBeWritten(error)) input,
        ...others,
      ];
      rethrow;
    }
  }

  /// Cancels the others, except those a provider answered to and live ones the
  /// customer has [opened]. When the server cannot be reached this fails, for
  /// the customer to try again.
  Future<void> _takeBackAllBut(_WrittenErrand? kept) async {
    final others = _written.where((errand) => errand != kept).toList();
    if (others.isEmpty) return;
    final jobs = await requests.getMyActiveJobs();
    for (final errand in others) {
      final status = jobs
          .where((job) => job.id == errand.id)
          .firstOrNull
          ?.status;
      if (status == JobStatus.draft ||
          (status == JobStatus.published && !_opened.contains(errand.id))) {
        // Unless the server refuses the cancel, it is not posted from here any
        // more, whatever comes of it.
        final says = errand.says;
        errand.says = null;
        try {
          await errand.cancel(requests);
        } on AppError catch (error) {
          if (error.code != ErrorCodes.jobNotCancellable) rethrow;
          // A provider answered since the look, so it stays. Or it was
          // cancelled on another page, which the next look finds out.
          errand.says = says;
          continue;
        }
      } else if (status != null) {
        // It stays, and is still known here when the customer asks for the
        // same again.
        continue;
      }
      _forget(errand);
    }
  }

  /// It as the server has it now, or null when it is over.
  Future<JobRequest?> _active(String id) async =>
      (await requests.getMyActiveJobs())
          .where((job) => job.id == id)
          .firstOrNull;

  _WrittenErrand? _find(CreateRequestInput input) =>
      _written.where((errand) => errand.says == input).firstOrNull;

  _WrittenErrand _keep(JobRequest job) {
    final errand = _WrittenErrand(job.id, posted: _isPosted(job));
    _written.add(errand);
    return errand;
  }

  void _forget(_WrittenErrand errand) => _written.remove(errand);
}

/// An errand the server has. Every step has its own key: tried again, it is
/// done once.
class _WrittenErrand {
  _WrittenErrand(this.id, {required this.posted});

  final String id;

  /// As the server last said it.
  bool posted;

  /// What it was written from. Null once it is not to be posted from here any
  /// more.
  CreateRequestInput? says;

  final String _publishKey = newIdempotencyKey();
  final String _cancelKey = newIdempotencyKey();

  /// What was last sent about the business, or null when nothing was.
  RequestBusinessDetails? _business;
  late String _businessKey;
  bool _businessAnswered = false;

  Future<JobRequest> publish(RequestRepository requests) =>
      requests.publishRequest(id, idempotencyKey: _publishKey);

  Future<void> cancel(RequestRepository requests) =>
      requests.cancelRequest(id, 'replaced', idempotencyKey: _cancelKey);

  /// Says which business the draft is for, or that it is for none after one
  /// was named.
  Future<void> nameBusiness(
    RequestRepository requests,
    RequestBusinessDetails? business,
  ) async {
    if (business == null && _business == null) return;
    final details = business ?? const RequestBusinessDetails();
    if (_business != details) {
      _business = details;
      _businessKey = newIdempotencyKey();
      _businessAnswered = false;
    }
    if (_businessAnswered) return;
    await requests.setRequestBusinessDetails(
      id,
      details,
      idempotencyKey: _businessKey,
    );
    _businessAnswered = true;
  }
}

/// Whether the errand may be written although this came back: the answer got
/// lost, or the errand could not be read back. Every other error is a refusal.
bool _mayBeWritten(Object error) =>
    error is! AppError ||
    switch (error.code) {
      ErrorCodes.network ||
      ErrorCodes.unauthenticated ||
      ErrorCodes.permissionDenied => true,
      // Unless the database cannot take a value in it (SQLSTATE 22 and 23). It
      // never will, so asking again whether it is written would hold up every
      // correction.
      ErrorCodes.unknown => !RegExp('^2[23]').hasMatch('${error.details}'),
      _ => false,
    };

bool _isPosted(JobRequest job) => job.status != JobStatus.draft;

/// Nobody will do it any more. For up to an hour after it ran out its keys
/// still answer with it.
bool _isGone(JobRequest job) =>
    job.status == JobStatus.cancelled || job.status == JobStatus.expired;

/// Whether the row of [job] says what [input] asks for. It does not have the
/// name of a custom service, nor that Ask Suskii gathered it, and the photos
/// come back in any order. A field that is new in [CreateRequestInput] has to
/// be named here: forgotten, a correction of it alone could be taken for the
/// errand before it. A test of this file reads the class for it.
bool _shows(JobRequest job, CreateRequestInput input) =>
    job.categoryId == input.categoryId &&
    job.isCustomCategory == input.isCustomCategory &&
    job.description == input.description &&
    job.pickup == input.pickup &&
    job.destination == input.destination &&
    job.urgency == input.urgency &&
    // The form's time is the phone's, the row's is UTC.
    job.scheduledAt?.toUtc() == input.scheduledAt?.toUtc() &&
    job.preferredPrice?.minorUnits == input.preferredPrice?.minorUnits &&
    job.itemFloat?.minorUnits == input.itemFloat?.minorUnits &&
    job.declaredValue?.minorUnits == input.declaredValue?.minorUnits &&
    (<String>[...job.mediaPaths]..sort()).join('\n') ==
        (<String>[...input.mediaPaths]..sort()).join('\n');
