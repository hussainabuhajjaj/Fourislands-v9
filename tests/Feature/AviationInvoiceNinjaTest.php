<?php

namespace Tests\Feature;

use App\Services\Aviation\InvoiceNinjaQuotes;
use Brick\Math\BigDecimal;
use Illuminate\Http\Client\Request;
use Illuminate\Support\Facades\Http;
use InvalidArgumentException;
use RuntimeException;
use Tests\TestCase;

class AviationInvoiceNinjaTest extends TestCase
{
    private const ORIGIN = 'https://new.fourislands.net';
    private const PDF = "%PDF-1.7\ninternal fixture\n";

    protected function setUp(): void
    {
        parent::setUp();
        config([
            'aviation.invoice_ninja_origin' => self::ORIGIN,
            'aviation.invoice_ninja_token' => 'fixture-token',
        ]);
    }

    private function fixture(array $changes = []): array
    {
        return ['data' => array_replace([
            'id' => 'fixtureQuote',
            'client_id' => 'fixtureClient',
            'number' => 'FI-8-V2',
            'amount' => 327.82,
            'status_id' => '1',
            'invitations' => [['key' => 'fixtureInvitation']],
        ], $changes)];
    }

    private function createDraft(): array
    {
        return app(InvoiceNinjaQuotes::class)->createDraft(
            'fixtureClient', 'FI-8-V2', 'TEST-123', 2, BigDecimal::of('327.82')
        );
    }

    public function test_read_only_access_probe_uses_the_configured_invoice_ninja_api(): void
    {
        Http::preventStrayRequests();
        Http::fake([self::ORIGIN.'/api/v1/quotes*' => Http::response(['data' => []])]);

        $this->artisan('aviation:check-invoice-ninja')
            ->expectsOutput('Invoice Ninja quote API read access verified.')
            ->assertSuccessful();

        Http::assertSentCount(1);
        Http::assertSent(fn (Request $request) => $request->method() === 'GET'
            && $request->url() === self::ORIGIN.'/api/v1/quotes?per_page=1'
            && $request->hasHeader('X-API-TOKEN', 'fixture-token')
            && $request->hasHeader('X-Requested-With', 'XMLHttpRequest'));
    }

    public function test_creates_draft_and_builds_an_email_with_the_exact_pdf(): void
    {
        Http::preventStrayRequests();
        Http::fake([
            self::ORIGIN.'/api/v1/quotes' => Http::response($this->fixture(['amount' => 327.82000000000005])),
            self::ORIGIN.'/api/v1/quote/fixtureInvitation/download' => Http::response(self::PDF, 200, ['Content-Type' => 'application/pdf']),
        ]);

        $draft = $this->createDraft();
        $ninja = app(InvoiceNinjaQuotes::class);
        $this->assertSame('fixtureQuote', $draft['quote_id']);
        $pdf = $ninja->downloadPdf($draft['invitation_key']);
        $this->assertSame(self::PDF, $pdf);

        $gmail = $ninja->gmailDraft('office@example.test', 'buyer@example.test', 'FI-8-V2', $pdf);
        $mime = base64_decode(strtr($gmail['message']['raw'], '-_', '+/'), true);
        $this->assertStringContainsString('To: buyer@example.test', $mime);
        $this->assertStringContainsString('Subject: Quote FI-8-V2', $mime);
        $this->assertStringContainsString('filename=FI-8-V2.pdf', $mime);
        $this->assertStringContainsString(base64_encode(self::PDF), $mime);

        $signed = $ninja->gmailDraft('office@example.test', 'buyer@example.test', 'FI-8-V2', $pdf, "Regards,\nFour Islands Sales");
        $signedMime = base64_decode(strtr($signed['message']['raw'], '-_', '+/'), true);
        $this->assertMatchesRegularExpression('/quotation attached\.\r?\n\r?\nRegards,\r?\nFour Islands Sales/', quoted_printable_decode($signedMime));

        Http::assertSentCount(2);
        Http::assertSent(fn (Request $request) => $request->method() === 'POST'
            && $request->url() === self::ORIGIN.'/api/v1/quotes'
            && $request->hasHeader('X-API-TOKEN', 'fixture-token')
            && $request['line_items'][0]['cost'] === '327.82'
            && $request['line_items'][0]['quantity'] === 1
            && str_contains($request['line_items'][0]['notes'], 'Supply 2 unit(s)'));
    }

    public function test_rejects_a_draft_with_a_different_total_or_status(): void
    {
        Http::fakeSequence()->push($this->fixture(['amount' => 327.821]))->push($this->fixture(['status_id' => '2']));
        for ($index = 0; $index < 2; $index++) {
            try {
                $this->createDraft();
                $this->fail('Expected Invoice Ninja response to fail validation.');
            } catch (RuntimeException $exception) {
                $this->assertStringContainsString('expected draft and amount', $exception->getMessage());
            }
        }
    }

    public function test_redirects_are_treated_as_errors(): void
    {
        Http::preventStrayRequests();
        Http::fake([self::ORIGIN.'/api/v1/quotes' => Http::response('', 307, ['Location' => 'https://elsewhere.example.test/'])]);

        $this->expectExceptionMessage('Invoice Ninja returned HTTP 307.');
        $this->createDraft();
    }

    public function test_verifies_an_active_client_matching_buyer_and_explicit_currency(): void
    {
        $fixture = [
            'id' => 'fixtureClient', 'is_deleted' => false, 'archived_at' => 0,
            'settings' => ['currency_id' => '1'], 'contacts' => [['email' => 'buyer@example.test']],
        ];
        Http::preventStrayRequests();
        Http::fakeSequence(self::ORIGIN.'/api/v1/clients/fixtureClient')
            ->push(['data' => $fixture])
            ->push(['data' => [...$fixture, 'settings' => []]])
            ->push(['data' => [...$fixture, 'contacts' => [['email' => 'other@example.test']]]]);

        $adapter = app(InvoiceNinjaQuotes::class);
        $adapter->verifyClient('fixtureClient', 'Buyer@example.test', '1');
        foreach (['status or currency', 'no matching buyer contact'] as $error) {
            try {
                $adapter->verifyClient('fixtureClient', 'buyer@example.test', '1');
                $this->fail('Expected the client mapping to require review.');
            } catch (RuntimeException $exception) {
                $this->assertStringContainsString($error, $exception->getMessage());
            }
        }
        Http::assertSentCount(3);
    }

    public function test_converts_a_verified_quote_or_reuses_an_existing_invoice(): void
    {
        $invoice = ['data' => ['id' => 'fixtureInvoice', 'client_id' => 'fixtureClient', 'amount' => '327.82']];
        Http::preventStrayRequests();
        Http::fake([
            self::ORIGIN.'/api/v1/quotes/fixtureQuote' => Http::sequence()
                ->push($this->fixture())->push($this->fixture(['invoice_id' => 'fixtureInvoice'])),
            self::ORIGIN.'/api/v1/quotes/fixtureQuote/convert_to_invoice' => Http::response($invoice),
            self::ORIGIN.'/api/v1/invoices/fixtureInvoice' => Http::response($invoice),
        ]);

        $adapter = app(InvoiceNinjaQuotes::class);
        for ($index = 0; $index < 2; $index++) {
            $this->assertSame('fixtureInvoice', $adapter->convertAcceptedQuote(
                'fixtureQuote', 'fixtureClient', 'FI-8-V2', BigDecimal::of('327.82')
            ));
        }
        $this->assertCount(1, Http::recorded(fn (Request $request) => str_ends_with($request->url(), '/convert_to_invoice')));
    }

    public function test_finds_an_existing_vendor_by_exact_contact_email(): void
    {
        Http::preventStrayRequests();
        Http::fake([self::ORIGIN.'/api/v1/vendors?*' => Http::response(['data' => [[
            'id' => 'fixtureVendor', 'is_deleted' => false, 'archived_at' => 0,
            'contacts' => [['email' => 'supplier@example.test']],
        ]]])]);
        $this->assertSame('fixtureVendor', app(InvoiceNinjaQuotes::class)->findSupplierVendor('supplier@example.test'));
        Http::assertSentCount(1);
    }

    public function test_vendor_registered_at_rfq_takes_the_purchase_currency(): void
    {
        // Staging Deal 9: the RFQ step registered the vendor in the company default (89), the PO is in USD (1).
        Http::preventStrayRequests();
        $vendor = ['id' => 'fixtureVendor', 'number' => 'FI-VENDOR-abc', 'is_deleted' => false, 'archived_at' => 0,
            'contacts' => [['email' => 'supplier@example.test']]];
        Http::fake([
            self::ORIGIN.'/api/v1/vendors?*' => Http::response(['data' => [$vendor + ['currency_id' => '89']]]),
            self::ORIGIN.'/api/v1/vendors/fixtureVendor' => Http::sequence()
                ->push(['data' => $vendor + ['currency_id' => '89']])
                ->push(['data' => $vendor + ['currency_id' => '1']])
                ->push(['data' => $vendor + ['currency_id' => '1']]),
        ]);

        $this->assertSame('fixtureVendor', app(InvoiceNinjaQuotes::class)
            ->getOrRegisterSupplierVendor('Supplier', 'supplier@example.test', '1'));
        Http::assertSent(fn (Request $request) => $request->method() === 'PUT'
            && $request->url() === self::ORIGIN.'/api/v1/vendors/fixtureVendor' && $request->data() === ['currency_id' => '1']);
    }

    public function test_new_vendor_contact_has_send_email_switched_off(): void
    {
        Http::preventStrayRequests();
        $contact = ['id' => 'fixtureContact', 'email' => 'supplier@example.test'];
        $vendor = ['id' => 'fixtureVendor', 'number' => 'FI-VENDOR-abc', 'is_deleted' => false, 'archived_at' => 0];
        Http::fake([
            self::ORIGIN.'/api/v1/vendors?*' => Http::response(['data' => [], 'meta' => ['pagination' => ['total' => 0]]]),
            self::ORIGIN.'/api/v1/vendors' => Http::response(['data' => $vendor + ['contacts' => [$contact + ['send_email' => true]]]]),
            self::ORIGIN.'/api/v1/vendors/fixtureVendor' => Http::response(['data' => $vendor + ['contacts' => [$contact + ['send_email' => false]]]]),
        ]);

        app(InvoiceNinjaQuotes::class)->getOrRegisterSupplierVendor('Supplier', 'supplier@example.test');
        Http::assertSent(fn (Request $request) => $request->method() === 'PUT'
            && $request->data() === ['contacts' => [['id' => 'fixtureContact', 'email' => 'supplier@example.test', 'send_email' => false]]]);
    }

    public function test_vendor_created_by_a_person_keeps_its_currency(): void
    {
        Http::preventStrayRequests();
        Http::fake([self::ORIGIN.'/api/v1/vendors/humanVendor' => Http::response(['data' => [
            'id' => 'humanVendor', 'number' => 'V-0001', 'currency_id' => '89', 'is_deleted' => false, 'archived_at' => 0,
            'contacts' => [['email' => 'supplier@example.test']],
        ]])]);

        $adapter = app(InvoiceNinjaQuotes::class);
        $adapter->useCurrencyForRegisteredVendor('humanVendor', '1');
        Http::assertNotSent(fn (Request $request) => $request->method() === 'PUT');
        $this->expectException(\RuntimeException::class);
        $adapter->verifySupplierVendor('humanVendor', 'supplier@example.test', '1');
    }

    public function test_creates_an_unsent_supplier_rfq_for_the_selected_vendor(): void
    {
        Http::preventStrayRequests();
        $draft = ['id' => 'fixtureRfq', 'vendor_id' => 'fixtureVendor', 'number' => 'FI-RFQ-42', 'status_id' => '1'];
        Http::fake([self::ORIGIN.'/api/v1/rfqs' => Http::sequence()
            ->push(['data' => $draft])
            ->push(['data' => array_replace($draft, ['status_id' => '2'])])]);

        $adapter = app(InvoiceNinjaQuotes::class);
        $arguments = ['fixtureVendor', 'FI-RFQ-42', '204-012-104-005', 4, 'NE, CoC required. Confirm lead time.'];
        $this->assertSame('fixtureRfq', $adapter->createSupplierRfqDraft(...$arguments));
        Http::assertSent(fn (Request $request) => $request->method() === 'POST'
            && $request['vendor_id'] === 'fixtureVendor'
            && $request['line_items'][0]['quantity'] === 4
            && $request['line_items'][0]['notes'] === 'NE, CoC required. Confirm lead time.');

        $this->expectExceptionMessage('Invoice Ninja supplier RFQ draft requires reconciliation.');
        $adapter->createSupplierRfqDraft(...$arguments);
    }

    public function test_creates_a_supplier_purchase_order_draft_at_supplier_cost(): void
    {
        Http::preventStrayRequests();
        $draft = [
            'id' => 'fixturePO', 'vendor_id' => 'fixtureVendor', 'number' => 'FI-SPO-42',
            'currency_id' => '2', 'status_id' => '1', 'amount' => '400.00',
        ];
        Http::fake([
            self::ORIGIN.'/api/v1/purchase_orders' => Http::sequence()
                ->push(['data' => $draft])
                ->push(['data' => array_replace($draft, ['currency_id' => '1'])]),
        ]);

        $adapter = app(InvoiceNinjaQuotes::class);
        $arguments = ['fixtureVendor', 'FI-SPO-42', '2', '204-012-104-005', 4, BigDecimal::of('100.00')];
        $this->assertSame('fixturePO', $adapter->createSupplierPurchaseDraft(...$arguments));
        Http::assertSent(fn (Request $request) => $request->method() === 'POST'
            && $request['line_items'][0]['cost'] === '100.00'
            && $request['line_items'][0]['quantity'] === 4
            && $request['currency_id'] === '2'
            && ! str_contains($request->url(), 'send'));

        $this->expectExceptionMessage('Invoice Ninja supplier purchase draft requires reconciliation.');
        $adapter->createSupplierPurchaseDraft(...$arguments);
    }

    public function test_looks_up_and_creates_a_client_with_a_stable_number_without_email(): void
    {
        Http::preventStrayRequests();
        Http::fake([
            self::ORIGIN.'/api/v1/clients?*' => Http::sequence()
                ->push(['data' => [['id' => 'existingClient']]])->push(['data' => []]),
            self::ORIGIN.'/api/v1/clients' => Http::response(['data' => ['id' => 'newClient', 'number' => 'FI-BUYER-8']]),
        ]);

        $adapter = app(InvoiceNinjaQuotes::class);
        $this->assertSame('existingClient', $adapter->findClientId('buyer@example.test'));
        $this->assertNull($adapter->findClientId('buyer@example.test'));
        $this->assertSame('newClient', $adapter->createClient(8, 'Fixture Company', 'buyer@example.test', '1'));
        Http::assertSent(fn (Request $request) => $request->method() === 'POST'
            && $request['number'] === 'FI-BUYER-8' && $request['contacts'][0]['send_email'] === false);
    }

    public function test_rejects_html_masquerading_as_a_pdf(): void
    {
        Http::fake([self::ORIGIN.'/*' => Http::response('<html>Sign in</html>')]);

        $this->expectExceptionMessage('invalid or oversized quote PDF');
        app(InvoiceNinjaQuotes::class)->downloadPdf('fixtureInvitation');
    }

    public function test_rejects_invalid_mime_recipients(): void
    {
        $this->expectException(InvalidArgumentException::class);
        app(InvoiceNinjaQuotes::class)->gmailDraft('office@example.test', "buyer@example.test\r\nBcc: other@example.test", 'FI-8-V2', self::PDF);
    }
}
