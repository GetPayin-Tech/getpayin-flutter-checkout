import '../types.dart';
import 'invoice_id.dart';
import 'url.dart';

/*
 * The fields of GetPayIn's return link, as GetPayIn sends it:
 *
 *   myapp://payment-return?success=1&invoice_id=4512&invoice_status=PAID&message=…&signature=…
 *
 * `success` is `1` or `0`. Only `success`, `invoice_id`, `invoice_status`, `message` and
 * `external_reference` are read into a result, and `state` is read to check a link against
 * the `return_state` the app expected. A reader that also accepted other names (`status`,
 * `result`, …) would let a field GetPayIn adds later decide the outcome without anyone
 * noticing.
 *
 * The names must match exactly and the values are taken as sent. A link that repeats any
 * field, or that carries a name only a looser reader would take for one of these, such as
 * `Success`, `invoiceId` or `%73uccess`, is unreadable. That keeps this reader and a server
 * that checks the link's `signature` from ever reading different values out of the same
 * link. A link only claims a result; the `invoice.paid` webhook on the server is what
 * confirms it.
 */

const String _successKey = 'success';
const String _invoiceKey = 'invoice_id';
const String _invoiceStatusKey = 'invoice_status';
const String _messageKey = 'message';
const String _externalReferenceKey = 'external_reference';
const String _stateKey = 'state';

/// What a `return_state` can be: 1 to 128 letters, digits, `-` and `_`.
///
/// The server refuses anything else on `/init`, and none of those characters is ever
/// percent-encoded, so the value a link carries is byte for byte the value that was sent.
final RegExp returnStatePattern = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

/// The only field names this reader takes any notice of.
const Set<String> _readKeys = <String>{
  _successKey,
  _invoiceKey,
  _invoiceStatusKey,
  _messageKey,
  _externalReferenceKey,
  _stateKey,
};

/// The read keys with case and separators collapsed, for spotting a name that is not one
/// of them but that another reader of the same link could take for one.
final Set<String> _readTokens = _readKeys.map(normalizeToken).toSet();

/// The one `invoice_status` that means the invoice is settled in full.
///
/// `UNPAID`, `PARTIALLY_PAID` and `AUTHORIZED` are not orders to fulfil, so a link carrying
/// one of them is reported as not paid however its `success` flag reads.
const Set<String> _paidInvoiceStatuses = <String>{'paid'};

const String _unreadableMessage =
    'The checkout returned without a status this package recognises. Confirm the invoice on '
    'your server before you treat it as paid.';

const String _wrongInvoiceMessage =
    'The return link named a different invoice from the one this checkout was opened for, '
    "so it is not this checkout's result.";

const String _wrongReturnStateMessage =
    'The return link did not carry the return state this checkout was opened with, so it '
    "is not this checkout's result.";

const String _unexpectedStatusMessage =
    'The checkout reported the invoice as something other than paid in full. Confirm it on '
    'your server before you treat it as paid.';

/// True when [url] is the return link the checkout was opened with.
bool matchesReturnUrl(String url, String returnUrl) {
  return isSameTarget(url, returnUrl);
}

/// The single value of [key], or null when it is absent or empty.
String? _readField(Map<String, List<String>> params, String key) {
  final value = params[key]?.first;

  return value == null || value.isEmpty ? null : value;
}

/// The link's own message, with blank text treated as no message at all.
String? _readMessage(Map<String, List<String>> params) {
  final value = _readField(params, _messageKey);

  return value == null || value.trim().isEmpty ? null : value;
}

/// True when the link repeats any field.
///
/// Every field, not only the ones that are read: a repeated `signature` is how a server
/// that checks it and this reader could be made to disagree about which copy of the link
/// they are looking at.
bool _repeatsAField(Map<String, List<String>> params) {
  return params.values.any((values) => values.length > 1);
}

/// True when a field name is not one of those read, yet collapses onto one of them.
///
/// `Success`, `INVOICE_ID`, `invoiceId` and `%73uccess` all reach a reader that folds case,
/// ignores separators or decodes names before matching. A server verifying the signature
/// over the raw query string would not see them as those fields, so the link is refused
/// rather than read one way here and another way there. A name with a bracket or a control
/// character in it, written or encoded, is refused too, because a server may read it as one
/// of them.
bool _hasAmbiguousName(List<String> names) {
  return names.any(
    (name) =>
        _hasUnsafeCharacter(name) ||
        !_readKeys.contains(name) &&
            (_readTokens.contains(normalizeToken(name)) ||
                _readTokens
                    .contains(normalizeToken(decodeQueryComponent(name)))),
  );
}

/// A bracket or a control character in a field name.
final RegExp _unsafeCharacter = RegExp(r'[\[\]\x00-\x1F\x7F]');

/// True when [name] holds a bracket or a control character, as written or once decoded.
bool _hasUnsafeCharacter(String name) =>
    _unsafeCharacter.hasMatch(name) ||
    _unsafeCharacter.hasMatch(decodeQueryComponent(name));

/// Maps GetPayIn's `success` flag onto an outcome; anything but `1` or `0` is unreadable.
CheckoutStatus? _readStatus(String? success) {
  if (success == '1') {
    return CheckoutStatus.paid;
  }

  if (success == '0') {
    return CheckoutStatus.notPaid;
  }

  return null;
}

/// The result for a link whose own fields could not be read.
///
/// The link's own `message` is dropped rather than shown. GetPayIn always sends
/// one, so keeping it would make this indistinguishable from a genuine decline — and a link
/// reading `success=true&message=Payment+completed` would tell the payer the payment
/// succeeded while the app was told it had not. [CheckoutResult.code] is what an app
/// branches on.
CheckoutResult _unreadableResult(String url) {
  return CheckoutResult(
    status: CheckoutStatus.notPaid,
    code: CheckoutResultCode.unreadableReturnLink,
    message: _unreadableMessage,
    returnUrl: url,
  );
}

/// Refuses a paid result whose `invoice_status` is not `PAID`.
///
/// Only a downgrade, never an upgrade: a `success=0` carrying `invoice_status=PAID` stays
/// not paid. A link with no `invoice_status` at all is left as it was, so a server that
/// stops sending the field does not turn every payment into a failure.
CheckoutResult _bindToInvoiceStatus(CheckoutResult result) {
  final invoiceStatus = result.invoiceStatus;

  if (result.status != CheckoutStatus.paid || invoiceStatus == null) {
    return result;
  }

  if (_paidInvoiceStatuses.contains(normalizeToken(invoiceStatus))) {
    return result;
  }

  return result.downgradedTo(
    CheckoutStatus.notPaid,
    code: CheckoutResultCode.unexpectedInvoiceStatus,
    message: _unexpectedStatusMessage,
  );
}

/// The invoice id a hosted URL names, so a run can be bound to the one it opened.
///
/// `POST /v2/integration/tokens/init` hands back a `tokenization_url` rather than an invoice
/// id, and `/init` hands back both. Reading it off the URL is what lets a card save pass
/// `expectedInvoiceId` and so refuse a return link that names another run.
String? invoiceIdInCheckoutUrl(String url) {
  final value = readQuery(parseUrl(url)?.query ?? '')['invoice_id']?.first;

  return value == null || value.trim().isEmpty ? null : value.trim();
}

/// The invoice a checkout is bound to: the one the app named, or the one the link names.
///
/// A checkout link carries the invoice it was raised for — `/init` always puts it there —
/// so a checkout opened without [expected] still knows which invoice it is for. Bound, it
/// passes over a return link that names another invoice and goes on waiting for its own.
///
/// [expected] wins when it is given: it comes from the server that raised the invoice, and
/// an integrator who passes one has said which invoice this checkout is for.
///
/// Null when neither names an invoice anything can read, which is the one case with nothing
/// to check a link against. An unreadable id binds nothing rather than refusing every link:
/// a checkout that can never be answered is worse than one that cannot tell two apart.
Object? invoiceBoundTo(Object? expected, String checkoutUrl) {
  if (expected != null) {
    return expected;
  }

  final named = invoiceIdInCheckoutUrl(checkoutUrl);

  return named != null && invoiceIdFrom(named) != null ? named : null;
}

/// What the link says, before any rule about what it is allowed to mean.
///
/// A link whose fields cannot be read becomes not paid with
/// [CheckoutResultCode.unreadableReturnLink], never paid: the app is not allowed to decide
/// that something succeeded. Everything else is reported as sent, so a reader that is not
/// settling a payment — a card save, where the invoice is meant to stay unpaid — can decide
/// for itself what the claim is worth.
CheckoutResult readReturnClaim(String url) {
  final query = parseUrl(url)?.query ?? '';
  final params = readQuery(query);

  if (_repeatsAField(params) || _hasAmbiguousName(rawQueryNames(query))) {
    return _unreadableResult(url);
  }

  final status = _readStatus(_readField(params, _successKey));

  if (status == null) {
    return _unreadableResult(url);
  }

  return CheckoutResult(
    status: status,
    invoiceId: _readField(params, _invoiceKey),
    invoiceStatus: _readField(params, _invoiceStatusKey),
    message: _readMessage(params),
    externalReference: _readField(params, _externalReferenceKey),
    returnUrl: url,
  );
}

/// The invoice a return link names, read even when the rest of the link cannot be.
///
/// Null when the link names none, or names one more than once. It says only which
/// checkout the link is for, never how that checkout ended: [readReturnClaim] decides that.
String? readReturnInvoiceId(String url) {
  final values = readQuery(parseUrl(url)?.query ?? '')[_invoiceKey];

  return values == null || values.length != 1 || values.first.isEmpty
      ? null
      : values.first;
}

/// The `state` a return link carries, or null when it carries none the server could have
/// sent.
///
/// That is null for a state given twice, for a name only a looser reader would take for
/// `state` (`State`, `%73tate`), and for a value that is not 1 to 128 letters, digits, `-`
/// and `_`. The link is read the way a server checking it reads it, so a link cannot show
/// this reader one value and another reader a different one.
String? readReturnState(String url) {
  final query = parseUrl(url)?.query ?? '';
  final values = readQuery(query)[_stateKey];
  final otherNames = rawQueryNames(query).any(
    (name) =>
        name != _stateKey &&
        (normalizeToken(name) == _stateKey ||
            normalizeToken(decodeQueryComponent(name)) == _stateKey),
  );

  if (otherNames || values == null || values.length != 1) {
    return null;
  }

  return returnStatePattern.hasMatch(values.first) ? values.first : null;
}

/// Whether a return link carries the `return_state` the app expected.
///
/// Any link passes when none was expected. With one expected, a link carrying another state,
/// or none, fails: it is not the answer to the payment this app started. The state is not a
/// signature. It is a value only the merchant's server and this app know, so a link made up
/// by another app or a web page cannot carry it.
bool returnStateMatches(String url, String? expectedReturnState) {
  if (expectedReturnState == null) {
    return true;
  }

  final carried = readReturnState(url);

  return carried != null && carried == expectedReturnState;
}

/// Whether a return link can be the answer of a checkout bound to [expectedInvoiceId].
///
/// A link reaches a checkout whether it is that checkout's or not: a late one from an earlier
/// checkout, or a made-up one. Bound to an invoice, a link naming another invoice, or none,
/// is not this checkout answering, paid or not. Taken, it would end the checkout the payer is
/// still in with a decline or `wrongInvoice` while the real payment may yet finish, so every
/// checkout passes over it and goes on waiting for its own. Unbound, every link answers.
///
/// The invoice is read even from a link whose result cannot be: a server that cannot say how
/// the charge ended still names the invoice, and that link is this checkout's answer.
///
/// A checkout that expects a `return_state` passes over a link that does not carry it, in the
/// same way: a link some other app made up is not the answer, however well it names the
/// invoice.
bool returnLinkAnswers(
  String url, {
  Object? expectedInvoiceId,
  String? expectedReturnState,
}) {
  if (!returnStateMatches(url, expectedReturnState)) {
    return false;
  }

  return expectedInvoiceId == null ||
      invoiceIdMatches(
        expected: expectedInvoiceId,
        reported: readReturnInvoiceId(url),
      );
}

/// Turns a return link into a payment result.
///
/// The claim the link makes, with the one rule every payment claim goes through: an invoice
/// that is not paid in full is not an order to fulfil. The `payment.*` webhook on your
/// server is what settles it either way.
CheckoutResult readCheckoutResult(String url) {
  return _bindToInvoiceStatus(readReturnClaim(url));
}

/// Refuses a paid result that does not belong to the invoice the checkout was opened for.
///
/// Only a paid result is downgraded. A not-paid or cancelled one carries no claim worth
/// checking, and rewriting it would lose the reason the payer was given.
///
/// Both sides go through [invoiceIdFrom] and [normalizeInvoiceId], so a number from the
/// server and the text in the link are compared in one form. Only null means no invoice to
/// bind to; anything the validator would refuse — `''`, `true`, a non-finite or fractional
/// `double`, a `Map` — binds to nothing, so a paid result is refused. `open()` and the view
/// reject those values up front (`assertExpectedInvoiceId`); this is the fail-closed
/// backstop for callers of the lower-level exports, and it refuses exactly what the
/// validator refuses.
CheckoutResult _bindToInvoice(
    CheckoutResult result, Object? expectedInvoiceId) {
  if (expectedInvoiceId == null || result.status != CheckoutStatus.paid) {
    return result;
  }

  if (invoiceIdMatches(
      expected: expectedInvoiceId, reported: result.invoiceId)) {
    return result;
  }

  return result.downgradedTo(
    CheckoutStatus.notPaid,
    code: CheckoutResultCode.wrongInvoice,
    message: _wrongInvoiceMessage,
  );
}

/// Refuses a claim of payment whose link does not carry the `return_state` that was expected.
///
/// Only a claim of payment that came with a link, and for the reason a decline is left alone
/// in [_bindToInvoice]. A claim with no link, which is what a charge's answer over the card
/// page's own channel can be, has nothing to check a state against.
CheckoutResult _bindToReturnState(
    CheckoutResult result, String? expectedReturnState) {
  final url = result.returnUrl;

  if (expectedReturnState == null ||
      result.status != CheckoutStatus.paid ||
      url == null ||
      returnStateMatches(url, expectedReturnState)) {
    return result;
  }

  return result.downgradedTo(
    CheckoutStatus.notPaid,
    code: CheckoutResultCode.wrongReturnState,
    message: _wrongReturnStateMessage,
  );
}

/// Applies the refusals every claim of payment goes through, whatever it was read from.
///
/// A return link is one source; the payment message a hosted-fields charge answers with is
/// another. Both are a claim that an invoice was paid, both are refused on the same
/// grounds (only `PAID` is paid, a payment claimed for another invoice is refused, and so is
/// one whose link does not carry the `return_state` that was expected), and this is the one
/// place that decides it, so the hosted checkout and the payment sheet cannot drift apart
/// on what counts as paid.
CheckoutResult settlePaidClaim(
  CheckoutResult claim, {
  Object? expectedInvoiceId,
  String? expectedReturnState,
}) {
  return _bindToReturnState(
    _bindToInvoice(_bindToInvoiceStatus(claim), expectedInvoiceId),
    expectedReturnState,
  );
}

/// Turns a return link into a result, bound to the checkout it was opened for.
///
/// Both presentations go through this, so the in-app screen and the browser sheet cannot
/// drift apart on what a given link means.
CheckoutResult resolveReturn(
  String url, {
  Object? expectedInvoiceId,
  String? expectedReturnState,
}) {
  return settlePaidClaim(
    readCheckoutResult(url),
    expectedInvoiceId: expectedInvoiceId,
    expectedReturnState: expectedReturnState,
  );
}

const String _outcomeUnknownMessage =
    'The checkout passed over a return link that reported a payment, so a later result cannot '
    'be confirmed here. Confirm the invoice on your server before you treat it as paid.';

/// True when [url] reports a payment with `success=1`.
///
/// A link that cannot be read does not.
bool returnLinkReportsPayment(String url) {
  return readReturnClaim(url).status == CheckoutStatus.paid;
}

/// Reports a paid [result] as not paid, with [CheckoutResultCode.outcomeUnknown].
///
/// Used by a checkout that has passed over a return link reporting a payment: any paid
/// result after that is left for your server to confirm. Any other result is returned as it
/// is.
CheckoutResult unconfirmedIfPaid(CheckoutResult result) {
  if (result.status != CheckoutStatus.paid) {
    return result;
  }

  return result.downgradedTo(
    CheckoutStatus.notPaid,
    code: CheckoutResultCode.outcomeUnknown,
    message: _outcomeUnknownMessage,
  );
}

/// The result for a payer who closed the checkout without finishing.
CheckoutResult cancelledResult([String? message]) {
  return CheckoutResult(status: CheckoutStatus.cancelled, message: message);
}
