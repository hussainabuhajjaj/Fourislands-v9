import base64
import json
import unittest
from decimal import Decimal
from email import policy
from email.parser import BytesParser

import httpx

from invoice_ninja import InvoiceNinja, gmail_quote_draft


class InvoiceNinjaTests(unittest.TestCase):
    def setUp(self):
        self.pdf = b"%PDF-1.7\ninternal fixture\n"
        self.calls = []
        self.quote = {
            "id": "fixtureQuote",
            "client_id": "fixtureClient",
            "number": "FI-8-V2",
            "amount": 327.82,
            "status_id": "1",
            "invitations": [{"key": "fixtureInvitation"}],
        }
        self.origin = "https://invoice.example.test"
        self.client = httpx.Client(transport=httpx.MockTransport(self.respond), follow_redirects=True)
        self.addCleanup(self.client.close)
        self.ninja = InvoiceNinja(self.origin, "fixture-token", self.client)

    def respond(self, request):
        self.calls.append((request.method, request.url.path))
        self.assertEqual(request.headers["X-API-TOKEN"], "fixture-token")
        if request.method == "POST":
            self.assertEqual(request.url.path, "/api/v1/quotes")
            self.assertFalse(request.url.query)
            payload = json.loads(request.content)
            self.assertEqual(payload["number"], "FI-8-V2")
            self.assertEqual(payload["line_items"][0]["cost"], "327.82")
            self.assertEqual(payload["line_items"][0]["quantity"], 1)
            self.assertIn("Supply 2 unit(s)", payload["line_items"][0]["notes"])
            return httpx.Response(200, json={"data": self.quote})
        self.assertEqual(request.url.path, "/api/v1/quote/fixtureInvitation/download")
        return httpx.Response(200, content=self.pdf)

    def create(self):
        return self.ninja.create_quote(
            client_id="fixtureClient", quote_number="FI-8-V2", part_number="TEST-123",
            quantity=2, total=Decimal("327.82"),
        )

    def test_creates_only_draft_and_attaches_exact_pdf(self):
        draft = self.create()
        self.assertEqual(draft.id, "fixtureQuote")
        pdf = self.ninja.download_pdf(draft)
        payload = gmail_quote_draft("buyer@example.test", "FI-8-V2", pdf)
        message = BytesParser(policy=policy.default).parsebytes(
            base64.urlsafe_b64decode(payload["message"]["raw"])
        )
        self.assertEqual(message["To"], "buyer@example.test")
        attachment, = message.iter_attachments()
        self.assertEqual(attachment.get_filename(), "FI-8-V2.pdf")
        self.assertEqual(attachment.get_payload(decode=True), self.pdf)
        self.assertEqual(self.calls, [
            ("POST", "/api/v1/quotes"), ("GET", "/api/v1/quote/fixtureInvitation/download"),
        ])

    def test_rejects_total_mismatch_and_non_draft(self):
        self.quote["amount"] = 330
        with self.assertRaisesRegex(ValueError, "expected draft and amount"):
            self.create()
        self.quote.update(amount=327.82, status_id="2")
        with self.assertRaisesRegex(ValueError, "expected draft and amount"):
            self.create()

    def test_rejects_non_pdf_and_unsafe_recipient(self):
        for recipient, pdf in [
            ("buyer@example.test", b"<html>Login</html>"),
            ("buyer@example.test\r\nBcc: other@example.test", self.pdf),
        ]:
            with self.assertRaises(ValueError):
                gmail_quote_draft(recipient, "FI-8-V2", pdf)

    def test_does_not_follow_redirect(self):
        def redirect(request):
            self.assertEqual(str(request.url), self.origin + "/api/v1/quotes")
            return httpx.Response(307, headers={"location": "https://elsewhere.example.test/"})

        with httpx.Client(transport=httpx.MockTransport(redirect), follow_redirects=True) as client:
            self.ninja = InvoiceNinja(self.origin, "fixture-token", client)
            with self.assertRaises(httpx.HTTPStatusError):
                self.create()
