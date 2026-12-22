import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

void main() {
  test('a lost connection is tried again, a refusal is not', () {
    for (final code in <String>[
      ErrorCodes.network,
      ErrorCodes.unauthenticated,
    ]) {
      expect(appRetry(0, AppError(code)), isNotNull, reason: code);
      expect(appRetry(10, AppError(code)), isNull, reason: '$code, for good');
    }
    for (final code in <String>[
      ErrorCodes.permissionDenied,
      ErrorCodes.requestNotFound,
      ErrorCodes.unknown,
    ]) {
      expect(appRetry(0, AppError(code)), isNull, reason: code);
    }
  });

  testWidgets('a page that was refused says so at once', (tester) async {
    final app = await TestApp.pump(tester);
    await signInThroughUi(tester);
    app.container
        .read(routerProvider)
        .go(AppRoutes.customerRequestDetailPath('req-missing'));
    await settle(tester);
    expect(find.byType(SErrorState), findsOneWidget);
    await app.dispose(tester);
  });
}
