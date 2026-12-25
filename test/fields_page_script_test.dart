@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';

import 'support/fields_page_runner.dart';

/*
 * The card page is JavaScript the integrator hosts, and its rules are the sheet's rules: what
 * it puts on a message is what the sheet trusts. These run the page's own script under Node,
 * so they check what it does rather than what its text says.
 */
void main() {
  const started = '''
host.start({
  clientToken: 'tok',
  sdkUrl: 'https://pay.example.com/sdk/paylink-fields-v1.js',
  pageKey: 'key'
});
await tick();
await tick();
await tick();
''';

  Iterable<Map<String, Object?>> errors(List<Map<String, Object?>> posted) =>
      posted.where((message) => message['type'] == 'error');

  group('a charge', skip: skipWithoutNode, () {
    test('ends with its own code, even after another charge started', () async {
      final posted = await runFieldsPage('''
$started
host.pay({ attempt: 'first' });
await tick();
host.pay({ attempt: 'second' });
await tick();
sdk.pays[0].reject({ code: 'authentication_failed', message: 'late' });
await tick();
''');

      expect(
        errors(posted).single['attempt'],
        'first',
        reason: "the first charge's failure must not end the second one",
      );
    });

    test('answers with its own code', () async {
      final posted = await runFieldsPage('''
$started
host.pay({ attempt: 'first' });
await tick();
sdk.pays[0].resolve({ success: true, invoiceId: 90210, paidStatus: 'PAID' });
await tick();
''');

      expect(
        posted
            .singleWhere((message) => message['type'] == 'payment')['attempt'],
        'first',
      );
    });

    test('is not ended by an error the SDK reports on its own', () async {
      final posted = await runFieldsPage('''
$started
host.pay({ attempt: 'first' });
await tick();
sdk.handlers.error({ code: 'card_invalid', message: 'event' });
await tick();
''');

      expect(
        errors(posted).single.containsKey('attempt'),
        isFalse,
        reason: 'only the charge itself may say how the charge ended',
      );
    });
  });

  group('the wallet page', skip: skipWithoutNode, () {
    const reportAddress = '''
process.stdout.write(JSON.stringify({ type: 'address', hash: location.hash }) + '\\n');
''';

    String? addressAfter(List<Map<String, Object?>> posted) =>
        posted.singleWhere((message) => message['type'] == 'address')['hash']
            as String?;

    test('says on its address that it refused the SDK it was sent', () async {
      final posted = await runFieldsPage(
        'await tick();\n$reportAddress',
        hash: '#t=tok&s=https%3A%2F%2Fevil.example%2Fsdk.js&w=googlepay',
      );

      expect(addressAfter(posted), 'paylink-wallet-unavailable');
    });

    test('says so when the wallet cannot be shown', () async {
      final posted = await runFieldsPage(
        '''
await tick();
await tick();
await tick();
sdk.handlers.walleterror({ message: 'no wallet on this phone' });
$reportAddress''',
        hash:
            '#t=tok&s=https%3A%2F%2Fpay.example.com%2Fsdk%2Fpaylink-fields-v1.js'
            '&w=googlepay',
      );

      expect(addressAfter(posted), 'paylink-wallet-unavailable');
    });

    test('says nothing of a wallet error once its button is up', () async {
      final posted = await runFieldsPage(
        '''
await tick();
await tick();
await tick();
sdk.handlers.walletready({ paymentTypes: ['GOOGLEPAY'] });
sdk.handlers.walleterror({ message: 'the payer closed the wallet' });
$reportAddress''',
        hash:
            '#t=tok&s=https%3A%2F%2Fpay.example.com%2Fsdk%2Fpaylink-fields-v1.js'
            '&w=googlepay',
      );

      expect(addressAfter(posted), isNot('paylink-wallet-unavailable'));
    });

    /*
     * A wallet payment can get the issuer's 3-D Secure check, which GetPayIn's SDK draws over
     * the whole page. The wallet row is a button's height, so the page says on its address
     * when the check is up and when it has gone, and the host makes room for it.
     */
    group('with a bank check', () {
      const walletHash =
          '#t=tok&s=https%3A%2F%2Fpay.example.com%2Fsdk%2Fpaylink-fields-v1.js'
          '&w=googlepay';
      const buttonUp = '''
await tick();
await tick();
await tick();
sdk.handlers.walletready({ paymentTypes: ['GOOGLEPAY'] });
''';

      test('says on its address when the check is up', () async {
        final posted = await runFieldsPage(
          "${buttonUp}sdk.handlers.authenticating({ stage: 'challenge' });\n"
          '$reportAddress',
          hash: walletHash,
        );

        expect(addressAfter(posted), 'paylink-challenge');
      });

      test('says on its address when the check ends with no charge', () async {
        final posted = await runFieldsPage(
          "${buttonUp}sdk.handlers.authenticating({ stage: 'challenge' });\n"
          "sdk.handlers.walleterror({ message: 'verification not completed' });\n"
          '$reportAddress',
          hash: walletHash,
        );

        expect(addressAfter(posted), 'paylink-challenge-ended');
      });

      test('marks its charge once the check is passed', () async {
        final posted = await runFieldsPage(
          "${buttonUp}sdk.handlers.authenticating({ stage: 'challenge' });\n"
          'sdk.handlers.charging();\n'
          '$reportAddress',
          hash: walletHash,
        );

        expect(addressAfter(posted), 'paylink-charging');
      });

      test('says nothing when the bank asked for no check', () async {
        final posted = await runFieldsPage(
          "${buttonUp}sdk.handlers.authenticating({ stage: 'setup' });\n"
          "sdk.handlers.walleterror({ message: 'the payer closed the wallet' });\n"
          '$reportAddress',
          hash: walletHash,
        );

        expect(addressAfter(posted), 'paylink-page-2');
      });
    });

    test('leaves the card page alone, which has no wallet to start', () async {
      final posted = await runFieldsPage('await tick();\n$reportAddress');

      expect(addressAfter(posted), '');
    });
  });

  /*
   * The wallet page has no channel, so everything it tells the host is written on its own
   * address. These read every mark in order, because the last one alone cannot tell a mark
   * that is written from one that is overwritten at once.
   */
  group('the wallet page, run', skip: skipWithoutNode, () {
    const walletHash =
        '#t=tok&s=https%3A%2F%2Fpay.example.com%2Fsdk%2Fpaylink-fields-v1.js'
        '&w=APPLEPAY';
    const started = 'await tick();\nawait tick();\nawait tick();\n';

    Future<Map<String, Object?>> run(String scenario, {String? hash}) async {
      final posted = await runFieldsPage(
        '$started$scenario\nreportRun();',
        hash: hash ?? walletHash,
      );

      return posted.singleWhere((message) => message['type'] == 'run');
    }

    List<Object?> marksAfterVersion(Map<String, Object?> report) =>
        (report['marks']! as List<Object?>).skip(1).toList();

    test('states its version as soon as it has read its token', () async {
      final report = await run('');

      expect((report['marks']! as List<Object?>).first, 'paylink-page-2');
    });

    test('states no version when it was started with no token', () async {
      final report = await run('', hash: '#w=APPLEPAY');

      expect(report['marks'], isEmpty);
    });

    test('states its version before it says it cannot show the wallet',
        () async {
      final report = await run('',
          hash: '#t=tok&w=APPLEPAY&s=https%3A%2F%2Fevil.example%2Fsdk.js');

      expect(report['marks'],
          <String>['paylink-page-2', 'paylink-wallet-unavailable']);
    });

    test(
        'says a 409 the bank has not answered is held, not that the wallet '
        'is gone', () async {
      final report = await run(
          "sdk.handlers.error({ code: 'payment_pending', message: 'Held.' });");

      expect(marksAfterVersion(report), <String>['paylink-pending']);
    });

    test('says card payments paused is paused, not that the wallet is gone',
        () async {
      final report = await run(
          "sdk.handlers.error({ code: 'card_acceptance_paused', message: 'Paused.' });");

      expect(marksAfterVersion(report), <String>['paylink-paused']);
    });

    test('says card payments paused is paused even once the button is up',
        () async {
      final report = await run(
        "sdk.handlers.walletready({ paymentTypes: ['APPLEPAY'] });\n"
        "sdk.handlers.error({ code: 'card_acceptance_paused' });",
      );

      expect(marksAfterVersion(report), <String>['paylink-paused']);
    });

    test('ends a check that was up when card payments turned out paused',
        () async {
      final report = await run(
        "sdk.handlers.authenticating({ stage: 'challenge' });\n"
        "sdk.handlers.error({ code: 'card_acceptance_paused' });",
      );

      expect(marksAfterVersion(report),
          <String>['paylink-challenge', 'paylink-paused']);
    });

    test(
        'says any other failure before the button is up is a wallet that '
        'cannot be shown', () async {
      final report = await run("sdk.handlers.error({ code: 'expired' });");

      expect(marksAfterVersion(report), <String>['paylink-wallet-unavailable']);
    });

    test('keeps the button once it is up, whatever one attempt fails with',
        () async {
      final report = await run(
        "sdk.handlers.walletready({ paymentTypes: ['APPLEPAY'] });\n"
        "sdk.handlers.error({ code: 'expired' });",
      );

      expect(marksAfterVersion(report), isEmpty);
    });

    test(
        'says a held wallet charge is held, rather than going to the return '
        'link', () async {
      final report = await run(
        "sdk.handlers.success({ pending: true, returnUrl: 'myapp://payment-return?success=0' });",
      );

      expect(marksAfterVersion(report), <String>['paylink-pending']);
      expect(report['navigations'], isEmpty);
    });

    test('goes to the return link when a wallet charge is answered', () async {
      final report = await run(
        "sdk.handlers.success({ returnUrl: 'myapp://payment-return?success=1&invoice_id=4512' });\n"
        "sdk.handlers.declined({ returnUrl: 'myapp://payment-return?success=0&invoice_id=4512' });",
      );

      expect(report['navigations'], <String>[
        'myapp://payment-return?success=1&invoice_id=4512',
        'myapp://payment-return?success=0&invoice_id=4512',
      ]);
    });

    test('goes nowhere when a wallet charge is answered with no return link',
        () async {
      final report = await run(
        'sdk.handlers.success({});\nsdk.handlers.declined(undefined);',
      );

      expect(report['navigations'], isEmpty);
      expect(marksAfterVersion(report), isEmpty);
    });
  });

  group('the card page, run', skip: skipWithoutNode, () {
    test('states its version, and its key, on ready', () async {
      final posted = await runFieldsPage(started);

      expect(
        posted.singleWhere((message) => message['type'] == 'ready'),
        <String, Object?>{
          'type': 'ready',
          'pageVersion': 2,
          'amountMinor': 9742,
          'currency': 'USD',
          'pageKey': 'key',
        },
      );
    });

    test('says on every payment whether the bank answered, false included',
        () async {
      final held = await runFieldsPage('''
$started
host.pay({ attempt: 'a1' });
await tick();
sdk.pays[0].resolve({ success: false, pending: true });
await tick();
''');
      final declined = await runFieldsPage('''
$started
host.pay({ attempt: 'a1' });
await tick();
sdk.pays[0].resolve({ success: false });
await tick();
''');

      final heldPayment =
          held.singleWhere((message) => message['type'] == 'payment');
      final declinedPayment =
          declined.singleWhere((message) => message['type'] == 'payment');

      expect(heldPayment['pending'], isTrue);
      expect(heldPayment['attempt'], 'a1');
      expect(declinedPayment['pending'], isFalse);
    });

    test('answers a charge that threw with the code the charge was sent with',
        () async {
      final posted = await runFieldsPage('''
$started
host.pay({ attempt: 'a7' });
await tick();
var held = new Error('Held.');
held.code = 'payment_pending';
sdk.pays[0].reject(held);
await tick();
reportRun();
''');
      final error = errors(posted).single;

      expect(error['code'], 'payment_pending');
      expect(error['attempt'], 'a7');
      expect(posted.last['marks'], isEmpty);
    });
  });

  test('fails a charge asked for before its fields are up',
      skip: skipWithoutNode, () async {
    final posted = await runFieldsPage('''
host.pay({ attempt: 'first' });
await tick();
''');

    expect(
      errors(posted).single['attempt'],
      'first',
      reason: 'a page that says nothing leaves the sheet waiting for good',
    );
  });

  test('puts the key it was handed on every message', skip: skipWithoutNode,
      () async {
    final posted = await runFieldsPage('''
$started
sdk.handlers.charging();
host.pay({ attempt: 'first' });
await tick();
sdk.pays[0].resolve({ success: false, message: 'Declined' });
await tick();
''');

    expect(posted, isNotEmpty);
    expect(posted.map((message) => message['pageKey']), everyElement('key'));
  });
}
