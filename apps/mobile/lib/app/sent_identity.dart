import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

/// A provider's ID on its way to the server: the whole form, or the photo alone
/// for a number that is on file. One for each tap on the button.
///
/// A call without an answer may have arrived all the same, or arrive later,
/// even after the person has put the number right and sent again. So all forms
/// go out with one key until the server has written something under it. It
/// writes one form for one key: of all those without an answer it takes one at
/// most, and a late one is turned away. When it says that the key is used
/// (ERR_IDEMPOTENCY_KEY_REUSED), a form before this one is on file, and this
/// one follows under a new key and takes its place. The website does the same
/// (`apps/web-customer/src/lib/sentIdentity.ts`).
///
/// A refusal leaves the key as it is: the server lets go of it with everything
/// else it undoes, and says nothing about the forms before.
class SentIdentity {
  /// [openedOn] is what the form was opened on, and [isOver] says whether the
  /// person has signed out since the tap.
  SentIdentity({
    required ProviderKycRepository kyc,
    required IdempotencyKeys keys,
    required ProviderKycProfile openedOn,
    required bool Function() isOver,
  }) : _kyc = kyc,
       _keys = keys,
       _openedOn = openedOn,
       _isOver = isOver;

  final ProviderKycRepository _kyc;
  final IdempotencyKeys _keys;
  final ProviderKycProfile _openedOn;
  final bool Function() _isOver;
  bool _earlier = false;

  /// Whether a form of an earlier tap had got there, whatever became of this
  /// one.
  bool get earlierGotThere => _earlier;

  /// The key is kept outside the form, which may be closed and opened again,
  /// and it does not change with what is on file: whatever is still on its way
  /// has to meet the key it went out with.
  String get _intent => 'kyc.id:${_openedOn.userId}';

  /// Sends [input] and answers how everything stands then.
  Future<ProviderKycProfile> deliver(Object input) async {
    for (;;) {
      try {
        final answer = await _ask(input);
        _takeNewKey();
        if (_earlier || _isOver() || !_isOldAnswer(input, answer)) {
          return answer;
        }
      } on AppError catch (error) {
        if (error.code != ErrorCodes.idempotencyKeyReused) rethrow;
        _takeNewKey();
        if (_earlier || _isOver()) rethrow;
      }
      // The key belonged to a form before this one. Nothing was sent under the
      // new one yet, so this comes once.
      _earlier = true;
    }
  }

  /// Whether the number that was just sent stands there refused, and not one
  /// attempt further than when the form was opened. It was sent before, arrived
  /// in silence and was refused since. The server then repeats what it said to
  /// the same form under the same key, and writes nothing.
  bool _isOldAnswer(Object input, ProviderKycProfile answer) {
    if (input is! IdentityInput) return false;
    KycStep? number(ProviderKycProfile profile) => profile.steps
        .where((step) => step.kind == KycStepKind.governmentId)
        .firstOrNull;
    final now = number(answer);
    return now?.status == KycStepStatus.rejected &&
        now?.attemptCount == number(_openedOn)?.attemptCount;
  }

  /// Signing out has dropped it already. By now it may be the key of a form
  /// that was sent after signing in again.
  void _takeNewKey() {
    if (!_isOver()) _keys.done(_intent);
  }

  /// The server keeps what it said under the key. Without an answer, the same
  /// call once more tells for certain, or brings there what was lost on the
  /// way.
  Future<ProviderKycProfile> _ask(Object input) async {
    final key = _keys.forIntent(_intent);
    Future<ProviderKycProfile> call(Duration limit) => within(
      limit,
      input is IdentityInput
          ? _kyc.submitIdentity(input, idempotencyKey: key)
          : _kyc.submitStep(
              KycStepKind.idDocumentCapture,
              input,
              idempotencyKey: key,
            ),
    );
    try {
      return await call(const Duration(seconds: 60));
    } on Object catch (error) {
      final noAnswer = switch (error is AppError ? error.code : null) {
        null || ErrorCodes.network || ErrorCodes.unknown => true,
        _ => false,
      };
      if (_isOver() || !noAnswer) rethrow;
    }
    return call(const Duration(seconds: 30));
  }
}

/// [work], or the same as no connection when it takes longer than [limit]. A
/// call on a line that has died may never end by itself.
Future<T> within<T>(Duration limit, Future<T> work) => work.timeout(
  limit,
  onTimeout: () => throw const AppError(ErrorCodes.network),
);
