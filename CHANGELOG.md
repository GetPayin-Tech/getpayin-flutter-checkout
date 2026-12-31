# Changelog

All notable changes to this package are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the package follows
[semantic versioning](https://semver.org/spec/v2.0.0.html).

## 0.3.0

The card page, `doc/paylink-fields.html`, changed in this version, and the payment sheet
refuses a copy from an earlier release with `page_outdated` before any charge. If you host it
for the payment sheet, make a new copy with `tool/write_fields_page.dart` (or take the one in
`doc/`) and upload it in place of the old one.

### Breaking

- `CheckoutResultCode` has three new values: `wrongReturnState`, `paymentPending` and
  `cardAcceptancePaused`. A `switch` over `result.code` that is exhaustive, or that treats
  every code it does not know as "check the invoice", needs a case for each. Of the three,
  `cardAcceptancePaused` is the only one where nothing was charged.
- `FieldsFailure` has three new values: `paymentPending`, `paymentRefused` and
  `cardAcceptancePaused`. Before, each was read as `unknown`, which handed the payer to the
  hosted checkout. Now `paymentPending` and `cardAcceptancePaused` end the sheet without a
  hand-over (`sendsPayerToHostedCheckout` is false for both, and `fatal` is true for both),
  and `paymentRefused` is a retry on the same form.
- A charge the bank has not answered is no longer reported as a decline the payer can retry.
  The fields page now forwards `pending`, and the sheet ends with `paymentPending` and tells
  the payer not to pay again. A wallet payment held the same way ends the same way. A saved
  card your own server holds can be returned as `notPaid` with `paymentPending` and ends the
  same way. Whatever status `chargeSavedCard` gave an answer carrying `paymentPending`, the
  sheet reports it as `notPaid`, never `paid`.
- The fields page states its protocol version. The card page sends `pageVersion` on `ready`
  and on every payment says whether the bank answered (`pending`, `false` included), and the
  wallet page writes `paylink-page-2` on its own address as soon as it has its token. A host
  that sees no version, or an older one, ends with `page_outdated` before any charge, on the
  card form and on the wallet button, so a page copied from 0.2.x is refused instead of
  reading a held payment as a decline. Host the new `doc/paylink-fields.html`. The wallet
  page is given 4 seconds after it loads to state its version. A wallet page that marks its
  charge inside that wait is not refused, because the charge is already out: the sheet
  settles any answer from it other than paid as `outcomeUnknown`, and never offers the
  wallet again.
- The return link reader now also reads `state` and `external_reference`. A return link whose
  own query carries a name that is a different spelling of either of them, such as `State`, `STATE` or
  `externalReference`, reads as `unreadableReturnLink`, as `Success` and `invoiceId` already
  did. Rename any query parameter of your own on the return link that looks like one of the
  read names.
- The wallet surface reads two new marks, `paylink-pending` and `paylink-paused`, off the
  wallet page's address, and only off the origin the integration registered: a mark on any
  other address is ignored. The wallet page you host has to be the 0.3.0 one for a held
  wallet payment to be reported, and for a merchant whose card payments are paused to end the
  sheet as `cardAcceptancePaused` instead of leaving the wallet button up. The paused mark is
  read after the wallet reports its charge too, because a paused merchant is refused
  before any charge, so nothing was charged: the sheet then ends as `cardAcceptancePaused` rather than
  waiting on the wallet or settling `outcomeUnknown`.
- `CheckoutResult` and `CardSaveResult` have a new field, `externalReference`, and
  `CheckoutResult` compares it. `FieldsReady` has an optional `pageVersion`, `FieldsPayment`
  an optional `pending`, and `resultFromPayment`, `returnLinkAnswers`, `settlePaidClaim`
  and `resolveReturn` take the state too.

### Added

- `expectedReturnState`, on `OpenCheckoutOptions`, `GetPayInCheckoutView`,
  `CheckoutNavigationHandler`, `WalletSurface` and `PaymentSheetConfiguration`. Pass the
  `return_state` your server sent on `/init`: a return link whose `state` differs, or that
  carries none, is passed over, and a paid claim read from one is `notPaid` with
  `wrongReturnState`. A value that is not 1 to 128 letters, digits, `-` and `_` is refused
  with `GetPayInConfigError`. `readReturnState`, `returnStateMatches` and
  `returnStatePattern` come with it. `saveCard` refuses it with `GetPayInConfigError`:
  `tokens/init` takes no `return_state`, so a card save's return link never carries a
  `state`.
- `readCardSave` and `cardSaveFromCheckout` take an `expectedReturnState` typed `Never?`, so
  only `null` compiles. A card save's return link never carries a `state`, so every save read
  against one would have come back `notSaved` with `wrongReturnState`; `saveCard` refuses it
  with `GetPayInConfigError` for the same reason.
- `externalReference` on `CheckoutResult` and `CardSaveResult`: the `external_reference` the
  return link carried, for information only. The app cannot check a signature, so your server
  verifies the link and acts only on the values that returns.
- `paymentPending` and `cardPaymentsPaused` on `PaymentSheetStrings`, the sheet's words for a
  held payment and for paused card payments.
- `WalletSurface.onChargingUnversioned`, called right after `onCharging` when the wallet
  page marked its charge before it had stated any version. A page that old reads a held
  payment as a decline, so report any answer from that surface other than paid as
  `outcomeUnknown` and never offer the wallet again. A custom layout without it offers that
  page's decline as a retry. `GetPayInPaymentSheet` handles it already.

### Changed

- `GetPayInCheckout.busy` stays true, and a new checkout or sheet throws
  `GetPayInSessionBusyError`, while a challenge checkout lent to a saved card's charge is
  still open after the payment sheet has closed. A second challenge is refused while the
  first is open.
- `doc/paylink-fields.html` forwards `pending` on a charge, states its version, and marks a
  held wallet charge, a paused merchant and its version on its own address.
- The documentation lists every field of the return link and which of them are signed, says
  that keeping a card from a hosted fields payment needs `tokenize` and
  `tokenization_consent_text` on `/init`, calls the consent wording GetPayIn's own,
  and explains what `expectedReturnState` does and does not protect against.

### Fixed

- Once a checkout has passed over a return link that says `success=1`, any later paid
  result is reported as `notPaid` with `outcomeUnknown`, so your server confirms the
  invoice. This covers the in-app checkout view, `GetPayInCheckout.open`, the browser
  sheet and the wallet button.
- The payment sheet keeps that mark for the whole sheet, so it still applies after a wallet
  decline puts a new wallet button on screen, and to a paid answer from the card box.
- A link in the return scheme or in one of your app's own schemes that is not the return
  link, and the return link itself when it comes from a frame inside the page, counts as a
  link passed over: closing the checkout afterward is reported as `outcomeUnknown`, and
  one that says `success=1` marks any later paid result the same way. This applies to the
  in-app checkout view, the wallet button and the browser sheet.
- The card box checks again, after asking the page where it is, that the card form is still
  complete and that the page has not started loading again, before it takes a payment.
- The result for a paid answer that your server has to confirm now reads: "The checkout
  could not confirm the result. Confirm the invoice on your server before you treat it as
  paid."
- The card box starts only after the card page's address is on the origin of the session,
  and checks the address again before it takes a payment. A page on another address ends
  the box the same way a page that did not load does.

## 0.2.1

The card page, `doc/paylink-fields.html`, changed in this version. If you host it for the
payment sheet, make a new copy with `tool/write_fields_page.dart` and upload it in place of
the old one. An older copy still works as it did with 0.2.0, but without the two fixes below
that live in the page: the SDK addresses, and the consent row's height.

### Added

- `PayLinkFieldsSession.tokenizationId` and `PayLinkFieldsSession.wasOpenedToKeepTheCard`,
  which say whether `/init` opened this payment to keep the payer's card as well as charge
  it. The payment sheet reads them: a payment opened to keep the card, taken on a sheet that
  was not told to ask for it, is paid and keeps no card, and nothing anywhere says so. The
  sheet now says it — through `onDiagnostic`, and in a debug build's log — before it opens.
  It is said rather than refused, because the payment itself is a good one.

### Fixed

- A drag that begins on the wallet button no longer counts as the payer opening the wallet.
  The row is a web view and the tap inside it cannot be seen from here, so a pointer going
  down over it was taken as the wallet being reached for: a scroll started there, followed
  by a notification or a call, held the sheet, turned saved cards off for the rest of it and
  reported a deliberate close as `outcomeUnknown`. It now takes a pointer that goes down and
  comes up without travelling.
- The addresses the card page will load an SDK from are written the way the page writes them
  back when comparing, so a host given to `write_fields_page.dart` with a trailing slash, or
  one with no path at all, no longer leaves the payer a page that quietly shows no wallet.

- An Android `intent:` link whose own target is a web page is loaded in the checkout rather
  than refused. A bank step can send one with `scheme=https` and no fallback page, and the
  payer was told the checkout needed an app their phone could not open — for a step that
  needed no app at all. The page is held to the rule a fallback page is held to, so such a
  link still reaches nothing a plain link could not.
- The card box grows with the consent row when GetPayIn's framed row is taller than a row of
  the sheet's own, which it is where the wording wraps to a second line. The box is a fixed
  height around a web view, so the tick sat below the fold and the pay button refused with
  nothing on screen saying why. The page reports the row's height and the box takes it.

- The payment sheet ends when the card page loads again while a charge is running, instead
  of waiting for an answer that can no longer reach it. The page that sent the charge is
  gone and the one replacing it knows nothing of it, so the payer was left on an empty card
  form with Pay off and Back refused. It settles by the same rule as any other failure of
  the box: `outcomeUnknown` once the gateway had the charge, nothing charged before that.

- A saved card could be charged after a wallet the payer opened had gone quiet. The sheet
  lets go 15 seconds after the payer comes back with no charge started, and that hold now
  releases the card form only: a saved card is charged on an invoice of its own, so a slow
  wallet charge landing after it would be a second payment for the same order, which no
  per-invoice rule can refuse. The card form pays this invoice and stays open.
- A checkout opened without `expectedInvoiceId` took a return link for any invoice. It now
  binds to the invoice its own `checkout_url` names, which `/init` always puts there, so a
  link for another invoice is passed over and the checkout goes on waiting for its own. This
  covers `GetPayInCheckout.open`, `GetPayInCheckout.saveCard` and `GetPayInCheckoutView`;
  the payment sheet already bound to its session's invoice.
- The payment sheet answers when the app takes away the navigator it was opened from — a
  shell route, a tab, or a `MaterialApp` rebuilt on sign-out. Nothing pops the route then,
  so `GetPayInPaymentSheet.show` waited for an answer that could not come and the
  one-checkout guard stayed held for the rest of the process. It now settles the way closing
  does: `outcomeUnknown` while a charge is out, cancelled otherwise.

## 0.2.0

The first version on pub.dev. Version 0.1.0 was tagged in the repository but never
published, so this entry lists everything that changed since that tag.

### Added

- `CheckoutResultCode.outcomeUnknown`, for a charge that went out and whose answer never
  came back — the network went, the page died, the payer closed the sheet mid-charge, your
  own server threw after it had called — and for an invoice GetPayIn says is already paid.
  The one result that is neither a payment nor a refusal: read the invoice, and never take
  payment again on it. `PaymentSheetStrings.outcomeUnknown` is what the payer is told then;
  never "try another card", because the card may already have been charged.
- `closedByAppMessage`: a checkout screen your app takes away in its own code settles as
  `cancelled` with it, or with `closedByUnmountMessage` when the provider went with it, so
  `open()` always returns and the next checkout can open.
- `GetPayInCheckoutView.onPageLoaded`, which tells a failure that may follow a charge from
  one before the checkout ever loaded.
- `FieldsFailure.alreadyPaid`, `notPayable`, `expired` and `consentRequired`, so every code
  GetPayIn's fields send about a payment has a name, and `FieldsFailure.pageOutdated` for a
  card page older than the package.
- `WalletSurface.onCharging`, which says a wallet charge is out; `onChargingAfterLeaving`,
  which says it was marked as the button left the screen; `onUnavailable`, which says
  the page cannot show the wallet at all; and `onChallenge`, which says the issuer's 3-D
  Secure check is up on the wallet's page, or has gone.
- `FieldsPayment.attempt` and `FieldsError.attempt`, the code that ties an answer or a
  failure to the charge it belongs to.
- `CardFieldsController.onRefused`, one line for each message the card box refused and why.

### Changed

- `GetPayInPaymentSheet` is opened with `GetPayInPaymentSheet.show` and has no public
  constructor. The sheet ends by closing its own route, so placed on a screen of your own it
  would close that screen, and nobody would receive the result.
- The card page you host is generated by this package: generate it again and upload the new
  copy with every update. The sheet hands the page a key when it starts it and takes only
  messages that carry the key back, because anything the page frames can post to it. A page
  from an older version sends no key; the sheet notices before the payer can pay and hands
  them to the hosted checkout with `page_outdated`.
- The card page loads an SDK its own link names only from a GetPayIn host it was generated for,
  because a payer may be sent a link to it. Name every GetPayIn host whose wallet payments it takes,
  with `buildFieldsPageHtml(otherSdkUrls:)` or as more hosts to `tool/write_fields_page.dart`.
- A checkout is settled only by a return link that arrives while it is watching. The package
  listens for deep links once, as `GetPayInProvider` mounts, and a link that reaches the app
  with no checkout waiting for one is dropped. Neither source `app_links` offers is tied to a
  live checkout, so the ordering is decided here rather than taken from it. A dropped link,
  and one that settled a checkout, is refused for ten minutes after. See
  [Setup](doc/setup.md) if your app reads links of its own.
- Bound to `expectedInvoiceId`, every checkout (the browser sheet, the in-app screen and the
  wallet button) passes over a return link that names another invoice, or none, and goes on
  waiting for its own; before, the in-app screen and the wallet took a "not paid" in it as
  the answer. `GetPayInCheckoutView.onPassedOver` and
  `CheckoutNavigationHandler.onPassedOver` say when. A link that names its invoice is
  taken even when its result cannot be read. A checkout that closes with no answer after
  passing over a link settles `outcomeUnknown`, and so does a card save.
- The payment sheet holds every result to the session's invoice when `expectedInvoiceId` is
  left out. A value that is not an invoice id, a `returnUrl` with no scheme, or a session
  whose `checkout_url` is not a web link makes `show()` throw a `GetPayInConfigError` before
  the sheet opens.
- `onDiagnostic` says why the card box refused a message or handed the payer over. Blocked
  links and dropped return links are logged in debug builds only, without what they carried.
- `formatAmount` reads its amount in hundredths whatever the currency, which is how GetPayIn
  keeps and charges every amount. The pay button showed ¥2,500 as ¥250,000, and 97.42 JOD as
  9.742 JOD.
- What `chargeSavedCard` returns is held to the same rule as every other claim of payment: a
  `paid` naming an invoice status other than `PAID` is `notPaid`. A charge on a token makes
  its own invoice, so it is not held to `expectedInvoiceId`.
- The one-checkout-at-a-time guard covers the payment sheet too, and the sheet lends its
  place to the one checkout `chargeSavedCard` opens for an issuer's challenge.
- A return link with a bracket or a control character in a field name is unreadable. A
  server may read such a name as one of the link's fields, and the app and a server checking
  the link's signature must read the same values.
- In the app's own screen, a page that fails after the checkout has loaded is drawn over the
  checkout, which stays loaded underneath. From then on the checkout settles `notPaid` with
  `outcomeUnknown` however it goes without an answer: the payer's close, your app taking the
  screen away, or the provider going. The default texts never ask the payer to try again, or
  say that nothing was charged.
- Checkout links and server errors are written to the log in debug builds only.
- The docs no longer say a `cancelled` checkout means the payer did not pay, ask for
  `android:launchMode="singleTop"` and say why `singleTask` is wrong, and agree that the
  payment sheet can take a sale that also keeps the card.

### Fixed

Every fix here closes a way a payer could be invited to pay a second time for a card that
may already have been charged, or a way a payment that went through was reported otherwise.

- Nothing in flight is reported as `cancelled`. From the tap on Pay until the answer, while
  your server charges a saved card, and from the payer opening the wallet until it answers,
  the payment sheet refuses a swipe, a tap outside and Android Back, shuts every other way to
  pay, and keeps one close, which settles `outcomeUnknown`. The wallet counts as opened when
  the app goes to the background within 10 seconds of a touch on its button. A wallet that
  starts no charge within 15 seconds of the payer coming back frees the sheet again, and
  closing after it still settles `outcomeUnknown`.
- A wallet payment that gets the issuer's 3-D Secure check gives the check the whole sheet,
  as a card's does, and holds the sheet while it is up. It was drawn inside the wallet's
  button-high row, where the payer could not answer it. The card page changed with it:
  generate it again and upload the new copy.
- The wallet button's page may go only to your registered origin, GetPayIn's own pages and
  the return link, as the card box's may go only to your origin. It could go to any web
  page, which could then hand back a "paid" for the invoice.
- A `GetPayInProvider` that goes while its checkout screen stays, as one inside a router
  shell can, takes the screen away with it. The screen stayed, and its close button no
  longer reached anything.
- A `GetPayInCheckoutView` given a new checkout ignores the web view it replaced. A return
  link from the old page could end the new checkout with the old one's answer.
- A wallet charge marked after its button left the screen, or while the payer was in another
  wallet, makes whatever the sheet reports next `outcomeUnknown`, and the sheet no longer
  frees itself for a second payment when that wallet's hold ends.
- An error the page could not name, arriving after the charge had gone out, handed the payer
  to the hosted checkout. Nothing falls back once a charge is out.
- A card form that fails while another payment is in flight waits for that payment to end
  before it hands the payer over, and after a wallet that never answered it settles
  `outcomeUnknown` instead. GetPayIn saying the invoice is already paid waits the same way, so
  the wallet charge that paid it is reported as paid.
- A late failure of one card charge could end the next one, and an error the SDK reported on
  its own could end whatever charge was running. Each charge's failure now carries that
  charge's own code.
- A card page that could not be reached could leave the sheet waiting for an answer that
  would never come. It now ends the attempt as one that cannot run. While the page loads
  again, Pay is off until its fields are back.
- A card page that did not load left an empty card box with Pay off. It now hands the payer
  over. A wallet that cannot be shown, its page included, left an empty row. It is taken
  away, and the log says why.
- A saved card's charge that outlasted the sheet could open its bank step over a checkout
  the app opened afterwards. It can open one only while its own sheet is open.
- Unticking the box that keeps the card just before Pay sent the payer to the hosted
  checkout. They are asked to tick it again on the same form.
- The reason for a decline stayed on screen during the next charge. It is cleared on Pay.
- A payer whose wallet payment was declined could try again, and the second answer went
  nowhere. The wallet is rebuilt after a decline.
- An exception from `chargeSavedCard` offered the payer another card. The sheet settles with
  `outcomeUnknown` instead.
- On Android, an `intent:` link from a bank's step opens the app it names, under the same
  rules as any other link, or its web page (`browser_fallback_url`) when no app takes it. A
  fallback that cannot be decoded is shown as a link the phone could not open, and the
  fallback page loads only into the checkout it came from.
- On iPhone, a load the web view only cancelled, as one bank redirect replaces another, no
  longer interrupts the checkout.
- On a phone with a notch, the payment sheet stays below the status bar with the keyboard up
  or down, and a 3-D Secure challenge fits whole above the keyboard.

## 0.1.0

First release: the Flutter port of
[`@getpayin/expo-checkout`](https://www.npmjs.com/package/@getpayin/expo-checkout), with the
same checkout, the same return-link rules and the same security model.

### Added

- `GetPayInCheckout.open`, `presentationFor` and `busy`.
- `GetPayInProvider`, which presents the checkout as a full-screen route on the app's own
  `Navigator`, so the system back button closes it.
- `GetPayInCheckoutView`, for putting the checkout in a screen of your own.
- `declareHostAppSchemes`, which replaces the Expo package's reading of `app.json`: Flutter
  has no app config to read at runtime.
- `PaymentReturnRedirect`, for keeping `go_router` from opening the return link as a route.
- Google Pay in the app's own screen through
  `AndroidWebViewController.setPaymentRequestEnabled`, applied before the page loads.
- The browser-sheet presentation on `url_launcher`, with the sheet's dismissal read from the
  app's own lifecycle and a grace period for a return link that races it.
- `GetPayInPaymentSheet`: the same payment taken on a sheet in your own app, with a wallet
  button, the payer's saved cards, a card form and one pay button, running on GetPayIn's
  hosted card fields. The card number and security code are still rendered by the gateway,
  on a page you host at your registered origin; everything around them is Flutter. See
  [The payment sheet](doc/payment-sheet.md).
- `PayLinkFieldsSession`, `FieldsFailure`, `CardFieldsController`, `WalletSurface`,
  `buildFieldsPageHtml` and the `FieldsEvent` family, so a different sheet can be built from
  the same pieces.
- `CardFieldsSnapshot` and `applyFieldsEvent`: what the card box knows is a value, and what
  an event means to it is a pure function over that value.
- `CheckoutResultCode.checkoutUnavailable`, for a sheet that could not be shown at all with
  the fallback to the hosted checkout turned off. Nothing was charged and nothing was
  declined.
- `GetPayInCheckout.saveCard`: vault a card through a hosted tokenization run, read as a
  card save rather than as a payment. A verification authorizes one unit, vaults the card
  and releases the hold, so its invoice ends `VOIDED` and the payment rules would have
  called every successful save a failure. `CardSaveResult` says `saved`, `notSaved` or
  `cancelled`, and carries the verification's own state. The token is not on the return link
  and never reaches the app; it arrives with the `card_token.created` webhook. See
  [Saving a card](doc/saving-a-card.md).
- `invoiceIdInCheckoutUrl`, which reads the invoice id out of a `checkout_url` or
  `tokenization_url` so a run can be bound to its own result.
- `readReturnClaim`, the reading of a return link before any rule about what it may mean,
  which is what lets a card save and a payment share one parser.

### Notes

- The frame rule holds on both platforms here, not iOS only: `webview_flutter` reports
  whether a navigation came from the main frame on Android as well.
- `expectedInvoiceId: null` means "no invoice to bind to". Dart cannot tell that apart from
  a field your server left out of its JSON, so make your server always send the invoice id.
