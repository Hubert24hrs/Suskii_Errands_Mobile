import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

/// The draft behind one form or one Ask Suskii card.
///
/// Posting saves a draft and then publishes it, and a saved draft cannot be
/// changed on the server. So the draft is kept for as long as the customer
/// asks for the same thing (a retry replays it, which matters because every
/// new draft counts towards the day's limit), and is replaced as soon as they
/// correct something after a publish that failed (C9).
class RequestDraft {
  CreateRequestInput? _input;
  String? _id;
  String? _createKey;
  String? _publishKey;
  String? _cancelKey;

  /// The last create got no answer, so the draft may exist without its id
  /// being known here.
  bool _unanswered = false;

  /// The id of the draft that says exactly [input].
  Future<String> ensure(
    RequestRepository requests,
    CreateRequestInput input,
  ) async {
    if (_input != null && _input != input) await _replace(requests);
    _input = input;
    return _id ??= await _create(requests, input);
  }

  /// Publishes the draft [ensure] made, or [id] when it was made elsewhere.
  Future<JobRequest> publish(RequestRepository requests, {String? id}) =>
      requests.publishRequest(
        id ?? _id!,
        idempotencyKey: _publishKey ??= newIdempotencyKey(),
      );

  Future<String> _create(
    RequestRepository requests,
    CreateRequestInput input,
  ) async {
    _unanswered = true;
    try {
      final draft = await requests.createRequest(
        input,
        idempotencyKey: _createKey ??= newIdempotencyKey(),
      );
      _unanswered = false;
      return draft.id;
    } on AppError catch (error) {
      _unanswered = _noAnswer(error);
      rethrow;
    }
  }

  /// Cancels the draft that no longer says what the customer wants, and
  /// starts afresh. Not optional: a draft with a scheduled time publishes
  /// itself, and one whose publish got no answer may be live already. So a
  /// failure to reach the server stops here, for the customer to try again.
  Future<void> _replace(RequestRepository requests) async {
    if (_unanswered) {
      try {
        _id = await _create(requests, _input!);
      } on AppError {
        // Refused: there is no draft to cancel.
        if (_unanswered) rethrow;
      }
    }
    final id = _id;
    if (id != null) {
      try {
        await requests.cancelRequest(
          id,
          'replaced',
          idempotencyKey: _cancelKey ??= newIdempotencyKey(),
        );
      } on AppError catch (error) {
        // Already gone, or past the point where it can be cancelled.
        if (error.code != ErrorCodes.requestNotFound &&
            error.code != ErrorCodes.jobNotCancellable) {
          rethrow;
        }
      }
    }
    _id = null;
    _createKey = null;
    _publishKey = null;
    _cancelKey = null;
  }

  static bool _noAnswer(AppError error) =>
      error.code == ErrorCodes.network || error.code == ErrorCodes.unknown;
}
