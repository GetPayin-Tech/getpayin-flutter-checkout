import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:getpayin_checkout/getpayin_checkout.dart';

import 'support/fixtures.dart';

/// A handler with its two callbacks recorded, and the two ways a page can navigate.
class _Harness {
  _Harness({
    Object? expectedInvoiceId,
    String? expectedReturnState,
    List<String> ownSchemes = const <String>[],
  }) {
    handler = CheckoutNavigationHandler(
      returnUrl: testReturnUrl,
      expectedInvoiceId: expectedInvoiceId,
      expectedReturnState: expectedReturnState,
      ownSchemes: ownSchemes,
      onComplete: results.add,
      onExternal: external.add,
      onPassedOver: () => passedOver += 1,
      onPassedOverPayment: () => passedOverPayment += 1,
    );
  }

  late final CheckoutNavigationHandler handler;
  final List<CheckoutResult> results = <CheckoutResult>[];
  final List<String> external = <String>[];
  int passedOver = 0;
  int passedOverPayment = 0;

  bool navigate(String url) =>
      handler(NavigationRequestInfo(url: url, isTopFrame: true));

  bool navigateInFrame(String url) =>
      handler(NavigationRequestInfo(url: url, isTopFrame: false));
}

void main() {
  group('CheckoutNavigationHandler', () {
    test('lets the checkout itself load', () {
      final harness = _Harness();

      expect(harness.navigate(testCheckoutUrl), isTrue);
      expect(harness.results, isEmpty);
      expect(harness.external, isEmpty);
    });

    test('completes on the return link and stops the navigation', () {
      final harness = _Harness();

      expect(
          harness.navigate(returnLink('success=1&invoice_id=INV-3')), isFalse);
      expect(harness.results, hasLength(1));
      expect(harness.results.single.status, CheckoutStatus.paid);
      expect(harness.results.single.invoiceId, 'INV-3');
    });

    test('completes at most once, however often the return link arrives', () {
      final harness = _Harness();

      expect(harness.navigate(returnLink('success=1')), isFalse);
      expect(harness.navigate(returnLink('success=0')), isFalse);
      expect(harness.navigate(returnLink('success=1')), isFalse);

      expect(harness.results, hasLength(1));
      expect(harness.results.single.status, CheckoutStatus.paid);
    });

    /*
     * A link naming another invoice is not this checkout answering, paid or not: a late link
     * from an earlier checkout, or a made-up one. Taken, a "not paid" in it would end the
     * checkout the payer is still in while the real payment may yet go through.
     */
    test('passes over a success=0 link that names another invoice', () {
      final harness = _Harness(expectedInvoiceId: 'INV-1');

      expect(
        harness.navigate(returnLink('success=0&invoice_id=INV-OTHER')),
        isFalse,
      );
      expect(harness.results, isEmpty);
      expect(harness.passedOver, 1);

      harness.navigate(returnLink('success=1&invoice_id=INV-1'));

      expect(harness.results.single.status, CheckoutStatus.paid);
      expect(harness.results.single.invoiceId, 'INV-1');
    });

    /// Once the checkout has passed over a link that says `success=1`, a later paid result is
    /// left for the merchant's server to confirm.
    test('reports a paid result as outcomeUnknown after a success=1 link', () {
      final harness = _Harness(expectedInvoiceId: 'INV-1');

      expect(
        harness.navigate(returnLink('success=1&invoice_id=INV-OTHER')),
        isFalse,
      );
      expect(harness.results, isEmpty);
      expect(harness.passedOver, 1);

      harness.navigate(returnLink('success=1&invoice_id=INV-1'));

      expect(harness.results.single.status, CheckoutStatus.notPaid);
      expect(harness.results.single.code, CheckoutResultCode.outcomeUnknown);
      expect(
        harness.results.single.message,
        'The checkout could not confirm the result. Confirm the invoice on your '
        'server before you treat it as paid.',
      );
      expect(harness.results.single.invoiceId, 'INV-1');
    });

    test('keeps a not-paid result as it was after a success=1 link', () {
      final harness = _Harness(expectedInvoiceId: 'INV-1');

      harness.navigate(returnLink('success=1&invoice_id=INV-OTHER'));
      harness.navigate(returnLink('success=0&invoice_id=INV-1'));

      expect(harness.results.single.status, CheckoutStatus.notPaid);
      expect(harness.results.single.code, isNull);
    });

    test('passes over a link that names no invoice when bound to one', () {
      final harness = _Harness(expectedInvoiceId: 'INV-1');

      expect(harness.navigate(returnLink('success=0')), isFalse);
      expect(harness.results, isEmpty);
      expect(harness.passedOver, 1);
    });

    test('takes a link naming its invoice even when its result cannot be read',
        () {
      final harness = _Harness(expectedInvoiceId: 'INV-1');

      harness.navigate(returnLink('success=maybe&invoice_id=INV-1'));

      expect(
          harness.results.single.code, CheckoutResultCode.unreadableReturnLink);
      expect(harness.passedOver, 0);
    });

    test('hands a bank app to the phone and stops the navigation', () {
      final harness = _Harness();

      expect(harness.navigate('mybank://authorise/3ds/1'), isFalse);
      expect(harness.external, <String>['mybank://authorise/3ds/1']);
    });

    test('refuses a script scheme without handing it anywhere', () {
      final harness = _Harness();

      expect(harness.navigate('javascript:alert(1)'), isFalse);
      expect(harness.external, isEmpty);
      expect(harness.results, isEmpty);
    });

    test('says in a debug log what it refused, without what the link carried',
        () {
      final printed = <String>[];
      final original = debugPrint;

      debugPrint =
          (String? message, {int? wrapWidth}) => printed.add(message ?? '');
      addTearDown(() => debugPrint = original);

      _Harness().navigate('market://details?id=com.bank&token=secret');

      expect(printed, contains(contains('market://details')));
      expect(printed.join(), isNot(contains('secret')));
    });

    test('says in a debug log that it dropped a second return link', () {
      final printed = <String>[];
      final original = debugPrint;

      debugPrint =
          (String? message, {int? wrapWidth}) => printed.add(message ?? '');
      addTearDown(() => debugPrint = original);

      final harness = _Harness();

      harness.navigate(returnLink('success=1'));
      harness.navigate(returnLink('success=0'));

      expect(printed, contains(contains('second return link')));
    });

    test(
        'names the state, not the invoice, when the state is why it passed over',
        () {
      final printed = <String>[];
      final original = debugPrint;

      debugPrint =
          (String? message, {int? wrapWidth}) => printed.add(message ?? '');
      addTearDown(() => debugPrint = original);

      final harness =
          _Harness(expectedInvoiceId: 4512, expectedReturnState: 'k3-9_Zq');

      harness.navigate(returnLink('success=1&invoice_id=4512'));

      expect(harness.passedOver, 1);
      expect(printed, contains(contains('expected state')));
      expect(printed.join(), isNot(contains('another invoice')));
    });

    test('names the invoice when the invoice is why it passed over', () {
      final printed = <String>[];
      final original = debugPrint;

      debugPrint =
          (String? message, {int? wrapWidth}) => printed.add(message ?? '');
      addTearDown(() => debugPrint = original);

      final harness = _Harness(expectedInvoiceId: 4512);

      harness.navigate(returnLink('success=1&invoice_id=9'));

      expect(printed, contains(contains('another invoice')));
    });

    test("refuses another of the app's own schemes", () {
      final harness = _Harness(ownSchemes: <String>['com.shop.app']);

      expect(harness.navigate('com.shop.app://orders/1'), isFalse);
      expect(harness.external, isEmpty);
    });

    test('never completes or reaches the phone for a frame inside the page',
        () {
      final harness = _Harness();

      expect(harness.navigateInFrame(returnLink('success=1&invoice_id=4512')),
          isFalse);
      expect(harness.navigateInFrame('mybank://authorise/3ds/9'), isFalse);
      expect(harness.results, isEmpty);
      expect(harness.external, isEmpty);
    });

    /// The return scheme and the app's own schemes are not for the page to use. A link in one
    /// of them that is not the return link is refused, and counts as passed over.
    test('counts a refused link in the return scheme as passed over', () {
      final harness = _Harness();

      expect(harness.navigate('myapp://orders/1'), isFalse);
      expect(harness.passedOver, 1);
      expect(harness.passedOverPayment, 0);
    });

    test("counts a refused link in one of the app's schemes as passed over",
        () {
      final harness = _Harness(ownSchemes: <String>['com.shop.app']);

      expect(harness.navigate('com.shop.app://orders/1'), isFalse);
      expect(harness.passedOver, 1);
    });

    test('counts the return link from a frame as passed over', () {
      final harness = _Harness();

      expect(harness.navigateInFrame(returnLink('success=0')), isFalse);
      expect(harness.passedOver, 1);
      expect(harness.results, isEmpty);
    });

    test('reads a paid result as outcomeUnknown after a refused success=1 link',
        () {
      final harness = _Harness();

      harness.navigate('myapp://orders/1?success=1');
      harness.navigateInFrame(returnLink('success=1&invoice_id=4512'));

      expect(harness.passedOverPayment, 2);

      harness.navigate(returnLink('success=1&invoice_id=4512'));

      expect(harness.results.single.status, CheckoutStatus.notPaid);
      expect(harness.results.single.code, CheckoutResultCode.outcomeUnknown);
    });

    test('does not count a refused link that is neither of those', () {
      final harness = _Harness();

      harness.navigate('market://details?id=com.bank');
      harness.navigate('javascript:alert(1)');

      expect(harness.passedOver, 0);
    });

    test('does not count a link after the checkout has ended', () {
      final harness = _Harness();

      harness.navigate(returnLink('success=1'));
      harness.navigate('myapp://orders/1');

      expect(harness.passedOver, 0);
    });

    test('still loads ordinary web content inside a frame', () {
      expect(_Harness().navigateInFrame('https://3ds.issuer.example/step'),
          isTrue);
    });
  });
}
