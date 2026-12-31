import 'package:flutter/foundation.dart'
    show VoidCallback, debugPrint, kDebugMode;

import '../core/navigation.dart';
import '../core/return_url.dart';
import '../core/url.dart';
import '../types.dart';

/// One navigation request, as `webview_flutter` reports it to the navigation delegate.
///
/// [isTopFrame] has no default on purpose. It decides whether a frame inside the checkout
/// page can end the checkout, and a value guessed here would be guessed in favour of the
/// page.
class NavigationRequestInfo {
  /// Creates the request the rule is applied to.
  const NavigationRequestInfo({required this.url, required this.isTopFrame});

  /// Where the page is asking to go.
  final String url;

  /// Whether the main frame is the one being navigated, rather than a frame inside it.
  ///
  /// `webview_flutter` reports this as `NavigationRequest.isMainFrame`, and reports it on
  /// both platforms: Android from `WebResourceRequest.isForMainFrame`, iOS from
  /// `WKNavigationAction.targetFrame`. The frame rule therefore holds on both, which is not
  /// true of every web view library. Both name the frame being navigated rather than the
  /// one that asked for it, which neither platform reports.
  final bool isTopFrame;
}

/// The decision half of the checkout web view, with no widget and no plugin behind it.
///
/// Each handler completes at most once. The return link can reach a live web view more than
/// once — a redirect followed by the payer's own back navigation, for instance — and a
/// second result for one checkout would be reported as a second payment. One handler
/// belongs to one checkout, so a view that starts a new checkout builds a new handler and
/// one that merely rebuilt keeps the old one.
///
/// Bound to an invoice, it passes over a return link that names another invoice, or none:
/// that is not this checkout answering, and a "not paid" in it would end the checkout while
/// the real payment may yet go through. It stops the navigation, tells [onPassedOver], and
/// goes on waiting for its own.
class CheckoutNavigationHandler {
  /// Creates the handler for one checkout.
  CheckoutNavigationHandler({
    required this.returnUrl,
    required this.onComplete,
    required this.onExternal,
    this.expectedInvoiceId,
    this.expectedReturnState,
    this.ownSchemes = const <String>[],
    this.onPassedOver,
    this.onPassedOverPayment,
  });

  /// The link that ends this checkout.
  final String returnUrl;

  /// The invoice this checkout is bound to, if any.
  final Object? expectedInvoiceId;

  /// The `return_state` a return link has to carry to be this checkout's answer.
  final String? expectedReturnState;

  /// Called each time a return link that names another invoice, or none, or does not carry
  /// the expected `return_state`, is passed over.
  ///
  /// The real payment may still be running when it is, so a checkout that then ends with no
  /// answer of its own is one nobody can confirm: report it as
  /// [CheckoutResultCode.outcomeUnknown], never as cancelled.
  ///
  /// Also called for a link in the return scheme or one of [ownSchemes] that is not the exact
  /// return link, and for the exact return link when it comes from a frame inside the page.
  final VoidCallback? onPassedOver;

  /// Called each time a link that was passed over reports a payment with `success=1`.
  ///
  /// A paid result for this checkout after one is left for your server to confirm, and so is
  /// one from any other way of paying on the same screen.
  final VoidCallback? onPassedOverPayment;

  /// Every other scheme the host app answers to; refused like the return link's scheme.
  final List<String> ownSchemes;

  /// Called once, with the outcome, when the return link arrives.
  final void Function(CheckoutResult result) onComplete;

  /// Called with a link the web view cannot load itself, to hand to the phone.
  final void Function(String url) onExternal;

  bool _completed = false;

  /// Whether a return link that reported a payment (`success=1`) has been passed over.
  ///
  /// Once it has, a paid result for this checkout is reported as not paid with
  /// [CheckoutResultCode.outcomeUnknown], for your server to confirm.
  bool _passedOverPayment = false;

  /// Records that [url] was passed over, and that it reported a payment when it did.
  void _notePassedOver(String url) {
    if (returnLinkReportsPayment(url)) {
      _passedOverPayment = true;
      onPassedOverPayment?.call();
    }

    onPassedOver?.call();
  }

  /// Answers the web view's navigation delegate: true to let the navigation happen.
  ///
  /// False stops it, either because something other than the web view is handling it or
  /// because it was refused.
  bool call(NavigationRequestInfo request) {
    final context = NavigationContext(
      returnUrl: returnUrl,
      ownSchemes: ownSchemes,
      isTopFrame: request.isTopFrame,
    );
    final verdict = classifyNavigation(request.url, context);

    if (verdict == NavigationVerdict.endCheckout) {
      if (!_completed &&
          !returnLinkAnswers(request.url,
              expectedInvoiceId: expectedInvoiceId,
              expectedReturnState: expectedReturnState)) {
        if (kDebugMode) {
          debugPrint(
            returnStateMatches(request.url, expectedReturnState)
                ? 'GetPayIn: passed over a return link that names another invoice, or none'
                : 'GetPayIn: passed over a return link that does not carry the expected state',
          );
        }

        _notePassedOver(request.url);
      } else if (!_completed) {
        _completed = true;

        final result = resolveReturn(
          request.url,
          expectedInvoiceId: expectedInvoiceId,
          expectedReturnState: expectedReturnState,
        );

        onComplete(_passedOverPayment ? unconfirmedIfPaid(result) : result);
      } else if (kDebugMode) {
        debugPrint(
          'GetPayIn: dropped a second return link; the checkout had already ended',
        );
      }

      return false;
    }

    if (verdict == NavigationVerdict.openExternally) {
      onExternal(request.url);

      return false;
    }

    if (verdict == NavigationVerdict.block &&
        !_completed &&
        (matchesReturnUrl(request.url, returnUrl) ||
            isOwnSchemeLink(request.url, context))) {
      _notePassedOver(request.url);
    }

    // In a debug build only, and without what followed the address: a bank's link can carry
    // its own one-time values, and a release build's log is read by whoever reads the phone's.
    if (verdict == NavigationVerdict.block && kDebugMode) {
      debugPrint(
        'GetPayIn: refused a ${request.isTopFrame ? 'page' : 'frame'} link to '
        '${linkForLog(request.url)}',
      );
    }

    return verdict == NavigationVerdict.load;
  }
}
