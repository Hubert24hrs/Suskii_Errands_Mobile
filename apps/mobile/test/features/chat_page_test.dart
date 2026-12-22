import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_location.dart';
import 'package:suskii_mobile/app/external_links.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/features/customer/chat_page.dart';

/// Shows [messages] and records what the page sends.
class _Chat implements ChatRepository {
  List<ChatMessage> messages = const <ChatMessage>[];
  final List<ChatMessage> sent = <ChatMessage>[];
  final List<String> keys = <String>[];
  Object? failNextWith;

  @override
  Stream<List<ChatMessage>> watchMessages(String jobId) =>
      Stream<List<ChatMessage>>.value(messages);

  @override
  Future<ChatMessage> sendMessage({
    required String jobId,
    required ChatMessageType type,
    required String idempotencyKey,
    String? text,
    String? mediaPath,
    GeoPoint? location,
  }) async {
    keys.add(idempotencyKey);
    final failure = failNextWith;
    if (failure != null) {
      failNextWith = null;
      throw failure;
    }
    final message = ChatMessage(
      id: 'msg-${sent.length}',
      jobId: jobId,
      senderId: 'user-1',
      type: type,
      text: text,
      mediaPath: mediaPath,
      location: location,
      createdAt: DateTime.utc(2026, 12, 20),
    );
    sent.add(message);
    return message;
  }

  @override
  Future<void> markMessagesRead(String jobId) async {}
}

/// Records uploads and answers with the path the real repository would.
class _Uploads implements MediaUploadRepository {
  final List<(UploadBucket, String?, String)> uploads =
      <(UploadBucket, String?, String)>[];

  @override
  Future<String> upload({
    required UploadBucket bucket,
    required List<int> bytes,
    required String contentType,
    String? requestId,
    String? objectName,
  }) async {
    uploads.add((bucket, requestId, contentType));
    return '$requestId/0a1b2c3d.jpg';
  }
}

/// One reading, whatever is asked.
class _Location implements DeviceLocation {
  const _Location(this.reading);

  final LocationReading reading;

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async =>
      reading;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Hands back a one-pixel JPEG instead of opening the camera or the library.
class _Picker extends ImagePickerPlatform {
  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async => XFile.fromData(_jpeg, name: 'photo.jpg', mimeType: 'image/jpeg');
}

final Uint8List _jpeg = Uint8List.fromList(const <int>[
  0xFF, 0xD8, // SOI
  0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x01, 0x00, 0x01, 0x01, 0x01, 0x11,
  0x00, // SOF0, 1x1
  0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00, // SOS
  0x00, // the scan
  0xFF, 0xD9, // EOI
]);

const GeoPoint _kigali = GeoPoint(latitude: -1.9441, longitude: 30.0619);

void main() {
  late AppLocalizations l10n;

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  // Audit 2026-12-19b, A.13: the photo button sent a made-up path and the
  // location button a fixed point in Lekki, whoever pressed them and wherever.
  Future<(_Chat, _Uploads)> pump(
    WidgetTester tester, {
    LocationReading reading = const LocationReading.fix(_kigali),
    List<ChatMessage> messages = const <ChatMessage>[],
    List<Override> overrides = const <Override>[],
  }) async {
    final chat = _Chat()..messages = messages;
    final uploads = _Uploads();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatRepositoryProvider.overrideWithValue(chat),
          mediaUploadRepositoryProvider.overrideWithValue(uploads),
          deviceLocationProvider.overrideWithValue(_Location(reading)),
          sessionUserIdProvider.overrideWithValue('user-1'),
          supabaseGatewayProvider.overrideWithValue(null),
          ...overrides,
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ChatPage(jobId: 'job-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (chat, uploads);
  }

  Future<void> sendPhoto(WidgetTester tester) async {
    final previous = ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = _Picker();
    addTearDown(() => ImagePickerPlatform.instance = previous);
    await tester.tap(find.byTooltip(l10n.chatSendPhoto));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.captureFromLibrary));
    await tester.pumpAndSettle();
  }

  testWidgets('Share location sends where the phone is', (tester) async {
    final (chat, _) = await pump(tester);
    await tester.tap(find.byTooltip(l10n.chatSendLocation));
    await tester.pumpAndSettle();
    expect(chat.sent.single.type, ChatMessageType.location);
    expect(chat.sent.single.location, _kigali);
  });

  for (final (String reason, String Function() says)
      in <(String, String Function())>[
        ('location_denied', () => l10n.chatLocationDenied),
        ('location_off', () => l10n.errLocationUnavailable),
        ('location_unavailable', () => l10n.errLocationUnavailable),
      ]) {
    testWidgets('with no fix ($reason) nothing is sent, and it says why', (
      tester,
    ) async {
      final (chat, _) = await pump(
        tester,
        reading: LocationReading.missing(reason),
      );
      await tester.tap(find.byTooltip(l10n.chatSendLocation));
      await tester.pumpAndSettle();
      expect(chat.keys, isEmpty);
      expect(find.text(says()), findsOneWidget);
    });
  }

  testWidgets("Send photo uploads into the job's chat folder, then sends it", (
    tester,
  ) async {
    final (chat, uploads) = await pump(tester);
    await sendPhoto(tester);
    expect(uploads.uploads.single, (
      UploadBucket.chatMedia,
      'job-1',
      'image/jpeg',
    ));
    expect(chat.sent.single.type, ChatMessageType.image);
    expect(chat.sent.single.mediaPath, 'job-1/0a1b2c3d.jpg');
  });

  testWidgets("a failed photo leaves the typed message's key alone", (
    tester,
  ) async {
    final (chat, _) = await pump(tester);
    chat.failNextWith = const AppError(ErrorCodes.network);
    await sendPhoto(tester);
    expect(chat.sent, isEmpty);
    // The error's toast sits over the input row until it goes.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'At the gate');
    await tester.tap(find.byTooltip(l10n.chatSend));
    await tester.pumpAndSettle();
    expect(chat.sent.single.text, 'At the gate');
    expect(chat.keys, hasLength(2));
    expect(chat.keys.toSet(), hasLength(2));
  });

  testWidgets('a photo in the chat is a picture that opens full screen', (
    tester,
  ) async {
    const path = 'job-1/0a1b2c3d.jpg';
    await pump(
      tester,
      messages: <ChatMessage>[
        ChatMessage(
          id: 'msg-1',
          jobId: 'job-1',
          senderId: 'provider-1',
          type: ChatMessageType.image,
          mediaPath: path,
          createdAt: DateTime.utc(2026, 12, 20),
        ),
      ],
      overrides: <Override>[
        chatPhotoProvider(path).overrideWith((ref) async => _jpeg),
      ],
    );
    // Never the file's name, which is all the chat used to show.
    expect(find.text('0a1b2c3d.jpg'), findsNothing);
    expect(find.bySemanticsLabel(l10n.chatPhotoOpen), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('chat.photo')));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
  });

  // Finding 30: the server writes a missed call down without words, and the
  // chat showed an empty line.
  testWidgets('a missed call is named', (tester) async {
    await pump(
      tester,
      messages: <ChatMessage>[
        ChatMessage(
          id: 'msg-1',
          jobId: 'job-1',
          senderId: 'provider-1',
          type: ChatMessageType.system,
          createdAt: DateTime.utc(2026, 12, 20),
        ),
        ChatMessage(
          id: 'msg-2',
          jobId: 'job-1',
          senderId: 'provider-1',
          type: ChatMessageType.system,
          text: 'The errand has started.',
          createdAt: DateTime.utc(2026, 12, 20, 0, 1),
        ),
      ],
    );
    expect(find.text(l10n.chatMissedCall), findsOneWidget);
    expect(find.text('The errand has started.'), findsOneWidget);
  });

  // Finding 26: it was two bare numbers, which nobody can walk to.
  testWidgets('a shared location opens the way there, on either side', (
    tester,
  ) async {
    final urls = <String>[];
    await pump(
      tester,
      overrides: <Override>[
        externalUrlProvider.overrideWithValue((url) async {
          urls.add(url);
          return true;
        }),
      ],
      messages: <ChatMessage>[
        ChatMessage(
          id: 'msg-1',
          jobId: 'job-1',
          senderId: 'provider-1',
          type: ChatMessageType.location,
          location: const GeoPoint(latitude: 6.5244, longitude: 3.3792),
          createdAt: DateTime.utc(2026, 12, 20),
        ),
        // Their own.
        ChatMessage(
          id: 'msg-2',
          jobId: 'job-1',
          senderId: 'user-1',
          type: ChatMessageType.location,
          location: _kigali,
          createdAt: DateTime.utc(2026, 12, 20, 0, 1),
        ),
        // A point the mappers could not read (audit 2026-12-19b, A.17).
        ChatMessage(
          id: 'msg-3',
          jobId: 'job-1',
          senderId: 'provider-1',
          type: ChatMessageType.location,
          createdAt: DateTime.utc(2026, 12, 20, 0, 2),
        ),
      ],
    );
    expect(find.text(l10n.chatLocationShared), findsNWidgets(3));
    expect(find.textContaining('null'), findsNothing);
    final links = find.text(l10n.openInGoogleMaps);
    expect(links, findsNWidgets(2));
    await tester.tap(links.first);
    await tester.tap(links.last);
    await tester.pumpAndSettle();
    expect(urls.toSet(), <String>{
      'https://www.google.com/maps/dir/?api=1&destination=6.524400,3.379200',
      'https://www.google.com/maps/dir/?api=1&destination=-1.944100,30.061900',
    });
  });
}
