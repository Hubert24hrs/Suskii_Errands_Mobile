import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// Records what the upload repository asks storage for.
class _UploadGateway implements SupabaseGateway {
  final List<(String, String)> uploads = <(String, String)>[];

  @override
  String? get currentAuthUserId => 'customer';

  @override
  Future<void> uploadBinary(
    String bucket,
    String path,
    List<int> bytes, {
    required String contentType,
    bool existingIsUploaded = false,
  }) async => uploads.add((bucket, path));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const jpeg = <int>[0xFF, 0xD8, 0xFF, 0xD9];

  // Audit 2026-12-19b, A.13: the chat's photo button sent a made-up path.
  group('a chat photo', () {
    test(
      "goes into the job's folder of chat-media, as its policy reads it",
      () async {
        final gateway = _UploadGateway();
        final path = await SupabaseMediaUploadRepository(gateway).upload(
          bucket: UploadBucket.chatMedia,
          requestId: 'job-1',
          bytes: jpeg,
          contentType: 'image/jpeg',
        );
        expect(gateway.uploads.single.$1, 'chat-media');
        expect(gateway.uploads.single.$2, path);
        expect(path, matches(RegExp(r'^job-1/[0-9a-f]{32}\.jpg$')));
      },
    );

    test('needs the job: the uploader\'s own folder is refused', () async {
      final gateway = _UploadGateway();
      await expectLater(
        SupabaseMediaUploadRepository(gateway).upload(
          bucket: UploadBucket.chatMedia,
          bytes: jpeg,
          contentType: 'image/jpeg',
        ),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            ErrorCodes.invalidArgument,
          ),
        ),
      );
      expect(gateway.uploads, isEmpty);
    });
  });

  group('the mock chat refuses what send_message refuses', () {
    late MockDatabase db;
    late MockBehavior behavior;
    late MockChatRepository chat;
    late String jobId;

    setUp(() {
      db = MockDatabase();
      behavior = MockBehavior(latency: Duration.zero);
      chat = MockChatRepository(db, behavior);
      jobId = db.chats.keys.first;
    });

    Future<ChatMessage> send({
      required ChatMessageType type,
      String? text,
      String? mediaPath,
    }) => chat.sendMessage(
      jobId: jobId,
      type: type,
      idempotencyKey: 'key-${db.idempotentResults.length}-$type-$mediaPath',
      text: text,
      mediaPath: mediaPath,
    );

    Matcher refusedWith(String code) =>
        throwsA(isA<AppError>().having((e) => e.code, 'code', code));

    test('a photo uploaded into the job\'s folder is sent', () async {
      final path = await MockMediaUploadRepository(db, behavior).upload(
        bucket: UploadBucket.chatMedia,
        requestId: jobId,
        bytes: jpeg,
        contentType: 'image/jpeg',
      );
      expect(path, startsWith('$jobId/'));
      final message = await send(type: ChatMessageType.image, mediaPath: path);
      expect(message.mediaPath, path);
    });

    test('the old placeholder path is refused', () async {
      await expectLater(
        send(type: ChatMessageType.image, mediaPath: 'mock://media/photo.jpg'),
        refusedWith(ErrorCodes.invalidArgument),
      );
    });

    test('so is a file in the right folder that was never uploaded', () async {
      await expectLater(
        send(type: ChatMessageType.image, mediaPath: '$jobId/nothing.jpg'),
        refusedWith(ErrorCodes.uploadNotFound),
      );
    });

    test('and a text message carrying a file', () async {
      await expectLater(
        send(
          type: ChatMessageType.text,
          text: 'Look',
          mediaPath: '$jobId/x.jpg',
        ),
        refusedWith(ErrorCodes.invalidArgument),
      );
    });
  });
}
