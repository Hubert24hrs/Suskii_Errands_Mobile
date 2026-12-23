import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// A link to a page that does not exist: the Home button has to lead
/// somewhere, in either mode.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  for (final (mode, home) in <(UserMode, String)>[
    (UserMode.customer, AppRoutes.customerHome),
    (UserMode.provider, AppRoutes.providerFeed),
  ]) {
    testWidgets('Home leaves the not found page (${mode.name})', (
      tester,
    ) async {
      final app = await TestApp.pump(tester);
      await signInThroughUi(tester);
      await app.run(
        tester,
        () => app.container
            .read(modeControllerProvider.notifier)
            .switchMode(mode),
      );
      app.container.read(routerProvider).go('/nowhere');
      await settle(tester);
      expect(find.text(l10n.errNotFound), findsOneWidget);
      // The page's own button: the tab bar has gone with the shell.
      await tester.tap(find.text(l10n.navHome));
      await settle(tester);
      expect(find.text(l10n.errNotFound), findsNothing);
      expect(app.container.read(routerProvider).state.uri.path, home);
      await app.dispose(tester);
    });
  }
}
