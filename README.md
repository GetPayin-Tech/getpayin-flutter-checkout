# getpayin_checkout

Take Apple Pay, Google Pay and card payments in your Flutter app.

The GetPayIn checkout opens inside your app, under your own top bar, with no browser bar in
sight. When you would rather it looked like part of the app, the same payment runs on a
sheet you draw yourself.

| Phone                                    | Where the checkout opens  | Payment methods  |
| ---------------------------------------- | ------------------------- | ---------------- |
| iPhone                                   | Your app's own screen     | Apple Pay, card  |
| Android, after Google approves your app  | Your app's own screen     | Google Pay, card |
| Android, before Google approves your app | The phone's browser sheet | Google Pay, card |

Google Pay is not offered on iPhone: Google allows it only in Safari, never inside an app.

The package holds no secret and signs nothing. Your server creates the payment and confirms
it. The app shows the checkout and reports what came back.

## Install

```bash
flutter pub add getpayin_checkout
```

Then rebuild. The web view is native code, so a hot reload will not pick it up. For a
version not on pub.dev yet, [Setup](doc/setup.md#install) shows the git dependency.

You also need three things in place before a payment can work: a GetPayIn integration of
type **Mobile App**, your app's URL scheme declared in `AndroidManifest.xml` and
`Info.plist`, and a server that creates and confirms payments.
[Setup](doc/setup.md) covers all three.

## Quick start

Declare the schemes your app answers to, and mount the provider once.

```dart
import 'package:flutter/material.dart';
import 'package:getpayin_checkout/getpayin_checkout.dart';

/// Declares every scheme this app answers to, before anything can be paid for.
///
/// The checkout refuses all of them, so a page inside it cannot reach the app's own
/// deep-link routes.
void main() {
  declareHostAppSchemes(const ['myapp']);
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(home: GetPayInProvider(child: const ShopPage()));
  }
}
```

Then take a payment.

```dart
/// Takes one payment, and has your server confirm it.
///
/// `createPayment` is your own server calling `POST /api/v2/integration/init`, which hands
/// back `checkout_url` and the invoice id. `returnUrl` has to match the integration's
/// Mobile App Return Scheme, `expectedInvoiceId` ties the result to this checkout,
/// `expectedReturnState` is the `return_state` your server sent on `/init`, and
/// `googlePayInApp` stays false until Google has approved the app. The order is confirmed on
/// your server with the invoice id your server created.
Future<void> pay(Order order) async {
  final payment = await myApi.createPayment(order);

  final result = await GetPayInCheckout.open(
    payment.checkoutUrl,
    OpenCheckoutOptions(
      returnUrl: 'myapp://payment-return',
      expectedInvoiceId: payment.invoiceId,
      expectedReturnState: payment.returnState,
      googlePayInApp: false,
    ),
  );

  if (result.status == CheckoutStatus.paid) {
    await myApi.confirmPayment(payment.invoiceId);
  }
}
```

`result.status` is `paid`, `notPaid` or `cancelled`. Pass `expectedInvoiceId` whenever your
server gave you one: left null, the checkout falls back to the invoice its own
`checkout_url` names, which is the same invoice by a shorter route. A `notPaid` the package decided for itself carries a `code`, which a genuine
decline does not. See [Taking payments](doc/taking-payments.md#code-on-a-notpaid). Pass
`expectedReturnState` as well, with the `return_state` your server sent on `/init`, to have
the app refuse a link it did not ask for; see
[Refusing a link your app did not ask for](doc/taking-payments.md#refusing-a-link-your-app-did-not-ask-for).

> **The result in the app is not proof of payment.** Your return scheme is public, so
> anything on the phone can open your app with a link of its choosing. Confirm the `invoice.paid` webhook on your
> server before you deliver the order. The [Security model](doc/security.md) explains what
> the package does on its side, and why it is not enough on its own.

Using `go_router`? Add one redirect, or payers land on an unmatched route after paying.
See [Setup](doc/setup.md#go_router).

## A sheet of your own

The same payment, drawn as a payment sheet in your app: a wallet button, the payer's saved
cards, a card form, one pay button.

```dart
final session = PayLinkFieldsSession.fromInit(payment.data);

// No session means hosted card fields are off for this company: the same payment is
// taken on the hosted checkout instead.
final result = session == null
    ? await GetPayInCheckout.open(
        payment.checkoutUrl,
        OpenCheckoutOptions(
          returnUrl: 'myapp://payment-return',
          expectedInvoiceId: payment.invoiceId,
          expectedReturnState: payment.returnState,
        ),
      )
    : await GetPayInPaymentSheet.show(
        context,
        PaymentSheetConfiguration(
          session: session,
          fieldsPageUrl: 'https://shop.example.com/paylink-fields.html',
          returnUrl: 'myapp://payment-return',
          expectedReturnState: payment.returnState,
          amountLabel: r'$97.42',
          wallets: const [PaymentWallet.applePay, PaymentWallet.googlePay],
        ),
      );
```

The card number and security code are still rendered by the gateway, so they never reach
your app. In exchange it asks for more: hosted card fields enabled on your account, a
registered origin, one page hosted there, and PCI SAQ A-EP rather than SAQ A.
[The payment sheet](doc/payment-sheet.md) covers all of it, including the fallback to the
hosted checkout when the fields cannot run.

## Saving a card

`GetPayInCheckout.saveCard` vaults a card for next time. A save is not a payment and is not
read as one: the run authorises a single unit of currency to prove the card is live, then
releases it. The token lands on your server with the `card_token.created` webhook and is
not in the result the app gets. See [Saving a card](doc/saving-a-card.md).

## Documentation

| Guide                                      | What is in it                                                                              |
| ------------------------------------------ | ------------------------------------------------------------------------------------------ |
| [Setup](doc/setup.md)                      | Prerequisites, install, the provider, routing, and the iOS and Android configuration.      |
| [Taking payments](doc/taking-payments.md)  | Opening a checkout, reading the result, confirming it, retries, and using your own screen. |
| [The payment sheet](doc/payment-sheet.md)  | The checkout as a sheet in your app, on GetPayIn's hosted card fields.                     |
| [Saving a card](doc/saving-a-card.md)      | Vaulting a card for next time, and why the token never reaches the app.                    |
| [Google Pay on Android](doc/google-pay.md) | Getting Google's approval for in-app Google Pay, and the device requirements.              |
| [API reference](doc/api.md)                | Every export, option, type and error.                                                      |
| [Security model](doc/security.md)          | What the package guarantees, what it cannot, and what your server must do.                 |
| [Troubleshooting](doc/troubleshooting.md)  | The failures that are silent: no wallet button, HTTP 403, a blank screen.                  |
| [Architecture](doc/architecture.md)        | How the package is laid out and why, for anyone changing it.                               |

The server API your backend calls is documented in the GetPayIn integration docs:
<https://pay.getpayin.com/docs/integration>

Coming from the Expo package?
[`@getpayin/expo-checkout`](https://www.npmjs.com/package/@getpayin/expo-checkout) is the
same checkout with the same rules, and
[Architecture](doc/architecture.md#differences-from-the-expo-package) lists where this one
had to differ.

## Contributing

[`CONTRIBUTING.md`](CONTRIBUTING.md) has the layering rules, the house style and the
by-hand device checks. [`CHANGELOG.md`](CHANGELOG.md) records what changed.

## Reporting a vulnerability

Privately, please. See [`SECURITY.md`](SECURITY.md).

## License

MIT
