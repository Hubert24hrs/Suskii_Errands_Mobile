import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// Remembers what was asked, and drops the first answer when told to.
class _Team extends MockOrganizationRepository {
  _Team(super.db, super.behavior, this.asked);

  final List<(String, BusinessRole, String)> asked;
  bool offline = false;

  @override
  Future<OrgMember> inviteMember({
    required String email,
    required BusinessRole role,
    required String idempotencyKey,
  }) {
    asked.add((email, role, idempotencyKey));
    if (offline) throw const AppError(ErrorCodes.network);
    return super.inviteMember(
      email: email,
      role: role,
      idempotencyKey: idempotencyKey,
    );
  }
}

/// C16, D6: the team page invites by email address.
void main() {
  late _Team team;
  late List<(String, BusinessRole, String)> asked;

  Future<TestApp> owner(WidgetTester tester) async {
    asked = <(String, BusinessRole, String)>[];
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: <Override>[
        organizationRepositoryProvider.overrideWith(
          (ref) => team = _Team(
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
    app.behavior.currentUserId = 'user-bola';
    await goTo(tester, app, AppRoutes.providerOrg);
    await tapOn(tester, find.text(l10n.orgInvite));
    return app;
  }

  testWidgets('and shows the invited person under a masked address', (
    tester,
  ) async {
    final app = await owner(tester);
    // What the invited person has to do is said before it is sent.
    expect(find.text(l10n.orgInviteHow), findsOneWidget);
    await enterInto(tester, l10n.authEmailLabel, 'femi@example.com');
    await tapOn(tester, find.text(l10n.orgInviteSend));

    expect(asked.single.$1, 'femi@example.com');
    expect(asked.single.$2, BusinessRole.worker);
    expect(find.text(l10n.orgInviteSent), findsOneWidget);
    expect(find.text('f***@e***.com'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('says in the sheet that something is not an address', (
    tester,
  ) async {
    final app = await owner(tester);
    await enterInto(tester, l10n.authEmailLabel, '+2348011122233');
    await tapOn(tester, find.text(l10n.orgInviteSend));
    expect(find.text(l10n.authEmailInvalid), findsOneWidget);
    expect(asked, isEmpty);
    await app.dispose(tester);
  });

  testWidgets('keeps what was typed when it could not be sent', (tester) async {
    final app = await owner(tester);
    await enterInto(tester, l10n.authEmailLabel, 'femi@example.com');
    team.offline = true;
    await tapOn(tester, find.text(l10n.orgInviteSend));
    expect(find.text(l10n.errNetwork), findsOneWidget);
    expect(find.text('femi@example.com'), findsOneWidget);

    // The same again is a retry; a corrected address is a new invitation.
    await tapOn(tester, find.text(l10n.orgInviteSend));
    await enterInto(tester, l10n.authEmailLabel, 'femi@example.org');
    team.offline = false;
    await tapOn(tester, find.text(l10n.orgInviteSend));
    expect(asked, hasLength(3));
    expect(asked[1].$3, asked[0].$3);
    expect(asked[2].$3, isNot(asked[0].$3));
    expect(find.text('f***@e***.org'), findsOneWidget);
    await app.dispose(tester);
  });
}
