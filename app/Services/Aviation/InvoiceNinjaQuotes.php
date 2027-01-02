<?php

namespace App\Services\Aviation;

use Brick\Math\BigDecimal;
use Brick\Math\Exception\MathException;
use Illuminate\Http\Client\Factory;
use Illuminate\Http\Client\PendingRequest;
use Illuminate\Http\Client\Response;
use InvalidArgumentException;
use RuntimeException;
use Symfony\Component\Mime\Email;

final class InvoiceNinjaQuotes
{
    private const ID_PATTERN = '/\A[A-Za-z0-9_-]{1,128}\z/';
    private const MAX_PDF_BYTES = 10 * 1024 * 1024;

    public function __construct(private Factory $http)
    {
    }

    public function createDraft(
        string $clientId,
        string $quoteNumber,
        string $partNumber,
        int $quantity,
        BigDecimal $total,
        ?string $condition = null,
    ): array {
        if (! $this->validId($clientId) || ! $this->validId($quoteNumber)
            || trim($partNumber) === '' || $quantity < 1 || $total->isNegative()) {
            throw new InvalidArgumentException('Invalid Invoice Ninja quote input.');
        }

        $response = $this->request()->acceptJson()->post('/api/v1/quotes', [
            'client_id' => $clientId,
            'number' => $quoteNumber,
            'line_items' => [[
                'product_key' => $partNumber,
                'notes' => "Supply {$quantity} unit(s) of {$partNumber}".($condition ? " in {$condition} condition." : '.'),
                'quantity' => 1,
                'cost' => (string) $total,
            ]],
        ]);
        $this->requireSuccess($response);

        return $this->verifiedDraft($response->json('data'), $clientId, $quoteNumber, $total);
    }

    public function loadDraft(string $id, string $clientId, string $quoteNumber, BigDecimal $total): array
    {
        if (! $this->validId($id)) {
            throw new InvalidArgumentException('Invalid Invoice Ninja quote ID.');
        }
        $response = $this->request()->acceptJson()->get("/api/v1/quotes/{$id}");
        $this->requireSuccess($response);
        $draft = $this->verifiedDraft($response->json('data'), $clientId, $quoteNumber, $total);
        if ($draft['quote_id'] !== $id) {
            throw new RuntimeException('Invoice Ninja returned a different quote ID.');
        }

        return $draft;
    }

    public function convertAcceptedQuote(string $id, string $clientId, string $quoteNumber, BigDecimal $total): string
    {
        if (! $this->validId($id)) {
            throw new InvalidArgumentException('Invalid Invoice Ninja quote ID.');
        }
        $response = $this->request()->acceptJson()->get("/api/v1/quotes/{$id}");
        $this->requireSuccess($response);
        $quote = $response->json('data');
        if (! is_array($quote) || ($quote['id'] ?? null) !== $id
            || ($quote['number'] ?? null) !== $quoteNumber || ($quote['client_id'] ?? null) !== $clientId
            || ! $this->amountMatches($quote['amount'] ?? null, $total)) {
            throw new RuntimeException('Accepted Invoice Ninja quote does not match the recorded purchase order.');
        }

        $invoiceId = $quote['invoice_id'] ?? null;
        $path = $this->validId($invoiceId) ? "/api/v1/invoices/{$invoiceId}" : "/api/v1/quotes/{$id}/convert_to_invoice";
        $response = $this->request()->acceptJson()->get($path);
        $this->requireSuccess($response);
        $invoice = $response->json('data');
        if (! is_array($invoice) || ! $this->validId($invoice['id'] ?? null)
            || ($invoice['client_id'] ?? null) !== $clientId
            || ! $this->amountMatches($invoice['amount'] ?? null, $total)
            || ($this->validId($invoiceId) && $invoice['id'] !== $invoiceId)) {
            throw new RuntimeException('Invoice Ninja invoice reference or amount requires reconciliation.');
        }

        return $invoice['id'];
    }

    public function findSupplierVendor(string $email): ?string
    {
        $response = $this->request()->acceptJson()->get('/api/v1/vendors', ['filter' => $email, 'per_page' => 100]);
        $this->requireSuccess($response);
        $vendors = $response->json('data');
        if (! is_array($vendors) || $response->json('meta.pagination.total', 0) > count($vendors)) {
            throw new RuntimeException('Invoice Ninja vendor lookup requires review.');
        }

        $matches = array_values(array_filter($vendors, static function (array $vendor) use ($email): bool {
            foreach (($vendor['contacts'] ?? []) as $contact) {
                if (is_string($contact['email'] ?? null) && strcasecmp($contact['email'], $email) === 0) {
                    return true;
                }
            }

            return false;
        }));
        if (count($matches) > 1 || ($matches !== [] && ! $this->validId($matches[0]['id'] ?? null))) {
            throw new RuntimeException('Invoice Ninja vendor lookup is ambiguous.');
        }

        return $matches[0]['id'] ?? null;
    }

    public function getOrRegisterSupplierVendor(string $company, string $email, ?string $currencyId = null): string
    {
        if (trim($company) === '' || ! filter_var($email, FILTER_VALIDATE_EMAIL)) {
            throw new InvalidArgumentException('Invalid verified supplier contact.');
        }
        $number = 'FI-VENDOR-'.substr(hash('sha256', strtolower($email)), 0, 24);
        $vendorId = $this->findSupplierVendor($email);
        if ($vendorId === null) {
            $existing = $this->request()->acceptJson()->get('/api/v1/vendors', ['number' => $number, 'per_page' => 2]);
            $this->requireSuccess($existing);
            $records = $existing->json('data');
            if (! is_array($records) || count($records) > 1 || ($records !== []
                && (($records[0]['number'] ?? null) !== $number || ! $this->validId($records[0]['id'] ?? null)))) {
                throw new RuntimeException('Invoice Ninja vendor registration requires reconciliation.');
            }
            $vendorId = $records[0]['id'] ?? null;
        }
        if ($vendorId === null) {
            $payload = [
                'name' => $company, 'number' => $number,
                'contacts' => [['email' => $email, 'send_email' => false]],
            ];
            if ($currencyId !== null) {
                $payload['currency_id'] = $currencyId;
            }
            $created = $this->request()->acceptJson()->post('/api/v1/vendors', $payload);
            $this->requireSuccess($created);
            $vendorId = $created->json('data.id');
            if (! $this->validId($vendorId)) {
                throw new RuntimeException('Invoice Ninja vendor registration requires reconciliation.');
            }
            // Invoice Ninja ignores send_email on create; switch it off so no one emails a supplier by one click.
            $contact = $created->json('data.contacts.0');
            if (($contact['send_email'] ?? false) !== false && $this->validId($contact['id'] ?? null)) {
                $this->requireSuccess($this->request()->acceptJson()->put("/api/v1/vendors/{$vendorId}", [
                    'contacts' => [['id' => $contact['id'], 'email' => $email, 'send_email' => false]],
                ]));
            }
        }

        if ($currencyId !== null) {
            $this->useCurrencyForRegisteredVendor($vendorId, $currencyId);
        }
        $this->verifySupplierVendor($vendorId, $email, $currencyId);

        return $vendorId;
    }

    // RFQ registration has no offer currency yet, so vendors this app registered inherit the company
    // default; align them to the purchase currency. Vendors created by people are never changed.
    public function useCurrencyForRegisteredVendor(string $vendorId, string $currencyId): void
    {
        if (! $this->validId($vendorId) || preg_match('/\A[1-9][0-9]*\z/', $currencyId) !== 1) {
            throw new InvalidArgumentException('Invalid Invoice Ninja vendor currency input.');
        }

        $response = $this->request()->acceptJson()->get("/api/v1/vendors/{$vendorId}");
        $this->requireSuccess($response);
        $vendor = $response->json('data');
        if (! is_array($vendor) || (string) ($vendor['currency_id'] ?? '') === $currencyId
            || ! str_starts_with((string) ($vendor['number'] ?? ''), 'FI-VENDOR-')) {
            return;
        }

        $this->requireSuccess($this->request()->acceptJson()->put("/api/v1/vendors/{$vendorId}", ['currency_id' => $currencyId]));
    }

    public function verifySupplierVendor(string $vendorId, string $supplierEmail, ?string $currencyId = null): void
    {
        if (! $this->validId($vendorId) || ! filter_var($supplierEmail, FILTER_VALIDATE_EMAIL)) {
            throw new InvalidArgumentException('Invalid Invoice Ninja vendor reference.');
        }

        $response = $this->request()->acceptJson()->get("/api/v1/vendors/{$vendorId}");
        $this->requireSuccess($response);
        $vendor = $response->json('data');
        if (! is_array($vendor) || ($vendor['id'] ?? null) !== $vendorId
            || ($vendor['is_deleted'] ?? true) !== false || (int) ($vendor['archived_at'] ?? -1) !== 0
            || ($currencyId !== null && (string) ($vendor['currency_id'] ?? '') !== $currencyId)) {
            throw new RuntimeException('Invoice Ninja did not return an active vendor for this reference.');
        }
        foreach ((array) ($vendor['contacts'] ?? []) as $contact) {
            if (is_string($contact['email'] ?? null) && strcasecmp($contact['email'], $supplierEmail) === 0) {
                return;
            }
        }

        throw new RuntimeException('Invoice Ninja vendor has no contact matching the verified supplier email.');
    }

    public function currencyId(string $code): string
    {
        $response = $this->request()->acceptJson()->get('/api/v1/statics');
        $this->requireSuccess($response);
        foreach ((array) $response->json('currencies') as $currency) {
            $id = (string) ($currency['id'] ?? '');
            if (($currency['code'] ?? null) === $code && preg_match('/\A[1-9][0-9]*\z/', $id)) {
                return $id;
            }
        }

        throw new RuntimeException('Invoice Ninja currency requires review.');
    }

    public function buyerQuoteWasSent(string $id, string $clientId, string $number, BigDecimal $price): bool
    {
        if (! $this->validId($id) || ! $this->validId($clientId) || ! $this->validId($number)) {
            throw new InvalidArgumentException('Invalid Invoice Ninja buyer quote reference.');
        }

        $response = $this->request()->acceptJson()->get("/api/v1/quotes/{$id}");
        $this->requireSuccess($response);
        $quote = $response->json('data');

        return is_array($quote) && ($quote['id'] ?? null) === $id && ($quote['client_id'] ?? null) === $clientId
            && ($quote['number'] ?? null) === $number && $this->amountMatches($quote['amount'] ?? null, $price)
            && in_array($quote['status_id'] ?? null, [2, '2', 3, '3'], true);
    }

    /** Sets the status only; Invoice Ninja sends no email. */
    public function markBuyerQuoteSent(string $id, string $clientId, string $number, BigDecimal $price): void
    {
        if ($this->buyerQuoteWasSent($id, $clientId, $number, $price)) {
            return;
        }
        $this->requireSuccess($this->request()->acceptJson()->post('/api/v1/quotes/bulk', ['action' => 'mark_sent', 'ids' => [$id]]));
        if (! $this->buyerQuoteWasSent($id, $clientId, $number, $price)) {
            throw new RuntimeException('Invoice Ninja did not mark the quote as sent.');
        }
    }

    public function supplierRfqWasSent(string $externalId, string $vendorId, string $number): bool
    {
        if (! $this->validId($externalId) || ! $this->validId($vendorId) || ! $this->validId($number)) {
            throw new InvalidArgumentException('Invalid Invoice Ninja RFQ reference.');
        }

        $response = $this->request()->acceptJson()->get("/api/v1/rfqs/{$externalId}");
        $this->requireSuccess($response);
        $rfq = $response->json('data');

        return is_array($rfq) && ($rfq['id'] ?? null) === $externalId
            && ($rfq['vendor_id'] ?? null) === $vendorId && ($rfq['number'] ?? null) === $number
            && in_array($rfq['status_id'] ?? null, [2, '2'], true);
    }

    public function createSupplierRfqDraft(
        string $vendorId,
        string $number,
        string $partNumber,
        int $quantity,
        string $requirements,
    ): string {
        if (! $this->validId($vendorId) || ! $this->validId($number)
            || trim($partNumber) === '' || $quantity < 1 || trim($requirements) === '') {
            throw new InvalidArgumentException('Invalid Invoice Ninja supplier RFQ input.');
        }

        $response = $this->request()->acceptJson()->post('/api/v1/rfqs', [
            'vendor_id' => $vendorId,
            'number' => $number,
            'status_id' => 1,
            'line_items' => [[
                'product_key' => $partNumber,
                'quantity' => $quantity,
                'notes' => $requirements,
            ]],
        ]);
        $this->requireSuccess($response);

        $draft = $response->json('data');
        if (! is_array($draft) || ! $this->validId($draft['id'] ?? null)
            || ($draft['vendor_id'] ?? null) !== $vendorId || ($draft['number'] ?? null) !== $number
            || ! in_array($draft['status_id'] ?? null, [1, '1'], true)) {
            throw new RuntimeException('Invoice Ninja supplier RFQ draft requires reconciliation.');
        }

        return $draft['id'];
    }

    public function createSupplierPurchaseDraft(
        string $vendorId,
        string $number,
        string $currencyId,
        string $partNumber,
        int $quantity,
        BigDecimal $unitCost,
    ): string {
        if (! $this->validId($vendorId) || ! $this->validId($number)
            || ! preg_match('/\A[1-9][0-9]*\z/', $currencyId)
            || trim($partNumber) === '' || $quantity < 1 || $unitCost->isNegative()) {
            throw new InvalidArgumentException('Invalid Invoice Ninja supplier purchase input.');
        }

        $response = $this->request()->acceptJson()->post('/api/v1/purchase_orders', [
            'vendor_id' => $vendorId,
            'number' => $number,
            'currency_id' => $currencyId,
            'line_items' => [[
                'product_key' => $partNumber,
                'quantity' => $quantity,
                'cost' => (string) $unitCost,
            ]],
        ]);
        $this->requireSuccess($response);

        $draft = $response->json('data');
        if (! is_array($draft) || ! $this->validId($draft['id'] ?? null)
            || ($draft['vendor_id'] ?? null) !== $vendorId || ($draft['number'] ?? null) !== $number
            || (string) ($draft['currency_id'] ?? '') !== $currencyId
            || ! in_array($draft['status_id'] ?? null, [1, '1'], true)
            || ! $this->amountMatches($draft['amount'] ?? null, $unitCost->multipliedBy($quantity))) {
            throw new RuntimeException('Invoice Ninja supplier purchase draft requires reconciliation.');
        }

        return $draft['id'];
    }

    private function verifiedDraft(mixed $quote, string $clientId, string $quoteNumber, BigDecimal $total): array
    {
        if (! is_array($quote)
            || ! in_array($quote['status_id'] ?? null, [1, '1'], true)
            || ($quote['number'] ?? null) !== $quoteNumber
            || ($quote['client_id'] ?? null) !== $clientId
            || ! $this->amountMatches($quote['amount'] ?? null, $total)
            || ! $this->validId($quote['id'] ?? null)) {
            throw new RuntimeException('Invoice Ninja did not return the expected draft and amount.');
        }

        $invitations = $quote['invitations'] ?? [];
        $invitation = is_array($invitations) && count($invitations) === 1
            ? ($invitations[0]['key'] ?? null)
            : null;
        if (! $this->validId($invitation)) {
            throw new RuntimeException('Invoice Ninja must return one valid quote invitation.');
        }

        return ['quote_id' => $quote['id'], 'invitation_key' => $invitation];
    }

    public function downloadPdf(
        #[\SensitiveParameter] string $invitationKey,
    ): string {
        if (! $this->validId($invitationKey)) {
            throw new InvalidArgumentException('Invalid quote invitation.');
        }

        return $this->pdf("/api/v1/quote/{$invitationKey}/download");
    }

    public function downloadSupplierRfqPdf(string $externalId): string
    {
        if (! $this->validId($externalId)) {
            throw new InvalidArgumentException('Invalid Invoice Ninja RFQ reference.');
        }

        return $this->pdf("/api/v1/rfqs/{$externalId}/download");
    }

    public function downloadSupplierPurchasePdf(string $externalId): string
    {
        if (! $this->validId($externalId)) {
            throw new InvalidArgumentException('Invalid Invoice Ninja purchase order reference.');
        }

        return $this->pdf("/api/v1/purchase_orders/{$externalId}/download");
    }

    private function pdf(string $path): string
    {
        $response = $this->request()->accept('application/pdf')
            ->timeout(30)->withOptions(['stream' => true])
            ->get($path);
        $body = $response->toPsrResponse()->getBody();

        try {
            $this->requireSuccess($response);
            $pdf = '';
            while (! $body->eof() && strlen($pdf) <= self::MAX_PDF_BYTES) {
                $chunk = $body->read(min(8192, self::MAX_PDF_BYTES + 1 - strlen($pdf)));
                if ($chunk === '' && ! $body->eof()) {
                    throw new RuntimeException('Invoice Ninja PDF download stopped before completion.');
                }
                $pdf .= $chunk;
            }
        } finally {
            $body->close();
        }

        if (! $this->validPdf($pdf)) {
            throw new RuntimeException('Invoice Ninja returned an invalid or oversized PDF.');
        }

        return $pdf;
    }

    public function gmailDraft(string $sender, string $recipient, string $quoteNumber, string $pdf, ?string $signature = null, ?string $partNumber = null): array
    {
        if (! filter_var($sender, FILTER_VALIDATE_EMAIL) || ! filter_var($recipient, FILTER_VALIDATE_EMAIL)
            || ! $this->validId($quoteNumber) || ! $this->validPdf($pdf)) {
            throw new InvalidArgumentException('Invalid Gmail quote draft input.');
        }

        $message = (new Email)
            ->from($sender)
            ->to($recipient)
            ->subject("Quote {$quoteNumber}".($partNumber ? " - {$partNumber}" : ''))
            ->text('Thank you for your inquiry'.($partNumber ? " for part number {$partNumber}" : '').'. Please find our quotation attached.'
                .($partNumber ? ' To order, please reply with your purchase order.' : '').($signature ? "\n\n".$signature : ''))
            ->attach($pdf, "{$quoteNumber}.pdf", 'application/pdf');

        return ['message' => ['raw' => rtrim(strtr(base64_encode($message->toString()), '+/', '-_'), '=')]];
    }

    // The subject carries "RFQ n - part", which links the supplier's answer to the deal.
    public function supplierOrderDraft(string $sender, object $order, string $pdf, ?string $signature = null): array
    {
        if (! filter_var($sender, FILTER_VALIDATE_EMAIL) || ! filter_var($order->supplier_email, FILTER_VALIDATE_EMAIL)
            || ! $this->validId($order->number) || ! $this->validPdf($pdf)) {
            throw new InvalidArgumentException('Invalid Gmail supplier order input.');
        }

        $message = (new Email)
            ->from($sender)
            ->to($order->supplier_email)
            ->subject("Purchase order {$order->number}, RFQ {$order->rfq_id} - {$order->part_number}")
            ->text("Hello,\n\nPlease find attached our purchase order {$order->number} for part number {$order->part_number}, "
                ."quantity {$order->quantity}, condition {$order->condition}, at {$order->currency} {$order->unit_cost} each, as you quoted."
                .($order->certificates ? "\nCertificates as quoted: {$order->certificates}." : '')
                ."\n\nPlease confirm the order and the ship date, and send us your invoice and copies of the certificates. "
                .'We will send the shipping address separately; please do not ship before you have it.'
                .($signature ? "\n\n".$signature : ''))
            ->attach($pdf, "{$order->number}.pdf", 'application/pdf');

        return ['message' => ['raw' => rtrim(strtr(base64_encode($message->toString()), '+/', '-_'), '=')]];
    }

    public function checkQuoteAccess(): void
    {
        $response = $this->request()->acceptJson()->get('/api/v1/quotes', ['per_page' => 1]);
        $this->requireSuccess($response);
        if (! is_array($response->json('data'))) {
            throw new RuntimeException('Invoice Ninja did not return an API quote list.');
        }
    }

    public function verifyClient(string $clientId, string $buyerEmail, string $currencyId): void
    {
        if (! $this->validId($clientId) || ! filter_var($buyerEmail, FILTER_VALIDATE_EMAIL)
            || preg_match('/\A[1-9][0-9]*\z/', $currencyId) !== 1) {
            throw new InvalidArgumentException('Invalid Invoice Ninja client mapping.');
        }

        $response = $this->request()->acceptJson()->get("/api/v1/clients/{$clientId}");
        $this->requireSuccess($response);
        $client = $response->json('data');
        if (! is_array($client) || ($client['id'] ?? null) !== $clientId
            || ($client['is_deleted'] ?? null) !== false || ! empty($client['archived_at'])
            || (string) ($client['settings']['currency_id'] ?? '') !== $currencyId) {
            throw new RuntimeException('Invoice Ninja client status or currency requires review.');
        }

        foreach ($client['contacts'] ?? [] as $contact) {
            if (is_string($contact['email'] ?? null) && strcasecmp($contact['email'], $buyerEmail) === 0) {
                return;
            }
        }

        throw new RuntimeException('Invoice Ninja client has no matching buyer contact.');
    }

    public function findClientId(string $buyerEmail): ?string
    {
        if (! filter_var($buyerEmail, FILTER_VALIDATE_EMAIL)) {
            throw new InvalidArgumentException('Invalid buyer email.');
        }
        $response = $this->request()->acceptJson()->get('/api/v1/clients', [
            'email' => $buyerEmail, 'per_page' => 2,
        ]);
        $this->requireSuccess($response);
        $clients = $response->json('data');
        if (! is_array($clients) || count($clients) > 1 || $response->json('meta.pagination.total', 0) > 1) {
            throw new RuntimeException('Invoice Ninja client lookup requires review.');
        }
        if ($clients === []) {
            return null;
        }
        $id = $clients[0]['id'] ?? null;
        if (! $this->validId($id)) {
            throw new RuntimeException('Invoice Ninja returned an invalid client ID.');
        }

        return $id;
    }

    public function createClient(int $buyerId, string $company, string $buyerEmail, string $currencyId): string
    {
        if ($buyerId < 1 || trim($company) === '' || ! filter_var($buyerEmail, FILTER_VALIDATE_EMAIL)
            || preg_match('/\A[1-9][0-9]*\z/', $currencyId) !== 1) {
            throw new InvalidArgumentException('Invalid Invoice Ninja client input.');
        }
        $number = "FI-BUYER-{$buyerId}";
        $response = $this->request()->acceptJson()->post('/api/v1/clients', [
            'name' => $company, 'number' => $number,
            'settings' => ['currency_id' => $currencyId],
            'contacts' => [['email' => $buyerEmail, 'send_email' => false]],
        ]);
        $this->requireSuccess($response);
        $id = $response->json('data.id');
        if (! $this->validId($id) || $response->json('data.number') !== $number) {
            throw new RuntimeException('Invoice Ninja client creation requires reconciliation.');
        }

        return $id;
    }

    private function request(): PendingRequest
    {
        $origin = (string) config('aviation.invoice_ninja_origin');
        $token = (string) config('aviation.invoice_ninja_token');
        $url = parse_url($origin);
        if (($url['scheme'] ?? null) !== 'https' || empty($url['host'])
            || array_intersect(['user', 'pass', 'query', 'fragment'], array_keys($url ?: []))
            || ! in_array($url['path'] ?? '', ['', '/'], true) || trim($token) === '') {
            throw new InvalidArgumentException('An HTTPS Invoice Ninja origin and API token are required.');
        }

        return $this->http->baseUrl(rtrim($origin, '/'))->withHeaders([
            'X-API-TOKEN' => $token,
            'X-Requested-With' => 'XMLHttpRequest',
        ])
            ->withoutRedirecting()->timeout(20);
    }

    private function requireSuccess(Response $response): void
    {
        if (! $response->successful()) {
            throw new RuntimeException('Invoice Ninja returned HTTP '.$response->status().'.');
        }
    }

    private function amountMatches(mixed $amount, BigDecimal $total): bool
    {
        if (! is_string($amount) && ! is_int($amount) && ! is_float($amount)) {
            return false;
        }

        try {
            $value = is_float($amount) ? json_encode($amount, JSON_PRESERVE_ZERO_FRACTION | JSON_THROW_ON_ERROR) : $amount;

            $actual = BigDecimal::of($value);
            if ($actual->isEqualTo($total)) {
                return true;
            }

            if (! is_float($amount)) {
                return false;
            }

            // Invoice Ninja can serialize a binary float with extra decimal digits.
            $tolerance = min(abs($amount) * PHP_FLOAT_EPSILON * 2, 0.00000001);

            return $actual->minus($total)->abs()->isLessThanOrEqualTo(BigDecimal::of((string) $tolerance));
        } catch (MathException|\JsonException) {
            return false;
        }
    }

    private function validId(mixed $value): bool
    {
        return is_string($value) && preg_match(self::ID_PATTERN, $value) === 1;
    }

    private function validPdf(string $pdf): bool
    {
        return strlen($pdf) <= self::MAX_PDF_BYTES && str_starts_with($pdf, '%PDF-');
    }
}
