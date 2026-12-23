import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// Counts how often the jobs to hand out are asked for.
class _Business extends MockOrganizationRepository {
  _Business(super.db, super.behavior, this.asked);

  final List<String> asked;

  @override
  Future<List<JobRequest>> getAssignableJobs() {
    asked.add(currentUser.id);
    return super.getAssignableJobs();
  }
}

/// Finding 30: a worker saw Invite and Assign, and the server refused both.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Future<(TestApp, List<String>)> open(WidgetTester tester, String who) async {
    final asked = <String>[];
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: <Override>[
        organizationRepositoryProvider.overrideWith(
          (ref) => _Business(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            asked,
          ),
        ),
      ],
    );
    await signInThroughUi(tester);
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    app.behavior.currentUserId = who;
    // Tall enough for the whole page, so that what is not there is not there.
    tester.view.physicalSize = const Size(411, 2600);
    app.container.read(routerProvider).go(AppRoutes.providerOrg);
    await settle(tester);
    expect(find.text('SwiftErrands Ltd'), findsOneWidget);
    // Three people besides the owner, and the vehicles, whoever is looking.
    expect(find.text('Tayo Adeleke'), findsWidgets);
    expect(find.text(l10n.orgVehicles), findsOneWidget);
    return (app, asked);
  }

  final invite = find.text(l10n.orgInvite);
  final remove = find.byTooltip(l10n.orgRemoveMember);
  final addVehicle = find.text(l10n.orgVehicleAdd);
  final assignVehicle = find.byTooltip(l10n.orgVehicleAssign);
  final jobs = find.text(l10n.orgDispatch);
  final assignJob = find.text(l10n.orgDispatchAssign);

  testWidgets('the owner builds the team and hands out the work', (
    tester,
  ) async {
    final (app, asked) = await open(tester, 'user-bola');
    expect(invite, findsOneWidget);
    expect(remove, findsNWidgets(3));
    expect(addVehicle, findsOneWidget);
    expect(assignVehicle, findsWidgets);
    expect(jobs, findsOneWidget);
    expect(assignJob, findsWidgets);
    expect(asked, <String>['user-bola']);
    await app.dispose(tester);
  });

  testWidgets('a dispatcher hands out the work, and the team is not theirs', (
    tester,
  ) async {
    final (app, _) = await open(tester, 'user-dafe');
    expect(invite, findsNothing);
    expect(remove, findsNothing);
    expect(addVehicle, findsOneWidget);
    expect(assignVehicle, findsWidgets);
    expect(jobs, findsOneWidget);
    expect(assignJob, findsWidgets);
    await app.dispose(tester);
  });

  testWidgets('a worker sees the business, and nothing that is refused', (
    tester,
  ) async {
    final (app, asked) = await open(tester, 'user-tayo');
    expect(invite, findsNothing);
    expect(remove, findsNothing);
    expect(addVehicle, findsNothing);
    expect(assignVehicle, findsNothing);
    expect(jobs, findsNothing);
    expect(assignJob, findsNothing);
    expect(asked, isEmpty);
    expect(find.text(l10n.stateErrorGeneric), findsNothing);
    await app.dispose(tester);
  });
}
