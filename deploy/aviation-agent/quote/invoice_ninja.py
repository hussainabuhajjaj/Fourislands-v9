import base64
import re
from dataclasses import dataclass
from decimal import Decimal
from email.message import EmailMessage
from urllib.parse import urlsplit

import httpx


API_ID = re.compile(r"[A-Za-z0-9_-]{1,128}")
EMAIL = re.compile(r"[^\s<>@,;:\"]+@[^\s<>@,;:\"]+\.[A-Za-z]{2,}")
MAX_PDF_BYTES = 10 * 1024 * 1024


@dataclass(frozen=True)
class InvoiceNinjaDraft:
    id: str
    invitation_key: str


class InvoiceNinja:
    def __init__(self, base_url: str, token: str, client: httpx.Client):
        parsed = urlsplit(base_url)
        if (
            parsed.scheme != "https" or not parsed.hostname or parsed.username is not None
            or parsed.path not in ("", "/") or parsed.query or parsed.fragment or not token.strip()
        ):
            raise ValueError("An HTTPS Invoice Ninja origin and API token are required")
        self.base_url = base_url.rstrip("/")
        self.token = token
        self.client = client

    def create_quote(
        self, *, client_id: str, quote_number: str, part_number: str, quantity: int, total: Decimal
    ) -> InvoiceNinjaDraft:
        if not API_ID.fullmatch(client_id) or not API_ID.fullmatch(quote_number):
            raise ValueError("Invalid client ID or quote number")
        if not part_number.strip() or quantity < 1 or not total.is_finite() or total < 0:
            raise ValueError("Invalid quote item")
        response = self.client.post(
            self.base_url + "/api/v1/quotes",
            headers={"X-API-TOKEN": self.token, "Accept": "application/json"},
            json={
                "client_id": client_id,
                "number": quote_number,
                "line_items": [{
                    "product_key": part_number,
                    "notes": f"Supply {quantity} unit(s) of {part_number}.",
                    "quantity": 1,
                    "cost": format(total, "f"),
                }],
            },
            follow_redirects=False,
            timeout=20,
        )
        response.raise_for_status()
        quote = response.json(parse_float=Decimal)["data"]
        if (
            str(quote.get("status_id")) != "1" or quote.get("number") != quote_number
            or quote.get("client_id") != client_id
            or Decimal(str(quote["amount"])) != total
        ):
            raise ValueError("Invoice Ninja did not return the expected draft and amount")
        invitations = quote.get("invitations") or []
        invitation = invitations[0].get("key") if len(invitations) == 1 else None
        quote_id = quote.get("id")
        if not isinstance(quote_id, str) or not API_ID.fullmatch(quote_id):
            raise ValueError("Invoice Ninja returned an invalid quote ID")
        if not isinstance(invitation, str) or not API_ID.fullmatch(invitation):
            raise ValueError("Invoice Ninja must return one valid quote invitation")
        return InvoiceNinjaDraft(quote_id, invitation)

    def download_pdf(self, draft: InvoiceNinjaDraft) -> bytes:
        if not API_ID.fullmatch(draft.invitation_key):
            raise ValueError("Invalid quote invitation")
        with self.client.stream(
            "GET", self.base_url + f"/api/v1/quote/{draft.invitation_key}/download",
            headers={"X-API-TOKEN": self.token, "Accept": "application/pdf"},
            follow_redirects=False, timeout=30,
        ) as response:
            response.raise_for_status()
            pdf = bytearray()
            for chunk in response.iter_bytes():
                if len(pdf) + len(chunk) > MAX_PDF_BYTES:
                    raise ValueError("Quote PDF exceeds the attachment size limit")
                pdf.extend(chunk)
        if not pdf.startswith(b"%PDF-"):
            raise ValueError("Invoice Ninja did not return a PDF")
        return bytes(pdf)


def gmail_quote_draft(recipient: str, quote_number: str, pdf: bytes) -> dict:
    if not EMAIL.fullmatch(recipient) or not API_ID.fullmatch(quote_number):
        raise ValueError("Invalid quote recipient or number")
    if not pdf.startswith(b"%PDF-") or len(pdf) > MAX_PDF_BYTES:
        raise ValueError("Invalid quote PDF attachment")
    message = EmailMessage()
    message["To"] = recipient
    message["Subject"] = f"Quote {quote_number}"
    message.set_content("Thank you for your inquiry. Please find our quotation attached.")
    message.add_attachment(pdf, maintype="application", subtype="pdf", filename=f"{quote_number}.pdf")
    return {"message": {"raw": base64.urlsafe_b64encode(message.as_bytes()).decode("ascii")}}
