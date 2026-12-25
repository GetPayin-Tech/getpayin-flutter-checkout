import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:getpayin_checkout/getpayin_checkout.dart';
import 'package:getpayin_checkout/src/core/return_url.dart'
    show returnLinkAnswers, settlePaidClaim;
import 'package:getpayin_checkout/src/core/validate.dart';
import 'package:getpayin_checkout/src/sessions/browser_session.dart';
import 'package:getpayin_checkout/src/sessions/registry.dart';
import 'package:getpayin_checkout/src/webview/checkout_source.dart';

import 'support/fakes.dart';
import 'support/fixtures.dart';

const String _state = 'k3-9_Zq';
final String _paid =
    returnLink('success=1&invoice_id=4512&invoice_status=PAID&message=ok');

void main() {
  group('readReturnState', () {
    test('reads the one state the link carries', () {
      expect(readReturnState('$_paid&state=$_state'), _state);
    });

    test('is nothing for a link with no state', () {
      expect(readReturnState(_paid), isNull);
    });

    test('is nothing for a state given twice', () {
      expect(readReturnState('$_paid&state=$_state&state=other'), isNull);
    });

    for (final name in <String>['State', 'STATE', '%73tate', 'st-ate']) {
      test('is nothing when a look-alike name is present: $name', () {
        expect(readReturnState('$_paid&$name=$_state'), isNull);
      });
    }

    for (final value in <String>['', 'has%20space', 'semi;colon', 'a' * 129]) {
      test('is nothing for a value the server would never have sent: $value',
          () {
        expect(readReturnState('$_paid&state=$value'), isNull);
      });
    }
  });

  group('returnStateMatches', () {
    test('takes any link when no state was expected', () {
      expect(returnStateMatches(_paid, null), isTrue);
      expect(returnStateMatches('$_paid&state=whatever', null), isTrue);
    });

    test('takes a link carrying the state that was expected', () {
      expect(returnStateMatches('$_paid&state=$_state', _state), isTrue);
    });

    test('refuses another state, none, and a different case', () {
      expect(returnStateMatches('$_paid&state=other', _state), isFalse);
      expect(returnStateMatches(_paid, _state), isFalse);
      expect(
        returnStateMatches('$_paid&state=${_state.toUpperCase()}', _state),
        isFalse,
      );
    });
  });

  group('returnLinkAnswers with an expected state', () {
    test('is this checkout when the state matches', () {
      expect(
        returnLinkAnswers('$_paid&state=$_state',
            expectedInvoiceId: 4512, expectedReturnState: _state),
        isTrue,
      );
    });

    test('passes over a link that names the right invoice and the wrong state',
        () {
      expect(
        returnLinkAnswers('$_paid&state=guess',
            expectedInvoiceId: 4512, expectedReturnState: _state),
        isFalse,
      );
      expect(
        returnLinkAnswers(_paid,
            expectedInvoiceId: 4512, expectedReturnState: _state),
        isFalse,
      );
    });

    test('checks the state with no invoice to bind to as well', () {
      expect(returnLinkAnswers(_paid, expectedReturnState: _state), isFalse);
      expect(
        returnLinkAnswers('$_paid&state=$_state', expectedReturnState: _state),
        isTrue,
      );
    });

    test('keeps the invoice rule when the state matches', () {
      expect(
        returnLinkAnswers('$_paid&state=$_state',
            expectedInvoiceId: 9999, expectedReturnState: _state),
        isFalse,
      );
    });
  });

  /// A decline carries no claim worth checking, and rewriting one takes the retry away. A
  /// charge's answer over the channel names no link, and nothing there can be checked.
  group('a paid claim held to the state', () {
    test('stands when the link carries the expected state', () {
      final paid = readCheckoutResult('$_paid&state=$_state');

      expect(
        settlePaidClaim(paid,
                expectedInvoiceId: 4512, expectedReturnState: _state)
            .status,
        CheckoutStatus.paid,
      );
    });

    test('is refused when the link carries another state or none', () {
      for (final link in <String>['$_paid&state=nope', _paid]) {
        final settled = settlePaidClaim(
          readCheckoutResult(link),
          expectedInvoiceId: 4512,
          expectedReturnState: _state,
        );

        expect(settled.status, CheckoutStatus.notPaid);
        expect(settled.code, CheckoutResultCode.wrongReturnState);
      }
    });

    test('leaves a decline as it was', () {
      final declined = readCheckoutResult(
          returnLink('success=0&invoice_id=4512&message=No'));

      expect(
        settlePaidClaim(declined,
            expectedInvoiceId: 4512, expectedReturnState: _state),
        declined,
      );
    });

    test('leaves a claim that came with no link as it was', () {
      const claim =
          CheckoutResult(status: CheckoutStatus.paid, invoiceId: '4512');

      expect(
        settlePaidClaim(claim,
            expectedInvoiceId: 4512, expectedReturnState: _state),
        claim,
      );
    });

    test('is part of what resolveReturn settles', () {
      expect(
        resolveReturn('$_paid&state=$_state',
                expectedInvoiceId: 4512, expectedReturnState: _state)
            .status,
        CheckoutStatus.paid,
      );
      expect(
        resolveReturn(_paid,
                expectedInvoiceId: 4512, expectedReturnState: _state)
            .code,
        CheckoutResultCode.wrongReturnState,
      );
    });
  });

  group('external_reference', () {
    test('is reported on the result, as sent', () {
      expect(
        readCheckoutResult('$_paid&external_reference=ORD-77')
            .externalReference,
        'ORD-77',
      );
    });

    test('is absent when the link carries none', () {
      expect(readCheckoutResult(_paid).externalReference, isNull);
    });

    test('is read from the claim a card save reads too', () {
      expect(
        readReturnClaim('$_paid&external_reference=ORD-77').externalReference,
        'ORD-77',
      );
    });

    test('is unreadable for a look-alike name or a repeat', () {
      expect(
        readCheckoutResult('$_paid&External_Reference=ORD-77').code,
        CheckoutResultCode.unreadableReturnLink,
      );
      expect(
        readCheckoutResult('$_paid&external_reference=A&external_reference=B')
            .code,
        CheckoutResultCode.unreadableReturnLink,
      );
    });

    test('does not change what the link says about payment', () {
      expect(
        readCheckoutResult('$_paid&external_reference=ORD-77').status,
        CheckoutStatus.paid,
      );
    });
  });

  group('assertExpectedReturnState', () {
    test('is nothing for no state', () {
      expect(assertExpectedReturnState(null), isNull);
    });

    test('hands back a state the server could have sent', () {
      expect(assertExpectedReturnState(_state), _state);
      expect(assertExpectedReturnState('a' * 128), 'a' * 128);
    });

    for (final value in <Object>[
      '',
      ' ',
      'has space',
      'a' * 129,
      'semi;colon',
      5,
      <String, Object>{},
      'café',
    ]) {
      test('refuses $value rather than taking it as not given', () {
        expect(() => assertExpectedReturnState(value),
            throwsA(isA<GetPayInConfigError>()));
      });
    }
  });

  group('buildCheckoutSource with an expected state', () {
    test('carries the validated state', () {
      expect(
        buildCheckoutSource(testCheckoutUrl, testReturnUrl, 4512, _state)
            .expectedReturnState,
        _state,
      );
    });

    test('reports an unusable state as an error instead of throwing', () {
      final source = buildCheckoutSource(
          testCheckoutUrl, testReturnUrl, 4512, 'bad state');

      expect(source.uri, 'about:blank');
      expect(source.error, contains('expectedReturnState'));
    });
  });

  group('the navigation handler with an expected state', () {
    late List<CheckoutResult> results;
    late int passedOver;
    late CheckoutNavigationHandler handler;

    setUp(() {
      results = <CheckoutResult>[];
      passedOver = 0;
      handler = CheckoutNavigationHandler(
        returnUrl: testReturnUrl,
        expectedInvoiceId: 4512,
        expectedReturnState: _state,
        onComplete: results.add,
        onExternal: (_) {},
        onPassedOver: () => passedOver += 1,
      );
    });

    test('goes on waiting past a link carrying the wrong state', () {
      final allowed = handler(
          NavigationRequestInfo(url: '$_paid&state=guess', isTopFrame: true));

      expect(allowed, isFalse);
      expect(results, isEmpty);
      expect(passedOver, 1);
    });

    test('completes on the link that carries it', () {
      handler(
          NavigationRequestInfo(url: '$_paid&state=$_state', isTopFrame: true));

      expect(results, hasLength(1));
      expect(results.single.status, CheckoutStatus.paid);
    });
  });

  group('a browser checkout that expects a return state', () {
    final request = CheckoutRequest(
      checkoutUrl: testCheckoutUrlFor(4512),
      options: const OpenCheckoutOptions(
        returnUrl: testReturnUrl,
        expectedReturnState: _state,
      ),
    );

    /// A page or app on the phone can open the return scheme with the right invoice and a
    /// made-up outcome. Only the real link carries the state, so the made-up one is passed
    /// over and the real one is still read.
    test('passes a link without the state over and still answers its own',
        () async {
      final phone = FakePhone(onOpened: (phone) {
        phone.deliver(returnLink('success=0&invoice_id=4512&message=Declined'));
        phone.deliver(returnLink('success=1&invoice_id=4512&state=$_state'));
      });

      final result = await runBrowserCheckout(request, ports: phone.ports);

      expect(result.status, CheckoutStatus.paid);
    });

    test('reports an unconfirmed close when only a wrong state arrived',
        () async {
      final phone = FakePhone(onOpened: (phone) {
        phone.deliver(returnLink('success=1&invoice_id=4512&state=guess'));
        phone.dismiss();
      });

      final result = await runBrowserCheckout(request, ports: phone.ports);

      expect(result.code, CheckoutResultCode.outcomeUnknown);
    });
  });

  group('GetPayInCheckout with an expected return state', () {
    late CheckoutPresenter presenter;
    late List<CheckoutRequest> presented;

    setUp(() {
      presented = <CheckoutRequest>[];
      presenter = (request) async {
        presented.add(request);

        return const CheckoutResult(status: CheckoutStatus.paid);
      };
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    });

    tearDown(() {
      unregisterPresenter(presenter);
      debugDefaultTargetPlatformOverride = null;
    });

    test('refuses a state the server would never have accepted', () async {
      await expectLater(
        GetPayInCheckout.open(
          testCheckoutUrl,
          const OpenCheckoutOptions(
              returnUrl: testReturnUrl, expectedReturnState: 'a b'),
        ),
        throwsA(isA<GetPayInConfigError>()),
      );
    });

    test('hands the state to the presenter', () async {
      registerPresenter(presenter);

      await GetPayInCheckout.open(
        testCheckoutUrl,
        const OpenCheckoutOptions(
            returnUrl: testReturnUrl, expectedReturnState: 'right_one'),
      );

      expect(presented.single.options.expectedReturnState, 'right_one');
    });

    test('saveCard refuses it before opening anything', () async {
      registerPresenter(presenter);

      await expectLater(
        GetPayInCheckout.saveCard(
          testCheckoutUrlFor(4512),
          const OpenCheckoutOptions(
              returnUrl: testReturnUrl, expectedReturnState: 'right_one'),
        ),
        throwsA(isA<GetPayInConfigError>()),
      );
      expect(presented, isEmpty);
    });
  });

  group('a card save held to the state', () {
    final saved = returnLink('success=1&invoice_id=4512&invoice_status=VOIDED');

    test('is a save when the link carries the expected state', () {
      expect(
        readCardSave('$saved&state=$_state',
                expectedInvoiceId: 4512, expectedReturnState: _state)
            .status,
        CardSaveStatus.saved,
      );
    });

    test('is no save when the link carries another state or none', () {
      for (final link in <String>['$saved&state=nope', saved]) {
        final save = readCardSave(link,
            expectedInvoiceId: 4512, expectedReturnState: _state);

        expect(save.status, CardSaveStatus.notSaved);
        expect(save.code, CheckoutResultCode.wrongReturnState);
      }
    });

    test('leaves a refused card as it was', () {
      final save = readCardSave(returnLink('success=0&invoice_id=4512'),
          expectedInvoiceId: 4512, expectedReturnState: _state);

      expect(save.code, isNull);
    });

    test('reports the external reference the link carried', () {
      expect(
        readCardSave('$saved&external_reference=ORD-77').externalReference,
        'ORD-77',
      );
    });

    test('holds the checkout it was read out of to the state as well', () {
      final checkout =
          CheckoutResult(status: CheckoutStatus.paid, returnUrl: saved);

      expect(
        cardSaveFromCheckout(checkout,
                expectedInvoiceId: 4512, expectedReturnState: _state)
            .code,
        CheckoutResultCode.wrongReturnState,
      );
    });
  });
}
