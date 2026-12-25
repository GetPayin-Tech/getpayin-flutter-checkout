# Troubleshooting

Most of what goes wrong here fails **silently**: the wallet button is simply absent, or the
payment completes and your app never hears about it. Nothing appears in the log. This page
is ordered by symptom.

## The payment works but my app never gets the result

1. **The return scheme does not match.** `options.returnUrl` must match the **Mobile App
   Return Scheme** on the integration, and that must match the `android:scheme` in your
   `AndroidManifest.xml` and the `CFBundleURLSchemes` entry in your `Info.plist`. All of
   them.
2. **The scheme is not declared natively at all.** Flutter has no app config that does this
   for you; see [Setup](setup.md#your-apps-scheme).
3. **You changed the manifest or `Info.plist` without rebuilding.** That is native
   configuration, so a hot restart will not pick it up.

## Payers land on an error page after paying

Your router is treating the return link as a route. Add the `go_router` redirect from
[Setup](setup.md#go_router).

## The checkout answers HTTP 403

The link's signature no longer matches what was signed.

1. **You passed `checkoutUrl` through a route parameter.** A router decodes it a second
   time. Keep it in memory and hand it straight to `open()`.
2. **The order title contains unusual characters.** Characters such as `(`, `)` and `'` in
   `order_title` can break the signature. Keep titles to letters, numbers and spaces, and
   check with GetPayIn support whether the backend fix for this has shipped.

## The wallet slot is empty on the payment sheet

The sheet draws the wallet from `wallets` in the configuration, which says what your app
offers, not what the company sells. When GetPayIn has no wallet to give, the surface loads
and renders nothing, leaving a button-sized gap above the divider.

Check the two in order: the company's subscription to that wallet, then everything in
[No Google Pay button on Android](#no-google-pay-button-on-android). Pass an empty
`wallets` list to drop the slot entirely.

## No Apple Pay button on iPhone

1. **Something added a script to the page.** WebKit turns Apple Pay off on any page the host
   app has added scripts to. If you wrapped the checkout in a web view of your own, remove
   every JavaScript channel and every `runJavaScript` call. Use `GetPayInCheckoutView` as it
   is.
2. **The device has no card in Wallet**, or you are on a simulator without one.
3. **Apple Pay is not enabled on the GetPayIn company.** Ask support.
4. **Your origin never answered Apple's domain check.** Apple fetches
   `/.well-known/apple-developer-merchantid-domain-association` from the host serving the
   fields page, from its own servers, carrying none of your headers. A host that answers
   that with a 401, a redirect or a 404 is never verified, and the button is absent with
   nothing logged on the device. Fetch the path yourself from off your network and check
   you get the file back. The example's dev server answers it from `~/.config/getpayin`
   -- see [the example's README](../example/README.md).

## No Google Pay button on Android

In the app's own screen (`googlePayInApp: true`):

1. **The three `<queries>` entries are missing from `AndroidManifest.xml`.** Android's
   WebView then cannot find the payment apps on the phone. See [Setup](setup.md#android).
2. **Google has not approved your app yet.** Set `googlePayInApp: false` until it has.
   Google Pay then works in the browser sheet with no approval. See
   [Google Pay on Android](google-pay.md).
3. **Android System WebView is older than 137**, or **Google Play services older than
   25.18.30**.
4. **Something overrode the user agent.** Google checks it and requires it to end with
   `GOOGLE_PAY_SUPPORTED`. Do not set a user agent on the web view.

In the browser sheet (`googlePayInApp: false`): the payer has no card in Google Pay, or the
sheet opened in a browser without Google Pay support.

On the payment sheet, the same four apply — the wallet is drawn in a web view there too —
and one more: the company has to sell the wallet. GetPayIn mints a wallets capture context
only for a company subscribed to Google Pay, and answers with no `wallets` block
otherwise, at which point the SDK reports no wallet and the button never arrives.

## Everything fails with `errno = 1` in a release build, but debug worked

`SocketException: Connection failed (OS Error: Operation not permitted, errno = 1)` is
Android refusing the socket because the app has no INTERNET permission. Flutter's template
declares it in the debug manifest alone, so the app networks fine until the day it is built
for release. Add it to the main manifest — see [Setup](setup.md#android).

A plain-HTTP address of your own fails separately, and silently differently: Android has
refused cleartext by default since Android 9. GetPayIn is HTTPS throughout, so this only
reaches a development server of yours.

## A blank white checkout screen

The page could not load. The provider shows the message and a close button; if you render
`GetPayInCheckoutView` yourself, handle `onLoadError` or you get a blank screen with no way
out.

Check that the `checkoutUrl` your server returned is reachable from the device, and that the
link has not expired. The `detail` argument to `onLoadError` names the cause; the provider
writes it with `debugPrint`, prefixed `GetPayIn checkout:`.

## The card box shows a tunnel or gateway page instead of card fields

The origin served something other than your page. Free development tunnels answer an
ordinary request with an interstitial, and a gated staging host answers with its sign-in
page; the web view renders whichever one it got.

Pass the header that origin wants through `fieldsPageHeaders`, which the sheet sends with
the fields page and with the wallet's:

```dart
PaymentSheetConfiguration(
  fieldsPageUrl: 'https://your-tunnel.example.dev/paylink-fields.html',
  fieldsPageHeaders: const {'ngrok-skip-browser-warning': 'true'},
  // ...
)
```

A quick way to tell this apart from a page that is genuinely missing: fetch the URL with
`curl` and compare the byte count with your own file's. An interstitial is much smaller.

## `GetPayInProviderMissingError`

An in-app checkout was opened with no `GetPayInProvider` mounted above it. Mount it under
your app. Note that iOS always uses the in-app screen, so an app that only ever tested the
Android browser sheet will hit this the first time it runs on an iPhone.

The message tells you which of the two it is. "found no Navigator" means the provider is
mounted, but above your app's `Navigator` — in `MaterialApp.builder`, or in a router shell.
Give it the `navigatorKey` you pass to `MaterialApp`; see [Setup](setup.md#the-provider).

## `GetPayInSessionBusyError`

Another checkout is still open, almost always a double tap on Pay. Guard the button with
`GetPayInCheckout.busy`, or catch and ignore it.

## A real payment came back as `cancelled`

The app came back to the front and no return link followed within the grace period. Check
that the return scheme matches everywhere, as above: without the native declaration the deep
link never reaches the app at all, and dismissing the sheet looks exactly like closing it.
Your server's `invoice.paid` webhook is the authority here, and it will have fired.

## A browser-sheet checkout never finishes

`open()` stays pending when the sheet goes away without the app reporting that it is back in
front and without the return link arriving. That is the one case the browser presentation
cannot see, and it is why `presentation: CheckoutPresentation.browser` is for diagnostics
rather than for production on iOS, where the platform rule uses the in-app screen anyway.

## A result came back as `notPaid` with a message about a different invoice

`expectedInvoiceId` did its job: the return link named an invoice other than the one this
checkout was opened for. Either something forged the link, or your code passed the wrong
`expectedInvoiceId`. Check which invoice your server actually created.

## The checkout never ends, or ends as `outcomeUnknown`, after the payer paid

If you pass `expectedReturnState`, the return link has to carry it as `state`. It only does
when your server sent the same value as `return_state` on `/init`, or, for a saved card's
challenge, put it on the final link your own server builds. A link without it, or with
another one, is passed over, and the checkout goes on waiting for a link that does not come.
Check that the value your server sent or built is the value your app passes, and that it is 1
to 128 letters, digits, `-` and `_`, which is all `/init` accepts.

## A return link reads as `unreadableReturnLink` since 0.3.0

The reader refuses a return link whose query carries a name that is not one it reads but that
a looser reader could take for one: `State`, `STATE`, `externalReference` and the like are now a different
spelling of `state` and `external_reference`. If your own return URL adds parameters of your own,
rename any that looks like `success`, `invoice_id`, `invoice_status`, `message`,
`external_reference` or `state`, in any case or spelling, for example `order_state` or
`order_ref`.

## The sheet reports `page_outdated`

The fields page you host is older than this package: it states no version, or a lower one than
the package speaks, and the sheet refuses it before any charge rather than read a held payment
as a decline. Generate the page again with `tool/write_fields_page.dart`, or copy
`doc/paylink-fields.html` from the release your app depends on, host that file at
`fieldsPageUrl`, then clear any cache in front of it. The card form and the wallet button are
checked the same way.

## The sheet ended with `paymentPending`

The bank has not answered the charge, so the payment may still go through. Do not ask the payer
to pay again. If it went through, the `invoice.paid` webhook follows. If it did not, the
payment becomes payable again.

## The sheet ended with `cardAcceptancePaused`

Card payments are paused for this merchant, so nothing was charged, and the hosted checkout is
paused too, which is why the sheet does not hand the payer over. Ask your account manager why
card payments are paused. The wallet button ends the sheet the same way, provided the page you
host is the one from this release.

## A 3-D Secure bank app does not open

The package opens the bank's link directly, with no scheme to declare. If nothing opens, the
bank's app is most likely not installed on that phone. The payer is shown
`linkErrorMessage` over the checkout, and the top bar appears so they can close it. The
payer may have answered the bank by then, so closing settles `notPaid` with
`CheckoutResultCode.outcomeUnknown`: confirm the invoice on your server.

On Android, some bank pages use `intent://` links, which no app answers to as written. The
package reads them the way Chrome does: it opens the app the link names, under the same
rules as any other link, and when no app takes it, loads the link's own web page
(`browser_fallback_url`) in the checkout. Only a link with neither shows `linkErrorMessage`.

The package deliberately refuses some links rather than handing them to the phone:

1. Script schemes: `javascript:`, `vbscript:`.
2. Your own app's schemes, when the link is not the return link. That is every scheme you
   passed to `declareHostAppSchemes`, not only the return link's. See
   [Security model](security.md).
3. Schemes with no part in paying: `market:`, `itms-apps:`, `itms-services:`, `sms:`,
   `smsto:`, `mms:`, `shortcuts:`, `content:`, `android-app:`.
4. Anything a frame inside the checkout page asks for, other than ordinary web content.

`tel:`, `mailto:` and `intent:` are allowed. If a legitimate flow needs one of the refused
ones, it is a bug, so please report it with the bank's name.

## Reporting a bug

Include the package version, the phone and OS version, the output of `flutter doctor`, which
presentation was used (`GetPayInCheckout.presentationFor()` tells you), and the
`CheckoutResult` you received. Never include real card numbers or live credentials.

For a suspected vulnerability, report privately. See [`SECURITY.md`](../SECURITY.md).
