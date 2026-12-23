import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/meet/activity/activity_page.dart';
import 'package:suskii_mobile/features/meet/chats/chats_page.dart';
import 'package:suskii_mobile/features/meet/nearby/nearby_page.dart';
import 'package:suskii_mobile/features/meet/requests/requests_page.dart';

import '../support/harness.dart';

/// "On Android, screens that show ... other people's Suskii Meet photos and
/// messages block screenshots and screen recording" (privacy policy). A
/// notification opens such a page with nothing of Meet underneath, so each of
/// them has to do it by itself.
void main() {
  const channel = MethodChannel('suskii/secure_screen');

  for (final (String route, Type page) in <(String, Type)>[
    (AppRoutes.meetRequests, MeetRequestsPage),
    (AppRoutes.meetChats, MeetChatsPage),
    (AppRoutes.meetLikes, MeetActivityPage),
    (AppRoutes.meetNearby, MeetNearbyPage),
  ]) {
    testWidgets('$route, opened by itself', (tester) async {
      var secure = false;
      final messenger = tester.binding.defaultBinaryMessenger
        ..setMockMethodCallHandler(channel, (call) async {
          secure = call.arguments as bool;
          return null;
        });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final app = await TestApp.pump(
        tester,
        prefs: const <String, Object>{'welcome_seen': true},
      );
      await signInThroughUi(tester);
      app.database.meet.v5 = true;
      expect(secure, isFalse);
      app.container.read(routerProvider).go(route);
      await settle(tester);
      expect(find.byType(page), findsOneWidget);
      expect(secure, isTrue);
      await app.dispose(tester);
    });
  }
}
