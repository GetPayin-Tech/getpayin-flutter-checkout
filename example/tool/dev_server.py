#!/usr/bin/env python3
"""The server half of the example, for trying a real payment on a real phone.

An app never creates a payment itself: `POST /api/v2/integration/init` is signed with the
integration's hash token, and anything that signs belongs on a server. This is the smallest
server that does it, so the phone only ever receives a `checkout_url`.

It is for testing, not for production. Run it on your machine, point the example app at it,
and keep the credentials in `~/.config/getpayin/dev.env`:

    GETPAYIN_BASE_URL=https://pay.getpayin.com
    GETPAYIN_PUBLIC_TOKEN=...
    GETPAYIN_HASH_TOKEN=...

    python3 example/tool/dev_server.py                 # this computer only, port 8788
    HOST=0.0.0.0 python3 example/tool/dev_server.py    # also a phone on the same network

It signs with those credentials and takes none from the phone. Every call the app makes
carries the key it prints as it starts (`GETPAYIN_DEV_SERVER_KEY` in the same file keeps
one key across restarts), so nothing else that can reach it can ask it for payments, or
charge or revoke the cards it holds.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import socket
import ssl
import sys
import secrets
import urllib.error
import urllib.parse
import urllib.request
from collections import OrderedDict
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

CONFIG = Path.home() / ".config" / "getpayin" / "dev.env"

# The one file served out of the config directory, by exact name. Everything else in there
# is a credential -- `dev.env` holds the hash token -- so the name is matched rather than
# taken from the path, and a request for anything else is a 404.
APPLE_PAY_ASSOCIATION = "apple-developer-merchantid-domain-association"

# GetPayIn refuses urllib's default User-Agent, so the request names itself with `USER_AGENT`.
USER_AGENT = (
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) "
    "Chrome/131.0 Safari/537.36"
)

# The fields `/init` signs, in the order GetPayIn documents them. The signature is a
# concatenation of the values, so the order has to match or the API answers "Invalid
# signature" and says nothing else.
SIGNED_FIELDS = (
    "first_name",
    "last_name",
    "email",
    "order_title",
    "order_amount",
    "currency",
)


def configuration() -> dict[str, str]:
    """The base URL and the two tokens, from the environment or the config file."""
    values = {}

    if CONFIG.exists():
        for line in CONFIG.read_text().splitlines():
            if line.strip() and not line.startswith("#") and "=" in line:
                key, _, value = line.partition("=")
                values[key.strip()] = value.strip()

    values.update({k: v for k, v in os.environ.items() if k.startswith("GETPAYIN_")})

    missing = [
        key
        for key in ("GETPAYIN_BASE_URL", "GETPAYIN_PUBLIC_TOKEN", "GETPAYIN_HASH_TOKEN")
        if not values.get(key)
    ]

    if missing:
        sys.exit(f"Missing {', '.join(missing)}. Put them in {CONFIG}.")

    return values


def sign(payload: "OrderedDict[str, str]", hash_token: str) -> str:
    """The signature `/init` expects over [payload].

    Base64 of an HMAC-SHA256 over the signed values run together, which is what
    GetPayIn checks on its side.
    """
    joined = "".join(str(payload[field]) for field in SIGNED_FIELDS if field in payload)
    digest = hmac.new(hash_token.encode(), joined.encode(), hashlib.sha256).digest()

    return base64.b64encode(digest).decode()


def create_payment(
    amount: str,
    currency: str,
    title: str,
    config: dict[str, str],
    hosted_fields: bool = False,
    tokenize: bool = False,
    first_name: str = "Test",
    last_name: str = "Payer",
    email: str = "test.payer@example.com",
    consent_text: str = "",
) -> dict:
    """Creates one payment and hands back the whole of what `/init` answered.

    The app is given the `data` block rather than a URL, so it can read the hosted-fields
    session out of it the way an integrator's app would.

    Neither `mode` nor `tokenize` is signed, so asking for hosted fields, or for the card to
    be kept for next time, changes nothing about the signature.
    A company that does not have them answers 403 `fields_unavailable`, and rather than
    leave the tester with nothing, this asks again without them and says what happened.

    `tokenization_consent_text` is required with mode "fields": on the integrator's own form
    there is no consent box of GetPayIn's, so the wording shown is what gets stored and relied
    on in a dispute. Like `tokenize`, it is outside the signature.
    """
    payload: "OrderedDict[str, str]" = OrderedDict(
        (
            ("first_name", first_name),
            ("last_name", last_name),
            ("email", email),
            ("order_title", title),
            ("order_amount", amount),
            ("currency", currency),
        )
    )
    if hosted_fields:
        payload["mode"] = "fields"

    if tokenize:
        payload["tokenize"] = True

    if consent_text:
        payload["tokenization_consent_text"] = consent_text

    payload["token"] = config["GETPAYIN_PUBLIC_TOKEN"]
    payload["signature"] = sign(payload, config["GETPAYIN_HASH_TOKEN"])

    url = config["GETPAYIN_BASE_URL"].rstrip("/") + "/api/v2/integration/init"
    request = urllib.request.Request(
        url,
        data=json.dumps(payload).encode(),
        headers={
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": USER_AGENT,
        },
        method="POST",
    )

    try:
        with urllib.request.urlopen(request, timeout=30, context=ssl.create_default_context()) as answer:
            body = json.loads(answer.read().decode())
    except urllib.error.HTTPError as failure:
        detail = failure.read().decode()[:500]
        refusal = refused_code(detail)

        if hosted_fields and refusal:
            plain = create_payment(
                amount,
                currency,
                title,
                config,
                hosted_fields=False,
                tokenize=tokenize,
                first_name=first_name,
                last_name=last_name,
                email=email,
                consent_text=consent_text,
            )
            plain["fields_error"] = refusal

            return plain

        raise RuntimeError(f"{failure.code} from {url}: {detail}") from failure

    return {"data": body.get("data", body), "fields_error": None}


# Refusals that mean "take this payment on the hosted checkout instead", rather than
# "this payment cannot be taken". `tokenize_unavailable_on_fields` is among them by design:
# keeping a card needs consent wording GetPayIn can evidence, and on a page the integrator
# owns there is nothing it could show or stand behind.
FALLS_BACK_TO_CHECKOUT = {
    "fields_unavailable",
    "fields_unsupported",
    "origin_missing",
    # A GetPayIn host that cannot keep a card from hosted fields refuses it outright. One that
    # can refuses it only when the consent wording was left out.
    "tokenize_unavailable_on_fields",
    "tokenize_consent_required",
}


CARDS = CONFIG.parent / "dev-cards.json"


def read_cards() -> list[dict]:
    """The cards this harness has been told about, newest first."""
    try:
        return json.loads(CARDS.read_text())
    except (OSError, json.JSONDecodeError):
        return []


def remember_card(card: dict) -> None:
    """Keeps one card, replacing any earlier record of the same token.

    Each card carries an `id` of its own, random and kept here: it is the only name for the
    card that the app ever sees. A card kept again keeps the id it already had.
    """
    earlier = [c for c in read_cards() if c.get("card_token") == card.get("card_token")]
    kept = [c for c in read_cards() if c.get("card_token") != card.get("card_token")]
    card = {**card, "id": (earlier[0].get("id") if earlier else None) or new_card_id()}

    CARDS.parent.mkdir(parents=True, exist_ok=True)
    CARDS.write_text(json.dumps([card] + kept, indent=2))
    CARDS.chmod(0o600)


def new_card_id() -> str:
    """A random name for one card, which says nothing about its token."""
    return secrets.token_urlsafe(12)


def cards_for_app() -> list[dict]:
    """The cards as the app may see them: an id and the card's face, never the token.

    A record written before cards had ids is given one here and saved, so the map from id to
    token stays on this server.
    """
    cards = read_cards()

    if any(not c.get("id") for c in cards):
        cards = [{**c, "id": c.get("id") or new_card_id()} for c in cards]
        CARDS.parent.mkdir(parents=True, exist_ok=True)
        CARDS.write_text(json.dumps(cards, indent=2))
        CARDS.chmod(0o600)

    return [{k: v for k, v in c.items() if k != "card_token"} for c in cards]


def token_for_card(card_id: str) -> str | None:
    """The token behind an id the app sent, or None when this server holds no such card."""
    if not card_id:
        return None

    cards_for_app()

    for card in read_cards():
        if card.get("id") == card_id and card.get("card_token"):
            return str(card["card_token"])

    return None


# The fields a webhook's `signature_v2` does not cover, besides the signatures themselves. The
# event name is signed along with the rest.
WEBHOOK_UNSIGNED = (
    "event",
    "event_triggered_at",
    "timezone",
    "auth_code",
    "refund_amount",
    "refund_currency",
    "signature",
    "signature_v2",
)


def signature_text(value: object) -> str:
    """One value as `signature_v2` writes it: null is empty, booleans are 1 and 0."""
    if value is None:
        text = ""
    elif isinstance(value, bool):
        text = "1" if value else "0"
    elif isinstance(value, float) and value.is_integer():
        text = str(int(value))
    else:
        text = str(value)

    return text.replace("\\", "\\\\").replace("\n", "\\n").replace("\r", "\\r")


def webhook_signature_v2(payload: dict, hash_token: str) -> str:
    """The `signature_v2` a webhook should carry, under the `webhook` context.

    The text signed is the context on a line, then `field=value` lines in ascending field
    order, for every field except those in [WEBHOOK_UNSIGNED], with the event name added. The
    result is HMAC-SHA256 under the hash token, in base64.
    """
    signed = {k: v for k, v in payload.items() if k not in WEBHOOK_UNSIGNED}
    signed["event"] = payload.get("event")
    lines = ["webhook"] + [f"{k}={signature_text(signed[k])}" for k in sorted(signed)]
    digest = hmac.new(hash_token.encode(), "\n".join(lines).encode(), hashlib.sha256).digest()

    return base64.b64encode(digest).decode()


def webhook_is_card_saved(payload: dict, hash_token: str) -> bool:
    """True for a `card_token.created` webhook whose `signature_v2` verifies."""
    given = payload.get("signature_v2")

    if payload.get("event") != "card_token.created" or not isinstance(given, str) or not given:
        return False

    if any(isinstance(v, (dict, list)) for v in payload.values()):
        return False

    return hmac.compare_digest(webhook_signature_v2(payload, hash_token).encode(), given.encode())


def forget_card(token: str) -> None:
    """Drops one card from the store, for a token that can no longer be charged."""
    kept = [c for c in read_cards() if c.get("card_token") != token]

    CARDS.parent.mkdir(parents=True, exist_ok=True)
    CARDS.write_text(json.dumps(kept, indent=2))
    CARDS.chmod(0o600)


def call_tokens(path: str, payload: "OrderedDict[str, str]", config: dict[str, str]) -> tuple[int, dict]:
    """Signs a tokens/* call and makes it, handing back the status with the body.

    The signature covers every field except itself and the public token, in the order they
    are sent -- so the order each caller builds is part of the contract, not a style choice.
    A 202 is an answer rather than a failure: the charge is alive and waiting on the payer,
    so the status comes back instead of an exception.
    """
    signed = "".join(str(value) for value in payload.values())
    digest = hmac.new(
        config["GETPAYIN_HASH_TOKEN"].encode(), signed.encode(), hashlib.sha256
    ).digest()

    payload["token"] = config["GETPAYIN_PUBLIC_TOKEN"]
    payload["signature"] = base64.b64encode(digest).decode()

    url = config["GETPAYIN_BASE_URL"].rstrip("/") + "/api/v2/integration/" + path
    request = urllib.request.Request(
        url,
        data=json.dumps(payload).encode(),
        headers={
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": USER_AGENT,
        },
        method="POST",
    )

    try:
        with urllib.request.urlopen(request, timeout=30, context=ssl.create_default_context()) as answer:
            return answer.status, json.loads(answer.read().decode())
    except urllib.error.HTTPError as failure:
        body = failure.read().decode()

        try:
            return failure.code, json.loads(body)
        except json.JSONDecodeError:
            raise RuntimeError(f"{failure.code} from {url}: {body[:400]}") from failure


# Charges paused mid-flight, waiting on the payer to answer their bank. Held in memory
# only: a challenge that outlives this process is one nobody is still looking at.
PENDING: dict[str, dict] = {}

# Where a finished challenge sends the payer when the charge named nowhere. This app's own
# link, because it is the app this server was written for. Another app driving the same
# server sends `return_url` on the charge and is sent back to its own scheme instead: a
# link to an app the phone does not have goes nowhere at all.
DEFAULT_RETURN_URL = "myapp://payment-return"

# How long to let the device check run before charging anyway. CyberSource says a profile
# takes a few seconds, and a payer held in front of a blank page longer than that reads it
# as the app having hung. A charge sent without the profile is still a charge; it is the
# authentication that goes without.
DEVICE_CHECK_SECONDS = 6

# The link each finished challenge was answered with. A reload of the return page, or the
# issuer posting twice, gets the same answer again: the charge is not pending any more,
# and "not pending" is not a decline.
FINISHED: dict[str, str] = {}


def data_of(answer: dict) -> dict:
    """The `data` block of a GetPayIn answer, or an empty one when it carried none."""
    data = answer.get("data")

    return data if isinstance(data, dict) else {}


def charge_card(asked: dict, config: dict[str, str]) -> tuple[int, dict]:
    """Begins a charge on a vaulted card, by profiling the device the payer is on.

    Hands back GetPayIn's own status with the answer. A refusal that reached the app as a
    success would be read as a payment: the app has nothing else to go on, and a declined
    charge announced as paid is the one mistake a payments harness must not make.

    An authenticated charge is four calls, not one, and three of them need the payer's
    browser. `/tokens/authentication/setup` answers with a page to load and a reference to
    quote; the page profiles the device; only then is the charge sent, with that reference
    on it, and the issuer has something to judge before deciding whether to ask for a
    passcode. So this call ends at the page rather than at the charge, and the app opens it
    exactly as it opens a challenge -- [run_pending_charge] takes it from there.

    Skipped when there is nowhere public to send the payer: the pages need HTTPS. The
    example warns on stderr when 3-D Secure setup fails. Your own server should decide
    whether to charge in that case.

    A server error can follow a charge. Handed on with a 200 it would read as a decline the
    payer can try again after; raised, it reaches the app as a 502, which it reports as
    unconfirmed.

    The invoice id is printed so the invoice can be looked up with GetPayIn.

    The setup call sends `reference`, not `reference_number`: /tokens/charge calls this
    field one thing and /tokens/authentication/setup calls it the other. With the wrong name
    the call comes back 422 "Invalid signature".

    The return URL and the setup reference go on the charge both or neither. They are
    skipped when there is nowhere public to send the payer back to, and the example says so
    on stderr.

    The authentication fields are kept apart from the charge until it is sent, because the
    signature covers the fields in the order GetPayIn documents them, and the device fields
    come before these. Appending them to a charge that already carries these would sign a
    different string, and every charge would come back 422 "Invalid signature".

    `authentication_challenge` is asked for only when `GETPAYIN_REQUEST_3DS_CHALLENGE=1`,
    because it is one more signed field. If token charges come back
    `422 Invalid signature` with it on, turn it off. What it buys: without it the enrollment
    states no preference, CyberSource defaults to "01", and the issuer takes the cheap
    answer -- a frictionless pass, and a step-up nobody can try. The issuer may still
    refuse: it is a request.
    """
    card_token = token_for_card(str(asked.get("card_id", "")).strip())

    if card_token is None:
        return 422, {"success": False, "message": "This server holds no card with that id."}

    public_base = str(asked.get("public_base", "")).strip().rstrip("/")
    reference = secrets.token_hex(8)
    state = secrets.token_urlsafe(16)

    setup_status, setup = call_tokens(
        "tokens/authentication/setup",
        OrderedDict((("card_token", card_token), ("reference", reference))),
        config,
    )

    charge: "OrderedDict[str, str]" = OrderedDict(
        (
            ("card_token", card_token),
            ("initiator", "customer"),
            ("currency", str(asked.get("currency", "")).strip().upper()),
            ("price", str(asked.get("amount", "")).strip()),
            ("product", str(asked.get("title") or "Example order")),
        )
    )

    authenticating = bool(public_base) and setup_status < 300 and setup.get("success")

    if not authenticating:
        sys.stderr.write(
            f"not authenticating: public_base={public_base or 'none'} "
            f"setup={setup_status} {setup.get('message') or ''}\n"
        )

    if authenticating:
        authentication: "OrderedDict[str, str]" = OrderedDict(
            (
                (
                    "authentication_return_url",
                    f"{public_base}/3ds/{reference}/return",
                ),
            )
        )

        if config.get("GETPAYIN_REQUEST_3DS_CHALLENGE") == "1":
            authentication["authentication_challenge"] = "mandate"

        authentication["authentication_reference_id"] = setup["data"]["reference_id"]

        PENDING[reference] = {
            "state": state,
            "card_token": card_token,
            "charge": charge,
            "authentication": authentication,
            "access_token": setup["data"]["access_token"],
            "device_data_collection_url": setup["data"]["device_data_collection_url"],
            "return_url": str(asked.get("return_url") or DEFAULT_RETURN_URL).strip(),
            "config": config,
        }

        return 200, {
            "success": False,
            "status": "requires_authentication",
            "challenge_url": f"{public_base}/3ds/{reference}",
            "return_state": state,
        }

    status, answer = call_tokens("tokens/charge", charge, config)

    if status >= 500:
        raise RuntimeError(f"GetPayIn answered {status}: the card may have been charged")

    sys.stderr.write(
        f"charge {status} invoice={data_of(answer).get('invoice_id')} "
        f"asked_the_issuer=False\n"
    )

    return status, answer | {"authenticated": False}


def without_card_token(answer: dict) -> dict:
    """GetPayIn's answer with the card token left out, wherever it sits in it.

    The token is only ever held by this server. The app names a card by its id.
    """
    kept = {key: value for key, value in answer.items() if key != "card_token"}
    data = kept.get("data")

    if isinstance(data, dict):
        kept["data"] = {key: value for key, value in data.items() if key != "card_token"}

    return kept


def run_pending_charge(reference: str, device: dict[str, str]) -> tuple[str, str]:
    """Sends the charge this device was profiled for, and says where the payer goes next.

    Answers either ("challenge", the issuer's page) or ("link", a return link the app
    reads). The device fields go with it: an authentication is judged on the machine the
    payer is on, and a charge that states nothing about it is judged on nothing.

    The reference is spent once the charge is sent. A page the payer reloads, or a back
    button, must not put a second charge on the same card: the first one's answer is already
    on its way to the app, and a harness that charged twice would be the only thing in the
    room that could not tell one payment from two.

    An entry that holds no charge is the one waiting on the issuer, after a 202. A reload of
    the charge page that finds it is not a charge to send, and it must not use the entry
    up, or the issuer's later return would find nothing. The link it gets carries that
    entry's `state`, so a sheet bound to it reads the link too.
    """
    pending = PENDING.get(reference)

    if pending is None:
        return "link", unconfirmed_link(
            "This server is not waiting on that charge", None, DEFAULT_RETURN_URL
        )

    if "charge" not in pending:
        return "link", unconfirmed_link(
            "This server is not waiting on that charge",
            None,
            pending.get("return_url") or DEFAULT_RETURN_URL,
            pending.get("state"),
        )

    del PENDING[reference]

    charge = OrderedDict(pending["charge"])
    config = pending["config"]
    return_url = pending["return_url"]
    state = pending.get("state")

    for field, value in device.items():
        if value:
            charge[field] = value

    charge.update(pending["authentication"])

    try:
        status, answer = call_tokens("tokens/charge", charge, config)
    except Exception:  # noqa: BLE001 - no answer at all is as unknown as a server error
        return "link", unconfirmed_link(
            "GetPayIn did not answer: the card may have been charged",
            None,
            return_url,
            state,
        )

    if status >= 500:
        return "link", unconfirmed_link(
            f"GetPayIn answered {status}: the card may have been charged",
            None,
            return_url,
            state,
        )

    data = answer.get("data", {})

    sys.stderr.write(
        f"charge {status} invoice={data.get('invoice_id')} asked_the_issuer=True "
        f"{answer.get('message') or ''}\n"
    )

    if status != 202:
        return "link", completion_link(
            status, answer, data.get("invoice_id"), return_url, state
        )

    PENDING[reference] = {
        "state": state,
        "card_token": data.get("card_token") or pending["card_token"],
        "invoice_id": data.get("invoice_id"),
        "step_up_url": data.get("step_up_url"),
        "access_token": data.get("access_token"),
        "authentication_transaction_id": data.get("authentication_transaction_id"),
        "return_url": return_url,
        "config": config,
    }

    return "challenge", step_up_page(PENDING[reference])


def revoke_card(asked: dict, config: dict[str, str]) -> dict:
    """Takes a vaulted card out of use, and forgets it here once GetPayIn has.

    Revoking is the payer asking for a card to be removed, so it is the one call here a
    real app's own backend would make on a tap rather than on a payment. GetPayIn answers
    the same way for a token it no longer holds as for one it has just taken away, so a
    store left out of step can be cleared by asking again.
    """
    token = token_for_card(str(asked.get("card_id", "")).strip())

    if token is None:
        return {"success": False, "message": "This server holds no card with that id."}

    status, answer = call_tokens(
        "tokens/revoke", OrderedDict((("card_token", token),)), config
    )

    if status < 300 and answer.get("success"):
        forget_card(token)
        print(f"Revoked card token ending {token[-4:]}")

    return answer


def device_check_page(pending: dict, reference: str) -> str:
    """The page that lets CyberSource look at the machine the payer is on.

    GetPayIn answers `/tokens/authentication/setup` with a URL and an access token, and this
    is what they are for: the token is posted into a hidden frame on that URL, the frame
    profiles the browser, and the charge that quotes the same reference is judged with the
    answer. A charge sent without it carries no authentication at all -- the issuer is never
    asked, the passcode never appears, and a company whose fraud rules want 3-D Secure
    refuses what arrives.

    It moves on either when the frame says it is done or when the wait is up, because the
    frame is on another origin and nothing here can see inside it. Whichever comes first,
    the charge goes out once: `go` is spent the first time it runs.

    The browser's own user agent travels on the link, since it is the payer's and this
    server never sees it -- the app's calls come from the app's own HTTP client.
    """
    return f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Checking your device</title>
<style>
  body {{ margin:0; font:16px -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;
         color:#30313d; display:flex; align-items:center; justify-content:center; height:100vh; }}
  iframe {{ display:none; }}
</style></head>
<body>
  <p>Checking your device&hellip;</p>
  <iframe name="deviceCheck"></iframe>
  <form id="profile" method="post" target="deviceCheck"
        action="{pending['device_data_collection_url']}">
    <input type="hidden" name="JWT" value="{pending['access_token']}">
  </form>
  <script>
    var went = false;
    function go() {{
      if (went) {{ return; }}
      went = true;
      location.replace('/3ds/{reference}/charge?ua=' +
        encodeURIComponent(navigator.userAgent));
    }}
    window.addEventListener('message', function (event) {{
      var said = event.data;
      if (typeof said !== 'string') {{ said = JSON.stringify(said || ''); }}
      if (said.indexOf('profile.completed') !== -1) {{ go(); }}
    }});
    document.getElementById('profile').submit();
    setTimeout(go, {DEVICE_CHECK_SECONDS * 1000});
  </script>
</body></html>"""


def step_up_page(pending: dict) -> str:
    """The page that puts the issuer's passcode form in front of the payer.

    The issuer will only render it for a form POST carrying the access token, so the page
    exists to make that POST. It posts to the top level rather than into a frame: the answer
    comes back as a navigation to the return URL, which is what finishes the charge.
    """
    return f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Your bank</title>
<style>
  body {{ margin:0; font:16px -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;
         color:#30313d; display:flex; align-items:center; justify-content:center; height:100vh; }}
</style></head>
<body>
  <p>Contacting your bank&hellip;</p>
  <form id="stepUp" method="post" action="{pending['step_up_url']}">
    <input type="hidden" name="JWT" value="{pending['access_token']}">
  </form>
  <script>document.getElementById('stepUp').submit();</script>
</body></html>"""


def finish_authentication(reference: str) -> str:
    """Completes a challenged charge and hands the app its answer as a return link.

    The link is the one the hosted checkout sends an app back on, so the package reads it
    with the rules it already has. It is this server asserting the outcome, not GetPayIn --
    which is why the app treats a result as a report and the webhook as the proof.

    An entry that holds no invoice has not been charged yet, so the issuer has nothing to
    return from. It is left where it is and the link carries its `state`, so a sheet bound
    to it reads the link too.
    """
    if reference in FINISHED:
        return FINISHED[reference]

    pending = PENDING.get(reference)

    if pending is None:
        return unconfirmed_link(
            "This server is not waiting on that challenge", None, DEFAULT_RETURN_URL
        )

    if pending.get("invoice_id") is None:
        return unconfirmed_link(
            "This server is not waiting on that challenge",
            None,
            pending.get("return_url") or DEFAULT_RETURN_URL,
            pending.get("state"),
        )

    del PENDING[reference]

    return_url = pending.get("return_url") or DEFAULT_RETURN_URL
    state = pending.get("state")

    try:
        status, answer = call_tokens(
            "tokens/authentication/complete",
            OrderedDict(
                (
                    ("card_token", pending["card_token"]),
                    ("invoice_id", str(pending["invoice_id"])),
                    ("authentication_transaction_id", pending["authentication_transaction_id"]),
                )
            ),
            pending["config"],
        )
    except Exception:  # noqa: BLE001 - no answer at all is as unknown as a server error
        link = unconfirmed_link(
            "GetPayIn did not answer: the card may have been charged",
            pending["invoice_id"],
            return_url,
            state,
        )
    else:
        link = completion_link(
            status, answer, pending["invoice_id"], return_url, state
        )

    FINISHED[reference] = link

    return link


def completion_link(
    status: int,
    answer: object,
    invoice_id: object,
    return_url: str = DEFAULT_RETURN_URL,
    state: str | None = None,
) -> str:
    """The return link for GetPayIn's answer to a completed challenge.

    Only two answers say how it went: `success: true` with the invoice's paid status, and
    a 422 with `success: false`, which is a decline. The link carries GetPayIn's own paid
    status, so the package can refuse an invoice that is not paid in full. Anything else --
    a server error, an answer that names no invoice -- can follow the charge, so it gets a
    link that says nothing about the outcome.

    `state` is the `return_state` the app was given with the challenge URL and passes as
    `expectedReturnState`: a link that does not carry it is not this challenge's answer. It
    is a value of its own, not the challenge's reference, which also sits in the challenge
    URL and in what GetPayIn was sent. It goes on every link built here, whatever the outcome.
    `invoice_id` is left off when no invoice is known: a decline can come back with none.
    """
    body = answer if isinstance(answer, dict) else {}
    data = body.get("data") if isinstance(body.get("data"), dict) else {}

    named = data.get("invoice_id") or invoice_id

    if status < 300 and body.get("success") is True and data.get("paid_status") and named:
        fields = {
            "success": "1",
            "invoice_id": named,
            "invoice_status": str(data["paid_status"]),
            "message": "Charged the saved card.",
        }
    elif status == 422 and body.get("success") is False:
        fields = {
            "success": "0",
            "invoice_id": invoice_id,
            "invoice_status": "UNPAID",
            "message": str(body.get("message") or "The bank did not approve it."),
        }
    else:
        return unconfirmed_link(
            f"GetPayIn answered {status}: the card may have been charged",
            invoice_id,
            return_url,
            state,
        )

    if fields["invoice_id"] is None:
        del fields["invoice_id"]

    if state is not None:
        fields["state"] = state

    return return_url + "?" + urllib.parse.urlencode(fields)


def unconfirmed_link(
    reason: str,
    invoice_id: object = None,
    return_url: str = DEFAULT_RETURN_URL,
    state: str | None = None,
) -> str:
    """A return link that says nothing about how the charge ended.

    There is no link for "nobody knows". The package reads one without `success` as
    unreadable and closes the sheet, where `success=0` would offer the payer another try on
    a card that may have been charged. It names the invoice when there is one: a browser
    sheet bound to that invoice passes over a link that names none. It carries the
    challenge's `state` when there is one, so a sheet bound to it reads this link too.
    """
    fields = {"message": reason}

    if invoice_id is not None:
        fields["invoice_id"] = str(invoice_id)

    if state is not None:
        fields["state"] = state

    return return_url + "?" + urllib.parse.urlencode(fields)


def refused_code(detail: str) -> str | None:
    """The `code` a refusal carries, when it is one hosted fields can be refused with."""
    try:
        code = json.loads(detail).get("code")
    except json.JSONDecodeError:
        return None

    return code if code in FALLS_BACK_TO_CHECKOUT else None


class Handler(BaseHTTPRequestHandler):
    """Answers the one question the app asks: make me a payment."""

    config: dict[str, str] = {}

    # The key every call from the app carries. The routes a browser or GetPayIn reaches -- the
    # fields page, the bank's challenge and the webhook -- cannot carry it and do not ask.
    key: str = ""

    def _from_the_app(self) -> bool:
        """True when the request carries this server's key; answers 401 when it does not."""
        given = self.headers.get("X-Dev-Server-Key", "")

        if self.key and hmac.compare_digest(given.encode(), self.key.encode()):
            return True

        self._send(401, {"error": "Missing or wrong X-Dev-Server-Key."})

        return False

    def _send(self, status: int, body: dict) -> None:
        encoded = json.dumps(body).encode()

        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(encoded)))
        self.end_headers()
        self.wfile.write(encoded)

    def _send_html(self, html: str, status: int = 200) -> None:
        encoded = html.encode()

        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(encoded)))
        self.end_headers()
        self.wfile.write(encoded)

    def _send_to_app(self, link: str) -> None:
        """Sends the payer's browser back to the app on a return link."""
        self.send_response(303)
        self.send_header("Location", link)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self) -> None:  # noqa: N802 - the name the server calls
        if self.path.startswith("/3ds/"):
            self._three_d_secure()

            return

        if self.path.startswith("/paylink-fields.html"):
            self._send_page()

            return

        if self.path.startswith("/.well-known/"):
            self._well_known()

            return

        if not self._from_the_app():
            return

        if self.path.startswith("/cards"):
            self._send(200, {"cards": cards_for_app()})

            return

        self._send(200, {"ok": True, "base_url": self.config["GETPAYIN_BASE_URL"]})

    def _payers_device(self, asked: dict) -> dict[str, str]:
        """What this server can honestly say about the machine the payer is on.

        The address is read from the forwarding header first: a charge that reaches this
        server through a tunnel arrives from the tunnel, and the tunnel's own address says
        nothing about the payer. Only what is known is sent -- an invented device is worse
        than none, because it is believed.
        """
        forwarded = self.headers.get("X-Forwarded-For", "").split(",")[0].strip()
        agent = str(asked.get("ua", [""])[0]).strip()

        return {
            "customer_ip": forwarded or self.client_address[0],
            "user_agent": agent[:255],
        }

    def _three_d_secure(self) -> None:
        """The three stops a saved card's charge makes in the payer's browser.

        The device is profiled, then the charge goes out with the reference that profile
        was filed under, then the issuer's page raises the passcode and hands the payer
        back. All three arrive on the payer's browser rather than from the app, which is
        why they are GET routes on whatever host the charge was started on.
        """
        parts = self.path.split("?")[0].strip("/").split("/")
        reference = parts[1] if len(parts) > 1 else ""

        if parts[-1] == "return":
            self._send_to_app(finish_authentication(reference))

            return

        if parts[-1] == "charge":
            asked = urllib.parse.parse_qs(self.path.partition("?")[2])
            went, answer = run_pending_charge(reference, self._payers_device(asked))

            if went == "challenge":
                self._send_html(answer)
            else:
                self._send_to_app(answer)

            return

        pending = PENDING.get(reference)

        if pending is None:
            self._send_html("<p>That charge is no longer waiting.</p>", 404)

            return

        self._send_html(
            device_check_page(pending, reference)
            if "device_data_collection_url" in pending
            else step_up_page(pending)
        )

    def _send_page(self) -> None:
        """Serves the card fields page, pointed at whichever GetPayIn host this server uses.

        Served from here so one tunnel covers the page, the webhook and the charge: the
        origin registered on the integration has to serve the page, and the webhook has to
        arrive at the same host. A second server for the page is a second thing to get
        wrong.
        """
        page = (Path(__file__).resolve().parents[2] / "doc" / "paylink-fields.html")
        html = page.read_text().replace(
            "<YOUR-GETPAYIN-HOST>", self.config["GETPAYIN_BASE_URL"].rstrip("/")
        )
        encoded = html.encode()

        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(encoded)))
        self.end_headers()
        self.wfile.write(encoded)

    def _well_known(self) -> None:
        """Serves the file a wallet's own servers come for, without asking for the key.

        Apple Pay does not run on a domain until Apple has fetched
        `/.well-known/apple-developer-merchantid-domain-association` from it. That fetch
        comes from Apple rather than from the app, so it carries no `X-Dev-Server-Key` and
        is answered before the key is asked for -- the same reason the fields page and the
        bank's challenge are answered before it.

        The file is issued per domain by your Apple Developer account, so it is not in this
        repository. Put it next to `dev.env` and it is served from there; until then this
        answers 404, which is the honest answer and the one Apple reports usefully.

        Only that one name is served. Everything else in the config directory is a
        credential, so the name is compared rather than taken from the path: no request
        can choose which file is opened. The file itself is read as it is found, symlink
        and all, so that it can live wherever you keep it -- the name is the only check,
        which is worth knowing if you carry this routing into a backend of your own.

        A file that is there but unreadable -- the wrong owner is the usual reason -- is
        answered with a 500. Without that the handler raises, the connection drops with no
        status at all, and Apple Pay goes missing with nothing to say why, which is the whole
        thing this route exists to stop. The reason goes to the log because it carries the
        path, and this route answers before the key is asked for.
        """
        wanted = Path(self.path.split("?", 1)[0]).name

        if wanted != APPLE_PAY_ASSOCIATION:
            self._send(404, {"error": "Nothing served here."})

            return

        association = CONFIG.parent / APPLE_PAY_ASSOCIATION

        if not association.is_file():
            self._send(
                404,
                {
                    "error": f"No {APPLE_PAY_ASSOCIATION} here.",
                    "put_it_in": "~/.config/getpayin",
                },
            )

            return

        try:
            encoded = association.read_bytes()
        except OSError as failure:
            self.log_error("Could not read %s: %s", APPLE_PAY_ASSOCIATION, failure)
            self._send(500, {"error": f"{APPLE_PAY_ASSOCIATION} could not be read."})

            return

        self.send_response(200)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(encoded)))
        self.end_headers()
        self.wfile.write(encoded)

    def _webhook(self, asked: dict) -> None:
        """Keeps the card a `card_token.created` webhook delivers.

        A card is kept only from a webhook whose `signature_v2` verifies under the `webhook`
        context and whose event is `card_token.created`. Anything else is answered and
        dropped.

        The token itself only ever arrives here. It never reaches the app and never should:
        a vaulted card is charged with the hash token, which is what makes this a server.
        """
        if not webhook_is_card_saved(asked, self.config["GETPAYIN_HASH_TOKEN"]):
            self._send(200, {"ok": True})

            return

        data = asked

        if data.get("card_token"):
            remember_card(
                {
                    "card_token": data.get("card_token"),
                    "brand": data.get("card_brand"),
                    "last4": data.get("card_last4"),
                    "expiry_month": data.get("card_exp_month"),
                    "expiry_year": data.get("card_exp_year"),
                    "invoice_id": data.get("invoice_id"),
                }
            )
            print(f"Kept card ending {data.get('card_last4')} from invoice {data.get('invoice_id')}")

        self._send(200, {"ok": True})

    def _charge(self, asked: dict) -> None:
        """Charges a card this harness was told about, the way a real backend would.

        A challenge is an answer, not a failure: the app reads `challenge_url` and sends the
        payer to their bank. Everything else carries GetPayIn's own verdict, because a refusal
        flattened to 200 is what makes a declined charge look like a payment.
        """
        try:
            status, answer = charge_card(asked, self.config)
        except Exception as failure:  # noqa: BLE001 - the app is told whatever went wrong
            self._send(502, {"error": str(failure)})

            return

        answer = without_card_token(answer)

        self._send(200 if answer.get("challenge_url") or answer.get("success") else 422, answer)

    def _revoke(self, asked: dict) -> None:
        """Revokes a vaulted card, which is a call only something holding the token can make."""
        try:
            answer = revoke_card(asked, self.config)
        except Exception as failure:  # noqa: BLE001 - the app is told whatever went wrong
            self._send(502, {"error": str(failure)})

            return

        self._send(200, answer)

    def do_POST(self) -> None:  # noqa: N802 - the name the server calls
        """Routes a POST: the app's `/charge` and `/revoke`, the issuer's return, or the webhook.

        The issuer posts its answer rather than following a link, so the `/3ds/` return URL
        has to take a POST as readily as a GET. Anything that is not `/init` or `/charge` is
        treated as the webhook, because the URL on the integration is whatever the dashboard
        was set to and this server would rather receive the card than be right about the path.
        """
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length)

        try:
            asked = json.loads(raw or b"{}")
        except json.JSONDecodeError:
            asked = {}

        if self.path.startswith("/charge"):
            if self._from_the_app():
                self._charge(asked)

            return

        if self.path.startswith("/revoke"):
            if self._from_the_app():
                self._revoke(asked)

            return

        if self.path.startswith("/3ds/"):
            self._send_to_app(
                finish_authentication(self.path.split("?")[0].strip("/").split("/")[1])
            )

            return

        if not self.path.startswith("/init") and self.path != "/":
            self._webhook(asked)

            return

        if not self._from_the_app():
            return

        try:
            payment = create_payment(
                amount=str(asked.get("amount", "")).strip(),
                currency=str(asked.get("currency", "")).strip().upper(),
                title=str(asked.get("title") or "Example order"),
                config=self.config,
                hosted_fields=bool(asked.get("hosted_fields")),
                tokenize=bool(asked.get("tokenize")),
                first_name=str(asked.get("first_name") or "Test"),
                last_name=str(asked.get("last_name") or "Payer"),
                email=str(asked.get("email") or "test.payer@example.com"),
                consent_text=str(asked.get("tokenization_consent_text") or ""),
            )
        except Exception as failure:  # noqa: BLE001 - the app is told whatever went wrong
            self._send(502, {"error": str(failure)})

            return

        self._send(201, payment)

    def log_message(self, format: str, *args) -> None:  # noqa: A002 - the name the server calls
        sys.stderr.write(f"{self.address_string()} {format % args}\n")


def lan_address() -> str:
    """This machine's address on the network the phone is also on."""
    probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)

    try:
        probe.connect(("192.168.1.1", 1))

        return probe.getsockname()[0]
    except OSError:
        return "127.0.0.1"
    finally:
        probe.close()


def main() -> None:
    """Serves until it is stopped.

    On this computer only unless `HOST` says otherwise: a tunnel on the same machine reaches
    it there, and a phone on the network needs `HOST=0.0.0.0`.
    """
    Handler.config = configuration()
    Handler.key = Handler.config.get("GETPAYIN_DEV_SERVER_KEY") or secrets.token_urlsafe(18)
    host = os.environ.get("HOST", "127.0.0.1")
    port = int(os.environ.get("PORT", "8788"))
    server = HTTPServer((host, port), Handler)
    address = lan_address() if host == "0.0.0.0" else host

    print(f"Point the example app at http://{address}:{port}")
    print(f"Server key for the app: {Handler.key}")
    print(f"Creating payments on {Handler.config['GETPAYIN_BASE_URL']}")
    server.serve_forever()


if __name__ == "__main__":
    main()
