import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_mobile/features/customer/checkout_webview_page.dart';

CheckoutNavigation _decide(String url, {bool mainFrame = true}) =>
    decideCheckoutNavigation(Uri.parse(url), mainFrame: mainFrame);

void main() {
  group('decideCheckoutNavigation', () {
    test('loads the gateway and 3-D Secure pages over https', () {
      expect(
        _decide('https://checkout-v2.dev-flutterwave.com/v3/hosted/pay/abc'),
        CheckoutNavigation.allow,
      );
      expect(
        _decide('https://acs.somebank.com/3ds/challenge', mainFrame: false),
        CheckoutNavigation.allow,
      );
    });

    test('closes on our return page, with or without a locale', () {
      for (final url in <String>[
        'https://suskiierrand.com/pay/return?status=successful&tx_ref=x',
        'https://suskiierrand.com/pay/return/',
        'https://app.example.com/en/pay/return?status=cancelled',
        'https://app.example.com/fr-RW/pay/return',
      ]) {
        expect(_decide(url), CheckoutNavigation.finished, reason: url);
      }
    });

    test('a return-looking path elsewhere in the page is not the return', () {
      expect(
        _decide('https://checkout.flutterwave.com/pay/return/extra'),
        CheckoutNavigation.allow,
      );
      expect(
        _decide('https://checkout.flutterwave.com/v3/pay/return'),
        CheckoutNavigation.allow,
      );
      // A frame cannot close the checkout.
      expect(
        _decide('https://suskiierrand.com/pay/return', mainFrame: false),
        CheckoutNavigation.allow,
      );
    });

    test('refuses plain http, even to the return page', () {
      expect(
        _decide('http://checkout.flutterwave.com/pay'),
        CheckoutNavigation.block,
      );
      expect(
        _decide('http://suskiierrand.com/pay/return'),
        CheckoutNavigation.block,
      );
    });

    test('hands a USSD code to the dialler, from the page only', () {
      expect(_decide('tel:*737*000*1234%23'), CheckoutNavigation.dial);
      expect(
        _decide('tel:*737%23', mainFrame: false),
        CheckoutNavigation.block,
      );
    });

    test('never launches another app or a local page', () {
      for (final url in <String>[
        'intent://pay#Intent;scheme=bankapp;package=com.bank;end',
        'bankapp://pay?amount=4725',
        'file:///sdcard/card.html',
        'content://com.android.contacts/data',
        'javascript:alert(1)',
        'data:text/html,<h1>pay</h1>',
        'about:blank',
      ]) {
        expect(_decide(url), CheckoutNavigation.block, reason: url);
      }
    });

    test('lets a page build its own blank and blob frames', () {
      expect(
        _decide('about:blank', mainFrame: false),
        CheckoutNavigation.allow,
      );
      expect(
        _decide('blob:https://checkout.flutterwave.com/1-2', mainFrame: false),
        CheckoutNavigation.allow,
      );
    });

    test('an https URL without a host is refused', () {
      expect(_decide('https:///pay/return'), CheckoutNavigation.block);
    });
  });

  group('checkoutTextZoom', () {
    test('a screen as wide as the page keeps 100%', () {
      expect(checkoutTextZoom(412), 100);
      expect(checkoutTextZoom(checkoutFitWidth), 100);
    });

    test('a 360-wide phone scales the page to fit', () {
      // The Tecno CG7 the overflow was found on: 1080 px at density 3.
      final zoom = checkoutTextZoom(360);
      expect(zoom, 88);
      expect(404.125 * zoom / 100, lessThanOrEqualTo(360));
    });

    test('never below 75, and 100 before the screen is measured', () {
      expect(checkoutTextZoom(200), 75);
      expect(checkoutTextZoom(0), 100);
    });
  });
}
