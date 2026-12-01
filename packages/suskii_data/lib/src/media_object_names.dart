import 'dart:math';

import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

/// A lowercase RFC 4122 version-4 UUID drawn from [random], one byte at a
/// time (bitwise operators are 32-bit on the web; bytes stay exact).
String randomUuidV4(Random random) {
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}'
      '-${hex.substring(12, 16)}-${hex.substring(16, 20)}'
      '-${hex.substring(20)}';
}

final RegExp _meetName = RegExp(r'^[0-9a-f-]{36}$');
final RegExp _anyName = RegExp(r'^[A-Za-z0-9-]{1,64}$');

/// The Meet buckets' storage policy (`private.meet_upload_allowed`) accepts
/// only `<uid>/<uuid>.<ext>`, and `meet-verify` only `.jpg`.
bool isMeetBucket(UploadBucket bucket) =>
    bucket == UploadBucket.meetInbox || bucket == UploadBucket.meetVerify;

/// The object name (without extension) for an upload: [objectName] when
/// given, checked against what the bucket's policy accepts; otherwise a fresh
/// name the policy accepts. Throws `ERR_INVALID_ARGUMENT` for a name or a
/// content type the policy would refuse, so the failure is local and clear
/// rather than a storage 403.
String uploadObjectName({
  required UploadBucket bucket,
  required String contentType,
  required String? objectName,
  required Random random,
}) {
  if (isMeetBucket(bucket)) {
    if (bucket == UploadBucket.meetVerify && contentType != 'image/jpeg') {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    if (objectName == null) return randomUuidV4(random);
    if (!_meetName.hasMatch(objectName)) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    return objectName;
  }
  if (objectName == null) {
    return List<String>.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }
  if (!_anyName.hasMatch(objectName)) {
    throw const AppError(ErrorCodes.invalidArgument);
  }
  return objectName;
}
