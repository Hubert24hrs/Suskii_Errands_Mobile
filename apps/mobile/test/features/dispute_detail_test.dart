import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/error_l10n.dart';
import 'package:suskii_mobile/app/labels.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/features/shared/dispute_detail_page.dart';
import 'package:suskii_mobile/features/shared/dispute_widgets.dart';

/// Answers with one prepared dispute and records what the page sends.
class _OneDispute implements DisputeRepository {
  _OneDispute(this.dispute);

  Dispute dispute;
  final List<String> noteKeys = <String>[];
  final List<String> withdrawKeys = <String>[];
  final List<String> photoUuids = <String>[];
  Object? failNotesWith;
  Object? failPhotosWith;
  Completer<void>? holdNotes;
  int listReads = 0;

  /// The job's dispute stream, when a test drives it.
  StreamController<Dispute?>? changes;

  /// What the server says once a photo has been tried, when that changed.
  Dispute Function(Dispute)? afterPhoto;

  @override
  Future<Dispute> getDispute(String disputeId) async => dispute;

  @override
  Future<List<Dispute>> getMyDisputes() async {
    listReads++;
    return <Dispute>[dispute];
  }

  @override
  Stream<Dispute?> watchDispute(String jobId) =>
      changes?.stream ?? Stream<Dispute?>.value(dispute);

  @override
  Future<Dispute> openDispute({
    required String jobId,
    required String reasonKey,
    required String idempotencyKey,
    String? details,
    List<String> evidencePaths = const <String>[],
  }) async => dispute;

  @override
  Future<void> submitEvidencePhoto({
    required String disputeId,
    required String clientUuid,
    required List<int> bytes,
    required String contentType,
  }) async {
    photoUuids.add(clientUuid);
    final after = afterPhoto;
    if (after != null) dispute = after(dispute);
    final failure = failPhotosWith;
    if (failure != null) throw failure;
  }

  @override
  Future<void> submitEvidenceNote({
    required String disputeId,
    required String note,
    required String idempotencyKey,
  }) async {
    noteKeys.add(idempotencyKey);
    await holdNotes?.future;
    final failure = failNotesWith;
    if (failure != null) {
      failNotesWith = null;
      throw failure;
    }
  }

  @override
  Future<void> withdrawDispute({
    required String disputeId,
    required String idempotencyKey,
  }) async {
    withdrawKeys.add(idempotencyKey);
    dispute = dispute.copyWith(
      status: DisputeStatus.withdrawn,
      canWithdraw: false,
      canSubmitEvidence: false,
    );
  }
}

/// Hands back a one-pixel JPEG instead of opening the camera or the library.
class _Picker extends ImagePickerPlatform {
  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async => XFile.fromData(
    Uint8List.fromList(const <int>[
      0xFF, 0xD8, // SOI
      0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x01, 0x00, 0x01, 0x01, 0x01, 0x11,
      0x00, // SOF0, 1x1
      0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00, // SOS
      0x00, // the scan
      0xFF, 0xD9, // EOI
    ]),
    name: 'photo.jpg',
    mimeType: 'image/jpeg',
  );
}

final DateTime _opened = DateTime.utc(2026, 12, 19, 9);

Dispute _dispute({
  DisputeRole role = DisputeRole.customer,
  DisputeStatus status = DisputeStatus.inReview,
  DisputeOutcome? outcome,
  bool canSubmitEvidence = true,
  bool canWithdraw = false,
  int photoSlotsLeft = 10,
  int otherSide = 2,
}) => Dispute(
  id: 'disp-9',
  jobId: 'req-9',
  reasonKey: 'disputeReasonNotDelivered',
  status: status,
  createdAt: _opened,
  slaDeadline: _opened.add(const Duration(hours: 24)),
  myRole: role,
  openedByMe: role == DisputeRole.customer,
  outcome: outcome,
  otherSideEvidenceCount: otherSide,
  evidenceDueAt: canSubmitEvidence
      ? _opened.add(const Duration(hours: 48))
      : null,
  canSubmitEvidence: canSubmitEvidence,
  canWithdraw: canWithdraw,
  photoSlotsLeft: photoSlotsLeft,
);

/// The 12-19 device run: ₦2,500 off the job, the ₦250 charge with it.
const DisputeOutcome _partial = DisputeOutcome(
  resolutionKey: 'partial_refund',
  partyReason: 'Half the documents arrived.',
  fault: DisputeFault.provider,
  refundOnJob: Money(250000, 'NGN'),
  serviceChargeReturned: Money(25000, 'NGN'),
  customerReturned: Money(275000, 'NGN'),
  providerReceived: Money(218750, 'NGN'),
);

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Future<_OneDispute> pump(
    WidgetTester tester,
    Dispute dispute, {
    StreamController<Dispute?>? changes,
  }) async {
    final repo = _OneDispute(dispute)..changes = changes;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          disputeRepositoryProvider.overrideWithValue(repo),
          sessionUserIdProvider.overrideWithValue('user-1'),
          supabaseGatewayProvider.overrideWithValue(null),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: DisputeDetailPage(disputeId: 'disp-9'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return repo;
  }

  /// The page is a lazy list: scroll until the widget is built and shown.
  Future<void> reveal(WidgetTester tester, Key key) async {
    await tester.scrollUntilVisible(
      find.byKey(key),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }

  String naira(int minor) => Money(minor, 'NGN').format();

  group('outcome card', () {
    testWidgets('the customer reads the total returned and the charge in it', (
      tester,
    ) async {
      final resolved = _dispute(
        status: DisputeStatus.resolved,
        outcome: _partial.copyWith(providerReceived: null),
        canSubmitEvidence: false,
      );
      await pump(tester, resolved);
      expect(find.byKey(const Key('dispute-outcome')), findsOneWidget);
      expect(find.text(l10n.disputeOutcomePartialRefund), findsOneWidget);
      expect(find.text('Half the documents arrived.'), findsOneWidget);
      expect(find.text(l10n.disputeFaultProvider), findsOneWidget);
      expect(find.text(naira(275000)), findsOneWidget);
      expect(
        find.text(l10n.disputeServiceChargeIncluded(naira(25000))),
        findsOneWidget,
      );
      // Never the job-price refund in its place.
      expect(find.text(naira(250000)), findsNothing);
      expect(find.text(l10n.disputeYouReceived), findsNothing);
    });

    testWidgets('the provider reads what they received, not the customer', (
      tester,
    ) async {
      final resolved = _dispute(
        role: DisputeRole.provider,
        status: DisputeStatus.resolved,
        outcome: _partial.copyWith(
          serviceChargeReturned: null,
          customerReturned: null,
        ),
        canSubmitEvidence: false,
      );
      await pump(tester, resolved);
      expect(find.text(l10n.disputeYouReceived), findsOneWidget);
      expect(find.text(naira(218750)), findsOneWidget);
      expect(find.text(l10n.disputeReturnedToYou), findsNothing);
      expect(
        find.textContaining(l10n.disputeRefundedToCustomer),
        findsOneWidget,
      );
    });

    testWidgets('a provider who bears the fee on a full refund reads nought', (
      tester,
    ) async {
      final resolved = _dispute(
        role: DisputeRole.provider,
        status: DisputeStatus.resolved,
        outcome: const DisputeOutcome(
          resolutionKey: 'full_refund',
          fault: DisputeFault.provider,
          refundOnJob: Money(500000, 'NGN'),
          providerReceived: Money(-7500, 'NGN'),
        ),
        canSubmitEvidence: false,
      );
      await pump(tester, resolved);
      expect(find.text(l10n.disputeYouReceived), findsOneWidget);
      expect(find.text(naira(0)), findsOneWidget);
      expect(
        find.text(l10n.disputePaymentFeeFromEarnings(naira(7500))),
        findsOneWidget,
      );
      // Never a minus sign on what somebody "received".
      expect(find.text(naira(-7500)), findsNothing);
      expect(
        disputeMoneyLine(l10n, resolved, 'en'),
        '${l10n.disputeYouReceived}: ${naira(0)}',
      );
    });

    testWidgets('no reason from the officer reads as the stock sentence', (
      tester,
    ) async {
      final resolved = _dispute(
        status: DisputeStatus.resolved,
        outcome: const DisputeOutcome(
          resolutionKey: 'released_to_provider',
          customerReturned: Money(0, 'NGN'),
        ),
        canSubmitEvidence: false,
      );
      await pump(tester, resolved);
      expect(find.text(l10n.disputeStockReleased), findsOneWidget);
      expect(find.text(l10n.disputeNothingReturned), findsOneWidget);
    });

    testWidgets('an amount the server could not state is left out', (
      tester,
    ) async {
      final resolved = _dispute(
        status: DisputeStatus.resolved,
        outcome: const DisputeOutcome(resolutionKey: 'charged_back'),
        canSubmitEvidence: false,
      );
      await pump(tester, resolved);
      expect(find.text(l10n.disputeStockChargedBack), findsOneWidget);
      expect(find.byKey(const Key('dispute-outcome-amount')), findsNothing);
      expect(find.text(l10n.disputeNothingReturned), findsNothing);
    });
  });

  group('evidence', () {
    testWidgets('while the window is open, photos and a note can be added', (
      tester,
    ) async {
      await pump(tester, _dispute(photoSlotsLeft: 3));
      expect(find.byKey(const Key('dispute-add-photos')), findsOneWidget);
      expect(find.text(l10n.disputePhotosLeft(3)), findsOneWidget);
      expect(find.text(l10n.disputeOtherSideCount(2)), findsOneWidget);
      expect(find.byKey(const Key('dispute-window-closed')), findsNothing);
    });

    testWidgets('once the window has closed, nothing can be added', (
      tester,
    ) async {
      await pump(tester, _dispute(canSubmitEvidence: false));
      expect(find.byKey(const Key('dispute-window-closed')), findsOneWidget);
      expect(find.text(l10n.disputeWindowClosed), findsOneWidget);
      expect(find.byKey(const Key('dispute-add-photos')), findsNothing);
      expect(find.byKey(const Key('dispute-note')), findsNothing);
    });

    testWidgets('erased evidence says when it went', (tester) async {
      await pump(
        tester,
        _dispute(
          status: DisputeStatus.resolved,
          canSubmitEvidence: false,
        ).copyWith(evidencePurgedAt: DateTime.utc(2027, 6, 17, 12)),
      );
      expect(find.byKey(const Key('dispute-evidence-purged')), findsOneWidget);
      expect(find.text(l10n.disputeNoEvidenceYet), findsNothing);
    });

    testWidgets('a full side cannot add photos but can still write', (
      tester,
    ) async {
      await pump(tester, _dispute(photoSlotsLeft: 0));
      expect(find.byKey(const Key('dispute-add-photos')), findsNothing);
      expect(find.text(l10n.disputeNoPhotosLeft), findsOneWidget);
      expect(find.byKey(const Key('dispute-note')), findsOneWidget);
    });

    Future<void> addPhoto(WidgetTester tester) async {
      final previous = ImagePickerPlatform.instance;
      ImagePickerPlatform.instance = _Picker();
      addTearDown(() => ImagePickerPlatform.instance = previous);
      await reveal(tester, const Key('dispute-add-photos'));
      await tester.tap(find.byKey(const Key('dispute-add-photos')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.captureFromLibrary));
      await tester.pumpAndSettle();
    }

    testWidgets(
      'a failed photo waits for a retry, and nothing else is picked',
      (tester) async {
        final repo = await pump(tester, _dispute(photoSlotsLeft: 3));
        // Storage refused and the server could not say why.
        repo.failPhotosWith = const AppError(ErrorCodes.unknown);
        await addPhoto(tester);
        expect(repo.photoUuids, hasLength(1));
        expect(find.text(l10n.disputePhotoUploadFailed), findsOneWidget);
        expect(find.byTooltip(l10n.actionRetry), findsOneWidget);
        // Add photos does nothing until that one is retried or discarded.
        await tester.tap(find.byKey(const Key('dispute-add-photos')));
        await tester.pumpAndSettle();
        expect(find.text(l10n.captureFromLibrary), findsNothing);
        // The retry is the same photo under the same name.
        repo.failPhotosWith = null;
        await tester.tap(find.byTooltip(l10n.actionRetry));
        await tester.pumpAndSettle();
        expect(repo.photoUuids, hasLength(2));
        expect(repo.photoUuids.toSet(), hasLength(1));
        expect(find.byTooltip(l10n.actionRetry), findsNothing);
      },
    );

    for (final (
          String why,
          Dispute Function(Dispute) after,
          String Function() says,
        )
        in <(String, Dispute Function(Dispute), String Function())>[
          (
            'the window closed',
            (Dispute d) =>
                d.copyWith(canSubmitEvidence: false, evidenceDueAt: null),
            () => l10n.errEvidenceWindowClosed,
          ),
          (
            'the side is full',
            (Dispute d) => d.copyWith(photoSlotsLeft: 0),
            () => l10n.errEvidenceLimitReached,
          ),
        ]) {
      testWidgets('a waiting photo is dropped once the page learns $why', (
        tester,
      ) async {
        final repo = await pump(tester, _dispute(photoSlotsLeft: 3));
        repo
          ..failPhotosWith = const AppError(ErrorCodes.network)
          ..afterPhoto = after;
        await addPhoto(tester);
        expect(repo.photoUuids, hasLength(1));
        expect(find.byTooltip(l10n.actionRetry), findsNothing);
        expect(find.text(says()), findsOneWidget);
      });
    }

    testWidgets('a failed note is retried under the same key', (tester) async {
      final repo = await pump(tester, _dispute());
      repo.failNotesWith = const AppError(ErrorCodes.network);
      await reveal(tester, const Key('dispute-note-send'));
      await tester.enterText(find.byKey(const Key('dispute-note')), 'Gate B');
      await tester.tap(find.byKey(const Key('dispute-note-send')));
      await tester.pumpAndSettle();
      // Let the error toast go, then try again.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await reveal(tester, const Key('dispute-note-send'));
      await tester.tap(find.byKey(const Key('dispute-note-send')));
      await tester.pumpAndSettle();
      expect(repo.noteKeys, hasLength(2));
      expect(repo.noteKeys.toSet(), hasLength(1));
    });

    testWidgets('a note edited after a failure is sent as a new note', (
      tester,
    ) async {
      final repo = await pump(tester, _dispute());
      repo.failNotesWith = const AppError(ErrorCodes.network);
      await reveal(tester, const Key('dispute-note-send'));
      await tester.enterText(find.byKey(const Key('dispute-note')), 'Gate B');
      await tester.tap(find.byKey(const Key('dispute-note-send')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await reveal(tester, const Key('dispute-note-send'));
      await tester.enterText(find.byKey(const Key('dispute-note')), 'Gate C');
      await tester.tap(find.byKey(const Key('dispute-note-send')));
      await tester.pumpAndSettle();
      expect(repo.noteKeys, hasLength(2));
      expect(repo.noteKeys.toSet(), hasLength(2));
    });

    testWidgets('deadlines are in local time and carry the hour', (
      tester,
    ) async {
      await pump(tester, _dispute());
      final context = tester.element(find.byType(DisputeDetailPage));
      final due = _opened.add(const Duration(hours: 48));
      final hour = MaterialLocalizations.of(context)
          .formatTimeOfDay(TimeOfDay.fromDateTime(due.toLocal()));
      expect(localDateTime(context, due), endsWith(hour));
      expect(
        find.text(
          l10n.disputeSlaLabel(
            localDateTime(context, _opened.add(const Duration(hours: 24))),
          ),
        ),
        findsOneWidget,
      );
      await reveal(tester, const Key('dispute-add-photos'));
      expect(
        find.text(l10n.disputeEvidenceDue(localDateTime(context, due))),
        findsOneWidget,
      );
    });
  });

  testWidgets("an officer's question shows on a page that is already open", (
    tester,
  ) async {
    final changes = StreamController<Dispute?>();
    addTearDown(changes.close);
    final repo = await pump(tester, _dispute(), changes: changes);
    changes.add(repo.dispute);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('dispute-info-requests')), findsNothing);
    // request_dispute_info moves updated_at, so the stream reports a change.
    repo.dispute = repo.dispute.copyWith(
      infoRequests: <DisputeInfoRequest>[
        DisputeInfoRequest(
          id: 'dir-9',
          message: 'Send a photo of the gate.',
          dueAt: _opened.add(const Duration(hours: 30)),
          createdAt: _opened.add(const Duration(hours: 6)),
        ),
      ],
    );
    changes.add(repo.dispute);
    await tester.pumpAndSettle();
    expect(find.text('Send a photo of the gate.'), findsOneWidget);
  });

  testWidgets('an answer that lands after the page closed still refreshes', (
    tester,
  ) async {
    final repo = _OneDispute(_dispute())..holdNotes = Completer<void>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          disputeRepositoryProvider.overrideWithValue(repo),
          sessionUserIdProvider.overrideWithValue('user-1'),
          supabaseGatewayProvider.overrideWithValue(null),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          // The list the page was opened from, still on screen underneath.
          home: Consumer(
            builder: (context, ref, _) {
              ref.watch(myDisputesProvider);
              return Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          const DisputeDetailPage(disputeId: 'disp-9'),
                    ),
                  ),
                  child: const Text('open'),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(repo.listReads, 1);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await reveal(tester, const Key('dispute-note-send'));
    await tester.enterText(find.byKey(const Key('dispute-note')), 'Gate B');
    await tester.tap(find.byKey(const Key('dispute-note-send')));
    await tester.pump();
    // Back to the list before the server answers.
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(find.byType(DisputeDetailPage), findsNothing);
    repo.holdNotes!.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(repo.listReads, 2);
  });

  testWidgets('the opener withdraws after confirming', (tester) async {
    final repo = await pump(
      tester,
      _dispute(status: DisputeStatus.open, canWithdraw: true),
    );
    await reveal(tester, const Key('dispute-withdraw'));
    await tester.tap(find.byKey(const Key('dispute-withdraw')));
    await tester.pumpAndSettle();
    expect(find.text(l10n.disputeWithdrawConfirmTitle), findsOneWidget);
    await tester.tap(find.text(l10n.disputeWithdrawConfirm));
    await tester.pumpAndSettle();
    expect(repo.withdrawKeys, hasLength(1));
    expect(find.byKey(const Key('dispute-withdraw')), findsNothing);
  });

  test('the list shows what came back, never the job-price refund', () {
    final customer = _dispute(
      status: DisputeStatus.resolved,
      outcome: _partial.copyWith(providerReceived: null),
    );
    expect(
      disputeMoneyLine(l10n, customer, 'en'),
      '${l10n.disputeReturnedToYou}: ${naira(275000)}',
    );
    final provider = _dispute(
      role: DisputeRole.provider,
      status: DisputeStatus.resolved,
      outcome: _partial.copyWith(customerReturned: null),
    );
    expect(
      disputeMoneyLine(l10n, provider, 'en'),
      '${l10n.disputeYouReceived}: ${naira(218750)}',
    );
    expect(disputeMoneyLine(l10n, _dispute(), 'en'), isNull);
  });

  test('the evidence errors read as plain messages', () {
    expect(
      localizedError(l10n, const AppError(ErrorCodes.evidenceWindowClosed)),
      l10n.errEvidenceWindowClosed,
    );
    expect(
      localizedError(l10n, const AppError(ErrorCodes.evidenceLimitReached)),
      l10n.errEvidenceLimitReached,
    );
    expect(
      localizedError(l10n, const AppError(ErrorCodes.evidenceNotUploaded)),
      l10n.errEvidenceNotUploaded,
    );
    expect(
      localizedError(l10n, const AppError(ErrorCodes.disputeNotFound)),
      l10n.errDisputeNotFound,
    );
  });
}
