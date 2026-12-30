import 'dart:convert';

/// The channel the fields page posts its events on.
const String fieldsChannelName = 'PayLinkFields';

/// The fragment the wallet page sets on its own address once its charge is out.
///
/// The wallet surface has no channel, because WebKit turns Apple Pay off on a page the host
/// has scripted, so its address is the one thing the page can change and the host can see.
const String walletChargingFragment = 'paylink-charging';

/// The fragment the wallet page sets on its own address when it cannot show the wallet.
///
/// Set only before its button is up: the SDK address it was sent is not one it was made
/// for, it could not start, or the wallet is not available on this phone. Once the button is
/// up, a wallet error is about one attempt, and the button stays.
const String walletUnavailableFragment = 'paylink-wallet-unavailable';

/// The fragment the wallet page sets on its own address while the issuer's 3-D Secure check
/// is up.
///
/// GetPayIn's SDK draws the check over the whole page, and the wallet row is a button's
/// height, so the host gives the page room for it until the check has gone.
const String walletChallengeFragment = 'paylink-challenge';

/// The fragment the wallet page sets on its own address when the check has gone with no
/// charge: the payer gave up, or the issuer said no. A check that is passed is followed by
/// [walletChargingFragment] instead.
const String walletChallengeEndedFragment = 'paylink-challenge-ended';

/// The fragment the wallet page sets when the bank has not answered its charge.
///
/// The payment may still go through, so the host reports it as held rather than as a
/// decline, and never offers the payer another way to pay it.
const String walletPendingFragment = 'paylink-pending';

/// The version of the protocol this build of the page speaks with the host.
///
/// The page states it on `ready`, and the wallet page states it on its own address with
/// [walletPageFragmentPrefix]. A host that sees none, or a lower one, refuses the page
/// before any charge, because a page that predates a message the host relies on reads as a
/// decline what is in fact a payment that may still go through. The page copied from 0.2.1
/// states none, and is version 1 in all but name.
const int fieldsPageVersion = 2;

/// The fragment the wallet page sets when card payments are paused for this merchant.
///
/// Nothing was charged, and the hosted checkout is paused too. Set whether or not the wallet
/// button is up, because once it is up the page keeps it for another attempt, and a paused
/// merchant has no other attempt to make: the host ends the sheet and says so.
const String walletPausedFragment = 'paylink-paused';

/// What the payer's app reports when the page it was given is older than this package.
const String outdatedPageMessage =
    'The card fields page is older than this package. Host the paylink-fields.html of the '
    'release the app depends on.';

/// The start of the fragment the wallet page sets to state its version, which is this prefix
/// followed by the number: `paylink-page-2`.
///
/// The wallet page has no channel, so it states its version the way it states everything
/// else, on its own address, as soon as it has read the token it was started with.
const String walletPageFragmentPrefix = 'paylink-page-';

/// Where GetPayIn at [host] serves its SDK, for a page that should load it from there.
///
/// A closing slash on the host is dropped, so the address is the one `/init` reports and
/// the page's check of it matches.
String paylinkSdkUrl(String host) =>
    '${host.replaceFirst(RegExp(r'/+$'), '')}/sdk/paylink-fields-v1.js';

/// Builds the page that hosts GetPayIn's card fields.
///
/// **You host this file yourself**, on the origin registered on your integration, over
/// HTTPS. That is not a formality: the origin is baked into the capture context CyberSource
/// issues and checked on every call, so fields served from anywhere else render nothing at
/// all. The sheet loads this page into a web view and drives it over [fieldsChannelName].
///
/// The page is deliberately inert until it is told to start. In the sheet it waits for the
/// host to hand it a client token over the channel, so the token never reaches the page's
/// URL — and so never reaches your access log, the web view's history, or a `Referer`
/// header. The wallet surface has no channel (a web view the host has scripted cannot show
/// Apple Pay), so there the token arrives in the fragment, which browsers do not send.
///
/// Everything it does, it does through GetPayIn: the SDK comes from [sdkUrl], the capture
/// context, payer authentication and the charge are GetPayIn's endpoints, and the card
/// iframes are the gateway's own. Nothing here talks to a gateway directly.
///
/// The wallet button reads its configuration from the page's own link, and anyone can send
/// a payer a link to your page. So the page loads an SDK that link names only when it is
/// [sdkUrl] or one of [otherSdkUrls], compared by address and path: list every other GetPayIn
/// whose wallet payments this page takes. The card form is told its SDK by the sheet itself,
/// which no link can reach.
String buildFieldsPageHtml({
  required String sdkUrl,
  List<String> otherSdkUrls = const <String>[],
  String channel = fieldsChannelName,
}) {
  final script = jsonEncode(sdkUrl);
  final known = jsonEncode(
    <String>[sdkUrl, ...otherSdkUrls].map(_addressAndPath).toList(),
  );
  final channelName = jsonEncode(channel);
  final charging = jsonEncode(walletChargingFragment);
  final unavailable = jsonEncode(walletUnavailableFragment);
  final challenge = jsonEncode(walletChallengeFragment);
  final challengeEnded = jsonEncode(walletChallengeEndedFragment);
  final pending = jsonEncode(walletPendingFragment);
  final paused = jsonEncode(walletPausedFragment);
  final version = jsonEncode(fieldsPageVersion);
  final versionMark = jsonEncode('$walletPageFragmentPrefix$fieldsPageVersion');

  return '''
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
<title>Card</title>
<style>
  :root { color-scheme: light; }
  * { box-sizing: border-box; }
  html, body { margin: 0; padding: 0; background: transparent; }
  body {
    font: 16px/1.4 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
    color: #30313d;
    -webkit-text-size-adjust: 100%;
  }
  #box { border: 1px solid var(--border, #e6e6e6); border-radius: 8px; overflow: hidden; background: #fff; }
  #box.invalid { border-color: var(--danger, #df1b41); }
  .row { display: flex; }
  .row[hidden] { display: none; }
  .cell { position: relative; flex: 1; height: var(--rowHeight, 56px); padding: 0 12px; display: flex; align-items: center; }
  .cell + .cell { border-left: 1px solid var(--border, #e6e6e6); }
  .row:not([hidden]) ~ .row { border-top: 1px solid var(--border, #e6e6e6); }
  .cell > div, .cell > input { width: 100%; height: 100%; }
  input {
    border: 0; outline: 0; background: transparent; font: inherit; color: inherit;
    padding: 0; min-width: 0;
  }
  input::placeholder { color: var(--placeholder, #a3acb9); }
  .marks {
    position: absolute; right: 12px; top: 50%; transform: translateY(-50%);
    display: flex; gap: 4px; pointer-events: none;
  }
  .mark {
    width: 34px; height: 23px; border-radius: 4px; background: #fff;
    border: 1px solid #e3e5e9; box-shadow: 0 1px 1px rgba(16, 24, 40, 0.06);
    display: block; object-fit: contain; padding: 2px;
  }
  .mark[hidden] { display: none; }
  .hint { width: 34px; height: 23px; display: block; }
  /* The gateway's wallet widget renders its own launchers at its own size. These are the
     same rules GetPayIn's own checkout puts around it, so the button is one row of this
     form rather than a panel sitting on top of one. */
  /* GetPayIn's SDK writes this row, wording and all, so that it can evidence what the payer
     agreed to. The page says where it sits and how much room it gets, never what it says.

     Newer SDKs frame a document GetPayIn serves rather than writing the row into this page,
     which is what lets it stand as evidence: a page around it can hide the frame, but it
     cannot tick it. So the container is a plain block that the frame fills, and grows with
     it: wording that wraps to a second line in another language has to be readable, because
     a row the payer cannot read is a row they do not tick and a card that is not kept.

     The two rules below still style the row an older SDK writes in place. */
  #consent { min-height: var(--rowHeight, 56px); display: block; }
  #consent[hidden] { display: none; }
  #consent [data-paylink-consent-frame] {
    display: block; width: 100%; min-height: var(--rowHeight, 56px); border: 0;
  }
  #consent [data-paylink-consent-row] {
    display: flex; align-items: center; gap: 10px; width: 100%;
    min-height: var(--rowHeight, 56px); font-size: 14px; color: var(--text, #30313d);
  }
  #consent [data-paylink-consent] { width: 18px; height: 18px; accent-color: var(--accent, #0570de); }

  #wallet { min-height: var(--rowHeight, 56px); }
  #wallet .app { display: flex; flex: 1; gap: 12px; align-items: stretch; }
  #wallet .app > * { flex: 1 1 0; min-width: 0; width: auto; margin: 0; }
  #wallet .launcher-googlepay { height: var(--rowHeight, 56px); border: 0; }
  #wallet apple-pay-button {
    --apple-pay-button-width: 100%;
    --apple-pay-button-height: var(--rowHeight, 56px);
    --apple-pay-button-border-radius: var(--radius, 8px);
    width: 100%;
  }
</style>
</head>
<body>
  <div id="card">
    <div id="box">
      <div class="row" id="name-row" hidden><div class="cell"><input id="name" autocomplete="cc-name" aria-label="Name on card"></div></div>
      <div class="row"><div class="cell"><div id="number"></div><span class="marks" id="marks"><img class="mark" data-brand="visa" src="data:image/png;base64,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" alt=""><img class="mark" data-brand="mastercard" src="data:image/png;base64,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" alt=""><img class="mark" data-brand="amex" src="data:image/png;base64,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" alt=""></span></div></div>
      <div class="row">
        <div class="cell"><input id="expiry" inputmode="numeric" autocomplete="cc-exp" aria-label="Expiry"></div>
        <div class="cell"><div id="cvc"></div><span class="marks"><svg class="hint" viewBox="0 0 34 23" fill="none" aria-hidden="true"><rect x="1.2" y="1.6" width="22" height="14.6" rx="2.8" stroke="#3a3b45" stroke-width="2"/><path d="M1.2 6.3h22" stroke="#3a3b45" stroke-width="2.4"/><path d="M4.8 11.8h5.4" stroke="#3a3b45" stroke-width="2" stroke-linecap="round"/><path d="M17.4 17.9 14.9 20.4" stroke="#3a3b45" stroke-width="2.2" stroke-linecap="round"/><circle cx="22.6" cy="13.1" r="6.8" fill="#fff" stroke="#3a3b45" stroke-width="2"/><text x="22.6" y="15.5" font-size="5.9" font-weight="700" fill="#3a3b45" text-anchor="middle" font-family="-apple-system,Helvetica,sans-serif">CVV</text></svg></span></div>
      </div>
    </div>
  </div>
  <div id="consent" hidden></div>
  <div id="wallet" hidden></div>

<script>
(function () {
  var CHANNEL = $channelName;
  var DEFAULT_SDK = $script;
  var KNOWN_SDKS = $known;
  var CHARGING = $charging;
  var UNAVAILABLE = $unavailable;
  var CHALLENGE = $challenge;
  var CHALLENGE_ENDED = $challengeEnded;
  var PENDING = $pending;
  var PAUSED = $paused;

  /*
   * The protocol this page speaks with the host. The card page states VERSION on ready, and
   * the wallet page, which has no channel, writes VERSION_MARK on its own address as soon as
   * it has its token. A host that sees neither, or a lower number, refuses the page before
   * any charge.
   */
  var VERSION = $version;
  var VERSION_MARK = $versionMark;
  var fields = null;
  var started = false;
  var loading = null;
  var inWallet = false;
  var walletShown = false;
  var challengeShown = false;

  /*
   * The wallet page has no channel, so a failure it posts reaches nobody, and the host would
   * be left with an empty row where the button should be. Until the button is up, the page
   * says on its own address that it cannot show the wallet. After that a failure is about
   * one attempt, and the button stays.
   */
  function walletUnavailable() {
    if (!walletShown) { window.location.hash = UNAVAILABLE; }
  }

  /*
   * The issuer's check is drawn over the whole page, and the wallet row is a button's height.
   * The page says on its address while the check is up, so the host makes room for it, and
   * says when it has gone with no charge, so the host gives the row back. A check that is
   * passed is followed by the charge's own mark.
   */
  function walletChallenge() {
    challengeShown = true;
    window.location.hash = CHALLENGE;
  }

  function walletChallengeEnded() {
    if (challengeShown) {
      challengeShown = false;
      window.location.hash = CHALLENGE_ENDED;
    }
  }

  /*
   * A charge the bank has not answered may still go through. The wallet page has no channel
   * to say so on, so it says it on its own address, and the host holds the payment as
   * unsettled instead of reading the return link as a decline.
   */
  function walletPending() {
    challengeShown = false;
    window.location.hash = PENDING;
  }

  /*
   * Card payments paused for this merchant refuse every charge, the wallet's included, and
   * the hosted checkout is paused too. The wallet page has no channel to say so on, and the
   * button stays up after a failure, so it says it on its own address, button or not, and
   * the host ends the sheet.
   */
  function walletPaused() {
    challengeShown = false;
    window.location.hash = PAUSED;
  }

  /*
   * The key the host handed this page when it started the fields. Every message carries it:
   * the channel is open to every frame on this page, and only this page was handed the key,
   * so the host takes a message only when it has it.
   */
  var pageKey = null;

  /* The consent row is the only row whose height the host cannot know: GetPayIn frames it,
     and wording that wraps -- as it does in Arabic -- makes it taller than a row. The box
     the host draws is a fixed height, so a row that grew without saying so would have its
     tick below the fold of a web view nobody can scroll to. */
  function watchConsentHeight(box) {
    if (!box || typeof window.ResizeObserver !== 'function') {
      return;
    }

    var said = 0;

    new window.ResizeObserver(function () {
      var tall = Math.ceil(box.getBoundingClientRect().height);

      if (tall > 0 && tall !== said) {
        said = tall;
        post({ type: 'consentheight', pixels: tall });
      }
    }).observe(box);
  }

  function post(message) {
    var channel = window[CHANNEL];

    if (pageKey) { message.pageKey = pageKey; }

    if (channel && typeof channel.postMessage === 'function') {
      channel.postMessage(JSON.stringify(message));
    }
  }

  /*
   * A failure carries a charge's code only when it is that charge's own, and then the code
   * that charge was sent with, kept with the call that made it. The host takes a failure
   * during a charge only when it carries that charge's code, so a late failure of an earlier
   * charge cannot end a later one, and an error the SDK reports on its own, which carries no
   * code, cannot end one at all: the charge's own answer says how it ended.
   */
  function fail(error, code) {
    var failure = {
      type: 'error',
      code: (error && error.code) || 'unknown',
      message: (error && error.message) || 'The card could not be taken.'
    };

    if (code) { failure.attempt = code; }

    post(failure);

    if (inWallet && failure.code === 'payment_pending') {
      walletPending();
    } else if (inWallet && failure.code === 'card_acceptance_paused') {
      walletPaused();
    } else if (inWallet) {
      walletUnavailable();
      walletChallengeEnded();
    }
  }

  /**
   * Loads GetPayIn's SDK, from wherever this payment's GetPayIn environment serves it.
   *
   * Fetched rather than written into the page because the page is hosted once and a payment
   * knows which GetPayIn environment it belongs to: a page pinned to one environment, paid
   * with a token minted on another, fails with an error naming the wrong system. The host says which,
   * and the address it came from is the one that minted the token.
   *
   * Your Content Security Policy has to allow script from every GetPayIn environment you
   * take payments on. One load per page: a second call waits on the first.
   */
  function loadSdk(url) {
    if (loading) { return loading; }

    loading = new Promise(function (resolve, reject) {
      var tag = document.createElement('script');

      tag.src = url || DEFAULT_SDK;
      tag.async = false;
      tag.onload = resolve;
      tag.onerror = function () {
        reject({ code: 'library_unavailable', message: 'The card fields library could not be loaded.' });
      };

      document.head.appendChild(tag);
    });

    return loading;
  }

  /**
   * The SDK address a link names, when it is one this page was made for, or null.
   *
   * A script loaded here runs as your site, so only an address this page was made for is
   * loaded. Compared by origin and path, so a query GetPayIn adds does not matter.
   */
  function knownSdk(url) {
    try {
      var parsed = new URL(url, window.location.href);

      var path = (parsed.pathname || '/').replace(new RegExp('/{2,}', 'g'), '/');

      return KNOWN_SDKS.indexOf(parsed.origin + path) === -1 ? null : parsed.href;
    } catch (error) {
      return null;
    }
  }

  function applyStyle(style) {
    if (!style) { return; }

    Object.keys(style).forEach(function (name) {
      document.documentElement.style.setProperty('--' + name, style[name]);
    });
  }

  function expiry() {
    var parts = String(document.getElementById('expiry').value || '').split('/');
    var year = (parts[1] || '').trim();

    return {
      expirationMonth: (parts[0] || '').trim(),
      expirationYear: year.length === 2 ? String(2000 + Number(year)) : year
    };
  }

  function formatExpiry(raw) {
    var digits = String(raw || '').replace(/[^0-9]/g, '').slice(0, 4);

    return digits.length < 3 ? digits : digits.slice(0, 2) + ' / ' + digits.slice(2);
  }

  /**
   * True while the card is still in date. The last moment it is good for is the end of the
   * month printed on it, so the first of the next month is the comparison.
   */
  function expiryValid(parts) {
    var month = Number(parts.expirationMonth);
    var year = Number(parts.expirationYear);

    if (!(month >= 1 && month <= 12) || !(year >= 2000)) { return false; }

    return new Date(year, month, 1) > new Date();
  }

  /**
   * The name is reported rather than judged: what counts as a name the charge can be billed
   * to is the host's rule, and the page would only be a second place to keep it.
   */
  function watchName(label) {
    var input = document.getElementById('name');

    input.placeholder = label || 'Name on card';
    document.getElementById('name-row').hidden = false;

    input.addEventListener('input', function () {
      post({
        type: 'change',
        field: 'name',
        empty: input.value.trim().length === 0,
        value: input.value,
        couldBeValid: true
      });
    });
  }

  function watchExpiry(label) {
    var input = document.getElementById('expiry');

    input.placeholder = label || 'MM / YY';

    input.addEventListener('input', function () {
      input.value = formatExpiry(input.value);

      post({
        type: 'change',
        field: 'expiry',
        valid: expiryValid(expiry()),
        empty: input.value.length === 0,
        couldBeValid: true
      });
    });
  }

  /**
   * Shows the networks a card could still be on, narrowing to one as the gateway decides.
   *
   * The number itself is rendered by the gateway in its own frame, so these sit beside it
   * in the page's own markup and take no pointer events: a tap anywhere in the row still
   * belongs to the field.
   */
  function showBrands(state) {
    var detected = (state && state.card) || [];
    var named = detected.length === 1 ? String(detected[0].name || '') : '';
    var marks = document.querySelectorAll('#marks .mark');

    for (var index = 0; index < marks.length; index++) {
      marks[index].hidden = named !== '' && marks[index].dataset.brand !== named;
    }
  }

  function listen(instance, walletMode) {
    instance.on('change', function (event) {
      var state = event.state || {};

      if (event.field === 'number') { showBrands(state); }

      post({
        type: 'change',
        field: event.field,
        valid: !!state.valid,
        empty: !!state.empty,
        couldBeValid: state.couldBeValid !== false
      });
    });
    instance.on('authenticating', function (event) {
      var stage = (event && event.stage) || 'setup';

      post({ type: 'authenticating', stage: stage });

      if (inWallet && stage === 'challenge') { walletChallenge(); }
    });
    instance.on('charging', function () { post({ type: 'charging' }); });
    instance.on('walletready', function (event) {
      walletShown = true;
      post({ type: 'walletready', paymentTypes: (event && event.paymentTypes) || [] });
    });
    instance.on('walleterror', function (event) {
      post({ type: 'walleterror', message: event && event.message });

      if (inWallet) {
        walletUnavailable();
        walletChallengeEnded();
      }
    });
    instance.on('error', fail);

    if (walletMode) { relayWalletOutcome(instance); }
  }

  /**
   * A wallet payer never calls pay(), so the outcome arrives as an event. With no channel to
   * answer on, the page does what a browser would: it goes to the return link, which the
   * host reads off the navigation.
   *
   * The charge runs for a few seconds after the wallet's own sheet has closed, so the page
   * says when it is out the same way, on its own address, and the host holds still until
   * the answer.
   */
  function relayWalletOutcome(instance) {
    function go(result) {
      if (result && result.pending) { walletPending(); return; }

      if (result && result.returnUrl) { window.location.href = result.returnUrl; }
    }

    instance.on('charging', function () {
      challengeShown = false;
      window.location.hash = CHARGING;
    });
    instance.on('success', go);
    instance.on('declined', go);
  }

  function start(config, walletMode) {
    if (started) { return; }

    started = true;
    inWallet = !!walletMode;
    pageKey = config.pageKey || null;

    loadSdk(config.sdkUrl).then(function () {
      mount(config, walletMode);
    }).catch(fail);
  }

  function mount(config, walletMode) {
    applyStyle(config.style);

    var wallets = config.wallets || [];
    var options = {
      clientToken: config.clientToken,
      number: '#number',
      securityCode: '#cvc',
      numberOptions: { placeholder: config.cardNumberLabel || 'Card number' },
      securityCodeOptions: { placeholder: config.securityCodeLabel || 'CVC' },
      styles: config.fieldStyles || {
        input: { 'font-size': '16px', 'font-family': 'inherit', color: '#30313d' },
        '::placeholder': { color: '#a3acb9' },
        invalid: { color: '#df1b41' }
      }
    };

    if (config.collectConsent) {
      options.consent = '#consent';
      document.getElementById('consent').hidden = false;
      watchConsentHeight(document.getElementById('consent'));
    }

    if (wallets.length > 0) {
      options.wallets = wallets;
      options.wallet = '#wallet';
      document.getElementById('wallet').hidden = false;
    }

    if (walletMode) {
      document.getElementById('card').hidden = true;
    }

    try {
      fields = PayLink.fields(options);
    } catch (error) {
      fail(error);
      return;
    }

    listen(fields, walletMode);
    watchExpiry(config.expiryLabel);

    if (config.collectName) { watchName(config.nameLabel); }

    fields.mount().then(function (ready) {
      post({
        type: 'ready',
        pageVersion: VERSION,
        amountMinor: ready.amountMinor,
        currency: ready.currency
      });
    }).catch(fail);
  }

  window.__paylinkHost = {
    start: function (config) { start(config || {}, false); },
    pay: function (options) {
      var asked = options || {};

      if (!fields) {
        fail({ code: 'not_mounted', message: 'The card fields are not ready.' }, asked.attempt);
        return;
      }

      var parts = expiry();

      if (asked.billing) { parts.billing = asked.billing; }
      if (asked.tokenize) { parts.tokenize = true; }

      fields.pay(parts).then(function (result) {
        post({
          type: 'payment',
          success: !!result.success,
          message: result.message,
          reasonCode: result.reasonCode,
          invoiceId: result.invoiceId,
          paidStatus: result.paidStatus,
          returnUrl: result.returnUrl,
          pending: !!result.pending,
          attempt: asked.attempt
        });
      }).catch(function (error) { fail(error, asked.attempt); });
    },
    destroy: function () {
      if (fields) { fields.destroy(); fields = null; started = false; }
    }
  };

  /**
   * The wallet surface carries its configuration in the fragment, because a web view the
   * host has scripted cannot show Apple Pay, so there is no channel to hand it over. The
   * card surface has one, and waits to be told.
   */
  function startFromFragment() {
    var hash = new URLSearchParams(String(window.location.hash || '').replace(/^#/, ''));
    var token = hash.get('t');
    var sdkUrl = hash.has('s') ? knownSdk(hash.get('s')) : DEFAULT_SDK;

    if (!token) { return; }

    window.location.hash = VERSION_MARK;

    if (!sdkUrl) {
      walletUnavailable();
      return;
    }

    start({
      clientToken: token,
      sdkUrl: sdkUrl,
      wallets: (hash.get('w') || '').split(',').filter(Boolean),
      style: {}
    }, true);
  }

  startFromFragment();
})();
</script>
</body>
</html>
''';
}

/// [url] as the page compares it: its origin and path, without the query.
///
/// The same reading the browser gives `origin + pathname`, so a GetPayIn host that adds a query to
/// its SDK address still matches. Text with no web origin, such as the placeholder in the
/// committed copy of the page, is written in as it stands.
String _addressAndPath(String url) {
  final uri = Uri.tryParse(url);

  if (uri == null || !uri.hasAuthority || !uri.isScheme('https')) {
    return url;
  }

  return '${uri.origin}${_normalPath(uri.path)}';
}

/// A path written the one way both sides of the comparison write it.
///
/// The page builds its half with `URL`, which reports no path as `/`, and a host given to
/// `write_fields_page.dart` with a trailing slash doubles the one in front of `sdk`. Either
/// way the two halves of the same address would not match, and the payer would get a page
/// that quietly shows no wallet.
String _normalPath(String path) =>
    path.isEmpty ? '/' : path.replaceAll(RegExp('/{2,}'), '/');

/// The URL the wallet surface is loaded with.
///
/// The client token travels in the fragment: a browser never sends it to the server, so it
/// stays out of the host's access log, and it is spent on one payment within the hour.
String walletPageUrl({
  required String pageUrl,
  required String clientToken,
  required List<String> wallets,
  String? sdkUrl,
}) {
  final base = pageUrl.split('#').first;
  final query = <String>[
    't=${Uri.encodeQueryComponent(clientToken)}',
    if (wallets.isNotEmpty) 'w=${Uri.encodeQueryComponent(wallets.join(','))}',
    if (sdkUrl != null) 's=${Uri.encodeQueryComponent(sdkUrl)}',
  ].join('&');

  return '$base#$query';
}
