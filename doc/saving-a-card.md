# Saving a card

Vault a card so the payer does not have to enter it again. The run is hosted, like a
checkout, and it ends with a token on your server, never in a result your app reads.

## What a card save actually is

```text
your server  ──▶  POST /v2/integration/tokens/init        creates the run
             ◀──  tokenization_url
your app     ──▶  GetPayInCheckout.saveCard(url, …)       payer enters the card
                  └─ one unit of currency is authorized, to prove the card is live
                  └─ the card is vaulted
                  └─ the authorization is released
your app     ◀──  CardSaveResult                          saved | notSaved | cancelled
your server  ◀──  card_token.created webhook              the token, and the real answer
```

The verification leaves its invoice **unpaid on purpose**. That is why a save has its own
call and its own result: read with the payment rules, every successful save would come back
as `notPaid`, because the invoice is `VOIDED` rather than `PAID`.

## Taking one

`startCardSave` is your server calling `/tokens/init`. By the time the run comes back
`saved`, the `card_token.created` webhook has brought your server the token, so the app
only has to ask for the list again.

```dart
final run = await myApi.startCardSave();

final result = await GetPayInCheckout.saveCard(
  run.tokenizationUrl,
  OpenCheckoutOptions(
    returnUrl: 'myapp://payment-return',
    expectedInvoiceId: invoiceIdInCheckoutUrl(run.tokenizationUrl),
    title: 'Save your card',
  ),
);

switch (result.status) {
  case CardSaveStatus.saved:
    await myApi.refreshSavedCards();
  case CardSaveStatus.notSaved:
    showMessage(result.message ?? 'The card could not be saved.');
  case CardSaveStatus.cancelled:
    break;
}
```

`saveCard` is `open` with a different reader over the same run: the same validation, the
same one-at-a-time guard, the same in-app screen or browser sheet, the same strict reading
of the return link.

## The result

| `status`    | What it means                                                           | What to do                                     |
| ----------- | ----------------------------------------------------------------------- | ---------------------------------------------- |
| `saved`     | The card was vaulted.                                                   | Refresh your saved cards from your own server. |
| `notSaved`  | The card was refused, or the link could not be trusted to say it was.   | Show `message`. See `code` below.              |
| `cancelled` | The payer closed the screen.                                            | Nothing.                                       |

`verificationStatus` is what the link said about the verification invoice: `AUTHORIZED`
while the hold stands, `VOIDED` once it is released, `CAPTURED` if it was taken. None of
them is a failure, and none of them is ever `PAID`.

`code` is `null` for a card the gateway refused — the same way a declined payment carries
none. Only three values can appear:

| `code`                                    | What happened                                                                                    |
| ----------------------------------------- | ------------------------------------------------------------------------------------------------ |
| `CheckoutResultCode.unreadableReturnLink` | The link's own fields could not be read. Alert on it; it is a bug.                               |
| `CheckoutResultCode.wrongInvoice`         | The link named a different verification run.                                                     |
| `CheckoutResultCode.outcomeUnknown`       | The checkout went without an answer when the card may have been saved. Refresh your saved cards. |

## The token is not here

The package reads `success`, `invoice_id`, `invoice_status`, `message` and
`external_reference` off the return link, and no card token: there is no field for one on
`CardSaveResult`. A link can carry more than that: the signed `signature` and
`signature_v2`, and the unsigned `state`, `auth_code` and `card_token`. A payment opened with
hosted fields and `tokenize` can end on a return-link page that shows the card token in the
in-app browser. It is not read into a result, and it is still in the raw `returnUrl`, so never
log or forward that link.

The token reaches you on the **`card_token.created` webhook**, which is also what makes the save
real: a payer whose phone dies between the vaulting and the return link has still saved
their card. Treat the webhook as the record, exactly as you treat `invoice.paid` for a payment.

## Binding the run to its own result

`expectedInvoiceId` is the verification's invoice, and with it set, a return link naming
another run is refused. `/tokens/init` does not hand you that id directly — it is in the
`tokenization_url`, and `invoiceIdInCheckoutUrl` reads it out:

```dart
expectedInvoiceId: invoiceIdInCheckoutUrl(run.tokenizationUrl),
```

## Saving a card while taking a payment

A separate run is not always needed. `POST /v2/integration/init` with `tokenize: true`
vaults the card off a sale the payer is already making — one authorization, the sale stands,
the card is kept. That is an ordinary payment, so open it with `GetPayInCheckout.open` and
read it as one; the token still arrives by webhook.

The payment sheet takes that payment too, in your own app, if you also send
`tokenization_consent_text` — the wording you showed the payer, which GetPayIn stores as the
evidence it cannot gather from a form it does not own. See
[Keeping the card](payment-sheet.md#keeping-the-card).

## What cannot save a card

The payment sheet, for a run whose only purpose is the save. `/v2/integration/tokens/init`
answers with a `tokenization_url` and nothing else — there is no `mode: "fields"` on it and
no client token to open a card box with — and the fields endpoints refuse a verification
outright with `fields_unsupported` if one ever reaches them. A verification places a hold
and releases it rather than selling anything, which is GetPayIn's own screen to show.
`GetPayInCheckout.saveCard` is the way to take one.

Hosted tokenization also needs CyberSource Unified Checkout on the account: it is the only
checkout that mints a token on the authorization. `/tokens/init` answers `403` otherwise.

## Next

[Taking payments](taking-payments.md) · [API reference](api.md) · [Security model](security.md)
