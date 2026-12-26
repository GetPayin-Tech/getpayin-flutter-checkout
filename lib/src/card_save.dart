import 'core/invoice_id.dart';
import 'core/return_url.dart';
import 'errors.dart';
import 'types.dart';

/// How a card save ended.
enum CardSaveStatus {
  /// The card was vaulted. The token is on your server, not here.
  saved('saved'),

  /// The card was not vaulted, or the link could not be trusted to say it was.
  notSaved('not_saved'),

  /// The payer closed the screen without finishing.
  cancelled('cancelled');

  const CardSaveStatus(this.wireName);

  /// The stable text form, for logs.
  final String wireName;
}

/// What a finished card save hands back.
///
/// A tokenization run is not a payment: GetPayIn authorizes one unit of currency to prove the
/// card is live, vaults it, and releases the authorization straight away. So the invoice it
/// runs against is *meant* to end unpaid, and reading it with the payment rules would report
/// every successful save as a failure.
///
/// This is still only a report of what the return link said. **The token is never on it**:
/// the card token is not one of the fields this package reads off the link. The token
/// reaches you on the `card_token.created` webhook, which is also what tells you the save
/// is real.
class CardSaveResult {
  /// Creates a card save result.
  const CardSaveResult({
    required this.status,
    this.invoiceId,
    this.verificationStatus,
    this.externalReference,
    this.code,
    this.message,
    this.returnUrl,
  });

  /// How the save ended.
  final CardSaveStatus status;

  /// The verification invoice the run went against, when the link named one.
  final String? invoiceId;

  /// The `external_reference` your server sent on `/init`, as the link carried it.
  ///
  /// Information only: this package cannot check a signature. Your server verifies the link
  /// with the server SDK's `returnLinks.verify`.
  final String? externalReference;

  /// What the link reported as the state of that verification.
  ///
  /// `AUTHORIZED` while the one-unit hold stands, `VOIDED` once it is released, `CAPTURED`
  /// if it was taken. None of them is a failure of the save, and none of them is `PAID`.
  final String? verificationStatus;

  /// Why this is not a save, when the reason is worth branching on.
  ///
  /// Only [CheckoutResultCode.unreadableReturnLink], [CheckoutResultCode.wrongInvoice] and
  /// [CheckoutResultCode.outcomeUnknown] can appear. A card the gateway refused carries no
  /// code, exactly as a declined payment does not.
  final CheckoutResultCode? code;

  /// Text for the payer, in the language the checkout produced it in.
  final String? message;

  /// The return link this was read from, when there was one.
  final String? returnUrl;

  /// True when the card was vaulted.
  ///
  /// Still not the token, and still not proof: wait for `card_token.created`.
  bool get isSaved => status == CardSaveStatus.saved;

  @override
  String toString() {
    return 'CardSaveResult(status: ${status.wireName}, invoiceId: $invoiceId, '
        'verificationStatus: $verificationStatus, code: ${code?.wireName})';
  }
}

const String _unreadableMessage =
    'The card save returned without a status this package recognises. Check the card on '
    'your server before you offer it to the payer again.';

const String _noReturnStateMessage =
    'A card save does not take expectedReturnState: tokens/init has no return_state, so the '
    'return link of a card save carries no state to match. Leave it out.';

const String _wrongInvoiceMessage =
    'The return link named a different verification from the one this card save was opened '
    "for, so it is not this run's result.";

/// Refuses an expected return state, which a card save can never match.
///
/// `tokens/init` takes no `return_state`, so the return link of a card save never carries a
/// `state`, and a save read against one would always come back `notSaved`.
///
/// [readCardSave] and [cardSaveFromCheckout] type the parameter `Never?`, so a value does
/// not compile there, and a dynamic call fails the type check before it gets here. The check
/// stays as a second line, and takes [Object] and is public so a test can reach it. It is
/// not exported from the package.
void refuseReturnState(Object? expectedReturnState) {
  if (expectedReturnState != null) {
    throw const GetPayInConfigError(_noReturnStateMessage);
  }
}

/// Reads a tokenization run's return link.
///
/// The link is read by the same strict rules a payment's is — exact field names, values as
/// sent, and a link that repeats a field or carries a name only a looser reader would take
/// for one of them is refused — because it is the same link, signed the same way. What
/// differs is only what a success is allowed to mean: here the invoice is expected to end
/// unpaid, so the state of the verification is reported rather than held against it.
///
/// There is no expected return state to hold the link to: the return link of a card save
/// never carries one, so [expectedReturnState] can only be null: the type is `Never?`, and a
/// value does not compile.
CardSaveResult readCardSave(
  String url, {
  Object? expectedInvoiceId,
  Never? expectedReturnState,
}) {
  refuseReturnState(expectedReturnState);

  final claim = readReturnClaim(url);

  if (claim.code == CheckoutResultCode.unreadableReturnLink) {
    return CardSaveResult(
      status: CardSaveStatus.notSaved,
      code: CheckoutResultCode.unreadableReturnLink,
      message: _unreadableMessage,
      returnUrl: url,
    );
  }

  final save = CardSaveResult(
    status: claim.status == CheckoutStatus.paid
        ? CardSaveStatus.saved
        : CardSaveStatus.notSaved,
    invoiceId: claim.invoiceId,
    verificationStatus: claim.invoiceStatus,
    externalReference: claim.externalReference,
    message: claim.message,
    returnUrl: url,
  );

  if (save.status != CardSaveStatus.saved || expectedInvoiceId == null) {
    return save;
  }

  if (invoiceIdMatches(expected: expectedInvoiceId, reported: save.invoiceId)) {
    return save;
  }

  return CardSaveResult(
    status: CardSaveStatus.notSaved,
    invoiceId: save.invoiceId,
    verificationStatus: save.verificationStatus,
    externalReference: save.externalReference,
    code: CheckoutResultCode.wrongInvoice,
    message: _wrongInvoiceMessage,
    returnUrl: url,
  );
}

/// Reads a card save out of the checkout the package already ran.
///
/// Both presentations hand back a [CheckoutResult] carrying the raw return link, so the save
/// is read off that link rather than off the payment verdict: a payment reader has already
/// decided that an unpaid invoice is not a success, which for a verification run is exactly
/// backwards.
///
/// A checkout that went with no link and nobody able to confirm it keeps its
/// [CheckoutResultCode.outcomeUnknown]: the card may have been saved, which is not a bug.
///
/// [expectedReturnState] can only be null, as it can for [readCardSave].
CardSaveResult cardSaveFromCheckout(
  CheckoutResult checkout, {
  Object? expectedInvoiceId,
  Never? expectedReturnState,
}) {
  refuseReturnState(expectedReturnState);

  if (checkout.status == CheckoutStatus.cancelled) {
    return CardSaveResult(
        status: CardSaveStatus.cancelled, message: checkout.message);
  }

  final link = checkout.returnUrl;

  if (link == null) {
    return CardSaveResult(
      status: CardSaveStatus.notSaved,
      code: checkout.code ?? CheckoutResultCode.unreadableReturnLink,
      message: checkout.message ?? _unreadableMessage,
    );
  }

  return readCardSave(
    link,
    expectedInvoiceId: expectedInvoiceId,
  );
}
