<?php

namespace Tests\Feature;

use Illuminate\Database\ConnectionInterface;
use Illuminate\Http\Client\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Http;
use PHPUnit\Framework\Attributes\DataProvider;
use App\Http\Middleware\RequireAviationAgentDraftMode;
use Tests\TestCase;

final class AviationSupplierRfqEndpointTest extends TestCase
{
    protected function setUp(): void
    {
        parent::setUp();
        // Agent mode is covered by AviationAgentControlTest.
        $this->withoutMiddleware(RequireAviationAgentDraftMode::class);
    }

    public static function vendorMappings(): array
    {
        return ['new vendor' => [null], 'mapped vendor' => ['fixtureVendor']];
    }

    #[DataProvider('vendorMappings')]
    public function test_agent_exports_reviewed_rfq_and_reuses_its_draft(?string $mappedVendor): void
    {
        $origin = 'https://invoice.example.test';
        config([
            'aviation.quote_token_sha256' => hash('sha256', 'fixture-token'),
            'aviation.invoice_ninja_origin' => $origin,
            'aviation.invoice_ninja_token' => 'fixture-ninja',
        ]);
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->andReturn($db);
        $db->shouldReceive('selectOne')->with('SELECT * FROM aviation.panel_rfq_vendor(?, ?, NULL::text)', [42, 8])
            ->twice()->andReturn(
                (object) ['export_in_progress' => false, 'external_id' => null],
                (object) ['export_in_progress' => false, 'external_id' => 'fixtureRfq'],
            );
        $db->shouldReceive('transaction')->once()->andReturnUsing(fn ($callback) => $callback());
        $db->shouldReceive('selectOne')->with('SELECT * FROM aviation.lock_panel_rfq_registration(?, ?)', [42, 8])
            ->once()->andReturn((object) ['company' => 'Fixture Supplier', 'email' => 'supplier@example.test', 'vendor_id' => $mappedVendor]);
        $db->shouldReceive('selectOne')->with('SELECT * FROM aviation.panel_rfq_vendor(?, ?, ?)', [42, 8, 'fixtureVendor'])
            ->once()->andReturn((object) ['supplier_email' => 'supplier@example.test']);
        $db->shouldReceive('selectOne')->with('SELECT * FROM aviation.claim_supplier_rfq_export(?)', [8])
            ->twice()->andReturn((object) [
                'external_id' => null, 'vendor_id' => 'fixtureVendor', 'rfq_number' => 'FI-RFQ-8',
                'part_number' => '204-012-104-005', 'quantity' => 4, 'requirements' => 'NE and CoC',
            ], (object) ['external_id' => 'fixtureRfq']);
        $db->shouldReceive('selectOne')->with('SELECT aviation.record_supplier_rfq_export(?, ?) AS id', [8, 'fixtureRfq'])
            ->once()->andReturn((object) ['id' => 8]);

        Http::preventStrayRequests();
        Http::fake([
            "$origin/api/v1/vendors?*" => Http::response(['data' => []]),
            "$origin/api/v1/vendors" => Http::response(['data' => ['id' => 'fixtureVendor']]),
            "$origin/api/v1/vendors/fixtureVendor" => Http::response(['data' => [
                'id' => 'fixtureVendor', 'is_deleted' => false, 'archived_at' => 0,
                'contacts' => [['email' => 'supplier@example.test']],
            ]]),
            "$origin/api/v1/rfqs" => Http::response(['data' => [
                'id' => 'fixtureRfq', 'vendor_id' => 'fixtureVendor', 'number' => 'FI-RFQ-8', 'status_id' => '1',
            ]]),
            "$origin/api/v1/rfqs/fixtureRfq/download" => Http::response('%PDF-1.7 fixture', 200, ['Content-Type' => 'application/pdf']),
        ]);

        $this->withToken('fixture-token')->postJson('/api/aviation/supplier-rfqs/8/export', ['deal_id' => 42])
            ->assertOk()->assertExactJson(['rfq_id' => 8, 'invoice_ninja_rfq_id' => 'fixtureRfq']);
        // The RFQ agent asks for the PDF to attach; a retry reuses the same Invoice Ninja RFQ.
        $this->withToken('fixture-token')->postJson('/api/aviation/supplier-rfqs/8/export', ['deal_id' => 42, 'with_pdf' => true])
            ->assertOk()->assertExactJson(['rfq_id' => 8, 'invoice_ninja_rfq_id' => 'fixtureRfq',
                'pdf' => base64_encode('%PDF-1.7 fixture')]);
        Http::assertSentCount($mappedVendor === null ? 6 : 3);
        if ($mappedVendor === null) {
            Http::assertSent(fn (Request $request) => $request->method() === 'POST'
                && $request->url() === "$origin/api/v1/vendors"
                && $request['contacts'] === [['email' => 'supplier@example.test', 'send_email' => false]]);
        }
        Http::assertSent(fn (Request $request) => $request->method() === 'POST'
            && $request->url() === "$origin/api/v1/rfqs" && $request['status_id'] === 1);
    }

    public function test_agent_cannot_register_vendor_for_an_rfq_on_another_deal(): void
    {
        config(['aviation.quote_token_sha256' => hash('sha256', 'fixture-token')]);
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->once()->andReturn($db);
        $db->shouldReceive('selectOne')->with('SELECT * FROM aviation.panel_rfq_vendor(?, ?, NULL::text)', [43, 8])
            ->once()->andReturn(null);
        Http::fake();

        $this->withToken('fixture-token')->postJson('/api/aviation/supplier-rfqs/8/export', ['deal_id' => 43])
            ->assertConflict();
        Http::assertNothingSent();
    }
}
