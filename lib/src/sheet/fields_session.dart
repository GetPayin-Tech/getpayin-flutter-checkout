import '../core/url.dart';

/// Why hosted card fields could not take this payment.
///
/// Straight from GetPayIn's hosted-fields contract. The [fatal] ones are where the fields
/// cannot run at all, and all of them but [alreadyPaid], [paymentPending] and
/// [cardAcceptancePaused] send the payer to `checkout_url` ([sendsPayerToHostedCheckout]);
/// everything else is about one attempt and the payer can try again on the same form.
enum FieldsFailure {
  /// Hosted fields are off for this company, or the gateway refused a capture context.
  fieldsUnavailable('fields_unavailable', fatal: true),

  /// This payment is a card verification, a subscription or an installment plan.
  ///
  /// Not a sale that also keeps the card: that one the fields take, against the consent
  /// wording the payment was created with.
  fieldsUnsupported('fields_unsupported', fatal: true),

  /// The client token expired (60 minutes) or was never valid.
  sessionInvalid('session_invalid', fatal: true),

  /// The page is not served from the integration's registered origin.
  originNotAllowed('origin_not_allowed', fatal: true),

  /// The integration itself has been switched off in the GetPayIn dashboard.
  ///
  /// Nothing about the page, the payment or the card: the account's own setting. A payer
  /// cannot type their way past it and neither can a retry.
  integrationInactive('integration_inactive', fatal: true),

  /// The payment the client token names is gone, or was never there.
  paymentNotFound('payment_not_found', fatal: true),

  /// GetPayIn says the invoice is already paid.
  ///
  /// Sent at every step of the fields, the first one included, so it can be the payer's
  /// own payment from a minute ago in another tab. It is the one fatal failure that does
  /// not send the payer to the hosted checkout: the sheet reports it as
  /// `CheckoutResultCode.outcomeUnknown`, so the app reads the invoice rather than creating
  /// a second payment for the order.
  alreadyPaid('already_paid', fatal: true),

  /// The invoice can no longer be paid: cancelled, voided or otherwise closed.
  notPayable('not_payable', fatal: true),

  /// The payment's checkout has expired.
  expired('expired', fatal: true),

  /// The card field library could not load: a content blocker, or a CSP that forbids it.
  libraryUnavailable('library_unavailable', fatal: true),

  /// The card fields page you host is older than this package.
  ///
  /// Not one of GetPayIn's codes: the box reports it when the page's first message carries
  /// no key, because such a page would charge the card and then post an answer the box has
  /// to refuse. It is caught before the payer can pay. Host the `doc/paylink-fields.html`
  /// of the release you depend on.
  pageOutdated('page_outdated', fatal: true),

  /// Card payments for this merchant are temporarily refused by failed-payment velocity.
  paymentsPaused('payments_paused', fatal: true),

  /// The card the payer entered is not usable.
  cardInvalid('card_invalid'),

  /// The payment keeps the card, and the payer has not ticked the box that agrees to it.
  ///
  /// The SDK checks its own tick when Pay is pressed, so a payer who unticks it a moment
  /// before is asked to tick it again on the same form.
  consentRequired('consent_required'),

  /// The expiry the payer entered is not usable.
  expiryInvalid('expiry_invalid'),

  /// 3-D Secure came back as not authenticated.
  authenticationFailed('authentication_failed'),

  /// The payer cancelled the 3-D Secure challenge, or it timed out.
  authenticationAbandoned('authentication_abandoned'),

  /// The fields were mounted twice on one instance.
  alreadyMounted('already_mounted'),

  /// A charge for this payment is already running.
  inProgress('in_progress'),

  /// The bank has not answered an earlier charge on this payment, so it may still go through.
  ///
  /// A 409 that also says `pending: true`. Never retried and never handed to the hosted
  /// checkout, which would be a second way to pay the same order: the sheet reports
  /// `payment_pending` and the app waits for the `invoice.paid` webhook.
  paymentPending('payment_pending', fatal: true),

  /// The attempt was refused before 3-D Secure began, and the card was not charged.
  ///
  /// About one attempt: the payer can try another card on the same mounted fields.
  paymentRefused('payment_refused'),

  /// Card payments are paused for this merchant (a 423), so nothing was charged.
  ///
  /// The hosted checkout is paused too, so the sheet stops and says so rather than handing
  /// the payer to it.
  cardAcceptancePaused('card_acceptance_paused', fatal: true),

  /// Something this package does not recognise, treated as fatal.
  unknown('unknown', fatal: true);

  const FieldsFailure(this.wireName, {this.fatal = false});

  /// The `code` GetPayIn reports.
  final String wireName;

  /// Whether the fields cannot run at all for this payment.
  final bool fatal;

  /// True when the only way left to take this payment is the hosted checkout.
  ///
  /// Never for [alreadyPaid]: a paid invoice has nothing left to take, and sending the
  /// payer to pay it again is how one order is paid for twice. Never for [paymentPending]
  /// either, for the same reason: the payment may still go through. And never for
  /// [cardAcceptancePaused], because the hosted checkout is paused too.
  bool get sendsPayerToHostedCheckout =>
      fatal &&
      this != alreadyPaid &&
      this != paymentPending &&
      this != cardAcceptancePaused;

  /// The failure [code] names, or [unknown] when it names none of them.
  ///
  /// Unknown is deliberately fatal: a code this package has not heard of is a code whose
  /// consequences it cannot reason about, and the hosted checkout always works.
  static FieldsFailure fromCode(String? code) {
    if (code == null) {
      return FieldsFailure.unknown;
    }

    final wanted = code.trim().toLowerCase();

    for (final failure in FieldsFailure.values) {
      if (failure.wireName == wanted) {
        return failure;
      }
    }

    return FieldsFailure.unknown;
  }
}

/// One payment, as `POST /v2/integration/init` with `mode: "fields"` described it.
///
/// Your server makes that call — it is signed with your hash token, which must never reach
/// the app — and passes this block on. Everything here is safe on a device: the client token
/// is encrypted, lasts 60 minutes, names exactly one payment, and cannot create, refund or
/// read anything.
class PayLinkFieldsSession {
  /// Creates a session from the parts `/init` returned.
  const PayLinkFieldsSession({
    required this.clientToken,
    required this.sdkUrl,
    required this.origin,
    required this.checkoutUrl,
    this.invoiceId,
    this.expiresAt,
    this.tokenizationId,
  });

  /// Reads the session out of what `/init` answered.
  ///
  /// Takes either the whole envelope or its `data` block, because a server that forwards
  /// "the payment" to its app sends one or the other and neither is wrong. Null when the
  /// response carries no `fields` block at all, which is what a company without hosted
  /// fields gets: the caller falls back to [checkoutUrl].
  static PayLinkFieldsSession? fromInit(Map<String, Object?> response) {
    final data = _mapAt(response, 'data') ?? response;
    final fields = _mapAt(data, 'fields');
    final checkoutUrl =
        _stringAt(data, 'checkout_url') ?? _stringAt(data, 'checkoutUrl');

    if (fields == null || checkoutUrl == null) {
      return null;
    }

    final clientToken =
        _stringAt(fields, 'client_token') ?? _stringAt(fields, 'clientToken');
    final sdkUrl = _stringAt(fields, 'sdk_url') ?? _stringAt(fields, 'sdkUrl');
    final origin = _stringAt(fields, 'origin');

    if (clientToken == null || sdkUrl == null || origin == null) {
      return null;
    }

    return PayLinkFieldsSession(
      clientToken: clientToken,
      sdkUrl: sdkUrl,
      origin: origin,
      checkoutUrl: checkoutUrl,
      invoiceId: _scalarAt(data, 'invoice_id') ?? _scalarAt(data, 'invoiceId'),
      expiresAt: DateTime.tryParse(
        _stringAt(fields, 'expires_at') ?? _stringAt(data, 'expires_at') ?? '',
      ),
      tokenizationId: _stringAt(data, 'tokenization_id') ??
          _stringAt(data, 'tokenizationId'),
    );
  }

  /// Authorises the fields calls. Carried as a bearer token, never in a URL.
  final String clientToken;

  /// Where GetPayIn serves the fields SDK the page loads.
  final String sdkUrl;

  /// The origin registered on the integration, which the fields page must be served from.
  final String origin;

  /// The hosted checkout, which is the fallback for everything the fields cannot do.
  final String checkoutUrl;

  /// The invoice this payment is for, as `/init` reported it.
  final Object? invoiceId;

  /// When the client token stops working.
  final DateTime? expiresAt;

  /// The card save this payment was opened with, when it was opened with one.
  ///
  /// `/init` answers with one for a payment asked for with `tokenize`, and with nothing for
  /// an ordinary sale. It is GetPayIn's own reference for the save and there is nothing to do
  /// with it here; the sheet reads it to know what this payment was for.
  final String? tokenizationId;

  /// True when this payment was opened to keep the payer's card as well as charge it.
  ///
  /// The save needs the payer's agreement on GetPayIn's own row, which the sheet draws when
  /// it is configured with `keepTheCard`. A payment opened for a save and taken without
  /// that row is paid and keeps no card, so the sheet says so rather than letting it pass
  /// for a save.
  bool get wasOpenedToKeepTheCard => tokenizationId != null;

  /// True once the client token can no longer be used, so the caller can mint a new one.
  bool get hasExpired {
    final expiry = expiresAt;

    return expiry != null && !expiry.isAfter(DateTime.now().toUtc());
  }

  /// True when [pageUrl] is served from the origin this session was issued for.
  ///
  /// The origin is baked into the capture context CyberSource issues and checked on every
  /// call, so a page served from anywhere else renders no fields at all. Checking it here
  /// turns that silence into an error the integrator can read.
  bool servesFrom(String pageUrl) {
    final page = parseUrl(pageUrl);
    final registered = parseUrl(origin);

    if (page == null || registered == null) {
      return false;
    }

    return page.scheme == registered.scheme &&
        page.authority == registered.authority;
  }
}

Map<String, Object?>? _mapAt(Map<String, Object?> source, String key) {
  final value = source[key];

  return value is Map<String, Object?> ? value : null;
}

String? _stringAt(Map<String, Object?> source, String key) {
  final value = source[key];

  return value is String && value.trim().isNotEmpty ? value.trim() : null;
}

Object? _scalarAt(Map<String, Object?> source, String key) {
  final value = source[key];

  return value is String || value is num ? value : null;
}
