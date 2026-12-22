import 'package:freezed_annotation/freezed_annotation.dart';

import '../enums.dart';
import '../geo_point.dart';

part 'safety.freezed.dart';
part 'safety.g.dart';

/// An SOS alert raised during an active job. Triggering is an action request:
/// the server records the incident and puts it on Suskii's safety console.
/// Nothing is sent to a partner (none is contracted) or to trusted contacts.
/// Only the person who raised it and Suskii staff can read it; the other
/// person on the errand learns nothing about it.
@freezed
abstract class SosAlert with _$SosAlert {
  const factory SosAlert({
    required String id,
    required String jobId,
    required String triggeredBy,
    required SosStatus status,
    required DateTime createdAt,

    /// The one point sent with the alert, if any. It is never updated.
    GeoPoint? location,

    /// The count the incident records. Nothing sends to trusted contacts, so
    /// it is 0, and a count on an older incident was never a message sent.
    @Default(0) int trustedContactsNotified,
  }) = _SosAlert;

  factory SosAlert.fromJson(Map<String, dynamic> json) =>
      _$SosAlertFromJson(json);
}

/// Why the other person on an errand is reported, in the order the sheet
/// lists them: danger first. The codes are the ones staff have words for, and
/// their queue puts [underage] and [childSafety] before everything else.
enum UserReportReason {
  threatOrViolence('threat_or_violence'),
  unsafeBehaviour('offline_safety'),
  harassment('harassment'),
  sexualContent('sexual_content'),
  scamOrMoneyRequest('scam_or_money_request'),
  fakeOrImpersonation('fake_or_impersonation'),
  hate('hate'),
  underage('underage'),
  childSafety('child_safety'),
  other('other');

  const UserReportReason(this.wire);
  final String wire;
}

/// Shareable, expiring live-tracking link for trusted contacts
/// (spec: safety.live_trip_share).
class TripShare {
  const TripShare({
    required this.id,
    required this.url,
    required this.expiresAt,
  });

  final String id;
  final String url;

  /// Server timestamp — render countdowns against the server-clock offset.
  final DateTime expiresAt;
}
