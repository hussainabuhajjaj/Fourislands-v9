<?php

use App\Models\Admin;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Http;
use Spatie\Permission\Models\Permission;
use Tests\TestCase;

final class ShippingWorkspaceTest extends TestCase
{
    public function test_shipping_checklist_and_timeline_through_permissioned_admin(): void
    {
        $socket = getenv('FOURISLANDS_SHIPPING_QA_SOCKET');
        $this->assertTrue(is_string($socket) && preg_match('#^/tmp/fourislands-shipping-qa\.[a-zA-Z0-9]+$#D', $socket) === 1
            && file_exists($socket.'/.s.PGSQL.5432'));
        config([
            'database.default' => 'sqlite', 'database.connections.sqlite.database' => ':memory:',
            'session.driver' => 'array', 'cache.default' => 'array', 'mail.default' => 'array',
            'database.connections.aviation' => [
                'driver' => 'pgsql', 'host' => $socket, 'port' => 5432, 'database' => 'postgres',
                'username' => 'postgres', 'password' => '', 'sslmode' => 'disable',
            ],
        ]);
        Http::preventStrayRequests();
        require_once database_path('migrations/2020_01_31_100544_create_admins_table.php');
        require_once database_path('migrations/2020_03_19_104922_create_permission_tables.php');
        require_once database_path('migrations/2019_11_14_085315_create_settings_table.php');
        (new CreateAdminsTable)->up();
        (new CreatePermissionTables)->up();
        (new CreateSettingsTable)->up();
        $operator = Admin::create(['name' => 'Fixture Operator', 'email' => 'reviewer@example.test', 'password' => 'fixture']);
        $permission = Permission::create(['name' => 'manage_aviation_deals', 'guard_name' => 'admin']);
        $db = DB::connection('aviation');
        $id = fn (string $sql, array $params = []) => $db->selectOne($sql, $params)->id;
        $buyer = $id("INSERT INTO aviation.contacts(company,email,type) VALUES ('Shipping Buyer','shipping-buyer@example.test','buyer') RETURNING id");
        $supplier = $id("INSERT INTO aviation.contacts(company,email,type) VALUES ('Shipping Supplier','shipping-supplier@example.test','supplier') RETURNING id");
        $part = $id("INSERT INTO aviation.parts(part_number) VALUES ('SHIP123') RETURNING id");
        $deal = $id("INSERT INTO aviation.deals(buyer_id,part_id,qty,source,source_request_id,condition,certs_required)
            VALUES (?,?,2,'test','shipping-workspace','NE',ARRAY['CoC']) RETURNING id", [$buyer, $part]);
        $rfq = $id("INSERT INTO aviation.rfqs(deal_id,supplier_id,status,sent_at) VALUES (?,?,'quoted',now()) RETURNING id", [$deal, $supplier]);
        $db->insert("INSERT INTO aviation.email_messages(gmail_id,thread_id,category,deal_id,processed)
            VALUES ('qa-ship-intake','qa-ship-buyer-thread','buy_request',?,true),
            ('qa-ship-offer','qa-ship-supplier-thread','supplier_quote',?,true)", [$deal, $deal]);
        $offer = $id("INSERT INTO aviation.supplier_quotes(rfq_id,price,currency,raw_email_id,confidence)
            VALUES (?,40,'USD','qa-ship-offer',1) RETURNING id", [$rfq]);
        $quote = $id("INSERT INTO aviation.customer_quotes(deal_id,version,cost,margin,price,currency,status,supplier_quote_id,
            invoice_ninja_quote_id,gmail_draft_id,export_approved_at,export_approved_by)
            VALUES (?,1,80,20,100,'USD','sent',?,'qaShipQuote','qaShipDraft',now(),'admin:1') RETURNING id", [$deal, $offer]);
        $po = $id("INSERT INTO aviation.buyer_purchase_orders(deal_id,customer_quote_id,gmail_id,po_number,verified_by,invoice_ninja_invoice_id)
            VALUES (?,?,'qa-ship-po','QA-SHIP-PO','admin:1','qaShipInvoice') RETURNING id", [$deal, $quote]);
        $db->insert("INSERT INTO aviation.supplier_purchases(buyer_purchase_order_id,supplier_quote_id,supplier_id,quantity,unit_cost,
            currency,approved_at,approved_by,invoice_ninja_vendor_id,invoice_ninja_currency_id,invoice_ninja_purchase_order_id)
            VALUES (?,?,?,2,40,'USD',now(),'admin:1','qaShipVendor','1','qaShipSupplierPO')", [$po, $offer, $supplier]);
        $db->insert("INSERT INTO aviation.approvals(deal_id,message_type,gmail_draft_id) VALUES (?,'customer_quote','qaShipDraft')", [$deal]);
        foreach (['sourcing','rfq_sent','quotes_received','quoted','po_received'] as $state) {
            $db->update('UPDATE aviation.deals SET status=?::aviation.deal_status WHERE id=?', [$state, $deal]);
        }
        $panel = "/panel/aviation-deals/$deal";
        $checklist = ['ship_to' => 'Fixture receiving desk', 'carrier' => 'Fixture Carrier', 'incoterm' => 'DAP',
            'payment_status' => 'approved_terms', 'payment_reference' => 'QA-TERMS', 'verified' => 'yes'];
        $ship = ['shipment_reference' => 'QA-SHIP-TRACKING', 'acknowledgment' => 'QA-ACK'];

        $this->actingAs($operator, 'admin');
        $this->get($panel)->assertForbidden();
        $this->post("$panel/shipping-checklist", $checklist)->assertForbidden();
        $this->post("$panel/shipping-documents", [])->assertForbidden();
        $this->post("$panel/shipping-documents/1/review", [])->assertForbidden();
        $this->patch("$panel/fulfillment", $ship)->assertForbidden();

        $operator->givePermissionTo($permission);
        $this->get($panel)->assertOk()->assertSee('Shipment blocked')->assertSee('CoC: missing')
            ->assertSee('Deal timeline')->assertSee('qa-ship-buyer-thread')->assertSee('Supplier offer')->assertSee('Buyer quote v1');
        $this->get("$panel?activity=exceptions")->assertOk()
            ->assertViewHas('timeline', fn (array $timeline) => count($timeline) === 1 && $timeline[0]->state === 'pending');
        $this->post("$panel/shipping-documents/1/review", ['decision' => 'approved', 'verified' => 'yes'])
            ->assertSessionHasErrorsIn('shipping', 'document');
        $this->from($panel)->patch("$panel/fulfillment", $ship)->assertSessionHasErrorsIn('pricing', 'quote');
        $this->assertSame('po_received', $db->selectOne('SELECT status FROM aviation.deals WHERE id=?', [$deal])->status);
        $this->post("$panel/shipping-checklist", [...$checklist, 'verified' => 'no'])->assertSessionHasErrorsIn('shipping', 'verified');
        $this->post("$panel/shipping-checklist", $checklist)->assertSessionHas('marketplace_saved');
        $this->post("$panel/shipping-checklist", $checklist)->assertSessionHas('marketplace_saved');

        foreach (['CoC', 'packing list', 'invoice'] as $index => $kind) {
            $fields = ['type' => $kind, 'version' => 1, 'reference' => 'QA-DOC-'.$index,
                'file_link' => "https://documents.example.test/qa/$index", 'certificate_part' => $kind === 'CoC' ? 'SHIP-123' : null];
            $this->post("$panel/shipping-documents", [...$fields, 'file_link' => 'http://documents.example.test/no'])
                ->assertSessionHasErrorsIn('shipping', 'file_link');
            $this->post("$panel/shipping-documents", $fields)->assertSessionHas('marketplace_saved');
            $this->post("$panel/shipping-documents", $fields)->assertSessionHas('marketplace_saved');
            $this->post("$panel/shipping-documents", [...$fields, 'reference' => 'CONFLICT'])->assertSessionHasErrorsIn('shipping', 'document');
            $document = $db->selectOne('SELECT id FROM aviation.documents WHERE deal_id=? AND type=? AND version=1', [$deal, $kind])->id;
            $this->post("$panel/shipping-documents/$document/review", ['decision' => 'approved', 'verified' => 'yes'])
                ->assertSessionHas('marketplace_saved');
        }

        $this->get("$panel?activity=document")->assertOk()->assertSee('Document versions')->assertSee('QA-DOC-0')
            ->assertViewHas('timeline', fn (array $timeline) => count($timeline) === 3 && collect($timeline)->every(fn ($event) => $event->kind === 'document'));
        $this->patch("$panel/fulfillment", $ship)->assertSessionHas('marketplace_saved');
        $this->patch("$panel/fulfillment", [...$ship, 'shipment_reference' => 'CONFLICT'])
            ->assertSessionHasErrorsIn('pricing', 'quote');
        $this->patch("$panel/fulfillment", [...$ship, 'delivery_reference' => 'QA-SHIP-POD'])->assertSessionHas('marketplace_saved');
        $this->patch("$panel/fulfillment", [...$ship, 'delivery_reference' => 'QA-SHIP-POD'])->assertSessionHas('marketplace_saved');
        $this->get("$panel?activity=shipment")->assertOk()->assertSee('Delivered')->assertSee('tracking event')->assertSee('QA-SHIP-POD');
        $this->assertSame(2, $db->selectOne("SELECT count(*) AS total FROM aviation.audit_log
            WHERE deal_id=? AND action='tracking_event'", [$deal])->total);
        Http::assertNothingSent();
    }
}
