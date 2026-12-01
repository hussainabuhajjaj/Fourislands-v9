#!/usr/bin/env python3
"""Create a draft RFQ from an existing Invoice Ninja quote, without any prices.

Uses only the Invoice Ninja HTTP API (no database access):
  GET  /api/v1/quotes?number=<n>   read the quote
  GET  /api/v1/vendors             optional vendor picker
  POST /api/v1/rfqs                create the RFQ as a draft (status_id 1)

Nothing is emailed or sent. Only product_key, notes and quantity are copied
from each line; every price field is forced to 0 and checked before sending.

Examples:
  python3 quote_to_rfq.py --dry-run
  python3 quote_to_rfq.py --dry-run --quote-file quote-0005.json   # offline
  python3 quote_to_rfq.py                                          # create it
  python3 quote_to_rfq.py --quote-number 0005 --quote-number qt-00006-kff \
      --expect-lines 19 --vendor-email anmol.b@awiair.com           # combine + vendor
"""

from __future__ import annotations

import argparse
import datetime as dt
import getpass
import json
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

DEFAULT_BASE_URL = "https://new.fourislands.net"
RFQ_STATUS_DRAFT = 1
# Line types worth requesting from vendors: 1 = product, 2 = service.
# 3/4 are gateway fees, 5 late fee, 6 expense: never copied.
COPY_LINE_TYPES = {"1", "2"}
PRICE_FIELDS = (
    "cost", "product_cost", "net_cost", "line_total", "gross_line_total",
    "tax_amount", "discount",
)

# Supplier-facing text used instead of the quote's customer-facing notes,
# terms and footer (which name the end customer and talk about "this quotation").
# Edit these to suit; pass --copy-quote-text to copy the quote's text instead.
RFQ_PUBLIC_NOTES = (
    "Request for quotation for the items and quantities listed below.\n\n"
    "Partial quotations are welcome. Please mark any item you cannot supply, "
    "and give full specifications for any alternative or equivalent you offer."
)
RFQ_TERMS = (
    "Please quote for each line item:\n"
    "- Unit price and currency\n"
    "- Lead time (excluding international shipping)\n"
    "- Incoterms: Ex Works (EXW) preferred; state the shipping point\n"
    "- Country of origin\n"
    "- Applicable standards / certification (e.g. EN, ETSO) and a certificate of conformity where available\n"
    "- Technical datasheet\n\n"
    "Freight and insurance may be quoted separately.\n\n"
    "Please state the validity period of your quotation."
)
RFQ_FOOTER = ""
LEAD_TIME_RE = re.compile(r"^(\s*)lead\s*time\s*:", re.IGNORECASE | re.MULTILINE)


class ApiError(RuntimeError):
    pass


class Api:
    def __init__(self, base_url: str, token: str):
        self.base_url = base_url.rstrip("/")
        self._token = token  # kept in memory only; never printed

    def _request(self, method: str, path: str, params: dict | None = None, body: dict | None = None) -> dict:
        url = f"{self.base_url}/api/v1/{path.lstrip('/')}"
        if params:
            url += "?" + urllib.parse.urlencode(params)
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(url, data=data, method=method, headers={
            "X-API-TOKEN": self._token,
            "X-Requested-With": "XMLHttpRequest",
            "Content-Type": "application/json",
            "Accept": "application/json",
        })
        try:
            with urllib.request.urlopen(req, timeout=60) as resp:
                return json.loads(resp.read().decode() or "{}")
        except urllib.error.HTTPError as e:
            detail = e.read().decode(errors="replace")[:2000]
            raise ApiError(f"{method} /api/v1/{path} failed: HTTP {e.code}\n{detail}") from None
        except urllib.error.URLError as e:
            raise ApiError(f"{method} /api/v1/{path} failed: {e.reason}") from None

    def get(self, path: str, params: dict | None = None) -> dict:
        return self._request("GET", path, params=params)

    def post(self, path: str, body: dict) -> dict:
        return self._request("POST", path, body=body)


# ---------------------------------------------------------------- quote input

def quote_from_api(api: Api, number: str) -> dict:
    res = api.get("quotes", {"number": number, "per_page": 5})
    quotes = [q for q in res.get("data", []) if str(q.get("number")) == number and not q.get("is_deleted")]
    if len(quotes) != 1:
        raise SystemExit(f"Expected exactly one quote numbered {number!r}, found {len(quotes)}.")
    return quotes[0]


def quote_from_file(path: str, number: str) -> dict:
    with open(path, encoding="utf-8") as fh:
        raw = json.load(fh)
    # Accept a raw GET /quotes response, a GET /quotes/{id} response, or a bare quote.
    data = raw.get("data", raw) if isinstance(raw, dict) else raw
    quotes = data if isinstance(data, list) else [data]
    quotes = [q for q in quotes if str(q.get("number")) == number]
    if len(quotes) != 1:
        raise SystemExit(f"{path}: expected exactly one quote numbered {number!r}, found {len(quotes)}.")
    return quotes[0]


# ------------------------------------------------------------------- vendors

def list_vendors(api: Api) -> list[dict]:
    vendors, page = [], 1
    while True:
        res = api.get("vendors", {"per_page": 200, "page": page, "status": "active", "sort": "name|asc"})
        vendors += res.get("data", [])
        pages = res.get("meta", {}).get("pagination", {}).get("total_pages", 1)
        if page >= pages:
            return vendors
        page += 1


def pick_vendors(vendors: list[dict]) -> list[str]:
    if not vendors:
        print("No active vendors found; the RFQ will be created without a vendor.")
        return []
    print("\nVendors (optional; you can add or change them later in the RFQ):")
    for i, v in enumerate(vendors, 1):
        print(f"  {i:3d}. {v.get('name') or '(no name)'}  [{v.get('number', '')}]")
    while True:
        ans = input("Pick vendor numbers separated by commas, or press Enter to skip: ").strip()
        if not ans:
            return []
        try:
            idx = sorted({int(x) for x in ans.replace(" ", "").split(",") if x})
            if all(1 <= i <= len(vendors) for i in idx):
                return [vendors[i - 1]["id"] for i in idx]
        except ValueError:
            pass
        print("  Not a valid choice, try again.")




def find_vendor_by_email(vendors: list[dict], email: str) -> dict | None:
    email = email.strip().lower()
    for v in vendors:
        for c in v.get("contacts") or []:
            if (c.get("email") or "").strip().lower() == email:
                return v
    return None


def new_vendor_payload(name: str, email: str) -> dict:
    return {"name": name, "contacts": [{"email": email, "send_email": True, "is_primary": True}]}


# ------------------------------------------------------------ build payload

def build_lines(quote: dict, lead_times: str = "required") -> tuple[list[dict], list[dict]]:
    lines, skipped = [], []
    for item in quote.get("line_items") or []:
        if str(item.get("type_id", "1")) not in COPY_LINE_TYPES:
            skipped.append(item)
            continue
        notes = item.get("notes", "") or ""
        if lead_times == "required":
            notes = LEAD_TIME_RE.sub(r"\1Required lead time:", notes)
        elif lead_times == "remove":
            notes = "\n".join(l for l in notes.splitlines() if not LEAD_TIME_RE.match(l)).rstrip()
        lines.append({
            "type_id": str(item.get("type_id", "1")),
            "product_key": item.get("product_key", "") or "",
            "notes": notes,
            "quantity": item.get("quantity", 1) or 0,
            "cost": 0,
            "product_cost": 0,
        })
    return lines, skipped


def build_payload(quotes: list[dict], vendor_ids: list[str], due_date: str | None, title: str,
                  copy_quote_text: bool = False, lead_times: str = "required") -> dict:
    numbers = ", ".join(str(q.get("number")) for q in quotes)
    lines: list[dict] = []
    for q in quotes:
        lines += build_lines(q, lead_times)[0]
    if copy_quote_text:
        def join(field: str) -> str:
            return "\n\n".join(q.get(field) for q in quotes if q.get(field))
        notes, terms, footer = join("public_notes"), join("terms"), quotes[0].get("footer") or ""
    else:
        notes, terms, footer = RFQ_PUBLIC_NOTES, RFQ_TERMS, RFQ_FOOTER
    payload = {
        "status_id": RFQ_STATUS_DRAFT,
        # Supplier-visible: deliberately neutral, no quote numbers (they can carry customer codes).
        "title": title,
        "date": dt.date.today().isoformat(),
        "public_notes": notes,
        "terms": terms,
        "footer": footer,
        # Internal reference only; the quotes' own private notes are NOT copied.
        "private_notes": f"Created from Quote(s) {numbers}",
        "line_items": lines,
    }
    if due_date:
        payload["due_date"] = due_date
    if vendor_ids:
        set_vendors(payload, vendor_ids)
    return payload


def set_vendors(payload: dict, vendor_ids: list[str]) -> None:
    # The RFQ has a main vendor (vendor_id: used for the PDF, invitations and email)
    # plus "additional vendors" (vendor_ids pivot). The first vendor becomes the main one.
    payload["vendor_id"] = vendor_ids[0]
    payload["vendor_ids"] = list(vendor_ids)


def check_payload(payload: dict, expect_lines: int | None, hidden: list[str] = ()) -> None:
    problems = []
    # Never show the end customer (or quote numbers that may encode it) to a supplier.
    # private_notes is internal and excluded from this check.
    visible = json.dumps({k: v for k, v in payload.items() if k != "private_notes"}, ensure_ascii=False).lower()
    for name in hidden:
        if name and len(name.strip()) >= 3 and name.strip().lower() in visible:
            problems.append(f"{name.strip()!r} appears in supplier-visible text")
    lines = payload["line_items"]
    if expect_lines is not None and len(lines) != expect_lines:
        problems.append(f"expected {expect_lines} lines, got {len(lines)}")
    for n, line in enumerate(lines, 1):
        for f in PRICE_FIELDS:
            if float(line.get(f, 0) or 0) != 0:
                problems.append(f"line {n}: {f} is not 0")
        if not str(line.get("product_key", "")).strip() and not str(line.get("notes", "")).strip():
            problems.append(f"line {n}: no product key or description")
    if payload.get("status_id") != RFQ_STATUS_DRAFT:
        problems.append("status is not draft")
    if problems:
        raise SystemExit("Refusing to continue:\n  - " + "\n  - ".join(problems))


# ---------------------------------------------------------------------- main

def main() -> int:
    ap = argparse.ArgumentParser(description="Create a draft, price-free RFQ from one or more Invoice Ninja quotes.")
    ap.add_argument("--quote-number", action="append", dest="quote_numbers", metavar="NUMBER",
                    help="quote number to include; repeat to combine quotes into one RFQ (default 0005)")
    ap.add_argument("--base-url", help=f"Invoice Ninja URL (asked at runtime, default {DEFAULT_BASE_URL})")
    ap.add_argument("--dry-run", action="store_true", help="print the JSON that would be sent; create nothing")
    ap.add_argument("--quote-file", help="read the quote(s) from a saved JSON file instead of the API (offline dry run)")
    ap.add_argument("--expect-lines", type=int,
                    help="required total line count (default 17 for quote 0005 alone; 0 disables)")
    ap.add_argument("--due-date", help="vendor reply deadline, YYYY-MM-DD (optional)")
    ap.add_argument("--title", default="Request for Quotation", help="supplier-visible RFQ title")
    ap.add_argument("--copy-quote-text", action="store_true",
                    help="copy the quotes' notes/terms/footer instead of the supplier-facing RFQ text")
    ap.add_argument("--lead-times", choices=("required", "keep", "remove"), default="required",
                    help="line 'Lead time:' text: relabel as 'Required lead time:' (default), keep, or remove")
    ap.add_argument("--hide-name", action="append", default=[], metavar="NAME",
                    help="extra name that must not appear in supplier-visible text (repeatable)")
    ap.add_argument("--vendor-email", help="use the vendor with this contact email; create it if it does not exist")
    ap.add_argument("--vendor-name", help="name for a vendor created from --vendor-email (default: email domain)")
    args = ap.parse_args()

    numbers = args.quote_numbers or ["0005"]
    if args.expect_lines is None:
        expect = 17 if numbers == ["0005"] else None
    else:
        expect = args.expect_lines or None
    if args.quote_file and not args.dry_run:
        ap.error("--quote-file is only allowed with --dry-run (a real RFQ must come from the live quotes)")
    if args.due_date:
        try:
            dt.date.fromisoformat(args.due_date)
        except ValueError:
            ap.error("--due-date must be YYYY-MM-DD")
    vendor_email = (args.vendor_email or "").strip()
    if vendor_email and not re.fullmatch(r"[^@\s]+@[^@\s]+\.[^@\s]+", vendor_email):
        ap.error("--vendor-email is not a valid email address")
    vendor_name = (args.vendor_name or (vendor_email.split("@")[-1].split(".")[0].title() if vendor_email else "")).strip()

    api = None
    new_vendor: dict | None = None
    vendor_ids: list[str] = []
    if args.quote_file:
        base_url = (args.base_url or DEFAULT_BASE_URL).rstrip("/")
        quotes = [quote_from_file(args.quote_file, n) for n in numbers]
        if vendor_email:
            new_vendor = new_vendor_payload(vendor_name, vendor_email)
        print("Offline dry run: vendor lookup and picker skipped.", file=sys.stderr)
    else:
        base_url = (args.base_url or input(f"Invoice Ninja URL [{DEFAULT_BASE_URL}]: ").strip() or DEFAULT_BASE_URL).rstrip("/")
        token = getpass.getpass("API token (input hidden): ").strip()
        if not token:
            raise SystemExit("No API token given.")
        api = Api(base_url, token)
        del token
        quotes = [quote_from_api(api, n) for n in numbers]
        vendors = list_vendors(api)
        if vendor_email:
            found = find_vendor_by_email(vendors, vendor_email)
            if found:
                vendor_ids.append(found["id"])
                print(f"Vendor: using existing {found.get('name')!r} ({vendor_email}).", file=sys.stderr)
            else:
                new_vendor = new_vendor_payload(vendor_name, vendor_email)
                print(f"Vendor: {vendor_email} not found; will create vendor {vendor_name!r}.", file=sys.stderr)
            print("You can pick additional vendors below, or press Enter for none.", file=sys.stderr)
        vendor_ids += [v for v in pick_vendors(vendors) if v not in vendor_ids]

    hide = list(args.hide_name) + numbers
    if api:
        for cid in {q.get("client_id") for q in quotes if q.get("client_id")}:
            client = api.get(f"clients/{cid}").get("data", {})
            hide += [client.get("name") or "", client.get("display_name") or ""]

    payload = build_payload(quotes, vendor_ids, args.due_date, args.title, args.copy_quote_text, args.lead_times)
    check_payload(payload, expect, hide)

    for q in quotes:
        lines, skipped = build_lines(q)
        print(f"Quote {q.get('number')}: {len(lines)} lines"
              + (f", {len(skipped)} fee/expense line(s) skipped" if skipped else ""), file=sys.stderr)
    print(f"Total: {len(payload['line_items'])} lines to request", file=sys.stderr)

    if args.dry_run:
        if new_vendor:
            print("DRY RUN: this vendor would be created first with POST "
                  f"{base_url}/api/v1/vendors and added to vendor_ids:", file=sys.stderr)
            print(json.dumps(new_vendor, indent=2, ensure_ascii=False))
        print("DRY RUN: this JSON would be sent to POST "
              f"{base_url}/api/v1/rfqs (nothing was created):", file=sys.stderr)
        print(json.dumps(payload, indent=2, ensure_ascii=False))
        return 0

    prompt = "Create this as a DRAFT RFQ"
    if new_vendor:
        prompt += f" and create vendor {new_vendor['name']!r} <{vendor_email}>"
    if input(prompt + "? Nothing will be emailed. [y/N]: ").strip().lower() != "y":
        print("Cancelled; nothing was created.")
        return 1

    if new_vendor:
        created = api.post("vendors", new_vendor).get("data", {})
        if not created.get("id"):
            raise SystemExit("The server did not return a vendor id; nothing else was created.")
        set_vendors(payload, [created["id"]] + [v for v in payload.get("vendor_ids", []) if v != created["id"]])
        print(f"Vendor created: {created.get('name')} (id {created['id']})")

    rfq = api.post("rfqs", payload).get("data", {})
    rfq_id = rfq.get("id")
    if not rfq_id:
        raise SystemExit("The server did not return an RFQ id; check the RFQ list before retrying.")

    print("\nRFQ created (draft, not sent)")
    print(f"  id:      {rfq_id}")
    print(f"  number:  {rfq.get('number', '')}")
    print(f"  lines:   {len(rfq.get('line_items') or [])}")
    print(f"  vendors: {len(rfq.get('vendor_ids') or [])}")
    print(f"  status:  {rfq.get('status_id')}")
    print(f"  open:    {base_url}/rfqs/{rfq_id}/edit")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ApiError as e:
        print(f"API error: {e}", file=sys.stderr)
        sys.exit(2)
    except KeyboardInterrupt:
        print("\nCancelled; nothing was created.", file=sys.stderr)
        sys.exit(130)
