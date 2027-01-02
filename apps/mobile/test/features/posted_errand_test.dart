import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/features/customer/posted_errand.dart';

/// As `cancel_request` has them: for the reason `replaced`, and for any other.
const Set<JobStatus> _replaceable = <JobStatus>{
  JobStatus.draft,
  JobStatus.published,
};
const Set<JobStatus> _cancellable = <JobStatus>{
  ..._replaceable,
  JobStatus.offersReceived,
  JobStatus.negotiating,
  JobStatus.agreed,
};

/// What a server on the way answers with when it gets no answer itself. None of
/// them is a code of the database, whose refusals begin with 22 and 23.
const List<String> _onTheWay = <String>['520', '522', '523'];

/// What the page gets instead of the answer to a call that was done.
final Map<String, Object> _answerLost = <String, Object>{
  'unheard': const AppError(ErrorCodes.network),
  for (final status in _onTheWay)
    status: mapSupabaseError(
      PostgrestException(message: '<html>$status</html>', code: status),
    ),
  // The errand could not be read back: the session ended, or it was refused.
  'unread': const AppError(ErrorCodes.unauthenticated),
  'hidden': const AppError(ErrorCodes.permissionDenied),
  // The app itself fell over the answer.
  'broken': const FormatException('Unexpected end of input'),
};

class _Errand {
  _Errand(this.id, this.input);

  final String id;
  final CreateRequestInput input;
  JobStatus status = JobStatus.draft;
  RequestBusinessDetails? business;
  String? reason;
}

/// What the pages call, answering as the functions in supabase/migrations do,
/// over a connection that fails. [wrong] says what becomes of the next call of
/// a kind, or of the tap's nth call: 'lost' never arrives, 'signed out' is
/// turned away at the door, 'swept' is done and the errand's time comes right
/// after it, a code is a refusal, and the others are in [_answerLost].
class _Server implements RequestRepository {
  final List<_Errand> errands = <_Errand>[];
  Map<Object, String> wrong = <Object, String>{};
  List<String> calls = <String>[];
  final Map<String, List<String?>> keys = <String, List<String?>>{
    for (final kind in <String>['create', 'details', 'publish', 'cancel'])
      kind: <String?>[],
    'read': <String?>[],
  };
  bool verified = true;

  /// Every errand counts, also a draft and one that is cancelled.
  num limit = double.infinity;

  /// Tells no errand from another by its key.
  bool comparesNothing = false;

  /// Refuses every new errand before it looks at the key.
  bool closed = false;
  void Function()? afterRead;
  final Map<String, ({String asked, Object? answer})> _answers =
      <String, ({String asked, Object? answer})>{};
  String? _refusal;

  List<_Errand> get open => <_Errand>[
    for (final errand in errands)
      if (!errand.status.isTerminal) errand,
  ];

  List<_Errand> get live => <_Errand>[
    for (final errand in open)
      if (errand.status != JobStatus.draft) errand,
  ];

  Future<T> _call<T>(String kind, String? key, T Function() run) async {
    if (calls.length >= 50) fail('it goes round in circles');
    final how = wrong.remove(wrong.containsKey(kind) ? kind : calls.length);
    calls.add(kind);
    keys[kind]!.add(key);
    await null;
    if (how == 'lost') throw const AppError(ErrorCodes.network);
    if (how == 'signed out') throw const AppError(ErrorCodes.unauthenticated);
    _refusal = how != null && how.startsWith('ERR_') ? how : null;
    final answer = run();
    if (how == 'swept') sweep();
    if (_answerLost[how] case final Object error) throw error;
    return answer;
  }

  /// `private.idempotency_claim`: a key gives its answer again before anything
  /// can be refused, and a refused call uses none up.
  T _once<T>(String key, List<Object?> asked, T Function() run) {
    final hash = comparesNothing ? '' : '$asked';
    if (_answers[key] case (asked: final before, :final answer)) {
      if (before != hash) throw const AppError(ErrorCodes.idempotencyKeyReused);
      return answer as T;
    }
    if (_refusal case final String code) throw AppError(code);
    final answer = run();
    _answers[key] = (asked: hash, answer: answer);
    return answer;
  }

  _Errand _of(String id) => errands.firstWhere(
    (errand) => errand.id == id,
    orElse: () => throw const AppError(ErrorCodes.requestNotFound),
  );

  /// An errand as the app reads it back: without the name of a custom service,
  /// its time in UTC, the photos in any order.
  JobRequest _asRow(_Errand errand) {
    final input = errand.input;
    return JobRequest(
      id: errand.id,
      customerId: 'me',
      categoryId: input.categoryId,
      isCustomCategory: input.isCustomCategory,
      description: input.description,
      mediaPaths: input.mediaPaths.reversed.toList(),
      pickup: input.pickup,
      destination: input.destination,
      urgency: input.urgency,
      status: errand.status,
      createdAt: DateTime.utc(2026, 12, 31),
      scheduledAt: input.scheduledAt?.toUtc(),
      preferredPrice: input.preferredPrice,
      itemFloat: input.itemFloat,
      declaredValue: input.declaredValue,
    );
  }

  /// `private.do_publish_request`
  void _publish(_Errand errand) {
    if (errand.status != JobStatus.draft) {
      throw const AppError(ErrorCodes.invalidState);
    }
    if (!verified) throw const AppError(ErrorCodes.verificationRequired);
    errand.status = JobStatus.published;
  }

  /// `private.publish_scheduled_requests`, once every time there is has come
  /// near.
  void sweep() {
    if (!verified) return;
    for (final errand in errands) {
      if (errand.status == JobStatus.draft &&
          errand.input.scheduledAt != null) {
        _publish(errand);
      }
    }
  }

  @override
  Future<JobRequest> createRequest(
    CreateRequestInput input, {
    required String idempotencyKey,
  }) => _call('create', idempotencyKey, () {
    if (closed) throw const AppError(ErrorCodes.featureUnavailable);
    // Not even the function is reached, however often this is sent.
    if (input.description.contains('\u0000')) {
      throw mapSupabaseError(
        const PostgrestException(
          message: 'unsupported Unicode escape sequence',
          code: '22P05',
        ),
      );
    }
    // What `create_request` puts into the claim. A key with another pin, note,
    // photo or name of a custom service is not told apart, and gives the
    // errand it has.
    final id = _once(
      idempotencyKey,
      <Object?>[
        input.categoryId,
        input.description,
        input.pickup.label,
        input.destination?.label,
        input.urgency,
        input.scheduledAt?.toUtc(),
        input.preferredPrice?.minorUnits,
        input.itemFloat?.minorUnits,
        input.declaredValue?.minorUnits,
      ],
      () {
        if (errands.length >= limit) {
          throw const AppError(ErrorCodes.rateLimited);
        }
        errands.add(_Errand('errand-${errands.length + 1}', input));
        return errands.last.id;
      },
    );
    return _asRow(_of(id));
  });

  @override
  Future<void> setRequestBusinessDetails(
    String jobId,
    RequestBusinessDetails details, {
    required String idempotencyKey,
  }) => _call('details', idempotencyKey, () {
    // Nor is one with another phone number.
    final asked = details.copyWith(onsiteContactPhone: null);
    _once(idempotencyKey, <Object?>[jobId, asked], () {
      final errand = _of(jobId);
      if (errand.status != JobStatus.draft) {
        throw const AppError(ErrorCodes.invalidState);
      }
      errand.business = details.organizationId == null ? null : details;
      return true;
    });
  });

  @override
  Future<JobRequest> publishRequest(
    String jobId, {
    required String idempotencyKey,
  }) => _call('publish', idempotencyKey, () {
    _once(idempotencyKey, <Object?>[jobId], () {
      _publish(_of(jobId));
      return true;
    });
    return _asRow(_of(jobId));
  });

  @override
  Future<JobRequest> cancelRequest(
    String jobId,
    String reasonKey, {
    required String idempotencyKey,
  }) => _call('cancel', idempotencyKey, () {
    _once(idempotencyKey, <Object?>[jobId, reasonKey], () {
      final errand = _of(jobId);
      final takes = reasonKey == 'replaced' ? _replaceable : _cancellable;
      if (!takes.contains(errand.status)) {
        throw const AppError(ErrorCodes.jobNotCancellable);
      }
      errand
        ..status = JobStatus.cancelled
        ..reason = reasonKey;
      return true;
    });
    return _asRow(_of(jobId));
  });

  @override
  Future<List<JobRequest>> getMyActiveJobs() async {
    final seen = await _call('read', null, () => open.map(_asRow).toList());
    afterRead?.call();
    return seen;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// What the screen shows when a button is pressed.
typedef _Screen = ({
  CreateRequestInput input,
  RequestBusinessDetails? business,
});

const PlaceRef _market = PlaceRef(
  label: 'The market',
  point: GeoPoint(latitude: 1, longitude: 1),
);
const PlaceRef _station = PlaceRef(
  label: 'The station',
  point: GeoPoint(latitude: 3, longitude: 3),
);

_Screen _errand({
  String categoryId = 'delivery',
  String? customLabel,
  String description = 'Collect a parcel',
  PlaceRef pickup = _market,
  PlaceRef destination = _station,
  List<String> mediaPaths = const <String>[],
  RequestBusinessDetails? business,
}) => (
  input: CreateRequestInput(
    categoryId: customLabel == null ? categoryId : 'custom',
    isCustomCategory: customLabel != null,
    customCategoryLabel: customLabel,
    description: description,
    pickup: pickup,
    destination: destination,
    mediaPaths: mediaPaths,
  ),
  business: business,
);

const RequestBusinessDetails _business = RequestBusinessDetails(
  organizationId: 'org-1',
  poReference: 'PO 7',
  onsiteContactName: 'A colleague',
  onsiteContactPhone: 'their number',
);

final _Screen _shown = _errand();
final _Screen _moved = _errand(
  pickup: _market.copyWith(point: const GeoPoint(latitude: 2, longitude: 2)),
);
final _Screen _reworded = _errand(description: 'Collect two parcels');
final _Screen _noted = _errand(
  pickup: _market.copyWith(landmarkNote: 'The blue gate'),
);
final _Screen _rerouted = _errand(
  destination: _station.copyWith(
    point: const GeoPoint(latitude: 4, longitude: 4),
  ),
);

/// Neither these nor the other way round are they in the order of their names.
final _Screen _pictured = _errand(
  mediaPaths: <String>['me/2.jpg', 'me/3.jpg', 'me/1.jpg'],
);
final _Screen _another = _errand(
  categoryId: 'repairs',
  description: 'Mend the kitchen tap',
);
final _Screen _custom = _errand(customLabel: 'Queueing');
final _Screen _renamed = _errand(customLabel: 'Standing in line');

/// What the screen may show after a tap that failed, other than [_shown].
final List<_Screen> _changed = <_Screen>[
  _moved,
  _reworded,
  _noted,
  _rerouted,
  _pictured,
  _another,
];

/// A text the database cannot hold.
final _Screen _garbled = _errand(description: 'Collect a parcel \u0000');
final _Screen _forBusiness = _errand(business: _business);
final _Screen _nobodyThere = _errand(
  business: _business.copyWith(
    onsiteContactName: null,
    onsiteContactPhone: null,
  ),
);
final _Screen _otherPhone = _errand(
  business: _business.copyWith(onsiteContactPhone: 'another number'),
);

/// Ask Suskii's card has one button and no business; the form has two buttons
/// for one errand.
final Map<String, Future<String> Function(PostedErrand, _Screen, String)>
_pages = <String, Future<String> Function(PostedErrand, _Screen, String)>{
  'the card': (errand, screen, _) => _post(errand, screen.input),
  'the form': _press,
};

Future<String> _press(PostedErrand errand, _Screen screen, String button) =>
    button == 'write'
    ? _write(errand, screen.input, screen.business)
    : _post(errand, screen.input, screen.business);

Future<String> _write(
  PostedErrand errand,
  CreateRequestInput input, [
  RequestBusinessDetails? business,
]) async => (await errand.write(input, business)).id;

Future<String> _post(
  PostedErrand errand,
  CreateRequestInput input, [
  RequestBusinessDetails? business,
]) async => (await errand.post(input, business)).id;

CreateRequestInput _with(CreateRequestInput input, DateTime? scheduledAt) =>
    CreateRequestInput(
      categoryId: input.categoryId,
      isCustomCategory: input.isCustomCategory,
      customCategoryLabel: input.customCategoryLabel,
      description: input.description,
      pickup: input.pickup,
      destination: input.destination,
      urgency: input.urgency,
      mediaPaths: input.mediaPaths,
      scheduledAt: scheduledAt,
    );

/// The errand has no time, a time that comes after the last tap, or one that
/// comes after every tap. It is the time on the phone's clock.
const List<String> _when = <String>['at once', 'later', 'soon'];
_Screen _at(String when, _Screen screen) => when == 'at once'
    ? screen
    : (
        input: _with(screen.input, DateTime(2027, 1, 5, 9)),
        business: screen.business,
      );

/// A tap, what goes wrong in it, and the button.
typedef _Tap = ({_Screen screen, Map<Object, String> wrong, String button});
_Tap _tap(
  _Screen screen, [
  Map<Object, String> wrong = const <Object, String>{},
  String button = 'post',
]) => (screen: screen, wrong: wrong, button: button);

class _Played {
  final _Server server = _Server();
  late _Screen shown;
  late String button;
  String? id;
  Object? error;

  /// Something was to go wrong with a call nobody made.
  bool missed = false;
}

/// Taps on one page until one goes through: that one opens the page of the
/// errand.
Future<_Played> _play(String page, String when, List<_Tap> taps) async {
  final played = _Played();
  final server = played.server;
  final errand = PostedErrand(server);
  for (final tap in taps) {
    played
      ..shown = _at(when, tap.screen)
      ..button = tap.button
      ..error = null;
    server
      ..wrong = Map<Object, String>.of(tap.wrong)
      ..calls = <String>[];
    try {
      played.id = await _pages[page]!(errand, played.shown, tap.button);
    } on Object catch (error) {
      played.error = error;
    }
    played.missed = played.missed || server.wrong.isNotEmpty;
    if (when == 'soon') server.sweep();
    // The customer may leave after any tap, and with a time a draft posts
    // itself then.
    final posted = when == 'at once' ? server.live : server.open;
    if (posted.length > 1) fail('two errands are posted, or will be');
    if (played.id != null) break;
  }
  return played;
}

/// The errand on the screen of the last tap is there, once, and nothing else.
void _onlyThat(
  _Server server,
  _Screen shown,
  String? id, {
  Object? error,
  String button = 'post',
  String? reason,
}) {
  expect(error, isNull, reason: reason);
  server.sweep();
  final saved = button == 'write' && shown.input.scheduledAt == null;
  expect(
    <Object>[
      for (final errand in server.open)
        (errand.id, errand.status, errand.input, errand.business),
    ],
    <Object>[
      (
        id,
        saved ? JobStatus.draft : JobStatus.published,
        shown.input,
        shown.business,
      ),
    ],
    reason: reason,
  );
}

void _onlyPlayed(_Played played, [String? reason]) => _onlyThat(
  played.server,
  played.shown,
  played.id,
  error: played.error,
  button: played.button,
  reason: reason,
);

Future<void> _isPosted(String page, List<_Tap> taps) async {
  for (final when in _when) {
    final played = await _play(page, when, taps);
    expect(played.missed, isFalse, reason: '$page, $when: nothing went wrong');
    _onlyPlayed(played, '$page, $when');
  }
}

Matcher _code(String code) =>
    isA<AppError>().having((error) => error.code, 'code', code);

/// A page on which the first tap failed in this way, with the errand of that
/// tap.
Future<(_Server, PostedErrand)> _afterFirst(
  _Screen screen,
  Map<Object, String> wrong, [
  String button = 'post',
]) async {
  final server = _Server();
  final errand = PostedErrand(server);
  server.wrong = Map<Object, String>.of(wrong);
  await expectLater(_press(errand, screen, button), throwsA(anything));
  server.calls = <String>[];
  return (server, errand);
}

final Map<String, List<_Tap>> _first = <String, List<_Tap>>{
  'refused when it was posted': <_Tap>[
    _tap(_shown, <Object, String>{'publish': ErrorCodes.contentNotAllowed}),
  ],
  'refused at once': <_Tap>[
    _tap(_shown, <Object, String>{'create': ErrorCodes.invalidArgument}),
  ],
  'signed out meanwhile': <_Tap>[
    _tap(_shown, <Object, String>{'create': 'signed out'}),
  ],
  'the connection lost while it was written': <_Tap>[
    _tap(_shown, <Object, String>{'create': 'lost'}),
  ],
  'the connection lost while it was posted': <_Tap>[
    _tap(_shown, <Object, String>{'publish': 'lost'}),
  ],
  'the connection lost while the old one was cancelled': <_Tap>[
    _tap(_shown, <Object, String>{'publish': 'lost'}),
    _tap(_moved, <Object, String>{'cancel': 'lost'}),
  ],
  'the connection lost while the old one was looked up': <_Tap>[
    _tap(_shown, <Object, String>{'publish': 'lost'}),
    _tap(_moved, <Object, String>{'read': 'lost'}),
  ],
  'written, and the answer lost': <_Tap>[
    _tap(_shown, <Object, String>{'create': 'unheard'}),
  ],
  for (final status in _onTheWay)
    'written, and a server on the way answers $status': <_Tap>[
      _tap(_shown, <Object, String>{'create': status}),
    ],
  'written, and not read back': <_Tap>[
    _tap(_shown, <Object, String>{'create': 'unread'}),
  ],
  'written, and refused when it was read back': <_Tap>[
    _tap(_shown, <Object, String>{'create': 'hidden'}),
  ],
  'written, and the app fell over the answer': <_Tap>[
    _tap(_shown, <Object, String>{'create': 'broken'}),
  ],
  'posted, and the answer lost': <_Tap>[
    _tap(_shown, <Object, String>{'publish': 'unheard'}),
  ],
  'the old one cancelled, and the answer lost': <_Tap>[
    _tap(_shown, <Object, String>{'publish': 'lost'}),
    _tap(_moved, <Object, String>{'cancel': 'unheard'}),
  ],
  'the pin moved, and that failed too': <_Tap>[
    _tap(_shown, <Object, String>{'publish': 'lost'}),
    _tap(_moved, <Object, String>{'publish': 'lost'}),
  ],
  'the words changed, and both not known to be written': <_Tap>[
    _tap(_shown, <Object, String>{'create': 'unheard'}),
    _tap(_reworded, <Object, String>{'create': 'lost'}),
  ],
  'the words changed and put back, and the connection lost again': <_Tap>[
    _tap(_shown, <Object, String>{'publish': 'lost'}),
    _tap(_reworded, <Object, String>{'create': 'unheard'}),
    _tap(_shown, <Object, String>{'create': 'lost'}),
  ],
};

/// The ways one call of a tap may fail that the customer can only try again.
const List<Map<Object, String>> _failures = <Map<Object, String>>[
  <Object, String>{'create': 'lost'},
  <Object, String>{'create': 'unheard'},
  <Object, String>{'publish': 'lost'},
  <Object, String>{'publish': 'unheard'},
];

const List<Map<Object, String>> _businessFails = <Map<Object, String>>[
  <Object, String>{'details': 'lost'},
  <Object, String>{'details': 'unheard'},
  <Object, String>{'details': 'ERR_ORG_ROLE_REQUIRED'},
  <Object, String>{'publish': 'lost'},
  <Object, String>{'publish': 'unheard'},
];

/// One errand on the screen is one errand posted, as it stands there, whatever
/// went wrong on the way. The cases are those of the website's class
/// (apps/web-customer/tests/postedErrand.test.mjs).
void main() {
  for (final page in _pages.keys) {
    _first.forEach((name, taps) {
      test('$page, $name: tapped again as it was, or with anything '
          'corrected', () async {
        for (final next in <_Screen>[_shown, ..._changed]) {
          await _isPosted(page, <_Tap>[...taps, _tap(next)]);
        }
      });
    });

    test('$page, a custom service is given another name after a failed tap: it '
        'is posted with that one', () async {
      for (final wrong in _failures) {
        await _isPosted(page, <_Tap>[_tap(_custom, wrong), _tap(_renamed)]);
        await _isPosted(page, <_Tap>[
          _tap(_custom, wrong),
          _tap(_renamed, wrong),
          _tap(_custom),
        ]);
      }
    });

    test('$page, nothing changed and tapped again: the same errand, written '
        'once', () async {
      for (final wrong in _failures) {
        final played = await _play(page, 'at once', <_Tap>[
          _tap(_shown, wrong),
          _tap(_shown, wrong),
          _tap(_shown),
        ]);
        expect(played.server.errands, hasLength(1), reason: '$wrong');
      }
    });

    // The old one must not be written only to be cancelled: it would take a
    // place under the limit, and with a time it would post itself if the
    // customer left then.
    test('$page, what never reached the server is not written after a '
        'correction', () async {
      for (final when in _when) {
        for (final next in _changed) {
          final played = await _play(page, when, <_Tap>[
            _tap(_shown, <Object, String>{'create': 'lost'}),
            _tap(_shown, <Object, String>{'create': 'signed out'}),
            _tap(next),
          ]);
          expect(played.error, isNull);
          expect(played.server.calls, <String>['create', 'publish']);
          expect(
            played.server.errands.map((errand) => errand.input),
            <CreateRequestInput>[_at(when, next).input],
          );
        }
      }
    });

    test('$page, the database cannot take it as it is: corrected, it is '
        'posted', () async {
      const lost = <Object, String>{'create': 'lost'};
      for (final next in <_Screen>[_shown, _moved]) {
        for (final before in <List<_Tap>>[
          <_Tap>[_tap(_garbled), _tap(_garbled)],
          <_Tap>[_tap(_garbled, lost)],
          <_Tap>[_tap(_garbled, lost), _tap(_garbled)],
          <_Tap>[
            _tap(_shown, <Object, String>{'publish': 'lost'}),
            _tap(_garbled),
          ],
          <_Tap>[
            _tap(_shown, <Object, String>{'create': 'unheard'}),
            _tap(_garbled),
          ],
        ]) {
          await _isPosted(page, <_Tap>[...before, _tap(next)]);
        }
      }
    });

    test('$page, the identity check comes first: after it the same errand is '
        'posted', () async {
      for (final when in _when) {
        for (final next in <_Screen>[_shown, _moved, _reworded]) {
          final server = _Server()..verified = false;
          final errand = PostedErrand(server);
          Future<String> tap(_Screen screen) =>
              _pages[page]!(errand, _at(when, screen), 'post');
          for (var i = 0; i < 2; i++) {
            await expectLater(
              tap(_shown),
              throwsA(_code(ErrorCodes.verificationRequired)),
            );
          }
          server.verified = true;
          if (when == 'soon') server.sweep();
          _onlyThat(server, _at(when, next), await tap(next), reason: when);
          expect(server.errands, hasLength(next == _shown ? 1 : 2));
        }
      }
    });
  }

  test('the form, first for a business and then personal: it is posted for no '
      'business', () async {
    for (final wrong in <Map<Object, String>>[
      <Object, String>{'create': 'unheard'},
      ..._businessFails,
    ]) {
      await _isPosted('the form', <_Tap>[
        _tap(_forBusiness, wrong),
        _tap(_shown),
      ]);
    }
  });

  test('the form, first personal and then for a business: it is posted for '
      'that business', () async {
    for (final wrong in <Map<Object, String>>[
      <Object, String>{'create': 'unheard'},
      <Object, String>{'publish': 'lost'},
      <Object, String>{'publish': 'unheard'},
    ]) {
      await _isPosted('the form', <_Tap>[
        _tap(_shown, wrong),
        _tap(_forBusiness),
      ]);
    }
  });

  test('the form, the person at the place taken off or their number corrected: '
      'that is what is posted', () async {
    for (final next in <_Screen>[_nobodyThere, _otherPhone]) {
      for (final wrong in _businessFails) {
        await _isPosted('the form', <_Tap>[
          _tap(_forBusiness, wrong),
          _tap(next),
        ]);
        // And put back: the key of the first try must not bring back the first
        // answer.
        await _isPosted('the form', <_Tap>[
          _tap(_forBusiness, <Object, String>{'publish': 'lost'}),
          _tap(next, wrong),
          _tap(_forBusiness),
        ]);
      }
    }
  });

  test('the form, one button and then the other: still one errand', () async {
    for (final first in <_Screen>[_shown, _forBusiness]) {
      for (final next in <_Screen>[first, _moved]) {
        await _isPosted('the form', <_Tap>[
          _tap(first, <Object, String>{'create': 'unheard'}, 'write'),
          _tap(next),
        ]);
        await _isPosted('the form', <_Tap>[
          _tap(first, <Object, String>{'publish': 'lost'}),
          _tap(next, const <Object, String>{}, 'write'),
        ]);
      }
    }
    final played = await _play('the form', 'at once', <_Tap>[
      _tap(_shown, <Object, String>{'publish': 'lost'}),
      _tap(_shown, const <Object, String>{}, 'write'),
    ]);
    expect(played.server.errands, hasLength(1));

    final server = _Server();
    final errand = PostedErrand(server);
    final id = await _write(errand, _shown.input);
    expect(await _post(errand, _shown.input), id);
    _onlyThat(server, _shown, id);
  });

  test('its time comes in the middle of the tap: it is posted once, for its '
      'business', () async {
    const swept = <Object, String>{'create': 'swept'};
    await _isPosted('the card', <_Tap>[_tap(_shown, swept)]);
    await _isPosted('the form', <_Tap>[_tap(_shown, swept)]);
    await _isPosted('the form', <_Tap>[_tap(_forBusiness, swept)]);
    await _isPosted('the form', <_Tap>[
      _tap(_forBusiness, <Object, String>{'details': 'swept'}),
    ]);
    // Twice in one tap, that tap gives up.
    final twice = _tap(_forBusiness, <Object, String>{0: 'swept', 4: 'swept'});
    final gaveUp = await _play('the form', 'later', <_Tap>[twice]);
    expect(gaveUp.error, _code(ErrorCodes.invalidState));
    _onlyPlayed(
      await _play('the form', 'later', <_Tap>[twice, _tap(_forBusiness)]),
    );
  });

  // It may be live with nobody knowing it here, so it is not given up for one
  // that is not posted then.
  test('the corrected errand is refused: the one before it stays, and is '
      'posted when that one is back', () async {
    for (final (next, wrong) in <(_Screen, Map<Object, String>)>[
      (_reworded, <Object, String>{'create': ErrorCodes.rateLimited}),
      (_reworded, <Object, String>{'create': 'lost'}),
      (
        (input: _reworded.input, business: _business),
        <Object, String>{'details': 'ERR_ORG_ROLE_REQUIRED'},
      ),
    ]) {
      final (server, errand) = await _afterFirst(_shown, <Object, String>{
        'publish': 'unheard',
      });
      final first = server.errands.single;
      server.wrong = Map<Object, String>.of(wrong);
      await expectLater(_press(errand, next, 'post'), throwsA(anything));
      expect(server.live, <_Errand>[first]);
      server.limit = server.errands.length;
      _onlyThat(server, _shown, await _post(errand, _shown.input));
      expect(first.status, JobStatus.published);
    }
  });

  test('however often a correction failed, it is looked for once', () async {
    final (server, errand) = await _afterFirst(_shown, <Object, String>{
      'publish': 'lost',
    });
    for (var i = 0; i < 3; i++) {
      server.wrong = <Object, String>{'create': 'lost'};
      await expectLater(_post(errand, _reworded.input), throwsA(anything));
    }
    server
      ..limit = 1
      ..calls = <String>[];
    _onlyThat(server, _shown, await _post(errand, _shown.input));
    expect(server.calls, <String>['create', 'publish']);
  });

  test('one place is left under the limit: a correction gets it, whatever '
      'became of the first try', () async {
    for (final next in _changed) {
      final (server, errand) = await _afterFirst(_shown, <Object, String>{
        'create': 'lost',
      });
      server.limit = 1;
      _onlyThat(server, next, await _post(errand, next.input));
    }
  });

  // The page says "Draft saved" or that it is posted.
  test('saved as a draft, it says when it is posted already', () async {
    Future<bool> saved(
      String when,
      Map<Object, String> wrong, [
      String button = 'post',
    ]) async {
      final server = _Server()..wrong = Map<Object, String>.of(wrong);
      final errand = PostedErrand(server);
      final shown = _at(when, _shown);
      await expectLater(_press(errand, shown, button), throwsA(anything));
      if (when == 'soon') server.sweep();
      return (await errand.write(shown.input)).posted;
    }

    const lost = <Object, String>{'publish': 'lost'};
    expect(await saved('at once', lost), isFalse);
    expect(
      await saved('at once', <Object, String>{'publish': 'unheard'}),
      isTrue,
    );
    expect(
      await saved('at once', <Object, String>{'create': 'unheard'}, 'write'),
      isFalse,
    );
    expect(
      await saved('soon', <Object, String>{'create': 'unheard'}, 'write'),
      isTrue,
    );
    expect(await saved('soon', lost), isTrue);
    final server = _Server();
    expect((await PostedErrand(server).write(_shown.input)).posted, isFalse);
    expect((await PostedErrand(server).post(_shown.input)).posted, isTrue);
  });

  test('posted, it is over: the next errand in the conversation is another '
      'one', () async {
    final server = _Server();
    final errand = PostedErrand(server);
    await _post(errand, _shown.input);
    await _post(errand, _reworded.input);
    expect(server.open.map((errand) => (errand.status, errand.input)), <Object>[
      (JobStatus.published, _shown.input),
      (JobStatus.published, _reworded.input),
    ]);
  });

  // Nothing in a conversation says whether the next card corrects the errand
  // or asks for another one, and a tap comes after a first one only when that
  // one seemed to fail.
  test('an errand a provider answered to stays when something else is '
      'posted', () async {
    for (final (page, first, next) in <(String, _Screen, _Screen)>[
      ('the card', _shown, _another),
      ('the form', _shown, _another),
      ('the form', _forBusiness, _shown),
    ]) {
      for (final status in JobStatus.values) {
        // Nobody has answered yet, or it is gone.
        if (status == JobStatus.draft ||
            status == JobStatus.published ||
            status == JobStatus.cancelled ||
            status == JobStatus.expired) {
          continue;
        }
        for (final when in _when) {
          final server = _Server();
          final errand = PostedErrand(server);
          server.wrong = <Object, String>{'publish': 'unheard'};
          await expectLater(
            _pages[page]!(errand, _at(when, first), 'post'),
            throwsA(_code(ErrorCodes.network)),
          );
          server.errands.single.status = status;
          await _pages[page]!(errand, _at(when, next), 'post');
          expect(
            server.errands.map((e) => (e.status, e.input.description)),
            <Object>[
              (status, first.input.description),
              (JobStatus.published, next.input.description),
            ],
            reason: '$page, $when',
          );
        }
      }
    }
  });

  test('asked for again as it was, an errand with offers opens and is not '
      'written twice', () async {
    final (server, errand) = await _afterFirst(_shown, <Object, String>{
      'publish': 'unheard',
    });
    final first = server.errands.single..status = JobStatus.offersReceived;
    server.wrong = <Object, String>{'publish': ErrorCodes.contentNotAllowed};
    await expectLater(
      _post(errand, _reworded.input),
      throwsA(_code(ErrorCodes.contentNotAllowed)),
    );
    expect(await _post(errand, _shown.input), first.id);
    expect(server.open, <_Errand>[first]);
  });

  // Only in the app: on the website the way to that page leads out of the
  // conversation, which is forgotten then.
  test('live, and its own page opened from the conversation: it stays when '
      'something else is posted', () async {
    for (final (wrong, postedThere) in <(Map<Object, String>, bool)>[
      // The page knows its id, and the class does not yet.
      (<Object, String>{'create': 'unheard'}, true),
      (<Object, String>{'publish': 'lost'}, true),
      (<Object, String>{'publish': 'unheard'}, false),
    ]) {
      for (final when in _when) {
        for (final next in _changed) {
          final (server, errand) = await _afterFirst(_at(when, _shown), wrong);
          final first = server.errands.single;
          errand.opened(first.id);
          if (postedThere) first.status = JobStatus.published;
          // Another try fails in between, and it is still known.
          server.wrong = <Object, String>{'publish': 'lost'};
          await expectLater(
            _post(errand, _at(when, next).input),
            throwsA(_code(ErrorCodes.network)),
          );
          await _post(errand, _at(when, next).input);
          expect(server.errands.map((e) => (e.status, e.input)), <Object>[
            (JobStatus.published, _at(when, _shown).input),
            (JobStatus.published, _at(when, next).input),
          ], reason: '$wrong, $when');
        }
      }
    }
  });

  test('live, and its own page opened from the conversation: asked for again '
      'as it was, it opens and is not written twice', () async {
    for (final wrong in _failures) {
      final (server, errand) = await _afterFirst(_shown, wrong);
      if (server.errands.isEmpty) continue;
      final first = server.errands.single..status = JobStatus.published;
      errand.opened(first.id);
      expect(await _post(errand, _shown.input), first.id);
      expect(server.errands, <_Errand>[first]);
    }
  });

  // The customer is told that it did not go out, and corrects it.
  test('looked at as a draft, and then posted from the conversation with its '
      'answer lost: corrected, it is replaced', () async {
    for (final when in _when) {
      for (final next in _changed) {
        final shown = _at(when, _shown).input;
        final (server, errand) = await _afterFirst(
          _at(when, _shown),
          <Object, String>{'publish': 'lost'},
        );
        errand.opened(server.errands.single.id);
        server.wrong = <Object, String>{'publish': 'unheard'};
        await expectLater(
          _post(errand, shown),
          throwsA(_code(ErrorCodes.network)),
        );
        expect(server.live, hasLength(1));
        final corrected = _at(when, next);
        _onlyThat(
          server,
          corrected,
          await _post(errand, corrected.input),
          reason: when,
        );
      }
    }
  });

  test('posted on its own page, and tried from the conversation once more with '
      'the connection lost: it stays when something else is posted', () async {
    for (final wrong in <Map<Object, String>>[
      <Object, String>{'read': 'lost'},
      <Object, String>{'publish': 'lost'},
    ]) {
      final (server, errand) = await _afterFirst(_shown, <Object, String>{
        'publish': 'lost',
      });
      final first = server.errands.single..status = JobStatus.published;
      errand.opened(first.id);
      server.wrong = Map<Object, String>.of(wrong);
      await expectLater(
        _post(errand, _shown.input),
        throwsA(_code(ErrorCodes.network)),
      );
      await _post(errand, _another.input);
      expect(server.open.map((e) => (e.status, e.input)), <Object>[
        (JobStatus.published, _shown.input),
        (JobStatus.published, _another.input),
      ], reason: '$wrong');
    }
  });

  // With a time it would post itself, and without one it would stay behind.
  test('a draft whose own page was only looked at is replaced like any '
      'other', () async {
    for (final wrong in <Map<Object, String>>[
      <Object, String>{'create': 'unheard'},
      <Object, String>{'publish': 'lost'},
    ]) {
      for (final when in _when) {
        for (final next in _changed) {
          final (server, errand) = await _afterFirst(_at(when, _shown), wrong);
          errand.opened(server.errands.single.id);
          final shown = _at(when, next);
          _onlyThat(
            server,
            shown,
            await _post(errand, shown.input),
            reason: '$wrong, $when',
          );
        }
      }
    }
  });

  test('an errand that is replaced is cancelled for that reason, unless it '
      'went another way in that moment', () async {
    for (final meanwhile in <JobStatus?>[
      null,
      JobStatus.offersReceived,
      JobStatus.cancelled,
      JobStatus.paymentPending,
    ]) {
      final (server, errand) = await _afterFirst(_shown, <Object, String>{
        'publish': 'unheard',
      });
      server.afterRead = () {
        if (meanwhile != null) server.errands.first.status = meanwhile;
      };
      await _post(errand, _moved.input);
      expect(server.errands.map((e) => (e.status, e.reason)), <Object>[
        if (meanwhile == null)
          (JobStatus.cancelled, 'replaced')
        else
          (meanwhile, null),
        (JobStatus.published, null),
      ]);
    }
  });

  // It looked, and then the offer came: the server refuses the cancel.
  test(
    'answered in the moment it was to be replaced, it stays: asked for again '
    'as it was, it opens and is not written twice',
    () async {
      for (final when in _when) {
        final (server, errand) = await _afterFirst(
          _at(when, _shown),
          <Object, String>{'publish': 'unheard'},
        );
        final first = server.errands.single;
        server
          ..afterRead = (() => first.status = JobStatus.offersReceived)
          ..wrong = <Object, String>{'publish': 'lost'};
        await expectLater(
          _post(errand, _at(when, _moved).input),
          throwsA(_code(ErrorCodes.network)),
        );
        expect(server.calls.where((call) => call == 'cancel'), hasLength(1));
        expect(await _post(errand, _at(when, _shown).input), first.id);
        expect(server.open, <_Errand>[first], reason: when);
      }
    },
  );

  test('cancelled on another page in the moment it was to be replaced: asked '
      'for again as it was, it is written again', () async {
    for (final when in _when) {
      final (server, errand) = await _afterFirst(
        _at(when, _shown),
        <Object, String>{'publish': 'unheard'},
      );
      server
        ..afterRead = (() => server.errands.first.status = JobStatus.cancelled)
        ..wrong = <Object, String>{'publish': 'lost'};
      await expectLater(
        _post(errand, _at(when, _moved).input),
        throwsA(_code(ErrorCodes.network)),
      );
      server.afterRead = null;
      String? id;
      for (var taps = 0; id == null && taps < 2; taps++) {
        try {
          id = await _post(errand, _at(when, _shown).input);
        } on AppError catch (error) {
          expect(error.code, ErrorCodes.invalidState);
        }
      }
      _onlyThat(server, _at(when, _shown), id, reason: when);
    }
  });

  test(
    'pressed twice in one moment it is one tap, and it ends as one',
    () async {
      for (final button in <String>['write', 'post']) {
        for (final wrong in <Map<Object, String>>[
          <Object, String>{},
          <Object, String>{'create': 'lost'},
          <Object, String>{'create': 'unheard'},
          <Object, String>{'publish': 'unheard'},
        ]) {
          final server = _Server();
          final errand = PostedErrand(server);
          server.wrong = Map<Object, String>.of(wrong);
          Future<Object> ended() => _press(
            errand,
            _forBusiness,
            button,
          ).then<Object>((id) => id, onError: (Object error) => error);
          final [first, second] = await Future.wait(<Future<Object>>[
            ended(),
            ended(),
          ]);
          expect(second, same(first));
          expect(
            server.calls.where((call) => call == 'create'),
            hasLength(1),
            reason: '$button $wrong',
          );
          final id = first is String
              ? first
              : await _press(errand, _forBusiness, button);
          _onlyThat(server, _forBusiness, id, button: button);
        }
      }
    },
  );

  // The pages keep other presses away while a tap is on its way. Should one
  // come through, it may not post or cancel anything next to it.
  test('another errand asked for while a tap is on its way changes nothing '
      'about that one', () async {
    final server = _Server();
    final errand = PostedErrand(server);
    final ids = await Future.wait(<Future<String>>[
      _post(errand, _shown.input),
      _post(errand, _moved.input),
      _write(errand, _reworded.input),
    ]);
    expect(ids, <String>['errand-1', 'errand-1', 'errand-1']);
    _onlyThat(server, _shown, 'errand-1');
  });

  test('cancelled on another page or run out: the tap says so, and the next '
      'one writes it again', () async {
    for (final wrong in <String>['lost', 'unheard']) {
      for (final status in <JobStatus>[
        JobStatus.cancelled,
        JobStatus.expired,
      ]) {
        final (server, errand) = await _afterFirst(_shown, <Object, String>{
          'publish': wrong,
        });
        server.errands.single.status = status;
        await expectLater(
          _post(errand, _shown.input),
          throwsA(_code(ErrorCodes.invalidState)),
        );
        _onlyThat(server, _shown, await _post(errand, _shown.input));
      }
    }
  });

  test('cancelled on another page, "Save draft" saves it again and does not '
      'open the cancelled one', () async {
    for (final wrong in <String>['lost', 'unheard']) {
      final (server, errand) = await _afterFirst(_shown, <Object, String>{
        'publish': wrong,
      });
      server.errands.single.status = JobStatus.cancelled;
      final id = await _write(errand, _shown.input);
      _onlyThat(server, _shown, id, button: 'write');
    }
  });

  test('written with its answer lost, and cancelled on another page or run '
      'out: the next tap writes it again', () async {
    for (final next in <_Screen>[_shown, _moved, _reworded]) {
      for (final button in <String>['write', 'post']) {
        for (final status in <JobStatus>[
          JobStatus.cancelled,
          JobStatus.expired,
        ]) {
          final (server, errand) = await _afterFirst(_shown, <Object, String>{
            'create': 'unheard',
          }, button);
          server.errands.single.status = status;
          final id = await _press(errand, next, button);
          _onlyThat(server, next, id, button: button);
        }
      }
    }
  });

  test('posted, done and closed before the next tap: that one opens it and '
      'posts no other', () async {
    final (server, errand) = await _afterFirst(_shown, <Object, String>{
      'publish': 'unheard',
    });
    final first = server.errands.single..status = JobStatus.closed;
    expect(await _post(errand, _shown.input), first.id);
    expect(server.errands, hasLength(1));
  });

  // The card looks at the errand's time for as long as this says no.
  test('it is written once its id has come, and no longer when its cancel '
      'went out', () async {
    final shown = _at('later', _shown).input;
    final moved = _at('later', _moved).input;
    final server = _Server();
    final errand = PostedErrand(server);
    Future<(bool, bool)> after(
      CreateRequestInput input,
      Map<Object, String> wrong,
    ) async {
      server.wrong = Map<Object, String>.of(wrong);
      await expectLater(_post(errand, input), throwsA(anything));
      return (errand.has(shown), errand.has(moved));
    }

    expect(await after(shown, <Object, String>{'create': 'unheard'}), (
      false,
      false,
    ));
    expect(await after(shown, <Object, String>{'publish': 'lost'}), (
      true,
      false,
    ));
    expect(await after(moved, <Object, String>{'cancel': 'lost'}), (
      false,
      false,
    ));
    expect(await after(moved, <Object, String>{'publish': 'lost'}), (
      false,
      true,
    ));
  });

  test('a step that is tried again keeps its key, and a corrected errand has '
      'keys of its own', () async {
    final server = _Server();
    final errand = PostedErrand(server);
    Future<void> failing(_Screen screen, String kind) async {
      server.wrong = <Object, String>{kind: 'lost'};
      await expectLater(
        _post(errand, screen.input, _business),
        throwsA(_code(ErrorCodes.network)),
      );
    }

    for (final kind in <String>['create', 'details', 'publish']) {
      for (var i = 0; i < 2; i++) {
        await failing(_shown, kind);
      }
    }
    for (final kind in <String>['create', 'cancel', 'publish']) {
      for (var i = 0; i < 2; i++) {
        await failing(_reworded, kind);
      }
    }
    await _post(errand, _reworded.input, _business);

    expect(server.errands.map((errand) => errand.status), <JobStatus>[
      JobStatus.cancelled,
      JobStatus.published,
    ]);
    final keys = Map<String, List<String?>>.of(server.keys);
    expect(
      keys.remove('read'),
      hasLength(3),
      reason: 'the open errands are read only while one is to be cancelled',
    );
    expect(
      keys.map(
        (kind, sent) => MapEntry<String, int>(kind, sent.toSet().length),
      ),
      <String, int>{'create': 2, 'details': 2, 'publish': 2, 'cancel': 1},
    );
    expect(keys.values.expand((sent) => sent).toSet(), hasLength(7));
    expect(
      keys['details'],
      hasLength(4),
      reason: 'details the server has are not sent again',
    );
  });

  // Two things go wrong one after the other, at any call and in every way, and
  // then a tap goes through.
  test('whatever went wrong twice, the tap that goes through leaves that one '
      'errand', () async {
    const ways = <String, List<String>>{
      'create': <String>[
        'lost',
        'unheard',
        'swept',
        'signed out',
        'hidden',
        ErrorCodes.invalidArgument,
      ],
      'details': <String>['lost', 'unheard', 'swept', 'ERR_ORG_ROLE_REQUIRED'],
      'publish': <String>['lost', 'unheard', ErrorCodes.verificationRequired],
      'cancel': <String>['lost', 'unheard', 'signed out'],
      'read': <String>['lost'],
    };
    var ends = 0;
    Future<void> from(String when, List<_Tap> taps, int more) async {
      if (more > 0) {
        await from(when, <_Tap>[...taps, _tap(_garbled)], more - 1);
      }
      for (final screen in <_Screen>[_shown, _moved, _forBusiness]) {
        final through = await _play('the form', when, <_Tap>[
          ...taps,
          _tap(screen),
        ]);
        _onlyPlayed(through);
        ends++;
        if (more == 0) continue;
        for (final (nth, call) in through.server.calls.indexed) {
          for (final how in ways[call]!) {
            final next = <_Tap>[
              ...taps,
              _tap(screen, <Object, String>{nth: how}),
            ];
            final played = await _play('the form', when, next);
            if (played.error == null) {
              _onlyPlayed(played);
            } else {
              await from(when, next, more - 1);
            }
          }
        }
      }
    }

    for (final when in <String>['at once', 'soon']) {
      await from(when, <_Tap>[], 2);
    }
    expect(ends, greaterThan(4000));
  });

  // Were anything lost between what is sent and the row that comes back, a
  // corrected errand would be taken for the one before it, cancelled and
  // written a second time.
  test('a corrected errand is known again in the row the server answers '
      'with', () async {
    CreateRequestInput custom(GeoPoint pickup, GeoPoint destination) =>
        CreateRequestInput(
          categoryId: 'custom',
          isCustomCategory: true,
          customCategoryLabel: 'Queueing',
          description: 'Collect a parcel',
          pickup: PlaceRef(
            label: 'The market',
            point: pickup,
            landmarkNote: 'Blue gate',
          ),
          destination: PlaceRef(label: 'The station', point: destination),
          urgency: Urgency.urgent,
          scheduledAt: DateTime(2027, 1, 5, 9, 30),
          preferredPrice: const Money(150000, 'NGN'),
          itemFloat: const Money(200000, 'NGN'),
          mediaPaths: const <String>['me/front.jpg', 'me/back.jpg'],
        );
    final random = Random(7);
    GeoPoint somewhere() => GeoPoint(
      latitude: random.nextDouble() * 180 - 90,
      longitude: random.nextDouble() * 360 - 180,
    );
    for (var i = 0; i < 2000; i++) {
      final gateway = _Rows();
      final errand = PostedErrand(SupabaseRequestRepository(gateway));
      final destination = i == 0
          ? const GeoPoint(latitude: -1.9, longitude: 30.000000000000004)
          : somewhere();
      await expectLater(
        _post(errand, custom(somewhere(), destination)),
        throwsA(_code(ErrorCodes.network)),
      );
      await _post(errand, custom(somewhere(), destination));
      expect(gateway.sent, <String>[
        'create_request',
        'create_request',
        'publish_request',
      ]);
    }
  });

  // Which fields it compares for a key is the server's own affair, and may
  // change.
  test('a corrected errand is told from the one before it by every field, also '
      'when the server compares none', () async {
    CreateRequestInput errand({
      String categoryId = 'delivery',
      bool isCustomCategory = false,
      String? customCategoryLabel,
      String description = 'Collect a parcel',
      PlaceRef pickup = _market,
      PlaceRef? destination = _station,
      Urgency urgency = Urgency.standard,
      int hour = 9,
      int preferredPrice = 1,
      int itemFloat = 1,
      int declaredValue = 1,
      List<String> mediaPaths = const <String>['me/front.jpg'],
    }) => CreateRequestInput(
      categoryId: categoryId,
      isCustomCategory: isCustomCategory,
      customCategoryLabel: customCategoryLabel,
      description: description,
      pickup: pickup,
      destination: destination,
      urgency: urgency,
      scheduledAt: DateTime(2027, 1, 5, hour),
      preferredPrice: Money(preferredPrice, 'NGN'),
      itemFloat: Money(itemFloat, 'NGN'),
      declaredValue: Money(declaredValue, 'NGN'),
      mediaPaths: mediaPaths,
    );

    final corrections = <String, CreateRequestInput>{
      'categoryId': errand(categoryId: 'repairs'),
      'isCustomCategory': errand(isCustomCategory: true),
      'customCategoryLabel': errand(customCategoryLabel: 'Queueing'),
      'description': errand(description: 'Collect two parcels'),
      'pickup': errand(pickup: _noted.input.pickup),
      'destination': errand(destination: null),
      'urgency': errand(urgency: Urgency.urgent),
      'scheduledAt': errand(hour: 10),
      'preferredPrice': errand(preferredPrice: 2),
      'itemFloat': errand(itemFloat: 2),
      'declaredValue': errand(declaredValue: 2),
      'mediaPaths': errand(
        mediaPaths: const <String>['me/front.jpg', 'me/back.jpg'],
      ),
    };
    for (final MapEntry(key: field, value: input) in corrections.entries) {
      final server = _Server()
        ..comparesNothing = true
        ..wrong = <Object, String>{'create': 'unheard'};
      final posted = PostedErrand(server);
      await expectLater(_post(posted, errand()), throwsA(anything));
      final shown = (input: input, business: null);
      _onlyThat(server, shown, await _post(posted, input), reason: field);
    }

    // A new field of an errand belongs into this table, into `_shows` and into
    // the comparison of CreateRequestInput itself.
    final source = File(
      '../../packages/suskii_domain/lib/src/repositories/repositories.dart',
    ).readAsStringSync();
    final [body] = <String?>[
      for (final match in RegExp(
        r'class CreateRequestInput \{(.*?)\n\}',
        dotAll: true,
      ).allMatches(source.replaceAll('\r\n', '\n')))
        match[1],
    ];
    final fields = <String?>{
      for (final match in RegExp(
        r'^  final \S+ (\w+);',
        multiLine: true,
      ).allMatches(body!))
        match[1],
    };
    // One page is one way, so this never changes from tap to tap.
    expect(fields, <String>{...corrections.keys, 'viaAskSuskii'});
    final [compared] = <String?>[
      for (final match in RegExp(
        r'get _fields => \((.*?)\n  \);',
        dotAll: true,
      ).allMatches(body))
        match[1],
    ];
    for (final field in fields) {
      expect(compared, contains(RegExp('\\b$field\\b')));
    }
  });

  // No refusal comes before the key is looked at today. Were there one, the
  // errand it hides would hold the key, and the next one would be sent with
  // that key again and again.
  test('refused before its key was looked at: the corrected errand gets a key '
      'of its own', () async {
    final (server, errand) = await _afterFirst(_shown, <Object, String>{
      'create': 'unheard',
    });
    server.closed = true;
    await expectLater(
      _post(errand, _shown.input),
      throwsA(_code(ErrorCodes.featureUnavailable)),
    );
    server.closed = false;
    expect(await _post(errand, _reworded.input), 'errand-2');
  });

  // The widget tests post to the mock. Where it refuses in another way than
  // the real server, the class goes another way there, and those tests say
  // nothing about it.
  test('on the mock: corrected, posted and cancelled as on the real '
      'server', () async {
    final behavior = MockBehavior(latency: Duration.zero);
    final requests = MockRequestRepository(MockDatabase(), behavior);
    final errand = PostedErrand(requests);
    final before = <String>{
      for (final job in await requests.getMyActiveJobs()) job.id,
    };
    Future<void> answerLost(_Screen screen) async {
      behavior.answersLost = true;
      await expectLater(
        _post(errand, screen.input),
        throwsA(_code(ErrorCodes.network)),
      );
      behavior.answersLost = false;
    }

    await answerLost(_shown);
    await answerLost(_moved);
    final corrected = await _post(errand, _reworded.input);

    // Posted on its own page meanwhile, and then one that is cancelled there.
    final posted = await _write(errand, _shown.input);
    await requests.publishRequest(posted, idempotencyKey: 'its own page');
    expect(await _post(errand, _shown.input), posted);

    final cancelled = await _write(errand, _shown.input);
    await requests.cancelRequest(
      cancelled,
      'changedMind',
      idempotencyKey: 'its own page, 2',
    );
    await expectLater(
      _post(errand, _shown.input),
      throwsA(_code(ErrorCodes.invalidState)),
    );

    // Posted, the answer lost, and cancelled then.
    final unheard = await _write(errand, _shown.input);
    await answerLost(_shown);
    await requests.cancelRequest(
      unheard,
      'changedMind',
      idempotencyKey: 'its own page, 3',
    );
    await expectLater(
      _post(errand, _shown.input),
      throwsA(_code(ErrorCodes.invalidState)),
    );

    final again = await _post(errand, _shown.input);
    expect(
      <(String, JobStatus)>{
        for (final job in await requests.getMyActiveJobs())
          if (!before.contains(job.id)) (job.id, job.status),
      },
      <(String, JobStatus)>{
        for (final id in <String>[corrected, posted, again])
          (id, JobStatus.published),
      },
    );
  });

  // A page that wrote an errand by itself would leave it behind, and one that
  // held its errand in a card would lose it with the card.
  test('nothing in the app writes an errand in another way, and the two pages '
      'hold one each for as long as they are open', () {
    final files = <String, String>{
      for (final file in Directory('lib').listSync(recursive: true))
        if (file is File && file.path.endsWith('.dart'))
          file.path.replaceAll(r'\', '/'): file.readAsStringSync().replaceAll(
            '\r\n',
            '\n',
          ),
    };
    Map<String, int> having(Pattern pattern) => <String, int>{
      for (final MapEntry(key: path, value: source) in files.entries)
        if (pattern.allMatches(source).length case final int times
            when times > 0)
          path: times,
    };
    const folder = 'lib/features/customer';
    expect(
      having(RegExp(r"\bcreateRequest\b|create_request\b(?=')")),
      <String, int>{'$folder/posted_errand.dart': 1},
    );
    expect(having(RegExp(r'\bsetRequestBusinessDetails\b')), <String, int>{
      '$folder/posted_errand.dart': 1,
    });
    // Posting a saved one from its own page, and one Ask Suskii had written.
    expect(having(RegExp(r'\bpublishRequest\(')), <String, int>{
      '$folder/posted_errand.dart': 1,
      '$folder/request_detail_page.dart': 1,
      '$folder/concierge_page.dart': 1,
    });
    // An errand seen live on its own page stays, so the conversation has one
    // way there, which tells [PostedErrand.opened].
    final conversation = files['$folder/concierge_page.dart']!;
    expect('customerRequestDetailPath('.allMatches(conversation), hasLength(1));
    expect('_errand.opened('.allMatches(conversation), hasLength(1));
    // A field of the page's own State, which outlives the cards on it.
    final held = RegExp(
      r'State<(?:ConciergePage|CreateRequestPage)> \{\n(?:(?!\n\}\n)[^])*?'
      r'\n  late final PostedErrand _errand = PostedErrand\(',
    );
    for (final pattern in <Pattern>[held, RegExp(r'\bPostedErrand\(')]) {
      expect(
        having(pattern)..remove('$folder/posted_errand.dart'),
        <String, int>{
          '$folder/concierge_page.dart': 1,
          '$folder/create_request_page.dart': 1,
        },
      );
    }
  });
}

/// The tables behind [SupabaseRequestRepository], with the errand that was
/// sent last. The first call of all is lost.
class _Rows implements SupabaseGateway {
  final List<String> sent = <String>[];
  Map<String, Object?> _created = const <String, Object?>{};

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    sent.add(function);
    if (sent.length == 1) throw const AppError(ErrorCodes.network);
    if (function == 'create_request') _created = args;
    return 'request-1';
  }

  @override
  Future<Map<String, dynamic>?> selectSingle(
    String table,
    String columns, {
    required String column,
    required Object value,
  }) async => <String, dynamic>{
    'id': 'request-1',
    'customer_id': 'me',
    'service_categories': <String, dynamic>{'key': _created['p_category_key']},
    'is_custom_category': _created['p_is_custom_category'],
    'custom_category_label': _created['p_custom_category_label'],
    'description': _created['p_description'],
    'urgency': _created['p_urgency'],
    'status': sent.last == 'publish_request' ? 'published' : 'draft',
    'pickup_label': _created['p_pickup_label'],
    'pickup_point': _pointAsHex(
      _created['p_pickup_lng']! as double,
      _created['p_pickup_lat']! as double,
    ),
    'pickup_landmark_note': _created['p_pickup_landmark_note'],
    'destination_label': _created['p_destination_label'],
    'destination_point': _pointAsHex(
      _created['p_destination_lng']! as double,
      _created['p_destination_lat']! as double,
    ),
    'destination_landmark_note': null,
    // As PostgREST writes it.
    'scheduled_at': (_created['p_scheduled_at']! as String).replaceFirst(
      '.000Z',
      '+00:00',
    ),
    'preferred_price_minor': _created['p_preferred_price_minor'],
    'item_float_minor': _created['p_item_float_minor'],
    'declared_value_minor': null,
    'currency': 'NGN',
    'created_at': '2026-12-31T09:00:00+00:00',
  };

  @override
  Future<List<Map<String, dynamic>>> selectList(
    String table,
    String columns, {
    String? column,
    Object? value,
    String? inColumn,
    List<Object>? inValues,
    String? ltColumn,
    Object? ltValue,
    String? orderBy,
    bool ascending = true,
    int? limit,
  }) async => <Map<String, dynamic>>[
    <String, dynamic>{'storage_path': 'me/back.jpg'},
    <String, dynamic>{'storage_path': 'me/front.jpg'},
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A point as the database gives it out: its bytes in hex, with the system it
/// is in.
String _pointAsHex(double longitude, double latitude) {
  final bytes = ByteData(25)
    ..setUint8(0, 1)
    ..setUint32(1, 0x20000001, Endian.little)
    ..setUint32(5, 4326, Endian.little)
    ..setFloat64(9, longitude, Endian.little)
    ..setFloat64(17, latitude, Endian.little);
  return <String>[
    for (final byte in bytes.buffer.asUint8List())
      byte.toRadixString(16).padLeft(2, '0').toUpperCase(),
  ].join();
}
