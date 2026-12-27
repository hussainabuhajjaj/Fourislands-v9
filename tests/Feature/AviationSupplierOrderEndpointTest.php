<?php

namespace Tests\Feature;

use App\Http\Middleware\RequireAviationAgentDraftMode;
use Illuminate\Database\ConnectionInterface;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Http;
use Tests\TestCase;

final class AviationSupplierOrderEndpointTest extends TestCase
{
    private ConnectionInterface $db;

    protected function setUp(): void
    {
        parent::setUp();
        $this->withoutMiddleware(RequireAviationAgentDraftMode::class);
        config([
            'aviation.quote_token_sha256' => hash('sha256', 'fixture-token'),
            'aviation.invoice_ninja_origin' => 'https://invoice.example.test',
            'aviation.invoice_ninja_token' => 'fixture-ninja',
            'aviation.gmail_sender' => 'sales@example.test',
        ]);
        $this->db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->andReturn($this->db);
        Http::preventStrayRequests();
    }

    private function order(array $values = []): object
    {
        return (object) ($values + ['deal_id' => 42, 'supplier_name' => 'Fixture Supplier', 'supplier_email' => 'supplier@example.test',
            'currency' => 'USD', 'vendor_id' => 'fixtureVendor', 'purchase_order_id' => null, 'approved' => false, 'number' => 'FI-SPO-5',
            'rfq_id' => 8, 'part_number' => '23700-7', 'quantity' => 2, 'unit_cost' => '100.00', 'condition' => 'OH', 'certificates' => '8130-3']);
    }

    public function test_agent_issues_a_routine_supplier_order_with_its_email(): void
    {
        $this->db->shouldReceive('selectOne')->with('SELECT * FROM aviation.agent_supplier_order(?)', [5])->once()->andReturn($this->order());
        $this->db->shouldReceive('selectOne')->with('SELECT aviation.approve_panel_supplier_purchase(?, ?, ?, ?, ?) AS id',
            [42, 5, 'fixtureVendor', '1', 'agent:auto'])->once()->andReturn((object) ['id' => 5]);
        $this->db->shouldReceive('selectOne')->with('SELECT * FROM aviation.claim_supplier_purchase_export(?)', [5])->once()
            ->andReturn((object) ['external_id' => null, 'vendor_id' => 'fixtureVendor', 'purchase_number' => 'FI-SPO-5', 'currency_id' => '1',
                'part_number' => '23700-7', 'quantity' => 2, 'unit_cost' => '100.00']);
        $this->db->shouldReceive('selectOne')->with('SELECT aviation.record_supplier_purchase_export(?, ?) AS id', [5, 'fixturePo'])
            ->once()->andReturn((object) ['id' => 5]);
        $this->db->shouldReceive('selectOne')->with('SELECT signature FROM aviation.agent_control()')->once()->andReturn((object) ['signature' => 'Sales']);
        $api = 'https://invoice.example.test/api/v1';
        Http::fake([
            "$api/statics" => Http::response(['currencies' => [['id' => '1', 'code' => 'USD']]]),
            "$api/vendors/fixtureVendor" => Http::response(['data' => ['id' => 'fixtureVendor', 'number' => 'FI-VENDOR-x', 'currency_id' => '1',
                'is_deleted' => false, 'archived_at' => 0, 'contacts' => [['email' => 'supplier@example.test']]]]),
            "$api/purchase_orders" => Http::response(['data' => ['id' => 'fixturePo', 'vendor_id' => 'fixtureVendor', 'number' => 'FI-SPO-5',
                'currency_id' => '1', 'status_id' => '1', 'amount' => 200]]),
            "$api/purchase_orders/fixturePo/download" => Http::response('%PDF-1.7 fixture', 200, ['Content-Type' => 'application/pdf']),
        ]);

        $raw = $this->withToken('fixture-token')->postJson('/api/aviation/supplier-purchases/5/issue')->assertOk()
            ->assertJsonPath('supplier_purchase_id', 5)->json('gmail.message.raw');
        $email = quoted_printable_decode(base64_decode(strtr($raw, '-_', '+/')));
        $this->assertStringContainsString('To: supplier@example.test', $email);
        $this->assertStringContainsString('Purchase order FI-SPO-5, RFQ 8 - 23700-7', $email);
        $this->assertStringContainsString('quantity 2, condition OH, at USD 100.00 each', $email);
    }

    public function test_an_order_that_is_not_routine_creates_nothing(): void
    {
        $this->db->shouldReceive('selectOne')->with('SELECT * FROM aviation.agent_supplier_order(?)', [5])->once()->andReturn(null);
        $this->withToken('fixture-token')->postJson('/api/aviation/supplier-purchases/5/issue')->assertStatus(409);
        $this->withToken('wrong')->postJson('/api/aviation/supplier-purchases/5/issue')->assertUnauthorized();
        Http::assertNothingSent();
    }
}
