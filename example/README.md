# Example

Your server creates the payment and gives the app its `checkout_url` and invoice id. The app
opens the checkout and reads the result.

```dart
import 'package:flutter/material.dart';
import 'package:getpayin_checkout/getpayin_checkout.dart';

void main() {
  declareHostAppSchemes(const ['myapp']);
  runApp(MaterialApp(home: GetPayInProvider(child: const ShopPage())));
}

/// Takes one payment. `payment` comes from your own server, which called
/// `POST /api/v2/integration/init`.
Future<void> pay(Payment payment) async {
  final result = await GetPayInCheckout.open(
    payment.checkoutUrl,
    OpenCheckoutOptions(
      returnUrl: 'myapp://payment-return',
      expectedInvoiceId: payment.invoiceId,
      expectedReturnState: payment.returnState,
    ),
  );

  if (result.status == CheckoutStatus.paid) {
    // Deliver the order only once your server has the invoice.paid webhook.
  }
}
```

[Setup](../doc/setup.md) covers the return scheme and the server, and
[Taking payments](../doc/taking-payments.md) covers every result.

## The test app in this folder

A harness for the checks that only a phone can make, and the thing the `apk` workflow
builds.

Give it an amount and a currency and it creates a payment, then opens it exactly as an
integration would: same provider, same options, same reading of the result. The invoice id
is read off the `checkout_url`, so the result stays bound to the checkout it came from.

The app does not create the payment itself, and no app should: `POST /v2/integration/init`
is signed with the integration's **hash token**, and anything that signs belongs on a
server. `tool/dev_server.py` is the smallest server that does it, so the phone only ever
receives a link.

```bash
# on your machine, once
cat > ~/.config/getpayin/dev.env <<'ENV'
GETPAYIN_BASE_URL=https://pay.getpayin.com
GETPAYIN_PUBLIC_TOKEN=your-authentication-token
GETPAYIN_HASH_TOKEN=your-hash-token
ENV
chmod 600 ~/.config/getpayin/dev.env

python3 example/tool/dev_server.py      # prints its address and its key
cd example && flutter run
```

Keep that file out of the repository. If a hash token ever reaches a bundle, a page or a
log, rotate it.

The server signs with those credentials and takes none from the phone, so no token is ever
typed into the app. Every call the app makes carries the key the server prints as it
starts: type it under the gear, or build it in with `--dart-define=DEV_SERVER_KEY=...`. Add
`GETPAYIN_DEV_SERVER_KEY=...` to `dev.env` to keep one key across restarts.

It listens on this computer only, which is all a tunnel on the same machine needs. For a
phone on the same network, start it with `HOST=0.0.0.0`, and only on a network you trust.

For Apple Pay, put the domain association file your Apple Developer account issues for the
tunnel's domain next to `dev.env`, as
`~/.config/getpayin/apple-developer-merchantid-domain-association`. The server answers
`/.well-known/apple-developer-merchantid-domain-association` with it, without the key,
because Apple fetches it from its own servers. Until the file is there the path answers
404, and Apple Pay will not appear on the fields page. The file is issued per domain, so a
tunnel hostname that changes needs a new one -- which is the argument for a reserved
domain.

## Putting it on a phone

The `apk` workflow builds the debug APK. Both addresses the harness needs are built in
rather than typed on a phone, and neither is committed:

```bash
gh workflow run apk.yml \
  -f payments_server=http://192.168.1.5:8788 \
  -f fields_page=https://your-origin.example.com/paylink-fields.html
```

`payments_server` is `tool/dev_server.py` as the **phone** reaches it, so a LAN address
(with the server started as `HOST=0.0.0.0`) or the tunnel, not `localhost`. `fields_page` is only for the payment sheet, and only works from the
origin registered for the integration. Leave either out and the field starts empty or on
its default, and you type it on the phone.

Locally the same two go through `--dart-define`:

```bash
cd example && flutter run --dart-define=PAYMENTS_SERVER=http://192.168.1.5:8788
```

Android is scaffolded already, and its manifest carries the two things the package needs:
the `myapp` return scheme and the three `<queries>` entries that let Android's WebView find
a payment app. For iOS, run `flutter create --platforms=ios .` and add the scheme to
`Info.plist`. See [Setup](../doc/setup.md).

`myapp` has to match the **Mobile App Return Scheme** on your GetPayIn integration, or the
payment will work and the app will never hear about it.

## Charging a card it saved

Tick **Save my card for future payments** and the card is saved from the same
authorization. The token itself never reaches the app: GetPayIn sends it to the integration's
**Webhook URL** as `card_token.created`, so point that at this server — any path will do,
it treats every POST that is not `/init`, `/charge` or `/revoke` as the webhook. It keeps a card
only from a webhook whose `signature_v2` verifies under the `webhook` context and whose event is
`card_token.created`, and it writes the card to `~/.config/getpayin/dev-cards.json`.

The server gives each card a random id and keeps which token the id stands for. The app is
sent only that id and the card's last four digits, never the token. The next payment then
offers that card on the sheet. Picking it calls `/charge` here with the card's `card_id`, and
the server looks up the token, signs `tokens/charge` with the hash token and answers. The payer
types nothing and the app never sees the token, which is the whole point of a vaulted card. The
server prints only the last four characters of a token.

The charge asks the issuer to authenticate the payer, which takes four calls and three
stops in the payer's browser. `tokens/authentication/setup` answers with a page to load and
a reference to quote. The app opens that page -- it is handed over as `challenge_url`, the
same field a challenge arrives on -- and it posts the setup's access token into a hidden
frame, where CyberSource looks at the browser it is running in. Only then does
`tokens/charge` go out, quoting the reference the profile was filed under, and the issuer
has something to judge before deciding whether to ask for a passcode.
`tokens/authentication/complete` finishes it once the payer has answered.

Skip the profiling and the enrollment check has nothing to judge: it returns without
authentication, the authorization goes to the gateway as a plain internet charge, and a
company whose fraud rules want 3-D Secure refuses it after the card has already authorized
-- an authorization, a reject and a reversal, with nothing captured and no passcode ever
shown. The charge also states what this server honestly knows about the payer's machine,
its address and its user agent, because an authentication is judged on the machine the
payer is on.

With no tunnel there is nowhere to run any of it, so the charge goes out unauthenticated
and says so on the server's log. That is the documented default, not a fault -- the card
was authenticated once, when it was vaulted.

Set `GETPAYIN_REQUEST_3DS_CHALLENGE=1` in `dev.env` and the charge also carries
`authentication_challenge: "mandate"`, which asks the issuer for a passcode rather than
leaving the choice to them. Left out, the enrollment states no preference, CyberSource
applies its own default, and an issuer with a card it recognises almost always passes the
payer through without asking anything -- so the step-up is never seen and never tested. The
issuer may still decline to challenge: it is a request, not a switch.

It is opt-in because the signature covers every field sent. If token charges come back
`422 Invalid signature` with it on, turn it off.

The challenge runs over the tunnel rather than this server's LAN address. A bank's page is
HTTPS and posts its answer back to the return URL, and no browser will carry that answer
down to plain HTTP.

The server returns a `return_state` with the challenge URL, and the app passes it as
`expectedReturnState`, so a return link that does not carry it is not accepted as this
challenge's answer.

The finished challenge is handed back as a return link, by default this app's own
`myapp://payment-return`. An app of your own driving this server sends `return_url` on the
charge and is sent back to its own scheme instead, because a link to an app the phone does
not have goes nowhere at all.

A card the payer no longer wants is removed the same way it is charged: the screen lists
every card this server is holding, **Remove** posts the card's `card_id` to `/revoke` here, and
the server looks up the token, signs `tokens/revoke` with the hash token and forgets the card
once GetPayIn has taken it away. Asking twice is harmless -- a token GetPayIn no longer holds is answered like one it
has just revoked -- so a list left out of step is cleared by asking again.

This server also serves the fields page at `/paylink-fields.html`, pointed at whichever
GetPayIn host it is configured for, so one tunnel covers the page, the webhook and the charge:

```bash
ngrok http --url=https://your-reserved-domain 127.0.0.1:8788
```

## What to check on the phone

1. The switch shows which surface a build will use before you open anything.
2. With `googlePayInApp` off, an Android checkout opens in the browser sheet.
3. With it on, it opens in the app's own screen, and Google Pay appears only once Google
   has approved the app.
4. Closing the screen reports `cancelled`; a real payment reports `paid`, and only the
   `invoice.paid` webhook on your server proves it.
