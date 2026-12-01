import 'dart:math';

import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/src/media_object_names.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

void main() {
  // private.meet_upload_allowed accepts '[0-9a-f-]{36}'; RFC 4122 v4 is the
  // stricter shape the client mints.
  final v4 = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  );

  test('randomUuidV4 is a lowercase version-4 UUID', () {
    final random = Random(7);
    for (var i = 0; i < 200; i++) {
      expect(randomUuidV4(random), matches(v4));
    }
  });

  test('the Meet buckets default to a UUID; the others keep 32 hex', () {
    final random = Random(1);
    for (final bucket in [UploadBucket.meetInbox, UploadBucket.meetVerify]) {
      expect(
        uploadObjectName(
          bucket: bucket,
          contentType: 'image/jpeg',
          objectName: null,
          random: random,
        ),
        matches(v4),
      );
    }
    expect(
      uploadObjectName(
        bucket: UploadBucket.avatars,
        contentType: 'image/jpeg',
        objectName: null,
        random: random,
      ),
      matches(RegExp(r'^[0-9a-f]{32}$')),
    );
  });

  test('a name or type the Meet policies refuse is ERR_INVALID_ARGUMENT', () {
    Matcher invalid() => throwsA(
      isA<AppError>().having((e) => e.code, 'code', ErrorCodes.invalidArgument),
    );
    final random = Random(2);
    expect(
      () => uploadObjectName(
        bucket: UploadBucket.meetInbox,
        contentType: 'image/jpeg',
        objectName: 'mock-1',
        random: random,
      ),
      invalid(),
    );
    expect(
      () => uploadObjectName(
        bucket: UploadBucket.meetVerify,
        contentType: 'image/webp',
        objectName: null,
        random: random,
      ),
      invalid(),
    );
    const id = '0b6f4c1e-8a4f-4d7e-9c1a-2f3b4c5d6e7f';
    expect(
      uploadObjectName(
        bucket: UploadBucket.meetVerify,
        contentType: 'image/jpeg',
        objectName: id,
        random: random,
      ),
      id,
    );
  });
}
