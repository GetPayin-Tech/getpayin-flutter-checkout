# Taking payments

## The flow

```text
your app  ──▶  your server  ──▶  GetPayIn        creates the payment, returns checkout_url
your app  ◀──  your server                       checkout_url + invoiceId
your app  ──▶  this package                      opens the checkout, payer pays
your app  ◀──  this package                      CheckoutResult
your app  ──▶  your server                       confirm before you deliver anything
          ◀──  GetPayIn                          invoice.paid webhook, the real answer
```

Your server is the only place that knows whether a payment happened. The app's result is a
report of what the return link said.

## Opening a checkout

```dart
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

  switch (result.status) {
    case CheckoutStatus.paid:
      await myApi.confirmPayment(payment.invoiceId);
    case CheckoutStatus.notPaid:
      if (result.code != null) {
        await myApi.checkInvoice(payment.invoiceId);
      }
      showMessage(result.message ?? 'The payment did not go through.');
    case CheckoutStatus.cancelled:
      break;
  }
}
```

A `code` means the package refused the link rather than the card being declined. The payer
may well have paid, so check the invoice instead of asking them to pay again. Passing
`expectedReturnState` is optional but worth it: see
[Refusing a link your app did not ask for](#refusing-a-link-your-app-did-not-ask-for).

Pass `checkoutUrl` **in memory**. A route parameter decodes it twice and the checkout
answers HTTP 403.

## The result

| `status`    | What it means                                                                     | What to do                            |
| ----------- | --------------------------------------------------------------------------------- | ------------------------------------- |
| `paid`      | The return link said the payment went through.                                    | Confirm on your server, then deliver. |
| `notPaid`   | Declined, failed, or a return link that could not be trusted. `message` says why. | Show `message`. See `code` below.     |
| `cancelled` | Nothing came back: the screen closed, or no return link followed it.              | Leave the cart as it was. See below.  |

**A cancelled checkout can still have been paid.** It is what the package reports whenever
no trustworthy answer arrived, and a payment can go through with no answer arriving: the
payer paid and then closed the screen, the page died after the charge in the browser sheet,
the return link came in after the grace period, or the provider was taken off the tree
mid-checkout. Before you create a second payment for the same order, read the old invoice
on your server — its `invoice.paid` webhook is the authority, and it will have fired. In the
app's own screen, a page that fails after the checkout has loaded is closed as `notPaid`
with `CheckoutResultCode.outcomeUnknown` instead, for the same reason, and so is a checkout
your app takes away after that.

Leaving the cart as it was is safe. Creating a second payment is what is not: that is a
new invoice, and nothing on GetPayIn's side can tell it is the same order. Reopening the
**same** `checkout_url` is safe either way — a paid invoice is never charged twice; the
hosted checkout answers that it is already complete, and the payment sheet settles it with
`CheckoutResultCode.outcomeUnknown`, which tells you to read the invoice. A hosted checkout
the payer abandons and comes back from reports `notPaid`.

`invoiceId` is present when the return link carried one. `invoiceStatus` is the invoice
state the link reported (`PAID`, `UNPAID`, `PARTIALLY_PAID`, `AUTHORIZED`), and only `PAID`
is reported as `paid`. `returnUrl` is the raw link the result came from, which is useful in
a bug report. `result.isPaid` is shorthand for the status check.

### `code` on a `notPaid`

A `notPaid` the package decided for itself carries a `code`; a genuine decline carries
none. It is the stable value to branch on and to look a message of your own up by, where
`message` is text for the payer and changes with your app's language.

| `code`                                       | What happened                                         | What to do                                                           |
| -------------------------------------------- | ----------------------------------------------------- | -------------------------------------------------------------------- |
| `null`                                       | The checkout declined or failed the payment.          | Show `message`. Offer a retry.                                       |
| `CheckoutResultCode.unreadableReturnLink`    | The link's own fields could not be read.              | Check the invoice on your server. Alert on this one; it is a bug.    |
| `CheckoutResultCode.wrongInvoice`            | A paid claim named another invoice.                   | Check the invoice on your server. Do not retry blindly.              |
| `CheckoutResultCode.unexpectedInvoiceStatus` | A paid claim whose invoice status is not `PAID`.      | Check the invoice on your server. An authorised invoice is not paid. |
| `CheckoutResultCode.wrongReturnState`        | The link did not carry the `expectedReturnState`.     | Check the invoice on your server. Do not retry blindly.              |
| `CheckoutResultCode.outcomeUnknown`          | No answer came back, or the invoice was already paid. | Check the invoice on your server. Never charge again on this one.    |
| `CheckoutResultCode.checkoutUnavailable`     | The payment sheet could not be shown at all.          | Nothing was charged. Open the hosted checkout, or show `message`.    |

The payer may well have paid on every one of those but the last, so none of them is a
reason to ask for payment again before the invoice has been checked on your server.

The payment sheet adds two more, `CheckoutResultCode.paymentPending` and
`CheckoutResultCode.cardAcceptancePaused`. See
[Held, refused and paused payments](payment-sheet.md#held-refused-and-paused-payments).

If your company authorises cards and captures them later, a checkout that went through ends
with `unexpectedInvoiceStatus` and `invoiceStatus` `AUTHORIZED`: the card is authorised, not
charged yet. Wait for the `invoice.authorized` webhook for those payments, not
`invoice.paid`.

## Confirming it

`CheckoutStatus.paid` is a claim, not an authorisation. Your return scheme is public: it is
in your `Info.plist` and your `AndroidManifest.xml`, so any web page, message, QR code or
other app on the phone can open your app with
`myapp://payment-return?success=1&invoice_id=anything`.

Confirm with the `invoice.paid` webhook on your server before you deliver. Deliver only
when the verified webhook also says `success` and `PAID`, and the invoice is one you
created.

On your server, for each webhook:

1. Verify `signature_v2` under the `webhook` context: recompute it with your hash token and
   compare the two in constant time, before you act on anything else in the webhook.
   GetPayIn's integration guide, served at `/docs/payment_integration/` on your GetPayIn
   host, says which fields the signature covers.
2. Require the event name you expect, such as `invoice.paid`, and ignore any other.
3. Find the order from your own records by the invoice id. Use the invoice id your server
   created for the order, and never an id the app sent.
4. Ignore a duplicate. A webhook can arrive more than once, so deliver an order only once.

The example app's test server keeps a saved card only from a `card_token.created` webhook
that passes the first two checks. It is for trying the package, never for production.

If your app is closed while a checkout is open, by the payer or by the phone, the return
link starts it again and the package drops that link on purpose: no checkout is waiting for
it any more, and taking it would hand one checkout's answer to the next. So when your app
starts, ask your server about any payment it opened that never got a result, and show the
payer what the invoice says.

See [the security model](security.md) for what the package does on its side.

## Errors

Every failure arrives as a failed future, so one `catch` covers them all:

```dart
try {
  final result = await GetPayInCheckout.open(checkoutUrl, options);
} on GetPayInSessionBusyError {
  return;
}
```

| Error                          | Cause                                                                                                                                                                 |
| ------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `GetPayInConfigError`          | `checkoutUrl` is not an http(s) URL, `returnUrl` has no scheme, `expectedInvoiceId` cannot be an invoice id, or `expectedReturnState` is not what the server accepts. |
| `GetPayInProviderMissingError` | An in-app checkout with no `GetPayInProvider` mounted, or one that cannot reach a `Navigator`.                                                                        |
| `GetPayInSessionBusyError`     | Another checkout is still open. Usually a double tap.                                                                                                                 |

That one is a double tap on Pay, which is worth ignoring rather than reporting. It is the
common one. Either guard the button with
`GetPayInCheckout.busy`, or catch and ignore `GetPayInSessionBusyError` as above.

`expectedInvoiceId: null` means "no invoice to bind to", and a field your server left out
of its JSON arrives as exactly that — Dart cannot tell the two apart. The checkout then
binds to the invoice its own `checkout_url` names, which `/init` always puts there, so a
link for another invoice is still passed over. Send the id anyway where you have it: it is
the one your server raised the invoice with, and a link built some other way may name none.
Anything else unusable — `''`, a `bool`, a `Map`, a fractional number — is
refused with `GetPayInConfigError` rather than quietly turning the check off.

## Retrying

After a decline, the old checkout link can still be paid until it expires. For a retry,
open the same `checkoutUrl` again. Create a **new** payment only after you have checked the
old invoice on your server: a new payment is a new invoice, and nothing on GetPayIn's side
can tell it is the same order.

A retry that is declined **the same way** can come back as `cancelled` rather than as the
decline. The return link carries the invoice, the status and the message but not the time,
so the second decline arrives as the same link letter for letter —
and a link the package has already settled a checkout with is refused for ten minutes,
because a link handed over twice would otherwise answer the next checkout with the last
one's result. The payer sees the sheet or the browser close; the app is told `cancelled`
with no `code`. Nothing was charged either time, and the invoice on your server says so.

## Saving the card for next time

A payment can vault the card as it goes — `POST /v2/integration/init` with
`tokenize: true` — and a card can be vaulted on its own, with no sale, through
`/v2/integration/tokens/init` and `GetPayInCheckout.saveCard`. A save is not a payment and
is not read like one, so it has its own guide: [Saving a card](saving-a-card.md).

## Where the checkout is drawn

You do not choose this per call; the platform does, with one setting for Android:

| Platform | `googlePayInApp`  | Where it opens            |
| -------- | ----------------- | ------------------------- |
| iOS      | anything          | Your app's own screen     |
| Android  | `false` (default) | The phone's browser sheet |
| Android  | `true`            | Your app's own screen     |

Keep `googlePayInApp: false` until Google has approved your app. See
[Google Pay on Android](google-pay.md). To show the payer, or a diagnostic screen, which one a
build will use, ask for it. It answers `inApp` or `browser`:

```dart
GetPayInCheckout.presentationFor(googlePayInApp: false);
```

## Using your own screen

`open()` draws the checkout on the provider's own route. To put it in a screen of your own
instead, render the view directly:

```dart
class CheckoutPage extends StatelessWidget {
  const CheckoutPage({required this.payment, super.key});

  final Payment payment;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Secure checkout')),
      body: GetPayInCheckoutView(
        checkoutUrl: payment.checkoutUrl,
        returnUrl: 'myapp://payment-return',
        expectedInvoiceId: payment.invoiceId,
        expectedReturnState: payment.returnState,
        onComplete: (result) => Navigator.of(context).pop(result),
        onLoadError: (message, detail) {
          if (kDebugMode) {
            debugPrint('GetPayIn checkout: $detail');
          }
          showMessage(message);
        },
      ),
    );
  }
}
```

Three things to know when you do this:

1. **Handle `onLoadError`.** The provider shows the message and a close button when the
   checkout cannot load. Your own screen has to do that itself, or a failed load is a blank
   screen with no way out.
2. **Give the payer a way to cancel.** The provider's top bar does this. In your own screen
   it is your `AppBar` or back button, and you decide what a cancel means.
3. **Log `detail`, never show it.** It names the option and the value it got.

`onComplete` fires once per checkout. Changing `checkoutUrl` starts a new one.

## What the result is read from

GetPayIn's return link can carry these fields: `success`, `invoice_id`, `invoice_status`,
`message`, `external_reference`, `signature`, `signature_v2` and `state`. The package reads
five of them into the result, and one more to check the link:

1. `success`: `1` is `paid` and `0` is `notPaid`. Any other value, or no value, is
   `notPaid` with `unreadableReturnLink`.
2. `invoice_id` becomes `invoiceId`.
3. `invoice_status` becomes `invoiceStatus`. A paid link carrying anything but `PAID` is
   reported as `notPaid` with `unexpectedInvoiceStatus`.
4. `message` becomes `message`.
5. `external_reference` becomes `externalReference`, when your server sent one on `/init`.
   See [`external_reference`](#external_reference).
6. `state` is compared with `expectedReturnState` and never reported. See
   [Refusing a link your app did not ask for](#refusing-a-link-your-app-did-not-ask-for).

`signature` and `signature_v2` are not read. They are for your server, and they stay in
`returnUrl`. The link can carry other fields the package does not read either. Send the raw
`returnUrl` only to your own server, and never log it or pass it on.

Names must match exactly, values are taken as sent, and the link is reported as `notPaid`
with `unreadableReturnLink` when it repeats **any** field or carries a name only a looser
reader would take for one of those six (`Success`, `invoiceId`, `%73uccess`). Nothing else
on the link is read, so a field GetPayIn does not send, such as `status=paid`, cannot change
the outcome. A link only claims a result, which is why your server confirms the payment.

### Which fields are signed

| Field                                                | Signed                                 |
| ---------------------------------------------------- | -------------------------------------- |
| `success`, `invoice_id`, `invoice_status`, `message` | Yes, by `signature` and `signature_v2` |
| `external_reference`                                 | Yes, by both, when it is present       |
| `signature`, `signature_v2`                          | They are the signatures                |
| `state`                                              | No                                     |

`state` is not signed on purpose: it protects the link by being impossible to guess, not by
a signature. On a card save, it is the `card_token.created` webhook that says the card is real.

**The app never verifies a signature.** Checking one takes your hash token, and a hash token
in an app is a hash token in every copy of it. Your server verifies the link. Send the
whole `returnUrl` to your own server, and never log it or pass it to anyone else. Let the
server SDK's `returnLinks.verify` read it, then act only on the values `verify` returns,
never on the app's own `invoiceId`, `invoiceStatus` or `externalReference`. Use `signature_v2`, which ties every value to its field.

The whole link stays in `returnUrl`, so your server can check it. If you read the values
yourself, read them the same strict way: exact names, no case folding, no decoding of names,
and refuse a field that appears twice, `signature` included. A looser reader could take a
different `invoice_id` from the one the signature covers, and accept a genuine link for one
invoice as payment for another.

A valid signature is still not enough on its own. Before you trust it, also require
`invoice_id` to be digits only, `invoice_status` to be one of GetPayIn's statuses, and
`invoice_id` to be the invoice you created for this order. The `invoice.paid` webhook goes
from GetPayIn straight to your server and never passes through the phone, which is why it is
the one to fulfil orders on.

### `external_reference`

If your server sent an `external_reference` on `/init`, the link carries it and the result
reports it as `externalReference`. It is for information, for example to show which order a
payer was returned from.

The app cannot check it, so it is no more trustworthy than any other field on the link. To
find an order by it, do that on your server, after `returnLinks.verify` has accepted the
link, and use the value `verify` gives back.

## Refusing a link your app did not ask for

Your return scheme is public, so any web page or app on the phone can open it with the right
invoice and an outcome of its own choosing. `expectedInvoiceId` catches a link for another
invoice. It does not catch a made-up decline or success for the payer's own invoice. The
app cannot check a signature, so `return_state` closes that gap with a value only your
server and your app know.

1. **Your server sends `return_state` on `/init`.** A random, unguessable value, 1 to 128
   letters, digits, `-` and `_`, and a fresh one for each `/init`: a value reused is a value
   a link from an earlier payment can carry. GetPayIn keeps it on the invoice.
2. **Your server hands the same value to the app**, alongside the `checkout_url`.
3. **The app passes it as `expectedReturnState`**, to `open`, the checkout view or the
   payment sheet. `saveCard` does not take it: `tokens/init` has no `return_state`.
4. **GetPayIn copies it into the return link as `state`.** The link is only this checkout's
   answer if it carries the same value.

```dart
final result = await GetPayInCheckout.open(
  checkoutUrl,
  OpenCheckoutOptions(
    returnUrl: 'myapp://payment-return',
    expectedInvoiceId: invoiceId,
    expectedReturnState: returnState,
  ),
);
```

A link whose `state` differs, or that carries none, is passed over: the checkout goes on
waiting for its own link, exactly as for a link naming another invoice. A payer who closes a
checkout that has passed one over is reported as `outcomeUnknown`, never `cancelled`. A paid
result read from a link without the state, by the lower-level readers, is `notPaid` with
`CheckoutResultCode.wrongReturnState`.

Send the same value on `/init` as you pass here. An app that expects a state the link never
carries waits for a link that does not come. A value that is not 1 to 128 letters, digits,
`-` and `_` is refused with `GetPayInConfigError`, because it could never match.

The state is not a signature and does not replace one. It makes a link your app did not ask
for easier to refuse. Your server still confirms the payment.

## Next

[API reference](api.md) · [Troubleshooting](troubleshooting.md)
