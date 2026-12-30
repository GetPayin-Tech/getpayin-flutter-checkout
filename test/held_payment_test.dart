import 'dart:async';
import 'dart:convert';

// Material moved to package:material_ui after Flutter 3.47, which does not exist in the
// older versions this package still supports.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:getpayin_checkout/getpayin_checkout.dart';
import 'package:getpayin_checkout/src/core/session_guard.dart';
import 'package:getpayin_checkout/src/sessions/deep_link.dart';
import 'package:getpayin_checkout/src/sheet/fields_page.dart';
import 'package:getpayin_checkout/src/sheet/wallet_surface.dart'
    show WalletSurface, walletVersionWait;

import 'support/fake_launcher.dart';
import 'support/fake_webview.dart';
import 'support/fakes.dart';
import 'support/fixtures.dart';

/*
 * A payment the bank has not answered may still go through, and a merchant whose card
 * payments are paused cannot take one at all. Neither is a decline: the payer is never offered
 * another try or another way to pay, and the sheet ends in its own words. These drive the
 * sheet the way the card page and the wallet page drive it.
 */
void main() {
  late FakeWebViewPlatform webView;
  late FakeUrlLauncher launcher;
  late FakeDeepLinks links;

  setUp(() {
    checkoutGuard = SessionGuard();
    webView = FakeWebViewPlatform.install();
    launcher = FakeUrlLauncher.install();
    links = FakeDeepLinks();
    returnLinkWatcher = ReturnLinkWatcher(source: links.source);
  });

  tearDown(() async {
    declareHostAppSchemes(const <String>[]);
    await links.dispose();
  });

  Future<void> pumpFrames(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
  }

  PaymentSheetConfiguration configuration({
    bool fallBackToHostedCheckout = true,
    String? expectedReturnState,
    PaymentSheetStrings strings = const PaymentSheetStrings(),
    List<SavedCard> savedCards = const <SavedCard>[],
    Future<CheckoutResult> Function(SavedCard card)? chargeSavedCard,
    void Function(FieldsError error)? onHandover,
  }) {
    return PaymentSheetConfiguration(
      session: testFieldsSession(),
      fieldsPageUrl: testFieldsPageUrl,
      returnUrl: testReturnUrl,
      expectedInvoiceId: 90210,
      expectedReturnState: expectedReturnState,
      amountLabel: r'$97.42',
      successPause: Duration.zero,
      wallets: const <PaymentWallet>[PaymentWallet.googlePay],
      savedCards: savedCards,
      chargeSavedCard: chargeSavedCard,
      strings: strings,
      onHandover: onHandover,
      fallBackToHostedCheckout: fallBackToHostedCheckout,
    );
  }

  Future<Future<CheckoutResult>> openSheet(
    WidgetTester tester,
    PaymentSheetConfiguration config,
  ) async {
    final completer = Completer<CheckoutResult>();
    final page = Builder(
      builder: (context) => TextButton(
        onPressed: () =>
            completer.complete(GetPayInPaymentSheet.show(context, config)),
        child: const Text('checkout'),
      ),
    );

    await tester.pumpWidget(MaterialApp(home: GetPayInProvider(child: page)));
    await tester.tap(find.text('checkout'));
    await pumpFrames(tester);

    return completer.future;
  }

  FakeWebViewController cardBox() => webView.controllers.first;

  FakeWebViewController walletSurface() => webView.controllers.lastWhere(
        (controller) =>
            (controller.loaded.lastOrNull?.fragment ?? '').isNotEmpty,
      );

  void postToCard(Map<String, Object?> event, {bool asCurrentPage = true}) =>
      cardBox().post(jsonEncode(event), asCurrentPage: asCurrentPage);

  String chargeCode() {
    final pay =
        cardBox().scripts.lastWhere((script) => script.contains('.pay('));

    return RegExp(r'"attempt":"([0-9a-f]+)"').firstMatch(pay)!.group(1)!;
  }

  void answerTheCharge(
    Map<String, Object?> payment, {
    bool asCurrentPage = true,
  }) =>
      postToCard(
        <String, Object?>{
          'type': 'payment',
          ...payment,
          'attempt': chargeCode(),
        },
        asCurrentPage: asCurrentPage,
      );

  void failTheCharge(Map<String, Object?> error) => postToCard(
        <String, Object?>{'type': 'error', ...error, 'attempt': chargeCode()},
      );

  Future<void> completeTheCard(WidgetTester tester) async {
    postToCard(<String, Object?>{
      'type': 'ready',
      'amountMinor': 9742,
      'currency': 'USD',
    });

    for (final field in <String>['number', 'securityCode', 'expiry']) {
      postToCard(<String, Object?>{
        'type': 'change',
        'field': field,
        'valid': true,
        'empty': false,
      });
    }

    await pumpFrames(tester);
  }

  /// Opens the card screen, fills it in and taps Pay, so a charge is out.
  Future<void> startACardCharge(WidgetTester tester) async {
    await tester.tap(find.text(const PaymentSheetStrings().newCard));
    await pumpFrames(tester);
    await completeTheCard(tester);
    await tester.tap(find.text(r'Pay $97.42'));
    await pumpFrames(tester);
  }

  String page(String mark) => '$testFieldsPageUrl#$mark';

  group('a charge the bank has not answered', () {
    testWidgets('settles the sheet as held and never offers another try',
        (tester) async {
      final pending = await openSheet(tester, configuration());

      await startACardCharge(tester);
      answerTheCharge(<String, Object?>{
        'success': false,
        'pending': true,
        'invoiceId': 90210,
        'message': 'Try another card.',
        'returnUrl': returnLink(
          'success=0&invoice_id=90210&message=Try+another+card.',
        ),
      });
      await pumpFrames(tester);

      final result = await pending;

      expect(result.status, CheckoutStatus.notPaid);
      expect(result.code, CheckoutResultCode.paymentPending);
      expect(result.message, const PaymentSheetStrings().paymentPending);
      expect(result.invoiceId, '90210');
      expect(launcher.launches, isEmpty);
    });

    testWidgets("says it in the words the app gave the sheet", (tester) async {
      final pending = await openSheet(
        tester,
        configuration(
            strings: const PaymentSheetStrings(paymentPending: 'Un instant.')),
      );

      await startACardCharge(tester);
      answerTheCharge(<String, Object?>{'success': false, 'pending': true});
      await pumpFrames(tester);

      expect((await pending).message, 'Un instant.');
    });

    testWidgets(
        'is a 409 failure on the charge, ended as held with no handover',
        (tester) async {
      final handovers = <FieldsError>[];
      final pending = await openSheet(
        tester,
        configuration(onHandover: handovers.add),
      );

      await startACardCharge(tester);
      failTheCharge(<String, Object?>{'code': 'payment_pending'});
      await pumpFrames(tester);

      expect((await pending).code, CheckoutResultCode.paymentPending);
      expect(handovers, isEmpty);
      expect(launcher.launches, isEmpty);
    });

    testWidgets('is held with the fallback off as well', (tester) async {
      final pending = await openSheet(
        tester,
        configuration(fallBackToHostedCheckout: false),
      );

      postToCard(<String, Object?>{'type': 'error', 'code': 'payment_pending'});
      await pumpFrames(tester);

      expect((await pending).code, CheckoutResultCode.paymentPending);
    });

    testWidgets('is the wallet page saying so on its own address',
        (tester) async {
      final pending = await openSheet(tester, configuration());

      walletSurface().changeUrl(page(walletPendingFragment));
      await pumpFrames(tester);

      final result = await pending;

      expect(result.code, CheckoutResultCode.paymentPending);
      expect(launcher.launches, isEmpty);
    });

    testWidgets('is the wallet charge ending as held once its charge was out',
        (tester) async {
      final pending = await openSheet(tester, configuration());
      final wallet = walletSurface();

      wallet.changeUrl(page('$walletPageFragmentPrefix$fieldsPageVersion'));
      wallet.changeUrl(page(walletChargingFragment));
      await pumpFrames(tester);
      wallet.changeUrl(page(walletPendingFragment));
      await pumpFrames(tester);

      expect((await pending).code, CheckoutResultCode.paymentPending);
    });

    testWidgets("is worded by the sheet when your server's saved card says it",
        (tester) async {
      final pending = await openSheet(
        tester,
        configuration(
          savedCards: const <SavedCard>[SavedCard(id: 'pm_1', last4: '7492')],
          chargeSavedCard: (_) async => const CheckoutResult(
            status: CheckoutStatus.notPaid,
            code: CheckoutResultCode.paymentPending,
            message: 'Pay again',
          ),
        ),
      );

      await tester.tap(find.text(r'Pay $97.42'));
      await pumpFrames(tester);

      final result = await pending;

      expect(result.code, CheckoutResultCode.paymentPending);
      expect(result.message, const PaymentSheetStrings().paymentPending);
    });

    testWidgets('is never reported paid, whatever status your server gave it',
        (tester) async {
      final pending = await openSheet(
        tester,
        configuration(
          savedCards: const <SavedCard>[SavedCard(id: 'pm_1', last4: '7492')],
          chargeSavedCard: (_) async => const CheckoutResult(
            status: CheckoutStatus.paid,
            code: CheckoutResultCode.paymentPending,
          ),
        ),
      );

      await tester.tap(find.text(r'Pay $97.42'));
      await pumpFrames(tester);

      final result = await pending;

      expect(result.status, CheckoutStatus.notPaid);
      expect(result.code, CheckoutResultCode.paymentPending);
    });

    testWidgets('stays held when the answer also carries an unpaid invoice',
        (tester) async {
      final pending = await openSheet(
        tester,
        configuration(
          savedCards: const <SavedCard>[SavedCard(id: 'pm_1', last4: '7492')],
          chargeSavedCard: (_) async => const CheckoutResult(
            status: CheckoutStatus.paid,
            code: CheckoutResultCode.paymentPending,
            invoiceStatus: 'PENDING',
          ),
        ),
      );

      await tester.tap(find.text(r'Pay $97.42'));
      await pumpFrames(tester);

      final result = await pending;

      expect(result.status, CheckoutStatus.notPaid);
      expect(result.code, CheckoutResultCode.paymentPending);
      expect(result.message, const PaymentSheetStrings().paymentPending);
    });
  });

  group('card payments paused for the merchant', () {
    testWidgets('ends the sheet saying so, with nothing handed over',
        (tester) async {
      final handovers = <FieldsError>[];
      final pending = await openSheet(
        tester,
        configuration(onHandover: handovers.add),
      );

      postToCard(
          <String, Object?>{'type': 'error', 'code': 'card_acceptance_paused'});
      await pumpFrames(tester);

      final result = await pending;

      expect(result.status, CheckoutStatus.notPaid);
      expect(result.code, CheckoutResultCode.cardAcceptancePaused);
      expect(result.message, const PaymentSheetStrings().cardPaymentsPaused);
      expect(handovers, isEmpty);
      expect(launcher.launches, isEmpty);
    });

    for (final fallBack in <bool>[true, false]) {
      testWidgets('does so with the fallback ${fallBack ? 'on' : 'off'}',
          (tester) async {
        final pending = await openSheet(
          tester,
          configuration(fallBackToHostedCheckout: fallBack),
        );

        postToCard(<String, Object?>{
          'type': 'error',
          'code': 'card_acceptance_paused',
        });
        await pumpFrames(tester);

        expect((await pending).code, CheckoutResultCode.cardAcceptancePaused);
        expect(launcher.launches, isEmpty);
      });
    }

    testWidgets('uses the words the app gave the sheet', (tester) async {
      final pending = await openSheet(
        tester,
        configuration(
          strings: const PaymentSheetStrings(cardPaymentsPaused: 'Pause.'),
        ),
      );

      postToCard(
          <String, Object?>{'type': 'error', 'code': 'card_acceptance_paused'});
      await pumpFrames(tester);

      expect((await pending).message, 'Pause.');
    });

    testWidgets('is the wallet page saying so, whether or not its button is up',
        (tester) async {
      final pending = await openSheet(tester, configuration());

      walletSurface().changeUrl(page(walletPausedFragment));
      await pumpFrames(tester);

      expect((await pending).code, CheckoutResultCode.cardAcceptancePaused);
      expect(launcher.launches, isEmpty);
    });

    testWidgets("ends as paused though the wallet's own sheet was open",
        (tester) async {
      final pending = await openSheet(tester, configuration());
      final wallet = walletSurface();

      wallet.changeUrl(page(walletChallengeFragment));
      await pumpFrames(tester);
      wallet.changeUrl(page(walletPausedFragment));
      await pumpFrames(tester);

      expect((await pending).code, CheckoutResultCode.cardAcceptancePaused);
    });

    Future<void> openTheWallet(WidgetTester tester) async {
      await tester.tapAt(tester.getCenter(find.byType(WalletSurface)));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
    }

    testWidgets('ends as paused after the wallet was opened and never answered',
        (tester) async {
      final pending = await openSheet(tester, configuration());

      await openTheWallet(tester);
      walletSurface().changeUrl(page(walletPausedFragment));
      await pumpFrames(tester);

      expect((await pending).code, CheckoutResultCode.cardAcceptancePaused);
    });

    testWidgets(
        "ends as paused after the wallet's charge mark, which the "
        'refusal came before', (tester) async {
      final pending = await openSheet(tester, configuration());
      final wallet = walletSurface();

      wallet.changeUrl(page(walletChargingFragment));
      await pumpFrames(tester);
      wallet.changeUrl(page(walletPausedFragment));
      await pumpFrames(tester);

      expect((await pending).code, CheckoutResultCode.cardAcceptancePaused);
    });

    testWidgets(
        'still ends unconfirmed when a paused mark follows a charge mark from '
        'a surface that had left', (tester) async {
      final answer = Completer<CheckoutResult>();
      final pending = await openSheet(
        tester,
        configuration(
          savedCards: const <SavedCard>[SavedCard(id: 'pm_1', last4: '7492')],
          chargeSavedCard: (_) => answer.future,
        ),
      );
      CheckoutResult? settled;

      unawaited(pending.then((result) => settled = result));

      final wallet = walletSurface();

      await tester.tap(find.text(r'Pay $97.42'));
      await pumpFrames(tester);
      wallet.changeUrl(page(walletChargingFragment));
      await pumpFrames(tester);
      wallet.changeUrl(page(walletPausedFragment));
      await pumpFrames(tester);
      answer.complete(const CheckoutResult(status: CheckoutStatus.notPaid));
      await pumpFrames(tester);

      expect(settled?.code, CheckoutResultCode.outcomeUnknown);
    });

    testWidgets('says nothing of a version once the surface has left',
        (tester) async {
      final calls = <String>[];
      final controllerCount = webView.controllers.length;

      await tester.pumpWidget(
        MaterialApp(
          home: WalletSurface(
            session: testFieldsSession(),
            pageUrl: testFieldsPageUrl,
            wallet: PaymentWallet.googlePay,
            returnUrl: testReturnUrl,
            onComplete: (_) {},
            onCharging: () => calls.add('charging'),
            onChargingAfterLeaving: () => calls.add('after leaving'),
            onChargingUnversioned: () => calls.add('unversioned'),
          ),
        ),
      );
      await tester.pump();

      final wallet = webView.controllers[controllerCount];

      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump();
      wallet.changeUrl(page(walletChargingFragment));
      await tester.pump();

      expect(calls, <String>['after leaving']);
    });

    testWidgets('ends as paused after the charge mark of an opened wallet',
        (tester) async {
      final pending = await openSheet(tester, configuration());
      final wallet = walletSurface();

      await openTheWallet(tester);
      wallet.changeUrl(page(walletChargingFragment));
      await pumpFrames(tester);
      wallet.changeUrl(page(walletPausedFragment));
      await pumpFrames(tester);

      expect((await pending).code, CheckoutResultCode.cardAcceptancePaused);
    });

    testWidgets(
        'starts no timer when a page finishes after the surface '
        'has gone', (tester) async {
      final pending = await openSheet(tester, configuration());
      final wallet = walletSurface();

      wallet.changeUrl(page(walletPausedFragment));
      await pumpFrames(tester);
      await pending;
      wallet.finishLoading();
    });
  });

  group('after a wallet the payer opened that never answered', () {
    Future<void> visitTheWallet(WidgetTester tester) async {
      await tester.tapAt(tester.getCenter(find.byType(WalletSurface)));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
    }

    for (final code in <String>['payment_pending', 'card_acceptance_paused']) {
      testWidgets('$code is unconfirmed, because the wallet can still charge',
          (tester) async {
        final pending = await openSheet(tester, configuration());

        await visitTheWallet(tester);
        await tester.pump(const Duration(seconds: 16));
        postToCard(<String, Object?>{'type': 'error', 'code': code});
        await pumpFrames(tester);

        expect((await pending).code, CheckoutResultCode.outcomeUnknown);
        expect(launcher.launches, isEmpty);
      });
    }
  });

  group('payment_refused, an attempt refused before 3-D Secure began', () {
    testWidgets('is a retry on the same form, in the failure message',
        (tester) async {
      await openSheet(tester, configuration());
      await startACardCharge(tester);
      failTheCharge(<String, Object?>{
        'code': 'payment_refused',
        'message': 'Not accepted.',
      });
      await pumpFrames(tester);

      expect(find.text('Not accepted.'), findsOneWidget);
      expect(launcher.launches, isEmpty);
    });
  });

  group('a failure kept while another payment is in flight', () {
    Future<(Future<CheckoutResult>, Completer<CheckoutResult>)> savedCard(
      WidgetTester tester,
    ) async {
      final answer = Completer<CheckoutResult>();
      final pending = await openSheet(
        tester,
        configuration(
          savedCards: const <SavedCard>[SavedCard(id: 'pm_1', last4: '7492')],
          chargeSavedCard: (_) => answer.future,
        ),
      );

      await tester.tap(find.text(r'Pay $97.42'));
      await pumpFrames(tester);

      return (pending, answer);
    }

    testWidgets('ends as held once the saved card is declined', (tester) async {
      final (pending, answer) = await savedCard(tester);

      postToCard(<String, Object?>{'type': 'error', 'code': 'payment_pending'});
      await pumpFrames(tester);
      answer.complete(const CheckoutResult(status: CheckoutStatus.notPaid));
      await pumpFrames(tester);

      expect((await pending).code, CheckoutResultCode.paymentPending);
    });

    testWidgets('ends as paused once the saved card is declined',
        (tester) async {
      final (pending, answer) = await savedCard(tester);

      postToCard(
          <String, Object?>{'type': 'error', 'code': 'card_acceptance_paused'});
      await pumpFrames(tester);
      answer.complete(const CheckoutResult(status: CheckoutStatus.notPaid));
      await pumpFrames(tester);

      expect((await pending).code, CheckoutResultCode.cardAcceptancePaused);
    });

    /// A failure that said the invoice was already paid is judged by the rule every failure is
    /// judged by, so the hosted checkout, which says nothing was charged, is never offered for
    /// a payment something has already paid.
    testWidgets('is unconfirmed when it said the invoice was already paid',
        (tester) async {
      final (pending, answer) = await savedCard(tester);

      postToCard(<String, Object?>{'type': 'error', 'code': 'already_paid'});
      await pumpFrames(tester);
      answer.complete(const CheckoutResult(status: CheckoutStatus.notPaid));
      await pumpFrames(tester);

      expect((await pending).code, CheckoutResultCode.outcomeUnknown);
      expect(launcher.launches, isEmpty);
    });

    testWidgets('hands the payer over for a failure that is only about the box',
        (tester) async {
      final (pending, answer) = await savedCard(tester);

      postToCard(<String, Object?>{'type': 'error', 'code': 'session_invalid'});
      await pumpFrames(tester);
      answer.complete(const CheckoutResult(status: CheckoutStatus.notPaid));
      await pumpFrames(tester);
      await pumpFrames(tester);
      unawaited(pending);

      expect(launcher.launches.single.$1, testCheckoutUrl);
    });
  });

  group('a page that does not speak this package protocol', () {
    testWidgets('is refused when it states no version on ready',
        (tester) async {
      final handovers = <FieldsError>[];
      await openSheet(tester, configuration(onHandover: handovers.add));

      postToCard(
        <String, Object?>{
          'type': 'ready',
          'amountMinor': 9742,
          'currency': 'USD',
        },
        asCurrentPage: false,
      );
      await pumpFrames(tester);
      await pumpFrames(tester);

      expect(handovers.single.failure, FieldsFailure.pageOutdated);
    });

    testWidgets('is refused when it states an older version', (tester) async {
      final handovers = <FieldsError>[];
      await openSheet(tester, configuration(onHandover: handovers.add));

      postToCard(<String, Object?>{
        'type': 'ready',
        'pageVersion': fieldsPageVersion - 1,
        'amountMinor': 9742,
        'currency': 'USD',
      });
      await pumpFrames(tester);
      await pumpFrames(tester);

      expect(handovers.single.failure, FieldsFailure.pageOutdated);
    });

    testWidgets('is taken when it states a newer version', (tester) async {
      final handovers = <FieldsError>[];
      await openSheet(tester, configuration(onHandover: handovers.add));

      postToCard(<String, Object?>{
        'type': 'ready',
        'pageVersion': fieldsPageVersion + 1,
        'amountMinor': 9742,
        'currency': 'USD',
      });
      await pumpFrames(tester);

      expect(handovers, isEmpty);
    });

    testWidgets(
        'ends unconfirmed when it answers a charge without saying whether '
        'the bank answered', (tester) async {
      final pending = await openSheet(tester, configuration());

      await startACardCharge(tester);
      answerTheCharge(
        <String, Object?>{'success': false, 'message': 'Declined'},
        asCurrentPage: false,
      );
      await pumpFrames(tester);

      expect((await pending).code, CheckoutResultCode.outcomeUnknown);
      expect(launcher.launches, isEmpty);
    });

    testWidgets('passes an answer that says the bank did not hold it',
        (tester) async {
      await openSheet(tester, configuration());

      await startACardCharge(tester);
      answerTheCharge(<String, Object?>{
        'success': false,
        'pending': false,
        'message': 'Card declined',
      });
      await pumpFrames(tester);

      expect(find.text('Card declined'), findsOneWidget);
    });
  });

  group('the wallet page version', () {
    testWidgets('is refused when it states nothing a while after it loaded',
        (tester) async {
      final handovers = <FieldsError>[];

      await openSheet(tester, configuration(onHandover: handovers.add));
      walletSurface().finishLoading();
      await tester.pump(walletVersionWait - const Duration(milliseconds: 1));

      expect(handovers, isEmpty);

      await tester.pump(const Duration(milliseconds: 1));
      await pumpFrames(tester);

      expect(handovers.single.failure, FieldsFailure.pageOutdated);
    });

    testWidgets('is taken when it states the current version', (tester) async {
      final handovers = <FieldsError>[];

      await openSheet(tester, configuration(onHandover: handovers.add));
      walletSurface()
          .changeUrl(page('$walletPageFragmentPrefix$fieldsPageVersion'));
      walletSurface().finishLoading();
      await tester.pump(walletVersionWait * 2);

      expect(handovers, isEmpty);
    });

    testWidgets('is refused at once when it states an older one',
        (tester) async {
      final handovers = <FieldsError>[];

      await openSheet(tester, configuration(onHandover: handovers.add));
      walletSurface().changeUrl(page('${walletPageFragmentPrefix}1'));
      await pumpFrames(tester);
      await pumpFrames(tester);

      expect(handovers.single.failure, FieldsFailure.pageOutdated);
    });

    testWidgets('is refused when what it states is not a number',
        (tester) async {
      final handovers = <FieldsError>[];

      await openSheet(tester, configuration(onHandover: handovers.add));
      walletSurface().changeUrl(page('${walletPageFragmentPrefix}x'));
      await pumpFrames(tester);
      await pumpFrames(tester);

      expect(handovers.single.failure, FieldsFailure.pageOutdated);
    });

    testWidgets('is reported when the only version stated came from elsewhere',
        (tester) async {
      final handovers = <FieldsError>[];

      await openSheet(tester, configuration(onHandover: handovers.add));
      walletSurface().changeUrl(
        'https://elsewhere.example.net/#$walletPageFragmentPrefix$fieldsPageVersion',
      );
      walletSurface().finishLoading();
      await tester.pump(walletVersionWait);
      await pumpFrames(tester);

      expect(handovers.single.failure, FieldsFailure.pageOutdated);
    });

    testWidgets('is not reported once the charge is out', (tester) async {
      final handovers = <FieldsError>[];

      await openSheet(tester, configuration(onHandover: handovers.add));
      final wallet = walletSurface();

      wallet.finishLoading();
      wallet.changeUrl(page(walletChargingFragment));
      await tester.pump(walletVersionWait);

      expect(handovers, isEmpty);
    });

    testWidgets('waits once, however many times the page loads',
        (tester) async {
      final handovers = <FieldsError>[];

      await openSheet(tester, configuration(onHandover: handovers.add));
      final wallet = walletSurface();

      wallet.finishLoading();
      wallet.finishLoading();
      await tester.pump(walletVersionWait * 3);
      await pumpFrames(tester);

      expect(handovers, hasLength(1));
    });
  });

  /*
   * A page that states no version reads a held payment as a decline. When its charge mark
   * lands inside the wait for a version it is not refused as outdated, so the sheet must not
   * trust a decline from it. A page that stated the version keeps its retry.
   */
  group('a charge from a page that had stated no version', () {
    final declined = returnLink('success=0&invoice_id=90210&message=Declined');
    final paid = returnLink('success=1&invoice_id=90210&invoice_status=PAID');

    Future<void> chargeInsideTheWait(
      WidgetTester tester, {
      required bool versionFirst,
    }) async {
      final wallet = walletSurface();

      if (versionFirst) {
        wallet.changeUrl(page('$walletPageFragmentPrefix$fieldsPageVersion'));
      }

      wallet.finishLoading();
      await tester.pump(walletVersionWait - const Duration(seconds: 1));
      wallet.changeUrl(page(walletChargingFragment));
    }

    testWidgets('settles a decline as outcome unknown and never retries',
        (tester) async {
      declareHostAppSchemes(const <String>['myapp']);
      final handovers = <FieldsError>[];

      final pending =
          await openSheet(tester, configuration(onHandover: handovers.add));
      final wallet = walletSurface();

      CheckoutResult? settled;

      unawaited(pending.then((result) => settled = result));

      await chargeInsideTheWait(tester, versionFirst: false);
      await wallet.navigate(declined);
      await tester.pump(walletVersionWait);
      await pumpFrames(tester);

      expect(settled?.code, CheckoutResultCode.outcomeUnknown);
      expect(handovers, isEmpty);
    });

    testWidgets('keeps today\'s retry on a page that stated the version',
        (tester) async {
      declareHostAppSchemes(const <String>['myapp']);

      await openSheet(tester, configuration());
      final first = walletSurface();

      await chargeInsideTheWait(tester, versionFirst: true);
      await first.navigate(declined);
      await pumpFrames(tester);

      expect(walletSurface(), isNot(same(first)));
    });

    testWidgets('judges a paid answer as it always did', (tester) async {
      declareHostAppSchemes(const <String>['myapp']);

      final pending = await openSheet(tester, configuration());
      CheckoutResult? settled;

      unawaited(pending.then((result) => settled = result));

      await chargeInsideTheWait(tester, versionFirst: false);
      await walletSurface().navigate(paid);
      await pumpFrames(tester);

      expect(settled?.status, CheckoutStatus.paid);
    });
  });

  group('a mark on an address from another origin', () {
    const elsewhere = 'https://elsewhere.example.net/page.html';

    for (final mark in <String>[
      walletChargingFragment,
      walletPendingFragment,
      walletPausedFragment,
      walletUnavailableFragment,
      walletChallengeFragment,
      walletChallengeEndedFragment,
    ]) {
      testWidgets('is not read as $mark', (tester) async {
        final handovers = <FieldsError>[];
        var settled = false;
        final pending =
            await openSheet(tester, configuration(onHandover: handovers.add));

        unawaited(pending.then((_) => settled = true));
        walletSurface().changeUrl('$elsewhere#$mark');
        await pumpFrames(tester);

        expect(settled, isFalse);
        expect(handovers, isEmpty);
        expect(find.text(r'Pay $97.42'), findsOneWidget);
        expect(
            find.byKey(const ValueKey<String>('wallet-row')), findsOneWidget);
      });
    }

    testWidgets("is not read off GetPayIn's own page either", (tester) async {
      var settled = false;
      final pending = await openSheet(tester, configuration());

      unawaited(pending.then((_) => settled = true));
      walletSurface()
          .changeUrl('https://pay.example.com/checkout/abc#paylink-charging');
      await pumpFrames(tester);

      expect(settled, isFalse);
    });

    testWidgets('does not stop the registered origin from being read after it',
        (tester) async {
      final pending = await openSheet(tester, configuration());
      final wallet = walletSurface();

      wallet.changeUrl('$elsewhere#$walletPausedFragment');
      wallet.changeUrl(page(walletPausedFragment));
      await pumpFrames(tester);

      expect((await pending).code, CheckoutResultCode.cardAcceptancePaused);
    });
  });

  group('an expected return state', () {
    const state = 'k3-9_Zq';
    final paid = returnLink('success=1&invoice_id=90210&invoice_status=PAID');

    testWidgets('refuses a paid card answer whose link carries none',
        (tester) async {
      final pending =
          await openSheet(tester, configuration(expectedReturnState: state));

      await startACardCharge(tester);
      answerTheCharge(<String, Object?>{
        'success': true,
        'invoiceId': 90210,
        'paidStatus': 'PAID',
        'returnUrl': paid,
      });
      await pumpFrames(tester);

      final result = await pending;

      expect(result.status, CheckoutStatus.notPaid);
      expect(result.code, CheckoutResultCode.wrongReturnState);
    });

    testWidgets('takes a paid card answer whose link carries it',
        (tester) async {
      final pending =
          await openSheet(tester, configuration(expectedReturnState: state));

      await startACardCharge(tester);
      answerTheCharge(<String, Object?>{
        'success': true,
        'invoiceId': 90210,
        'paidStatus': 'PAID',
        'returnUrl': '$paid&state=$state',
      });
      await pumpFrames(tester);

      expect((await pending).status, CheckoutStatus.paid);
    });

    testWidgets(
        'reports a paid wallet link as unconfirmed after a success=1 one',
        (tester) async {
      declareHostAppSchemes(const <String>['myapp']);

      final pending =
          await openSheet(tester, configuration(expectedReturnState: state));
      final wallet = walletSurface();

      await wallet.navigate(paid);
      await wallet.navigate('$paid&state=$state');
      await pumpFrames(tester);

      final result = await pending;

      expect(result.status, CheckoutStatus.notPaid);
      expect(result.code, CheckoutResultCode.outcomeUnknown);
    });

    testWidgets('passes over a wallet link that does not carry it',
        (tester) async {
      declareHostAppSchemes(const <String>['myapp']);

      var settled = false;
      final pending =
          await openSheet(tester, configuration(expectedReturnState: state));
      final wallet = walletSurface();

      unawaited(pending.then((_) => settled = true));
      await wallet.navigate(paid.replaceFirst('success=1', 'success=0'));
      await pumpFrames(tester);

      expect(settled, isFalse);

      await wallet.navigate('$paid&state=$state');
      await pumpFrames(tester);

      expect((await pending).status, CheckoutStatus.paid);
    });

    testWidgets('is refused by show when the server would never accept it',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));

      final context = tester.element(find.byType(SizedBox));

      await expectLater(
        GetPayInPaymentSheet.show(
          context,
          configuration(expectedReturnState: 'has space'),
        ),
        throwsA(isA<GetPayInConfigError>()),
      );
    });

    test('is held to the hosted fallback as well', () {
      expect(
        configuration(expectedReturnState: state)
            .hostedOptions
            .expectedReturnState,
        state,
      );
    });
  });

  group('the protocol messages', () {
    test('reads whether the bank answered, and leaves it out when unstated',
        () {
      final held = parseFieldsEvent(
        '{"type":"payment","success":false,"pending":true,"invoiceId":4512}',
      )! as FieldsPayment;
      final unstated = parseFieldsEvent('{"type":"payment","success":false}')!
          as FieldsPayment;
      final text = parseFieldsEvent(
        '{"type":"payment","success":false,"pending":"yes"}',
      )! as FieldsPayment;

      expect(held.pending, isTrue);
      expect(unstated.pending, isNull);
      expect(text.pending, isNull);
    });

    test('reads the version a ready message states', () {
      FieldsReady ready(String raw) => parseFieldsEvent(raw)! as FieldsReady;

      expect(
        ready('{"type":"ready","pageVersion":2,"amountMinor":5,"currency":"USD"}')
            .pageVersion,
        2,
      );
      expect(
        ready('{"type":"ready","amountMinor":5,"currency":"USD"}').pageVersion,
        isNull,
      );
      expect(
        ready('{"type":"ready","pageVersion":"2","amountMinor":5,"currency":"USD"}')
            .pageVersion,
        isNull,
      );
    });

    test('describes a held payment as held, never as declined', () {
      expect(
        describeFieldsEvent(const FieldsPayment(success: false, pending: true)),
        'payment held',
      );
      expect(
        describeFieldsEvent(
            const FieldsPayment(success: false, pending: false)),
        'payment declined',
      );
    });

    test('makes a result of its own for a held payment, whatever the link says',
        () {
      final result = resultFromPayment(
        FieldsPayment(
          success: false,
          pending: true,
          message: 'Try another card.',
          invoiceId: 4512,
          returnUrl: returnLink('success=0&invoice_id=4512'),
        ),
      );

      expect(
        result,
        CheckoutResult(
          status: CheckoutStatus.notPaid,
          code: CheckoutResultCode.paymentPending,
          message: const PaymentSheetStrings().paymentPending,
          invoiceId: '4512',
        ),
      );
    });

    test('says it in the words given', () {
      final result = resultFromPayment(
        const FieldsPayment(success: false, pending: true),
        strings: const PaymentSheetStrings(paymentPending: 'Un instant.'),
      );

      expect(result.message, 'Un instant.');
    });
  });

  group('the new failure codes', () {
    test('are read by name, and not as unknown', () {
      expect(FieldsFailure.fromCode('payment_pending'),
          FieldsFailure.paymentPending);
      expect(FieldsFailure.fromCode('payment_refused'),
          FieldsFailure.paymentRefused);
      expect(FieldsFailure.fromCode('card_acceptance_paused'),
          FieldsFailure.cardAcceptancePaused);
    });

    test('never send the payer to the hosted checkout', () {
      expect(FieldsFailure.paymentPending.sendsPayerToHostedCheckout, isFalse);
      expect(FieldsFailure.cardAcceptancePaused.sendsPayerToHostedCheckout,
          isFalse);
      expect(FieldsFailure.paymentRefused.sendsPayerToHostedCheckout, isFalse);
    });

    test('say which of them stop the fields', () {
      expect(FieldsFailure.paymentPending.fatal, isTrue);
      expect(FieldsFailure.cardAcceptancePaused.fatal, isTrue);
      expect(FieldsFailure.paymentRefused.fatal, isFalse);
    });

    test('leave a code it does not know fatal, as before', () {
      expect(FieldsFailure.fromCode('something_new'), FieldsFailure.unknown);
      expect(FieldsFailure.unknown.sendsPayerToHostedCheckout, isTrue);
    });
  });
}
