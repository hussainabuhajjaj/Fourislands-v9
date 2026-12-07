<?php

use App\Models\Admin;
use Illuminate\Http\Client\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Http;
use Spatie\Permission\Models\Permission;
use App\Http\Middleware\RequireAviationAgentDraftMode;
use Tests\TestCase;

final class CompleteStagingDealTest extends TestCase
{
    protected function setUp(): void
    {
        parent::setUp();
        // Agent mode is covered by AviationAgentControlTest.
        $this->withoutMiddleware(RequireAviationAgentDraftMode::class);
    }

    public function test_persisted_deal_two_through_approved_orders_and_delivery(): void
    {
        $socket = getenv('FOURISLANDS_DELIVERY_QA_SOCKET');
        if (! $socket || ! preg_match('#^/tmp/fourislands-delivery-qa\.[a-zA-Z0-9]+$#D', $socket)
            || ! file_exists($socket.'/.s.PGSQL.5432')) {
            $this->fail('Use the isolated staging runner.');
        }

        $origin = 'https://invoice.example.test';
        config([
            'database.default' => 'sqlite', 'database.connections.sqlite.database' => ':memory:',
            'session.driver' => 'array', 'cache.default' => 'array', 'mail.default' => 'array',
            'database.connections.aviation' => [
                'driver' => 'pgsql', 'host' => $socket, 'port' => 5432, 'database' => 'postgres',
                'username' => 'postgres', 'password' => '', 'sslmode' => 'disable',
            ],
            'aviation.invoice_ninja_origin' => $origin,
            'aviation.invoice_ninja_token' => 'fixture',
            'aviation.quote_token_sha256' => hash('sha256', 'fixture-only'),
        ]);
        Http::preventStrayRequests();
        $db = DB::connection('aviation');
        $value = fn (string $sql, array $params = []) => $db->selectOne($sql, $params)?->value;
        $snapshotDealOne = fn () => $value(<<<'SQL'
            SELECT jsonb_build_array(to_jsonb(d),to_jsonb(q),to_jsonb(b),to_jsonb(p),to_jsonb(f),
                (SELECT jsonb_agg(to_jsonb(a) ORDER BY a.id) FROM aviation.audit_log a WHERE a.deal_id=d.id),
                (SELECT jsonb_agg(to_jsonb(x) ORDER BY x.id) FROM aviation.documents x WHERE x.deal_id=d.id)) AS value
            FROM aviation.deals d
            JOIN aviation.customer_quotes q ON q.deal_id=d.id
            JOIN aviation.buyer_purchase_orders b ON b.customer_quote_id=q.id
            JOIN aviation.supplier_purchases p ON p.buyer_purchase_order_id=b.id
            JOIN aviation.deal_fulfillment f ON f.deal_id=d.id WHERE d.id=1
            SQL);
        $prior = $snapshotDealOne();
        $this->assertNotNull($prior);
        $quoteSnapshot = fn () => $value("SELECT to_jsonb(q)-'status' AS value FROM aviation.customer_quotes q WHERE q.id=2 AND q.deal_id=2");
        $oldQuote = $quoteSnapshot();
        $quote = $db->selectOne(<<<'SQL'
            SELECT q.*, d.qty, d.status AS deal_status, d.buyer_id, d.gmail_thread_id,
                   c.client_id, r.supplier_id, r.invoice_ninja_vendor_id, o.price AS unit_cost, o.currency AS supplier_currency,
                   p.part_number, a.id AS approval_id
            FROM aviation.customer_quotes q JOIN aviation.deals d ON d.id=q.deal_id
            JOIN aviation.parts p ON p.id=d.part_id
            JOIN aviation.invoice_ninja_clients c ON c.buyer_id=d.buyer_id AND c.currency=q.currency
            JOIN aviation.supplier_quotes o ON o.id=q.supplier_quote_id
            JOIN aviation.rfqs r ON r.id=o.rfq_id AND r.deal_id=d.id
            JOIN aviation.approvals a ON a.deal_id=d.id AND a.gmail_draft_id=q.gmail_draft_id
            WHERE d.id=2 AND q.id=2
            SQL);
        $this->assertSame(['quotes_received', 'draft', 1, 3, 4, 2, 'r-linked-buyer-quote'],
            [$quote->deal_status, $quote->status, $quote->version, $quote->buyer_id, $quote->supplier_id, $quote->approval_id, $quote->gmail_draft_id]);
        $external = $quote->invoice_ninja_quote_id;
        $invoice = 'fixtureDeal2Invoice';
        $supplierPo = 'fixtureDeal2SupplierPO';
        $accepted = ['id' => $external, 'client_id' => $quote->client_id, 'number' => 'FI-2-V1', 'amount' => '125.00', 'status_id' => 3];
        Http::fake([
            "$origin/api/v1/quotes/$external" => Http::sequence()
                ->push(['data' => [...$accepted, 'amount' => '126.00']])
                ->push(['data' => $accepted])
                ->push(['data' => [...$accepted, 'invoice_id' => $invoice]]),
            "$origin/api/v1/invoices/$invoice" => Http::response(['data' => [
                'id' => $invoice, 'client_id' => $quote->client_id, 'amount' => '125.00',
            ]]),
            "$origin/api/v1/statics" => Http::response(['currencies' => [['id' => 1, 'code' => 'USD']]]),
            "$origin/api/v1/vendors/$quote->invoice_ninja_vendor_id" => Http::response(['data' => [
                'id' => $quote->invoice_ninja_vendor_id, 'currency_id' => 1, 'is_deleted' => false,
                'archived_at' => 0, 'contacts' => [['email' => 'linked-supplier@example.test']],
            ]]),
            "$origin/api/v1/purchase_orders" => function (Request $request) use ($supplierPo, $quote) {
                $this->assertSame($quote->invoice_ninja_vendor_id, $request['vendor_id']);
                $this->assertSame('1', $request['currency_id']);
                $this->assertSame(2, $request['line_items'][0]['quantity']);
                $this->assertSame('50.00', $request['line_items'][0]['cost']);
                return Http::response(['data' => [
                    'id' => $supplierPo, 'vendor_id' => $request['vendor_id'], 'number' => $request['number'],
                    'currency_id' => 1, 'status_id' => 1, 'amount' => '100.00',
                ]]);
            },
        ]);

        require_once database_path('migrations/2020_01_31_100544_create_admins_table.php');
        require_once database_path('migrations/2020_03_19_104922_create_permission_tables.php');
        require_once database_path('migrations/2019_11_14_085315_create_settings_table.php');
        (new CreateAdminsTable)->up();
        (new CreatePermissionTables)->up();
        (new CreateSettingsTable)->up();
        $operator = new Admin(['name' => 'Staging Operator', 'email' => 'operator@example.test', 'password' => 'fixture']);
        $operator->id = 7;
        $operator->save();
        $operator->givePermissionTo(Permission::create(['name' => 'manage_aviation_deals', 'guard_name' => 'admin']));
        $this->actingAs($operator, 'admin');
        $panel = '/panel/aviation-deals/2';
        $status = fn () => $value('SELECT status AS value FROM aviation.deals WHERE id=2');
        $order = fn () => $db->selectOne('SELECT * FROM aviation.panel_deal_orders(2)');
        $poInput = ['po_number' => 'QA-DEAL2-PO-V1', 'gmail_id' => 'linked-buyer-po-v1', 'verified' => 'yes'];

        $db->transaction(function () use ($db, $value, $status, $order, $panel, $poInput, $quote, $quoteSnapshot, $oldQuote,
            $snapshotDealOne, $prior, $origin, $invoice, $supplierPo) {
            $this->from($panel)->post("$panel/quotes/2/buyer-po", $poInput)->assertSessionHasErrorsIn('pricing', 'quote');
            $this->from($panel)->post("$panel/quotes/2/verify-sent")->assertSessionHasErrorsIn('pricing', 'quote');
            $this->assertSame('quotes_received', $status());
            $this->post("$panel/quotes/2/verify-sent")->assertSessionHas('marketplace_saved');
            $this->assertSame('quoted', $status());

            $evidence = [
                'quote_id' => 2, 'quote_version' => 1, 'part' => 'QALINK123',
                'quantity' => 2, 'currency' => 'USD', 'amount' => '125.00', 'result' => 'accepted',
                'email_id' => $poInput['gmail_id'], 'thread_id' => 'linked-buyer-thread',
            ];
            $this->assertSame([$quote->id, $quote->version, $quote->part_number, $quote->qty, $quote->currency, $quote->price, $quote->gmail_thread_id],
                [$evidence['quote_id'], $evidence['quote_version'], $evidence['part'], $evidence['quantity'], $evidence['currency'], $evidence['amount'], $evidence['thread_id']]);
            $this->from($panel)->post("$panel/quotes/2/buyer-po", [...$poInput, 'verified' => 'no'])->assertSessionHasErrorsIn('pricing', 'verified');
            $db->insert("INSERT INTO aviation.email_messages(gmail_id,thread_id,category,deal_id,processed) VALUES (?,?,'po_order',2,true)",
                [$evidence['email_id'], $evidence['thread_id']]);
            $db->insert("INSERT INTO aviation.audit_log(deal_id,actor,action,input) VALUES (2,'admin:7','qa_buyer_acceptance',CAST(? AS jsonb))",
                [json_encode($evidence, JSON_THROW_ON_ERROR)]);
            $this->post("$panel/quotes/2/buyer-po", $poInput)->assertSessionHas('marketplace_saved');
            $po = $order()->buyer_po_id;
            $this->post("$panel/quotes/2/buyer-po", $poInput)->assertSessionHas('marketplace_saved');
            $this->assertSame($po, $order()->buyer_po_id);
            $this->from($panel)->post("$panel/quotes/2/buyer-po", [...$poInput, 'po_number' => 'CONFLICT'])->assertSessionHasErrorsIn('pricing', 'quote');
            $this->post("$panel/orders/$po/invoice")->assertSessionHas('marketplace_saved');
            $this->withToken('fixture-only')->postJson("/api/aviation/purchase-orders/$po/convert")
                ->assertOk()->assertJsonPath('invoice_ninja_invoice_id', $invoice);
            $this->assertSame('po_received', $status());

            $purchase = $order()->supplier_purchase_id;
            $this->withToken('fixture-only')->postJson("/api/aviation/supplier-purchases/$purchase/export")->assertConflict();
            $vendor = $quote->invoice_ninja_vendor_id;
            $this->post("$panel/supplier-purchases/$purchase/export", ['verified' => 'yes', 'vendor_id' => $vendor])
                ->assertSessionHas('marketplace_saved');
            $this->withToken('fixture-only')->postJson("/api/aviation/supplier-purchases/$purchase/export")
                ->assertOk()->assertJsonPath('invoice_ninja_purchase_order_id', $supplierPo);
            $this->assertSame('linked-supplier@example.test', $order()->supplier_email);
            $this->assertSame($poInput['po_number'], $order()->po_number);
            $this->assertSame(1, $order()->quote_version);

            // Existing fulfillment supports references. Fixture-only checklist and tracking history use the existing staging tables.
            $checklist = ['ship_to' => 'Synthetic receiving desk', 'incoterm' => 'DAP', 'payment_status' => 'fixture_verified',
                'required_certificates' => ['CoC'], 'certificate_part' => $quote->part_number];
            $this->assertSame('{CoC}', $value('SELECT certs_required::text AS value FROM aviation.deals WHERE id=2'));
            $tracker = 'QA-DEAL2-TRACK';
            $shipment = $value("INSERT INTO aviation.shipments(deal_id,carrier,tracking_number,ship_to)
                VALUES (2,'Fixture Carrier',?,?) RETURNING id AS value", [$tracker, $checklist['ship_to']]);
            foreach ([
                ['CoC', 'certificate-v1'], ['CoC', 'certificate-v2'], ['packing list', 'packing-v1'],
                ['invoice', 'commercial-invoice-v1'], ['invoice', 'supplier-bill-v1'],
            ] as [$type, $reference]) {
                $db->insert('INSERT INTO aviation.documents(deal_id,type,file_link) VALUES (2,?,?)',
                    [$type, "https://documents.example.test/deal-2/$reference"]);
            }
            $db->insert("INSERT INTO aviation.audit_log(deal_id,actor,action,input) VALUES (2,'admin:7','qa_shipping_checklist',CAST(? AS jsonb))",
                [json_encode($checklist, JSON_THROW_ON_ERROR)]);
            $track = function (string $state) use ($db, $shipment, $tracker) {
                $event = "qa-deal2-$state";
                $db->insert("INSERT INTO aviation.audit_log(deal_id,actor,action,input)
                    SELECT 2,'fixture:carrier','qa_tracking_event',CAST(? AS jsonb)
                    WHERE NOT EXISTS (SELECT FROM aviation.audit_log WHERE deal_id=2 AND action='qa_tracking_event' AND input->>'event_id'=?)",
                    [json_encode(['event_id' => $event, 'shipment_id' => $shipment, 'tracking' => $tracker, 'status' => $state], JSON_THROW_ON_ERROR), $event]);
                $db->update('UPDATE aviation.shipments SET status=? WHERE id=? AND status IS DISTINCT FROM ?', [$state, $shipment, $state]);
            };
            $this->from($panel)->patch("$panel/fulfillment", ['shipment_reference' => $tracker])->assertSessionHasErrorsIn('pricing', 'quote');
            $fields = [
                'acknowledgment' => 'QA-DEAL2-ACK', 'shipment_reference' => $tracker, 'certificate_reference' => 'certificate-v2',
                'supplier_bill_reference' => 'supplier-bill-v1', 'buyer_payment_reference' => 'QA-SIMULATED-PAYMENT',
            ];
            $this->patch("$panel/fulfillment", $fields)->assertSessionHas('marketplace_saved');
            $track('in_transit');
            $this->assertSame('shipping', $status());
            $this->patch("$panel/fulfillment", [...$fields, 'delivery_reference' => 'QA-DEAL2-POD'])->assertSessionHas('marketplace_saved');
            $track('delivered');
            $track('delivered');
            $this->assertSame('delivered', $status());
            $this->assertSame(2, $value("SELECT count(*) AS value FROM aviation.audit_log WHERE deal_id=2 AND action='qa_tracking_event'"));
            $this->assertSame(2, $value("SELECT count(*) AS value FROM aviation.documents WHERE deal_id=2 AND type='CoC'"));
            $this->assertSame($oldQuote, $quoteSnapshot());
            $this->assertSame($prior, $snapshotDealOne());
            Http::assertSentCount(8); // includes the vendor currency check before the supplier PO
            Http::assertNotSent(fn (Request $r) => $r->method() === 'PUT');
            $this->assertCount(1, Http::recorded(fn (Request $r) => $r->url() === "$origin/api/v1/purchase_orders"));
            Http::assertNotSent(fn (Request $r) => str_contains($r->url(), 'convert_to_invoice'));
            $page = $this->get($panel)->assertOk();
            $page->assertSee('Delivered')->assertSee('QA-DEAL2-PO-V1')->assertSee($invoice)->assertSee($supplierPo)
                ->assertSee('QA-DEAL2-TRACK')->assertSee('QA-DEAL2-POD')->assertSee('certificate-v2');
        });
    }
}
