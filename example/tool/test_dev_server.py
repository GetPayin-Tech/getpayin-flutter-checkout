"""Tests for the example server's card ids and webhook handling.

Run with `python3 -m unittest discover -s example/tool`.
"""

import base64
import hashlib
import hmac
import json
import tempfile
import threading
import unittest
from contextlib import redirect_stdout
from io import StringIO
from unittest import mock
import urllib.error
import urllib.request
from http.server import HTTPServer
from pathlib import Path

import dev_server

HASH_TOKEN = "hash-token-for-tests"
KEY = "key-for-tests"
CARD_TOKEN = "tok_abcdef123456"


def signed_webhook(**changes) -> dict:
    """A `card_token.created` webhook carrying a `signature_v2` built the documented way."""
    payload = {
        "event": "card_token.created",
        "event_triggered_at": "2026-01-01T00:00:00+00:00",
        "timezone": "UTC",
        "success": 1,
        "invoice_id": 4512,
        "invoice_status": "PAID",
        "message": "",
        "card_token": CARD_TOKEN,
        "card_brand": "visa",
        "card_last4": "4242",
        "card_exp_month": "12",
        "card_exp_year": "2030",
    }
    payload.update(changes)
    text = "\n".join(
        [
            "webhook",
            "card_brand=visa",
            f"card_exp_month={payload['card_exp_month']}",
            f"card_exp_year={payload['card_exp_year']}",
            f"card_last4={payload['card_last4']}",
            f"card_token={payload['card_token']}",
            f"event={payload['event']}",
            f"invoice_id={payload['invoice_id']}",
            "invoice_status=PAID",
            "message=",
            "success=1",
        ]
    )
    digest = hmac.new(HASH_TOKEN.encode(), text.encode(), hashlib.sha256).digest()
    payload["signature_v2"] = base64.b64encode(digest).decode()

    return payload


class ServerTest(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        dev_server.CARDS = Path(folder.name) / "dev-cards.json"
        dev_server.Handler.config = {
            "GETPAYIN_BASE_URL": "http://127.0.0.1:9",
            "GETPAYIN_PUBLIC_TOKEN": "public",
            "GETPAYIN_HASH_TOKEN": HASH_TOKEN,
        }
        dev_server.Handler.key = KEY
        self.server = HTTPServer(("127.0.0.1", 0), dev_server.Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def call(self, path: str, body: dict | None = None) -> tuple[int, dict]:
        request = urllib.request.Request(
            f"http://127.0.0.1:{self.server.server_address[1]}{path}",
            data=None if body is None else json.dumps(body).encode(),
            headers={"X-Dev-Server-Key": KEY, "Content-Type": "application/json"},
        )

        try:
            with urllib.request.urlopen(request) as answer:
                return answer.status, json.loads(answer.read())
        except urllib.error.HTTPError as failure:
            return failure.code, json.loads(failure.read())


class WebhookTest(ServerTest):
    def test_keeps_a_card_from_a_verified_card_token_created_webhook(self) -> None:
        self.call("/hook", signed_webhook())

        self.assertEqual(len(dev_server.read_cards()), 1)

    def test_keeps_the_card_expiry_from_card_exp_month_and_card_exp_year(self) -> None:
        self.call("/hook", signed_webhook())

        card = dev_server.read_cards()[0]

        self.assertEqual(card["expiry_month"], "12")
        self.assertEqual(card["expiry_year"], "2030")

    def test_refuses_a_webhook_whose_signature_does_not_verify(self) -> None:
        payload = signed_webhook()
        payload["signature_v2"] = "AAAA"

        self.call("/hook", payload)

        self.assertEqual(dev_server.read_cards(), [])

    def test_refuses_a_webhook_with_no_signature_v2(self) -> None:
        payload = signed_webhook()
        del payload["signature_v2"]

        self.call("/hook", payload)

        self.assertEqual(dev_server.read_cards(), [])

    def test_refuses_a_webhook_changed_after_it_was_signed(self) -> None:
        payload = signed_webhook()
        payload["card_last4"] = "1111"

        self.call("/hook", payload)

        self.assertEqual(dev_server.read_cards(), [])

    def test_refuses_another_event_even_when_it_verifies(self) -> None:
        self.call("/hook", signed_webhook(event="invoice.paid"))

        self.assertEqual(dev_server.read_cards(), [])


class CardIdTest(ServerTest):
    def keep(self) -> str:
        self.call("/hook", signed_webhook())
        _, answer = self.call("/cards")

        return answer["cards"][0]["id"]

    def test_lists_a_card_by_an_id_and_never_its_token(self) -> None:
        _, answer = self.call("/cards")
        self.assertEqual(answer, {"cards": []})

        card_id = self.keep()
        _, answer = self.call("/cards")

        self.assertNotIn(CARD_TOKEN, json.dumps(answer))
        self.assertNotIn("card_token", answer["cards"][0])
        self.assertEqual(answer["cards"][0]["last4"], "4242")
        self.assertNotIn(CARD_TOKEN, card_id)

    def test_keeps_the_same_id_when_the_card_is_kept_again(self) -> None:
        first = self.keep()

        self.assertEqual(self.keep(), first)

    def test_looks_up_the_token_from_the_id_on_the_server(self) -> None:
        card_id = self.keep()

        self.assertEqual(dev_server.token_for_card(card_id), CARD_TOKEN)
        self.assertIsNone(dev_server.token_for_card(CARD_TOKEN))
        self.assertIsNone(dev_server.token_for_card(""))

    def test_a_charge_with_a_token_instead_of_an_id_is_refused(self) -> None:
        self.keep()

        status, answer = self.call("/charge", {"card_id": CARD_TOKEN, "amount": "1"})

        self.assertEqual(status, 422)
        self.assertFalse(answer["success"])

    def test_the_charge_answer_carries_no_card_token(self) -> None:
        card_id = self.keep()
        answer_from_getpayin = {
            "success": True,
            "card_token": CARD_TOKEN,
            "data": {"invoice_id": 4512, "card_token": CARD_TOKEN, "status": "PAID"},
        }

        with mock.patch.object(dev_server, "call_tokens", return_value=(200, answer_from_getpayin)):
            status, answer = self.call("/charge", {"card_id": card_id, "amount": "1"})

        self.assertEqual(status, 200)
        self.assertNotIn(CARD_TOKEN, json.dumps(answer))
        self.assertEqual(answer["data"]["invoice_id"], 4512)

    def test_a_revoke_with_a_token_instead_of_an_id_changes_nothing(self) -> None:
        self.keep()

        _, answer = self.call("/revoke", {"card_id": CARD_TOKEN})

        self.assertFalse(answer["success"])
        self.assertEqual(len(dev_server.read_cards()), 1)

    def test_a_revoke_by_id_prints_only_the_last_four_characters_of_the_token(self) -> None:
        card_id = self.keep()
        printed = StringIO()

        with mock.patch.object(dev_server, "call_tokens", return_value=(200, {"success": True})):
            with redirect_stdout(printed):
                dev_server.revoke_card({"card_id": card_id}, dev_server.Handler.config)

        self.assertIn("3456", printed.getvalue())
        self.assertNotIn(CARD_TOKEN, printed.getvalue())
        self.assertEqual(dev_server.read_cards(), [])


if __name__ == "__main__":
    unittest.main()
