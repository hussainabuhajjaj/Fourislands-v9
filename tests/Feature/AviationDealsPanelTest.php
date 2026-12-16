<?php

namespace Tests\Feature;

use App\Models\Admin;
use Illuminate\Database\ConnectionInterface;
use Illuminate\Support\Facades\DB;
use Spatie\Permission\Middleware\PermissionMiddleware;
use Tests\TestCase;

class AviationDealsPanelTest extends TestCase
{
    public function test_panel_requests_gmail_draft_for_the_approved_deal_quote_only(): void
    {
        $webhook = 'http://127.0.0.1:5678/webhook/aviation-buyer-quote-draft';
        config([
            'aviation.gmail_draft_webhook_token' => 'fixture-webhook-token',
            'aviation.gmail_draft_webhook_url' => $webhook,
        ]);
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->once()->andReturn($db);
        $db->shouldReceive('selectOne')->with('SELECT * FROM aviation.panel_quote_document(?, ?)', [42, 81])
            ->once()->andReturn((object) ['invoice_ninja_quote_id' => 'fixtureQuote', 'client_id' => 'fixtureClient']);
        $db->shouldReceive('selectOne')->with('SELECT mode FROM aviation.agent_control()')
            ->once()->andReturn((object) ['mode' => 'draft']);
        \Illuminate\Support\Facades\Http::preventStrayRequests();
        \Illuminate\Support\Facades\Http::fake([
            $webhook => \Illuminate\Support\Facades\Http::response([], 202),
        ]);
        $admin = new Admin;
        $admin->id = 7;
        $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->post('/panel/aviation-deals/42/quotes/81/gmail-draft', ['quote_id' => 999])
            ->assertRedirect('/panel/aviation-deals/42')->assertSessionHas('marketplace_saved');
        \Illuminate\Support\Facades\Http::assertSent(fn ($request) => $request['quote_id'] === 81
            && $request->hasHeader('X-Fourislands-Draft-Token', 'fixture-webhook-token'));
    }

    public function test_quote_document_export_rejects_a_quote_outside_the_deal(): void
    {
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->once()->andReturn($db);
        $db->shouldReceive('selectOne')->with(
            'SELECT * FROM aviation.panel_quote_document(?, ?)', [42, 81]
        )->once()->andReturn(null);
        $admin = new Admin;
        $admin->id = 7;
        \Illuminate\Support\Facades\Http::fake();
        $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->from('/panel/aviation-deals/42')
            ->post('/panel/aviation-deals/42/quotes/81/document', ['client_id' => 'fixtureClient', 'currency_id' => '1'])
            ->assertRedirect('/panel/aviation-deals/42')->assertSessionHasErrorsIn('pricing', 'quote');
        \Illuminate\Support\Facades\Http::assertNothingSent();
    }

    public function test_panel_calculates_using_deal_and_offer_from_the_route(): void
    {
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->once()->andReturn($db);
        $db->shouldReceive('selectOne')->with('SELECT * FROM aviation.existing_customer_quote(?, ?)', [42, 'panel-qa'])
            ->once()->andReturn((object) [
                'id' => 81, 'version' => 1, 'supplier_quote_id' => 8, 'currency' => 'USD',
                'currency_places' => 2, 'exchange_rate_id' => null,
            ]);
        $admin = new Admin;
        $admin->id = 7;
        $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->post('/panel/aviation-deals/42/offers/8/price', [
                'deal_id' => 99, 'supplier_quote_id' => 98, 'request_key' => 'panel-qa',
                'quote_currency' => 'USD', 'currency_places' => '2',
            ])->assertRedirect('/panel/aviation-deals/42')->assertSessionHas('marketplace_saved');
    }

    public function test_supplier_reply_uses_the_url_rfq_and_preserves_review_flags(): void
    {
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->twice()->andReturn($db);
        $db->shouldReceive('selectOne')->with('SELECT * FROM aviation.panel_rfq_status(?, ?)', [42, 8])
            ->once()->andReturn((object) ['sent_at' => '2026-11-26 10:00:00+00', 'status' => 'sent']);
        $db->shouldReceive('selectOne')->with(
            'SELECT * FROM aviation.record_verified_supplier_quote(?, ?, ?, ?, CAST(? AS jsonb))',
            \Mockery::on(static function (array $input): bool {
                return array_slice($input, 0, 4) === [8, 'message123', 'thread123', 'supplier@example.test']
                    && in_array('validity', json_decode($input[4], true)['review_reasons'], true);
            }),
        )->once()->andReturn((object) ['quote_id' => 31, 'needs_review' => true]);
        $admin = new Admin;
        $admin->id = 7;
        $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->post('/panel/aviation-deals/42/rfqs/8/replies', [
                'rfq_id' => 99, 'gmail_id' => 'message123', 'thread_id' => 'thread123',
                'sender' => 'supplier@example.test', 'reply_text' => 'Unit price: USD 100.00',
            ])->assertRedirect('/panel/aviation-deals/42')
            ->assertSessionHas('marketplace_saved', 'Supplier offer recorded for review. Check its flags below.');
    }

    public function test_supplier_reply_requires_a_sent_rfq_on_the_same_deal(): void
    {
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->once()->andReturn($db);
        $db->shouldReceive('selectOne')->with(
            'SELECT * FROM aviation.panel_rfq_status(?, ?)', [42, 8]
        )->once()->andReturn(null);
        $admin = new Admin;
        $admin->id = 7;
        $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->from('/panel/aviation-deals/42')
            ->post('/panel/aviation-deals/42/rfqs/8/replies')
            ->assertRedirect('/panel/aviation-deals/42')->assertSessionHasErrorsIn('supplier', 'supplier');
    }

    public function test_unused_supplier_listing_can_be_removed_from_its_deal(): void
    {
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->once()->andReturn($db);
        $db->shouldReceive('selectOne')->with(
            "SELECT aviation.remove_panel_sourcing_record(?, ?, 'listing', ?) AS id", [42, 8, 'admin:7']
        )->once()->andReturn((object) ['id' => 8]);
        $admin = new Admin;
        $admin->id = 7;
        $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->delete('/panel/aviation-deals/42/suppliers/8')->assertRedirect('/panel/aviation-deals/42');
    }

    public function test_panel_creates_and_records_an_unsent_rfq_for_a_verified_vendor(): void
    {
        config(['aviation.invoice_ninja_origin' => 'https://new.fourislands.net', 'aviation.invoice_ninja_token' => 'fixture']);
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->times(3)->andReturn($db);
        $candidate = (object) ['supplier_email' => 'supplier@example.test', 'external_id' => null, 'export_in_progress' => false];
        $db->shouldReceive('selectOne')->with('SELECT * FROM aviation.panel_rfq_vendor(?, ?, NULL::text)', [42, 8])
            ->once()->andReturn($candidate);
        $db->shouldReceive('transaction')->once()->andReturnUsing(fn ($callback) => $callback());
        $db->shouldReceive('selectOne')->with('SELECT * FROM aviation.lock_panel_rfq_registration(?, ?)', [42, 8])
            ->once()->andReturn((object) ['email' => 'supplier@example.test']);
        $db->shouldReceive('selectOne')->with('SELECT * FROM aviation.panel_rfq_vendor(?, ?, ?)', [42, 8, 'fixtureVendor'])
            ->once()->andReturn($candidate);
        $db->shouldReceive('selectOne')->with('SELECT * FROM aviation.claim_supplier_rfq_export(?)', [8])
            ->once()->andReturn((object) [
                'external_id' => null, 'vendor_id' => 'fixtureVendor', 'rfq_number' => 'FI-RFQ-8',
                'part_number' => '204-012-104-005', 'quantity' => 4, 'requirements' => 'NE and CoC',
            ]);
        $db->shouldReceive('selectOne')->with('SELECT aviation.record_supplier_rfq_export(?, ?) AS id', [8, 'fixtureRfq'])
            ->once()->andReturn((object) ['id' => 8]);
        \Illuminate\Support\Facades\Http::preventStrayRequests();
        \Illuminate\Support\Facades\Http::fake([
            'https://new.fourislands.net/api/v1/vendors/fixtureVendor' => \Illuminate\Support\Facades\Http::response(['data' => [
                'id' => 'fixtureVendor', 'is_deleted' => false, 'archived_at' => 0,
                'contacts' => [['email' => 'supplier@example.test']],
            ]]),
            'https://new.fourislands.net/api/v1/rfqs' => \Illuminate\Support\Facades\Http::response(['data' => [
                'id' => 'fixtureRfq', 'vendor_id' => 'fixtureVendor', 'number' => 'FI-RFQ-8', 'status_id' => '1',
            ]]),
        ]);

        $admin = new Admin;
        $admin->id = 7;
        $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->post('/panel/aviation-deals/42/rfqs/8/export', ['vendor_id' => 'fixtureVendor'])
            ->assertRedirect('/panel/aviation-deals/42')->assertSessionHas('marketplace_saved');
        \Illuminate\Support\Facades\Http::assertSentCount(2);
    }

    public function test_panel_cannot_export_an_rfq_from_another_deal(): void
    {
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->once()->andReturn($db);
        $db->shouldReceive('selectOne')->with(
            'SELECT * FROM aviation.panel_rfq_vendor(?, ?, NULL::text)', [42, 8]
        )->once()->andReturn(null);

        $admin = new Admin;
        $admin->id = 7;
        \Illuminate\Support\Facades\Http::fake();
        $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->from('/panel/aviation-deals/42')
            ->post('/panel/aviation-deals/42/rfqs/8/export', ['vendor_id' => 'fixtureVendor'])
            ->assertRedirect('/panel/aviation-deals/42')->assertSessionHasErrorsIn('supplier', 'supplier');
        \Illuminate\Support\Facades\Http::assertNothingSent();
    }

    public function test_operator_sets_accepted_conditions_and_aog(): void
    {
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->once()->andReturn($db);
        $db->shouldReceive('selectOne')->with(
            'SELECT aviation.set_panel_deal_terms(?, CAST(? AS text[]), CAST(? AS boolean), ?) AS id',
            [42, '{NS,SV}', true, 'admin:7']
        )->once()->andReturn((object) ['id' => 42]);

        $admin = new Admin;
        $admin->id = 7;
        $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->patch('/panel/aviation-deals/42/terms', ['alternates' => ['NS', 'SV'], 'aog' => '1'])
            ->assertRedirect('/panel/aviation-deals/42');
    }

    public function test_operator_changes_a_deals_markup_and_the_waiting_quote_is_priced_again(): void
    {
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->andReturn($db);
        $db->shouldReceive('selectOne')->with('SELECT * FROM aviation.set_deal_markup(?, CAST(? AS numeric), ?)', [42, '25', 'admin:7'])
            ->once()->andReturn((object) ['id' => 42, 'quote_id' => 81, 'supplier_quote_id' => 8, 'currency' => 'USD',
                'currency_places' => 2, 'exchange_rate_id' => null]);
        $db->shouldReceive('selectOne')->with('SELECT * FROM aviation.existing_customer_quote(?, ?)', [42, 'markup-81'])->once()->andReturn(null);
        $db->shouldReceive('selectOne')->with(\Mockery::pattern('/quote_margin_input/'), [42, 8, 'USD', 2, null])->once()
            ->andReturn((object) ['payload' => json_encode(['unit_cost' => '1000', 'quantity' => 2, 'cost_currency' => 'USD',
                'quote_currency' => 'USD', 'currency_places' => 2, 'buyer_id' => 3, 'condition' => 'NE', 'aog' => false,
                'rules' => [['id' => 2, 'currency' => 'USD', 'margin_rate' => '0.25', 'min_cost' => '0', 'max_cost' => null,
                    'min_margin' => '0', 'handling_fee' => '0', 'freight_fee' => '0', 'buyer_id' => null, 'condition' => null, 'aog' => null]],
                'exchange_rate' => null])]);
        $db->shouldReceive('selectOne')->with(\Mockery::pattern('/record_customer_quote/'),
            \Mockery::on(fn ($values) => $values[2] === 'markup-81' && json_decode($values[3])->price === '2500.00'))
            ->once()->andReturn((object) ['id' => 82, 'version' => 2]);

        $admin = new Admin;
        $admin->id = 7;
        $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class);
        $this->patch('/panel/aviation-deals/42/markup', ['percent' => '25'])
            ->assertRedirect('/panel/aviation-deals/42')->assertSessionHas('marketplace_saved', 'Buyer quote version 2 is ready for review.');
        $this->patch('/panel/aviation-deals/42/markup', ['percent' => '10'])->assertSessionHasErrorsIn('markup', 'percent');
    }

    public function test_deal_terms_reject_unknown_conditions(): void
    {
        DB::partialMock()->shouldNotReceive('connection');
        $admin = new Admin;
        $admin->id = 7;
        $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->patch('/panel/aviation-deals/42/terms', ['alternates' => ['XX'], 'aog' => '0'])
            ->assertSessionHasErrorsIn('terms', 'alternates.0');
    }

    public function test_operator_can_add_a_supplier_listing_to_an_existing_deal(): void
    {
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->once()->andReturn($db);
        $db->shouldReceive('selectOne')->with(
            'SELECT aviation.record_deal_supplier_listing(?, ?, ?, ?, ?, ?) AS id',
            [42, 'Test Supplier', 'supplier@example.test', '204-012-104-005', 'NE', 4]
        )->once()->andReturn((object) ['id' => 8]);

        $admin = new Admin;
        $admin->id = 7;
        $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->post('/panel/aviation-deals/42/suppliers', [
                'company' => 'Test Supplier', 'email' => 'supplier@example.test',
                'part' => '204-012-104-005', 'condition' => 'NE', 'quantity' => 4,
            ])->assertRedirect('/panel/aviation-deals/42');
    }

    public function test_permission_editor_requires_role_management_access(): void
    {
        $routes = app('router')->getRoutes();
        foreach (['index', 'store', 'update', 'destroy'] as $action) {
            $this->assertContains(
                'permission:add_roles,admin',
                $routes->getByName('panel.permission.'.$action)->gatherMiddleware()
            );
        }
    }

    public function test_guest_cannot_access_marketplace_deals(): void
    {
        $this->get('/panel/aviation-deals')->assertRedirect(route('panel.showLogin'));
    }

    public function test_panel_saves_reviewed_marketplace_request_to_aviation(): void
    {
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->once()->andReturn($db);
        $db->shouldReceive('selectOne')->with(
            'SELECT aviation.create_marketplace_deal(?, ?, ?, ?, ?, ?, ?, ?) AS id',
            ['SM-42', 'Test Buyer', 'buyer@example.test', '204-012-104-005', 4, 'NE', 'CoC', 'admin:7']
        )->once()->andReturn((object) ['id' => 42]);

        $admin = new Admin;
        $admin->id = 7;
        $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->post('/panel/aviation-deals', [
                'reference' => 'SM-42', 'company' => 'Test Buyer', 'email' => 'buyer@example.test',
                'part' => '204-012-104-005', 'quantity' => 4, 'condition' => 'NE', 'certificates' => 'CoC',
            ])->assertRedirect('/panel/aviation-deals/42');
    }
}
