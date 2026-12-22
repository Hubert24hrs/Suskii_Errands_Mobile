import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// C18: when the two sides of a job can write and call, as the server decides
/// it (`private.chat_is_open`).
void main() {
  final now = DateTime.utc(2026, 12, 22, 12);

  JobRequest job(JobStatus status, {Duration? confirmedAgo}) => JobRequest(
    id: 'r1',
    customerId: 'u1',
    categoryId: 'errands',
    isCustomCategory: false,
    description: 'd',
    mediaPaths: const <String>[],
    pickup: const PlaceRef(label: 'x'),
    urgency: Urgency.standard,
    status: status,
    createdAt: now.subtract(const Duration(days: 3)),
    finishedAt: confirmedAgo == null ? null : now.subtract(confirmedAgo),
  );

  test('not before a provider is on the job, paid or not', () {
    for (final status in <JobStatus>[
      JobStatus.draft,
      JobStatus.published,
      JobStatus.offersReceived,
      JobStatus.negotiating,
      JobStatus.agreed,
      JobStatus.paymentPending,
      JobStatus.paidHeld,
      JobStatus.cancelled,
      JobStatus.expired,
    ]) {
      expect(job(status).contactIsOpen(now), isFalse, reason: '$status');
      expect(job(status).hasConversation, isFalse, reason: '$status');
    }
  });

  test('from assigned until the work is confirmed', () {
    for (final status in <JobStatus>[
      JobStatus.assigned,
      JobStatus.enRoute,
      JobStatus.arrived,
      JobStatus.inProgress,
      JobStatus.completedByProvider,
    ]) {
      expect(job(status).contactIsOpen(now), isTrue, reason: '$status');
    }
  });

  test('and for a day after, then the conversation can only be read', () {
    for (final status in <JobStatus>[
      JobStatus.confirmed,
      JobStatus.settlementPending,
      JobStatus.settled,
    ]) {
      expect(
        job(status, confirmedAgo: const Duration(hours: 23)).contactIsOpen(now),
        isTrue,
        reason: '$status, 23 hours on',
      );
      final late = job(status, confirmedAgo: const Duration(hours: 24));
      expect(late.contactIsOpen(now), isFalse, reason: '$status, a day on');
      expect(late.hasConversation, isTrue, reason: '$status, a day on');
    }
  });

  test('a dispute keeps it open; an ended job has closed it', () {
    expect(
      job(
        JobStatus.disputed,
        confirmedAgo: const Duration(days: 2),
      ).contactIsOpen(now),
      isTrue,
    );
    for (final status in <JobStatus>[JobStatus.closed, JobStatus.refunded]) {
      expect(job(status).contactIsOpen(now), isFalse, reason: '$status');
    }
  });
}
