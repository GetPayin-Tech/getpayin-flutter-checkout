# API reference

Everything the package exports. The doc comments ship with it, so your editor has all of
this too.

## `GetPayInCheckout.open(checkoutUrl, options)`

```dart
static Future<CheckoutResult> open(String checkoutUrl, OpenCheckoutOptions options)
```

Presents the checkout and completes once it ends. `checkoutUrl` is the `checkout_url` your
server received from `POST /api/integration/init`; it must be an `http(s)` URL and must be
passed in memory rather than through a route parameter.

Every failure arrives as a failed future, so one `catch` covers them all.

### `OpenCheckoutOptions`

| Option                | Type                    | Default             | What it does                                                                                                                                                                                                                                                                    |
| --------------------- | ----------------------- | ------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `returnUrl`           | `String`                | required            | The link the checkout returns to. Must match the integration's Mobile App Return Scheme.                                                                                                                                                                                        |
| `expectedInvoiceId`   | `Object?`               | `null`              | The invoice your server created this checkout for: a `String` or an `int`. Compared as trimmed text, leading zeros ignored. A paid link naming a different invoice is `notPaid`; the browser sheet waits past it for its own.                                                   |
| `expectedReturnState` | `String?`               | `null`              | The `return_state` your server sent on `/init`. A return link whose `state` differs, or that carries none, is passed over. 1 to 128 letters, digits, `-` and `_`, or `GetPayInConfigError`. See [Taking payments](taking-payments.md#refusing-a-link-your-app-did-not-ask-for). |
| `googlePayInApp`      | `bool`                  | `false`             | Draw the checkout in the app's own screen on Android. Set it only after Google approves your app. Ignored on iOS.                                                                                                                                                               |
| `ownSchemes`          | `List<String>`          | `const []`          | Extra schemes this checkout should refuse, on top of `declareHostAppSchemes`.                                                                                                                                                                                                   |
| `title`               | `String?`               | `'Secure checkout'` | Title in the in-app screen's top bar.                                                                                                                                                                                                                                           |
| `closeLabel`          | `String?`               | `'Close'`           | Label of the top bar's close button, in your app's language. Also what a screen reader announces when set.                                                                                                                                                                      |
| `loadErrorMessage`    | `String?`               | English text        | Shown to the payer when the checkout page cannot be loaded.                                                                                                                                                                                                                     |
| `linkErrorMessage`    | `String?`               | English text        | Shown to the payer when the phone cannot open a link the checkout needed, such as a bank app for 3-D Secure that is not installed.                                                                                                                                              |
| `headerShown`         | `bool`                  | `true`              | Show the top bar, which is the payer's only way to close the checkout. The bar is shown anyway if the checkout fails to load, so a failure always has a way out.                                                                                                                |
| `presentation`        | `CheckoutPresentation?` | `null`              | Overrides the platform rule. For tests and for diagnosing a build.                                                                                                                                                                                                              |

`expectedInvoiceId` is typed `Object?` because the two sides disagree: init returns the
invoice id as a JSON number and the return link carries it as text. A non-blank `String` or
a whole number is accepted; `''`, a `bool`, a `Map`, a `List`, and a fractional or
non-finite number are refused with `GetPayInConfigError`. `null` means "no invoice to bind
to" and turns the check off, which is also what a field your server left out of its JSON
looks like — Dart cannot tell those apart.

## `GetPayInCheckout.saveCard(tokenizationUrl, options)`

```dart
static Future<CardSaveResult> saveCard(
  String tokenizationUrl,
  OpenCheckoutOptions options,
)
```

Opens a hosted card tokenization — the `tokenization_url` from
`POST /v2/integration/tokens/init` — and completes once the payer has finished. Presented
exactly as a checkout is, and refusing exactly what `open` refuses, but read as a card save:
a verification run leaves its invoice unpaid on purpose, which the payment rules would call
a failure.

There is no `expectedReturnState` here: `tokens/init` takes no `return_state`, so the link of a
card save never carries a `state`, and giving one throws `GetPayInConfigError` before anything
opens.

The token is not in the result. It arrives on your server with the `card_token.created`
webhook. See [Saving a card](saving-a-card.md).

### `CardSaveResult`

```dart
class CardSaveResult {
  /// `saved`, `notSaved` or `cancelled`.
  final CardSaveStatus status;

  /// The verification invoice the run went against.
  final String? invoiceId;

  /// The `external_reference` the link carried. Information only.
  final String? externalReference;

  /// `AUTHORIZED`, `VOIDED` or `CAPTURED`. Never `PAID`.
  final String? verificationStatus;

  /// `unreadableReturnLink`, `wrongInvoice` or `outcomeUnknown`, and null for a card simply
  /// refused.
  final CheckoutResultCode? code;

  final String? message;
  final String? returnUrl;

  bool get isSaved;
}
```

## `invoiceIdInCheckoutUrl(url)`

```dart
String? invoiceIdInCheckoutUrl(String url)
```

The invoice id a hosted `checkout_url` or `tokenization_url` names, so a run can pass
`expectedInvoiceId` and refuse a return link that belongs to another one.

## `GetPayInCheckout.presentationFor(...)`

```dart
static CheckoutPresentation presentationFor({
  bool googlePayInApp = false,
  CheckoutPresentation? override,
})
```

Returns `CheckoutPresentation.inApp` or `.browser` for this phone and these options without
opening anything. Useful on a diagnostic screen.

## `GetPayInCheckout.busy`

```dart
static bool get busy
```

True while a checkout this package opens is open: `open`, `saveCard` and the payment
sheet. One guard covers them all, because a second checkout opened over a live one would
stack a web view under a dead one. Guard your Pay button with it to avoid
`GetPayInSessionBusyError` on a double tap. A `GetPayInCheckoutView` you place on a screen
of your own is yours to guard: it does not take this one.

## `declareHostAppSchemes(schemes)` and `hostAppSchemes()`

```dart
void declareHostAppSchemes(Iterable<String> schemes)
List<String> hostAppSchemes()
```

Declares every URL scheme your app answers to, once at startup, so the checkout can refuse
them all whenever a link is not the return link. `'myapp'`, `'myapp://'` and `'MyApp:'` are
all read as the same scheme. See [Setup](setup.md#declaring-every-scheme-your-app-answers-to).

## `GetPayInProvider`

```dart
GetPayInProvider({Widget? child, GlobalKey<NavigatorState>? navigatorKey})
```

Hosts the in-app checkout screen. Mount it once, under your app and above the screens that
take payments. `open()` needs it to present an in-app checkout.

It presents a full-screen route on your app's own `Navigator`, so the system back button
closes the checkout. Pass `navigatorKey` when the provider sits above the navigator, as in
`MaterialApp.builder` or a router shell.

## `GetPayInCheckoutView`

```dart
GetPayInCheckoutView({
  required String checkoutUrl,
  required String returnUrl,
  required void Function(CheckoutResult result) onComplete,
  Object? expectedInvoiceId,
  String? expectedReturnState,
  List<String> ownSchemes = const [],
  String? loadErrorMessage,
  String? linkErrorMessage,
  CheckoutLoadErrorCallback? onLoadError,
  VoidCallback? onPageLoaded,
  VoidCallback? onPassedOver,
})
```

The checkout itself, for a screen of your own. `onComplete` fires once per checkout;
changing `checkoutUrl` starts a new one. Handle `onLoadError`: it also reports an unusable
`checkoutUrl`, `returnUrl`, `expectedInvoiceId` or `expectedReturnState`, which is passed to
you rather than thrown, so a bad value from your server does not take the screen down.

`onLoadError`'s first argument is for the payer, already in your app's language. The second
is the developer-facing cause when there is one, naming the option and the value it got:
log it, and never put it on a payment screen.

`onPageLoaded` fires each time a page of the checkout finishes loading. From the first one
the payer can pay, so a failure reported after it is no sign that nothing was charged: if
your screen is closed then, report the payment as `CheckoutResultCode.outcomeUnknown`, never
as cancelled, and keep the view on screen under your message so a late answer still
arrives. A failed page finishes loading too, so note whether it had loaded as the failure
arrives. `GetPayInProvider`'s own screen does exactly this.

`onPassedOver` fires when, with `expectedInvoiceId` or `expectedReturnState` set, the page went
to a return link that names another invoice, or none, or that does not carry the state. The view stops that link and goes on waiting for its own,
but the real payment may still be running: a screen of yours closed after it should report
`CheckoutResultCode.outcomeUnknown`, never cancelled. `CheckoutNavigationHandler` takes the
same `onPassedOver`.

Do not register a JavaScript channel on this view, call `runJavaScript` on it, or add
scripts to a web view of your own around it.

## `GetPayInPaymentSheet.show(context, configuration)`

```dart
static Future<CheckoutResult> show(
  BuildContext context,
  PaymentSheetConfiguration configuration,
)
```

Presents the checkout as a payment sheet in your app and completes once the payment ends.
See [The payment sheet](payment-sheet.md), which covers what it needs before it can run.

### `PaymentSheetConfiguration`

| Option                     | Type                                          | Default    | What it does                                                                                                                                  |
| -------------------------- | --------------------------------------------- | ---------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| `session`                  | `PayLinkFieldsSession`                        | required   | The payment, from your server's `/init` with `mode: "fields"`.                                                                                |
| `fieldsPageUrl`            | `String`                                      | required   | The page you host at the integration's registered origin.                                                                                     |
| `returnUrl`                | `String`                                      | required   | The link a wallet charge comes back to, and the one the hosted fallback uses.                                                                 |
| `fieldsPageHeaders`        | `Map<String, String>`                         | `{}`       | Headers the page is asked for with, for an origin that will not serve it without.                                                             |
| `collectBillingAddress`    | `bool`                                        | `false`    | Ask the payer for the address the card is billed to, and the name it is in.                                                                   |
| `keepTheCard`              | `bool`                                        | `false`    | Ask the payer to keep the card for next time. GetPayIn's SDK draws the agreement.                                                             |
| `successPause`             | `Duration`                                    | `1200ms`   | How long the sheet says the payment went through before it closes.                                                                            |
| `onHandover`               | `void Function(FieldsError)?`                 | `null`     | Called with the reason when the sheet gives up and opens the hosted checkout.                                                                 |
| `onDiagnostic`             | `void Function(String)?`                      | `null`     | A line for everything the card box reports. Says what happened, never what was typed.                                                         |
| `billingCountries`         | `List<BillingCountry>`                        | all        | The countries the billing form offers. Narrow it, or translate it.                                                                            |
| `billingCountry`           | `String`                                      | `'EG'`     | The country that form starts on, as an ISO 3166-1 alpha-2 code.                                                                               |
| `expectedInvoiceId`        | `Object?`                                     | `null`     | A result naming another invoice is refused. Left `null`, the session's invoice is used. A saved card's charge makes its own.                  |
| `expectedReturnState`      | `String?`                                     | `null`     | The `return_state` your server sent on `/init`. A card's, a wallet's and the hosted fallback's return link is taken only when it carries it.  |
| `amountLabel`              | `String?`                                     | `null`     | What the pay button says until the gateway has priced the payment.                                                                            |
| `wallets`                  | `List<PaymentWallet>`                         | `[]`       | The wallets to offer. One is shown: the one that belongs on this platform.                                                                    |
| `savedCards`               | `List<SavedCard>`                             | `[]`       | The payer's vaulted cards, from your own backend.                                                                                             |
| `chargeSavedCard`          | `Future<CheckoutResult> Function(SavedCard)?` | `null`     | Charges a vaulted card. Your server's call; it may open the issuer's challenge itself. A held charge: return `notPaid` with `paymentPending`. |
| `ownSchemes`               | `List<String>`                                | `[]`       | Extra schemes the wallet surface should refuse, on top of `declareHostAppSchemes`.                                                            |
| `style`                    | `PaymentSheetStyle`                           | Stripe-ish | How the sheet is drawn, on both sides of the card box.                                                                                        |
| `strings`                  | `PaymentSheetStrings`                         | English    | Every word the sheet says.                                                                                                                    |
| `fallBackToHostedCheckout` | `bool`                                        | `true`     | Send the payer to `checkout_url` when the fields cannot take this payment.                                                                    |

## `PayLinkFieldsSession.fromInit(response)`

```dart
static PayLinkFieldsSession? fromInit(Map<String, Object?> response)
```

Reads the session out of what `/init` answered, taking either the whole envelope or its
`data` block. Null when the response carries no `fields` block — which is what a company
without hosted fields gets — so fall back to `checkout_url`.

`tokenizationId` is the card save the payment was opened with, and
`wasOpenedToKeepTheCard` says whether there is one. A payment opened with `tokenize` keeps
the card only if the payer agrees on GetPayIn's own row, which the sheet draws when it is
given `keepTheCard`: without it the payment is taken and no card is kept, so the sheet says
so on `onDiagnostic` before it opens.

## `buildFieldsPageHtml(sdkUrl:)`

```dart
String buildFieldsPageHtml({
  required String sdkUrl,
  List<String> otherSdkUrls = const <String>[],
  String channel = fieldsChannelName,
})
```

Writes the page you host at your registered origin. `dart run tool/write_fields_page.dart`
prints it, and [`doc/paylink-fields.html`](paylink-fields.html) is a copy of it. The wallet
button loads an SDK its link names only when it is `sdkUrl` or one of `otherSdkUrls`,
compared by address and path: list every GetPayIn host whose wallet payments the page takes.

## The payment sheet's pieces

For a sheet of your own. [Building your own sheet](payment-sheet.md#building-your-own-sheet)
says how they fit together.

| Export                           | What it is                                                                                                                   |
| -------------------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| `CardFieldsController`           | The card box: the page, the channel, and the events it reports.                                                              |
| `CardFieldsController.onRefused` | One line for each message the box refused, and why: one without the page's key, or an answer to no charge it is waiting for. |
| `CardFieldsSnapshot`             | What the box knows at one moment. `chargeStarted` is true from the charge until its answer.                                  |
| `applyFieldsEvent`               | What one event does to a snapshot, as a pure function.                                                                       |
| `FieldsEvent`                    | What the page reports. The nine kinds are listed below the table.                                                            |
| `FieldsPayment.attempt`          | The code the host sent with the charge; the box reports only an answer that carries it back.                                 |
| `FieldsError.attempt`            | The same code on a failure; while a charge runs, the box takes only a failure that carries it.                               |
| `payCommand({..., attempt})`     | The script that charges the card, carrying that code.                                                                        |
| `FieldsFailure`                  | Why the fields could not take the payment. `sendsPayerToHostedCheckout` says which ones hand the payer over.                 |
| `WalletSurface`                  | The wallet button. Its eight optional callbacks are listed below the table.                                                  |
| `PayLinkFieldsSession`           | The payment, as `/init` described it.                                                                                        |

A `FieldsEvent` is one of `FieldsReady`, `FieldsChanged`, `FieldsAuthenticating`,
`FieldsCharging`, `FieldsPayment`, `FieldsError`, `FieldsConsentHeight`,
`FieldsWalletReady` and `FieldsWalletError`. `FieldsConsentHeight` carries how tall the
consent row has become: GetPayIn frames that row and words it, so it is the one row of the
box whose height the sheet cannot work out for itself.

`WalletSurface` reports through eight optional callbacks. `onCharging` says its charge is out;
`onChargingAfterLeaving`, the same after the button left the screen; `onChargingUnversioned`,
that the charge came from a page that had stated no version; `onUnavailable`, that the
wallet cannot be shown; `onChallenge`, that the issuer's check is up or has gone; `onPending`,
that the bank has not answered its charge; `onPaused`, that card payments are paused for the
merchant; `onOutdated`, that the page states no version or an older one. It takes
`expectedReturnState` like the sheet does.

`FieldsFailure` names every code GetPayIn's fields send about a payment. `paymentPending` and
`cardAcceptancePaused` are fatal but never send the payer to the hosted checkout: the sheet
settles with `CheckoutResultCode.paymentPending` and `.cardAcceptancePaused`, and
`paymentRefused` is a retry on the same form. `FieldsPayment.pending` says whether the bank
did not answer (null from a page that cannot say), and `FieldsReady.pageVersion` is the
protocol version the page states. `alreadyPaid` is fatal
but never sends the payer to the hosted checkout: the sheet reports it as `outcomeUnknown`.
`notPayable` and `expired` hand the payer over like the other fatal ones, and GetPayIn's page
says why. `consentRequired` asks the payer to tick the box that keeps the card. A code about
the page itself, such as a missing container or client token, arrives as `unknown` and hands
the payer over.

## `PaymentReturnRedirect`

```dart
PaymentReturnRedirect(String returnUrl, {String initialPath = '/'})

bool matches(String path)
String? redirectFor(String path)
```

Recognises the return link arriving as a route, so your router does not open it as a screen.
`redirectFor` returns `initialPath` for the return link and `null` for everything else,
which is what `go_router`'s `redirect` expects. Matching is on whole path segments.

## Types

### `CheckoutResult`

```dart
class CheckoutResult {
  final CheckoutStatus status;
  final String? invoiceId;
  final String? invoiceStatus;
  final String? externalReference;
  final CheckoutResultCode? code;
  final String? message;
  final String? returnUrl;

  bool get isPaid;
}
```

A report of what the return link said, never proof of payment. Values compare by field, so
two results with the same contents are equal.

`invoiceStatus` is the invoice state the link reported, as GetPayIn wrote it: `PAID`,
`UNPAID`, `PARTIALLY_PAID`, `AUTHORIZED`. Only `PAID` is reported as `paid`.

`externalReference` is the `external_reference` your server sent on `/init`, as the return link
carried it. It is information only: the package cannot check a signature, so your server
verifies the link with the server SDK's `returnLinks.verify` and acts only on the values that
returns, never on this one. Null when the link carried none.

### `CheckoutStatus`

```dart
enum CheckoutStatus { paid, notPaid, cancelled }
```

Each value carries a `wireName` (`'paid'`, `'not_paid'`, `'cancelled'`), which is the form
GetPayIn's own APIs and the other SDKs use — for logs and payloads, not for branching.

### `CheckoutResultCode`

```dart
enum CheckoutResultCode {
  unreadableReturnLink,
  wrongInvoice,
  unexpectedInvoiceStatus,
  outcomeUnknown,
  checkoutUnavailable,
  wrongReturnState,
  paymentPending,
  cardAcceptancePaused,
}
```

Why a checkout was not reported as paid, when the reason is worth acting on. `message` is
text for the payer and changes with your app's language; this is the stable value to branch
on, and the key to look a message of your own up by.

| Code                      | What happened                                                                                                   |
| ------------------------- | --------------------------------------------------------------------------------------------------------------- |
| `unreadableReturnLink`    | The link's own fields could not be read. Alert on it: GetPayIn and this reader disagree about the shape.        |
| `wrongInvoice`            | A paid claim named an invoice other than the one it was bound to. A checkout passes over such a link.           |
| `unexpectedInvoiceStatus` | A paid claim (a link, the sheet's charge, a saved card) whose `invoice_status` is not `PAID`.                   |
| `outcomeUnknown`          | A charge was sent and its answer never arrived, or GetPayIn said the invoice was already paid.                  |
| `checkoutUnavailable`     | The sheet could not be shown at all and its hosted fallback was off. Nothing was charged.                       |
| `wrongReturnState`        | The link did not carry the `expectedReturnState`, so it is not this checkout's answer.                          |
| `paymentPending`          | The bank has not answered, so the payment may still go through. Only the sheet reports it. Do not charge again. |
| `cardAcceptancePaused`    | Card payments are paused for this merchant. Only the sheet reports it. Nothing was charged.                     |

A genuine decline carries no code at all, which is how it is told apart from a link that
could not be read. Only `checkoutUnavailable` and `cardAcceptancePaused` mean for certain that
nothing was charged; on every other code the payer may well have paid, so none of them is a
reason to ask for payment again before the invoice has been checked on your server. A switch
over the codes that treats every one it does not know as "check the invoice" is the safe
default.

### `CheckoutPresentation`

```dart
enum CheckoutPresentation { inApp, browser }
```

### Other exported types

`CheckoutOptions`, `CheckoutPresenter`, `CheckoutRequest`, `CheckoutLoadErrorCallback`,
`NavigationContext`, `NavigationVerdict`, `NavigationRequestInfo`,
`CheckoutWebViewSettings`.

### The default texts

`defaultLoadErrorMessage`, `defaultLinkErrorMessage`, `defaultCheckoutTitle`,
`defaultCloseLabel`, `defaultCloseAccessibilityLabel`, `closedByPayerMessage`,
`closedByUnmountMessage` and `closedByAppMessage` are exported so you can translate against
them, or recognise the message a cancelled result carries. `closedByAppMessage` is what an
in-app checkout settles with when your app takes its screen away in its own code. A reset
that takes the provider away too settles with `closedByUnmountMessage`; a provider mounted
above the navigator stays, so it reports `closedByAppMessage` even when the whole app is
replaced. A provider that goes while its screen stays, as one inside a router shell can,
takes the screen away with it. Both mean the screen went with no answer. After a failure
once the checkout page had loaded, neither is used: the checkout settles `notPaid` with
`outcomeUnknown`.

## Errors

All extend `GetPayInCheckoutError`, which implements `Exception` and carries a `message`.

| Error                          | When                                                                                                                                                                                                                             |
| ------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `GetPayInConfigError`          | `checkoutUrl` is not an `http(s)` URL, `returnUrl` has no scheme, `expectedInvoiceId` cannot be an invoice id, or `expectedReturnState` is not what the server accepts. Card saves throw it for any `expectedReturnState`.       |
| `GetPayInProviderMissingError` | An in-app checkout with no `GetPayInProvider` mounted, or one that cannot reach a `Navigator`.                                                                                                                                   |
| `GetPayInSessionBusyError`     | Another checkout is still open.                                                                                                                                                                                                  |

## Lower-level exports

These are the package's own decision-making, exported because they are useful for tests and
diagnostics. You do not need them for a normal integration.

| Export                                                                   | What it does                                                                                                                       |
| ------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------- |
| `readReturnClaim(url)`                                                   | What a return link says, before any rule about what it is allowed to mean.                                                         |
| `readCheckoutResult(url)`                                                | Turns GetPayIn's return link (`success`, `invoice_id`, `invoice_status`, `message`, `external_reference`) into a `CheckoutResult`. |
| `readReturnState(url)`                                                   | The `state` a link carries, or null for none, a repeated one, a look-alike name or a value the server never sends.                 |
| `returnStateMatches(url, expected)`                                      | True when a link carries the `return_state` that was expected, or none was.                                                        |
| `returnStatePattern`                                                     | What a `return_state` can be: 1 to 128 letters, digits, `-` and `_`.                                                               |
| `readCardSave(url, {expectedInvoiceId, expectedReturnState})`            | The same link, read as a card save. Its `expectedReturnState` is `Never?`: only `null` compiles.                                   |
| `cardSaveFromCheckout(result, {expectedInvoiceId, expectedReturnState})` | Reads a card save out of a `CheckoutResult`. Its `expectedReturnState` is `Never?` too.                                            |
| `resolveReturn(url, {expectedInvoiceId, expectedReturnState})`           | The same, bound to an invoice and a state. Both presentations use this.                                                            |
| `matchesReturnUrl(url, returnUrl)`                                       | True when `url` is the return link, whatever its query.                                                                            |
| `cancelledResult([message])`                                             | The result a payer who closed the checkout gets.                                                                                   |
| `resolvePresentation({platform, googlePayInApp, override})`              | The platform rule, as a pure function over a platform name.                                                                        |
| `classifyNavigation(url, context)`                                       | A `NavigationVerdict` for one navigation.                                                                                          |
| `CheckoutNavigationHandler`                                              | The web view's navigation decision, for embedding the checkout yourself.                                                           |
| `buildCheckoutWebViewSettings(platform)`                                 | The web view settings the wallets need.                                                                                            |

### Embedding the checkout in a web view of your own

`classifyNavigation` and `CheckoutNavigationHandler` both need the full picture of what the
app answers to, so neither has a default for it:

```dart
final handler = CheckoutNavigationHandler(
  returnUrl: 'myapp://payment-return',
  expectedInvoiceId: invoiceId,
  expectedReturnState: returnState,
  ownSchemes: hostAppSchemes(),
  onComplete: (result) => finish(result),
  onExternal: (url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
);

NavigationDelegate(
  onNavigationRequest: (request) {
    final allowed = handler(
      NavigationRequestInfo(url: request.url, isTopFrame: request.isMainFrame),
    );

    return allowed ? NavigationDecision.navigate : NavigationDecision.prevent;
  },
);
```

One handler belongs to one checkout: it completes at most once, so build a new one when the
checkout changes and keep the old one across rebuilds.
