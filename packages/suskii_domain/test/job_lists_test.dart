import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// Which list a job is in (owner, 2026-12-08): anything under way is active;
/// a finished job stays active for a week after it was confirmed, then moves
/// to history; cancelled, expired and refunded jobs go straight to history.
void main() {
  final now = DateTime.utc(2026, 12, 8, 12);

  JobRequest job(JobStatus status, {Duration? finishedAgo}) => JobRequest(
    id: 'r1',
    customerId: 'u1',
    categoryId: 'errands',
    isCustomCategory: false,
    description: 'd',
    mediaPaths: const <String>[],
    pickup: const PlaceRef(label: 'x'),
    urgency: Urgency.standard,
    status: status,
    createdAt: now.subtract(const Duration(days: 10)),
    finishedAt: finishedAgo == null ? null : now.subtract(finishedAgo),
  );

  test('work under way is active however old it is', () {
    for (final status in <JobStatus>[
      JobStatus.published,
      JobStatus.negotiating,
      JobStatus.paidHeld,
      JobStatus.inProgress,
      JobStatus.completedByProvider,
      JobStatus.disputed,
    ]) {
      expect(job(status).showsAmongActive(now), isTrue, reason: '$status');
    }
  });

  test('a finished job stays active for a week, then moves to history', () {
    for (final status in <JobStatus>[
      JobStatus.confirmed,
      JobStatus.settlementPending,
      JobStatus.settled,
      JobStatus.closed,
    ]) {
      expect(
        job(
          status,
          finishedAgo: const Duration(days: 6, hours: 23),
        ).showsAmongActive(now),
        isTrue,
        reason: '$status, finished six days ago',
      );
      expect(
        job(status, finishedAgo: const Duration(days: 7)).showsAmongActive(now),
        isFalse,
        reason: '$status, finished a week ago',
      );
    }
  });

  test('a finished job with no finish time is history, never stuck active', () {
    expect(job(JobStatus.settled).showsAmongActive(now), isFalse);
  });

  test('what ended without finishing goes straight to history', () {
    for (final status in <JobStatus>[
      JobStatus.cancelled,
      JobStatus.expired,
      JobStatus.refunded,
    ]) {
      expect(
        job(
          status,
          finishedAgo: const Duration(hours: 1),
        ).showsAmongActive(now),
        isFalse,
        reason: '$status',
      );
    }
  });
}
