import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/widgets.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../core/url.dart';
import '../webview/load_failure.dart';
import 'billing_details.dart';
import 'card_fields_snapshot.dart';
import 'fields_page.dart';
import 'fields_protocol.dart';
import 'fields_session.dart';
import 'sheet_strings.dart';
import 'sheet_style.dart';

/// Drives the card box: the page that renders it, and everything it reports back.
///
/// The box is a web view because the card number and security code have to be rendered by
/// the gateway, and nothing else on the sheet is. This owns the whole of that boundary:
/// Flutter asks it to pay, it answers with what GetPayIn said.
///
/// Scripting this web view is deliberate and safe, unlike the hosted checkout's: the page
/// here shows no wallet, and WebKit only turns Apple Pay off on a page the host has
/// scripted. The wallet lives on its own, unscripted surface for exactly that reason.
class CardFieldsController extends ChangeNotifier {
  /// Creates a controller for one payment.
  CardFieldsController({
    required this.session,
    required this.pageUrl,
    this.pageHeaders = const <String, String>{},
    this.collectsBilling = false,
    this.keepsTheCard = false,
    this.labels = const PaymentSheetStrings(),
    this.style = const PaymentSheetStyle(),
    this.onPayment,
    this.onFailure,
    this.onEvent,
    this.onRefused,
  }) {
    _webView = _build();
  }

  /// The payment, as `/init` described it.
  final PayLinkFieldsSession session;

  /// The page you host on the origin registered for this integration.
  final String pageUrl;

  /// Headers the page is asked for with, for an origin that will not serve it without.
  ///
  /// A development tunnel or a gated staging origin can answer a plain request with its own
  /// interstitial, which is what the payer would then see where the card box should be.
  final Map<String, String> pageHeaders;

  /// Whether the box carries a name row, for a sheet that bills the card to an address.
  ///
  /// The name belongs in the box rather than beside it: it is one of the card's own rows in
  /// every card form a payer has met, and a box whose rows are drawn by two engines cannot
  /// be kept aligned. The address it belongs to is drawn by the sheet.
  final bool collectsBilling;

  /// Whether the box carries the row where the payer agrees to the card being kept.
  ///
  /// GetPayIn's own SDK writes that row, wording and all: the card networks want explicit
  /// agreement before a credential is stored, and only the party that showed the words can
  /// evidence what was agreed to. The sheet says where it goes, never what it says.
  final bool keepsTheCard;

  /// What the box's own rows say before the payer types.
  ///
  /// The gateway renders two of the four, so their placeholders are set through it rather
  /// than in the page's markup; they come from the same wording as the rest of the sheet so
  /// a translated sheet does not have an English card box in the middle of it.
  final PaymentSheetStrings labels;

  /// How the box is drawn, shared with the Flutter side of the sheet.
  final PaymentSheetStyle style;

  /// Called once the charge has answered, either way.
  final void Function(FieldsPayment payment)? onPayment;

  /// Called when the attempt could not be completed.
  final void Function(FieldsError error)? onFailure;

  /// Called with every event the page reports, for a sheet keeping a diagnostic.
  ///
  /// Separate from the two above because they are how the sheet works and this is only how
  /// it is watched: a listener here changes nothing and misses nothing.
  final void Function(FieldsEvent event)? onEvent;

  /// Called with one line for every message the box refused, and why.
  ///
  /// A message is refused when it does not carry this page's key, or answers a charge the
  /// box is not waiting for. Refusing is right, but a refusal nobody hears is how a page
  /// that is out of date goes unnoticed, so each one is said here.
  final void Function(String note)? onRefused;

  late final WebViewController _webView;

  /// A code only the page this box started was handed, which it puts on every message.
  ///
  /// The channel carries messages from everything the page frames, the issuer's 3-D Secure
  /// page included, and no platform names the sender. A frame from another site cannot read
  /// what the host handed the page, so a message without this code is not the page's.
  final String _pageKey = _newCode();

  /// The controller the card box renders with.
  WebViewController get webView => _webView;

  bool _disposed = false;
  CardFieldsSnapshot _snapshot = const CardFieldsSnapshot();

  /// How many times the page has started loading, for a charge that waits on the page.
  int _pageLoads = 0;

  /// The code sent with the charge in flight, which its answer has to carry back.
  String? _attempt;

  /// Everything the box knows about itself, for a sheet that wants it in one piece.
  CardFieldsSnapshot get snapshot => _snapshot;

  /// True once the fields are live and the gateway has priced the payment.
  bool get isReady => _snapshot.ready;

  /// True while the issuer's 3-D Secure challenge is up.
  ///
  /// The challenge is framed by the SDK inside this web view and must stay framed that way,
  /// so the sheet gives the box the whole screen rather than drawing anything over it.
  bool get isAuthenticating => _snapshot.authenticating;

  /// True once the charge is running and can no longer be called off.
  bool get isCharging => _snapshot.charging;

  /// True from when the gateway has this attempt's charge until it answers.
  bool get chargeStarted => _snapshot.chargeStarted;

  /// What will actually be charged, in hundredths whatever the currency, once the gateway
  /// has said. `formatAmount` writes it for a pay button.
  int? get amountMinor => _snapshot.amountMinor;

  /// The currency it will be charged in, once the gateway has said.
  String? get currency => _snapshot.currency;

  /// The last thing worth showing the payer about the card they entered.
  String? get errorMessage => _snapshot.errorMessage;

  /// True when every field in the box holds something chargeable.
  bool get isComplete => _snapshot.isComplete;

  /// How tall the consent row is on the page, or zero before it has said.
  int get consentHeight => _snapshot.consentHeight;

  /// Charges the card in the box.
  ///
  /// Does nothing while a charge is already running: GetPayIn refuses the second one with
  /// `in_progress` anyway, and a payer who taps twice should not be told their payment
  /// failed.
  ///
  /// Asking the page where it is takes a moment. If the page started loading again in that
  /// moment, or the box is no longer complete, or the payer withdrew the consent to keep the
  /// card, nothing is charged.
  Future<void> pay({BillingDetails? billing}) async {
    if (!isComplete || isCharging || isAuthenticating) {
      return;
    }

    if (keepsTheCard && !_snapshot.hasConsent) {
      return;
    }

    final loadsBefore = _pageLoads;

    if (!await _pageIsOnOrigin()) {
      _pageNotLoaded(_wrongAddressMessage);

      return;
    }

    if (_disposed || isCharging || isAuthenticating) {
      return;
    }

    if (_pageLoads != loadsBefore ||
        !isComplete ||
        (keepsTheCard && !_snapshot.hasConsent)) {
      return;
    }

    _attempt = _newCode();
    _apply(
      _snapshot
          .copyWith(charging: true, chargeStarted: false)
          .withMessage(null),
    );

    try {
      await _webView.runJavaScript(
        payCommand(
          billing: billing,
          keepTheCard: keepsTheCard,
          attempt: _attempt,
        ),
      );
    } catch (cause) {
      _pageUnreachable(cause, 'The card page could not be asked to pay.');
    }
  }

  /// Fails the box as one that cannot run, when the page could not be told something.
  ///
  /// A web view that is gone, or a script it refused. Unstarted, the box would sit empty
  /// with nothing to say why. Asked to pay, the page never got the charge, and a box left
  /// marked as charging would hold the sheet for an answer that cannot come. The charge
  /// mark comes before the gateway has the charge, so a sheet that saw none settles this as
  /// nothing charged, and one that did settles it unconfirmed. The cause goes to the log in
  /// a debug build only, as the sheet's own causes do.
  void _pageUnreachable(Object cause, String message) {
    if (kDebugMode) {
      debugPrint('GetPayIn card box: $cause');
    }

    _failHere(
      FieldsError(
        failure: FieldsFailure.unknown,
        message: message,
        attempt: _attempt,
      ),
    );
  }

  /// A fresh code for one page or one charge: 16 random bytes, as hex.
  ///
  /// From the platform's secure source, because the code is only worth anything while
  /// nothing outside the page can guess it.
  static String _newCode() {
    final random = Random.secure();

    return List<String>.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  /// Takes the page down with the box.
  ///
  /// A charge can answer after the payer has closed the sheet, and the channel registered
  /// here would deliver it to a notifier that is gone. Nothing is received after this, and
  /// the page is told to let go of its fields and the capture context behind them.
  @override
  void dispose() {
    _disposed = true;
    unawaited(_letThePageGo());
    super.dispose();
  }

  /// Asks the page to tear its fields down, and does not care if it cannot.
  ///
  /// The web view may already be gone by the time this runs, which is the ordinary case
  /// when the whole sheet is being disposed, and nothing useful follows from saying so.
  Future<void> _letThePageGo() async {
    try {
      await _webView.runJavaScript(destroyCommand());
    } catch (_) {
      return;
    }
  }

  WebViewController _build() {
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0x00000000))
      ..addJavaScriptChannel(
        fieldsChannelName,
        onMessageReceived: (message) => _receive(message.message),
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: _judge,
          onPageStarted: (_) => _pageLoading(),
          onPageFinished: (address) => unawaited(_start(address)),
          onWebResourceError: _onLoadError,
          onHttpError: _onHttpError,
        ),
      );

    if (!session.servesFrom(pageUrl)) {
      _reportWrongOrigin();

      return controller;
    }

    unawaited(controller.loadRequest(Uri.parse(pageUrl), headers: pageHeaders));

    return controller;
  }

  /// Decides what may hold the top frame of the card box: its own page, and nothing else.
  ///
  /// The box talks to the page it was given, over a channel that page's own script answers
  /// on, so the page it was given is the only one that may hold it. A frame is left alone:
  /// the gateway renders the card number and the security code in its own frames, and the
  /// SDK frames the issuer's 3-D Secure step here too.
  ///
  /// A page sent elsewhere before its fields are live never mounts them, and the box would
  /// sit empty with nothing to say why: that is reported as a page on the wrong origin, so
  /// the sheet hands the payer over as it does for one.
  NavigationDecision _judge(NavigationRequest request) {
    final mine = !request.isMainFrame || session.servesFrom(request.url);

    if (!mine && !isReady) {
      _reportWrongOrigin();
    } else if (!mine) {
      onRefused?.call(
        'refused to let the card page go to ${linkForLog(request.url)}',
      );
    }

    return mine ? NavigationDecision.navigate : NavigationDecision.prevent;
  }

  /// True once the sheet has been told the page is on the wrong origin.
  bool _wrongOriginReported = false;

  /// Tells the sheet the page is on the wrong origin, once.
  ///
  /// A microtask rather than a call from here: this can run while the constructor is still
  /// running, and a listener that reaches back for the controller would find a field that
  /// is still being initialised. Nothing can have reached the page by then either, so
  /// nothing is lost by letting the turn finish first. Once, because a page can be sent
  /// elsewhere more than once, and the sheet hands the payer over only once.
  void _reportWrongOrigin() {
    if (_wrongOriginReported) {
      return;
    }

    _wrongOriginReported = true;
    scheduleMicrotask(
      () => _failHere(
        const FieldsError(
          failure: FieldsFailure.originNotAllowed,
          message:
              'The card fields page is not served from the registered origin.',
        ),
      ),
    );
  }

  void _onLoadError(WebResourceError error) {
    if (isMainFrameFailure(error.isForMainFrame) &&
        !isInterruptedLoad(error.errorCode)) {
      _pageNotLoaded('The card page could not be loaded: ${error.description}');
    }
  }

  void _onHttpError(HttpResponseError error) {
    if (isPageHttpFailure(
        failedUri: error.request?.uri.toString(), pageUri: pageUrl)) {
      _pageNotLoaded(
        'The card page answered HTTP ${error.response?.statusCode}.',
      );
    }
  }

  /// Fails the box as one that cannot run when its page did not load, or is gone.
  ///
  /// Offline, the site down, a tunnel's own page answering in its place, or a page that
  /// loaded and then failed when it loaded again: the box would sit empty, with nothing to
  /// say why. Not while a charge is out, which is held for its answer whatever the page does.
  /// Before that, nothing was charged.
  void _pageNotLoaded(String message) {
    if (isCharging || chargeStarted) {
      return;
    }

    _pageUnreachable(message, message);
  }

  /// Takes the box back to not ready when its page loads again.
  ///
  /// A page that loads again has no fields until it is started and mounts them, and a box
  /// still saying "ready" would offer Pay on a page that cannot take the charge: the charge
  /// would go nowhere and hold the sheet.
  ///
  /// A charge running when it loads again is a charge whose answer can no longer arrive:
  /// the page that sent it is gone, and the one replacing it knows nothing about it. So it
  /// is reported as a box that cannot run, and the sheet settles it by the same rule as
  /// every other failure — unconfirmed once the gateway had the charge, nothing charged
  /// before that. Holding instead left the payer on an empty form with Pay off and Back
  /// refused, waiting for an answer nothing could send.
  void _pageLoading() {
    _pageLoads += 1;

    if (_disposed) {
      return;
    }

    if (isCharging || chargeStarted) {
      _pageUnreachable(
        'the page loaded again mid-charge',
        'The card page loaded again while a charge was running.',
      );

      return;
    }

    if (!isReady) {
      return;
    }

    _apply(const CardFieldsSnapshot());
  }

  /// Starts the fields, every time the page finishes loading, if [address] is on the
  /// session's origin.
  ///
  /// Every time, because a page that loads again has no fields until it is started, and a
  /// box that skipped it would offer Pay on a page that can no longer take it. A page that
  /// is already running ignores a second start.
  ///
  /// The command answers whether the page has the card page's script at all. An address
  /// that served some other page, such as an error page, which iOS reports with no address
  /// on it, has none, and is a page that did not load whatever its status said.
  Future<void> _start(String address) async {
    if (!session.servesFrom(address)) {
      _pageNotLoaded(_wrongAddressMessage);

      return;
    }

    final Object answer;

    try {
      answer = await _webView.runJavaScriptReturningResult(_startCommand());
    } catch (cause) {
      _pageUnreachable(cause, 'The card page could not be started.');

      return;
    }

    if (answer != true && answer != 1 && answer != 'true' && answer != '1') {
      _pageNotLoaded(
        'The card page address served a page without the card page script.',
      );
    }
  }

  /// What the box says when the page it holds is not on the session's origin.
  static const String _wrongAddressMessage =
      'The card page address is not served from the registered origin.';

  /// True when the address the web view holds now is on the session's origin.
  ///
  /// Asked of the web view each time rather than remembered: the box starts, and takes a
  /// payment, only on a page served from the origin the session was issued for. An address
  /// the web view cannot report counts as not on it.
  Future<bool> _pageIsOnOrigin() async {
    try {
      final address = await _webView.currentUrl();

      return address != null && session.servesFrom(address);
    } catch (_) {
      return false;
    }
  }

  String _startCommand() => startFieldsCommand(
        clientToken: session.clientToken,
        sdkUrl: session.sdkUrl,
        pageKey: _pageKey,
        style: style.toCssVariables(),
        collectName: collectsBilling,
        collectConsent: keepsTheCard,
        nameLabel: labels.nameOnCard,
        cardNumberLabel: labels.cardNumber,
        expiryLabel: labels.expiry,
        securityCodeLabel: labels.securityCode,
      );

  /// Whether [event] answers a charge this box never started.
  ///
  /// The channel is shared with everything the page frames, and neither platform names the
  /// sender of a message. So the box reports one payment only: the one it asked for, while
  /// it is still waiting for the answer, carrying the code that charge was sent with. The
  /// issuer's challenge is framed in the box while the charge waits, and a frame from
  /// another site cannot read what the host handed the page.
  ///
  /// A failure while the charge runs is held to the same code: it ends the charge and frees
  /// the sheet, and one from another frame would do that while the real charge can still go
  /// through. A failure with no charge running is taken from the page as it comes.
  bool _answersNoCharge(FieldsEvent event) => switch (event) {
        FieldsPayment(:final attempt) =>
          !_snapshot.charging || _attempt == null || attempt != _attempt,
        FieldsError(:final attempt) =>
          _snapshot.charging && _attempt != null && attempt != _attempt,
        _ => false,
      };

  /// True once the page has been found to be older than this package.
  bool _outdatedReported = false;

  void _receive(String raw) {
    if (_disposed) {
      return;
    }

    final event = parseFieldsEvent(raw);

    if (event == null) {
      onRefused?.call('refused a message that is not one the card page sends');

      return;
    }

    final key = fieldsPageKeyOf(raw);

    if (key != _pageKey) {
      if (key == null && !isReady) {
        _reportOutdatedPage();

        return;
      }

      _refuse(event, 'it does not carry this page\'s key');

      return;
    }

    if (event is FieldsReady && !_pageIsCurrent(event.pageVersion)) {
      _reportOutdatedPage();

      return;
    }

    if (_answersNoCharge(event)) {
      _refuse(event, 'it answers no charge this box is waiting for');

      return;
    }

    if (event is FieldsPayment && event.pending == null) {
      _reportUnreadableAnswer();

      return;
    }

    onEvent?.call(event);

    if (event is FieldsError) {
      _fail(event);

      return;
    }

    _apply(applyFieldsEvent(_snapshot, event));

    if (event is FieldsPayment) {
      onPayment?.call(event);
    }
  }

  void _refuse(FieldsEvent event, String why) =>
      onRefused?.call('refused ${describeFieldsEvent(event)}: $why');

  /// Hands the payer over when the page is older than this package, once.
  ///
  /// Such a page posts no key, so the box would refuse its answer after the card was
  /// charged. Its first message comes before the payer can pay, which is when this is
  /// caught: a message without a key before the box is ready is that page, and nothing has
  /// been charged yet. Once the box is ready, a message without the key is only refused.
  ///
  /// A page that posts its key but states no version, or a lower one, on `ready` is caught
  /// the same way, before the box is ready: it predates a message this package relies on.
  void _reportOutdatedPage() {
    if (_outdatedReported) {
      return;
    }

    _outdatedReported = true;
    _failHere(
      const FieldsError(
        failure: FieldsFailure.pageOutdated,
        message: outdatedPageMessage,
      ),
    );
  }

  /// Fails the box when a charge it sent was answered by a page that cannot say whether the
  /// bank answered.
  ///
  /// Such an answer reads as a decline when the payment may still go through, so it is not
  /// passed on as one. The charge was sent, so the box marks it as started first, and the
  /// sheet settles the failure as unconfirmed rather than as nothing charged.
  void _reportUnreadableAnswer() {
    _apply(_snapshot.copyWith(chargeStarted: true));
    _reportOutdatedPage();
  }

  /// Replaces what the box knows, and tells its listeners only when something moved.
  ///
  /// An event that says nothing about this box, which is any of the wallet's, hands back
  /// the snapshot it was given, and a sheet that rebuilt for it would be rebuilding for the
  /// surface next door.
  ///
  /// Nothing changes once the box is disposed: its web view can still report a load after
  /// the sheet has closed, and a notifier that is gone cannot be told anything.
  void _apply(CardFieldsSnapshot next) {
    if (_disposed || identical(next, _snapshot)) {
      return;
    }

    _snapshot = next;
    notifyListeners();
  }

  /// Fails the box for a reason it found itself, and says so to whoever keeps a log.
  ///
  /// A failure the page reports reaches [onEvent] on its way in. One the box decides on
  /// its own would otherwise leave the log with a handover and no reason for it.
  void _failHere(FieldsError error) {
    if (_disposed) {
      return;
    }

    onEvent?.call(error);
    _fail(error);
  }

  void _fail(FieldsError error) {
    if (_disposed) {
      return;
    }

    _apply(applyFieldsEvent(_snapshot, error));
    onFailure?.call(error);
  }
}

/// Whether a page that stated [version] on `ready` speaks the protocol this package does.
bool _pageIsCurrent(int? version) =>
    version != null && version >= fieldsPageVersion;
