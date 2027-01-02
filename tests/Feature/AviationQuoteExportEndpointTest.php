<?php

namespace Tests\Feature;

use Illuminate\Database\ConnectionInterface;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Http;
use App\Http\Middleware\RequireAviationAgentDraftMode;
use Tests\TestCase;

class AviationQuoteExportEndpointTest extends TestCase
{
    protected function setUp(): void
    {
        parent::setUp();
        // Agent mode is covered by AviationAgentControlTest.
        $this->withoutMiddleware(RequireAviationAgentDraftMode::class);
    }

    public function test_retries_failed_pdf_download_without_recreating_quote_and_reuses_saved_draft(): void
    {
        $origin = 'https://new.fourislands.net';
        config([
            'aviation.quote_token_sha256' => hash('sha256', 'fixture-token'),
            'aviation.invoice_ninja_origin' => $origin,
            'aviation.invoice_ninja_token' => 'fixture-ninja-token',
        ]);
        $row = [
            'quote_number' => 'FI-8-V2', 'buyer_email' => 'buyer@example.test',
            'part_number' => 'TEST-123', 'quantity' => 2, 'condition' => 'OH', 'price' => '327.82',
            'client_id' => 'fixtureClient', 'currency_id' => '1',
            'invoice_ninja_quote_id' => null, 'gmail_draft_id' => null,
        ];

        $database = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->times(4)->andReturn($database);
        $database->shouldReceive('selectOne')->with('SELECT * FROM aviation.customer_quote_export_input(?)', [9])
            ->times(3)->andReturn((object) $row, (object) [...$row, 'invoice_ninja_quote_id' => 'fixtureQuote'],
                (object) [...$row, 'invoice_ninja_quote_id' => 'fixtureQuote', 'gmail_draft_id' => 'r-fixture']);
        $database->shouldReceive('selectOne')->with('SELECT id FROM aviation.claim_customer_quote_export(?)', [9])
            ->once()->andReturn((object) ['id' => 9]);
        $database->shouldReceive('selectOne')->with('SELECT aviation.record_customer_quote_export(?, ?) AS id', [9, 'fixtureQuote'])
            ->once()->andReturn((object) ['id' => 9]);
        $database->shouldReceive('selectOne')->with('SELECT signature FROM aviation.agent_control()')
            ->once()->andReturn((object) ['signature' => "Regards,\nFour Islands Sales"]);
        $database->shouldReceive('selectOne')->with('SELECT aviation.claim_customer_quote_gmail(?) AS claimed', [9])
            ->once()->andReturn((object) ['claimed' => true]);
        $database->shouldReceive('selectOne')->with('SELECT aviation.record_customer_quote_gmail(?, ?) AS id', [9, 'r-fixture'])
            ->once()->andReturn((object) ['id' => 9]);

        Http::preventStrayRequests();
        $quote = ['data' => [
            'id' => 'fixtureQuote', 'client_id' => 'fixtureClient', 'number' => 'FI-8-V2',
            'amount' => '327.82', 'status_id' => '1', 'invitations' => [['key' => 'fixtureInvitation']],
        ]];
        Http::fake([
            $origin.'/api/v1/clients/fixtureClient' => Http::response(['data' => [
                'id' => 'fixtureClient', 'is_deleted' => false, 'archived_at' => 0,
                'settings' => ['currency_id' => '1'], 'contacts' => [['email' => 'buyer@example.test']],
            ]]),
            $origin.'/api/v1/quotes' => Http::response($quote),
            $origin.'/api/v1/quotes/fixtureQuote' => Http::response($quote),
            $origin.'/api/v1/quote/fixtureInvitation/download' => Http::sequence()->push('', 503)->push("%PDF-1.7\nfixture"),
        ]);

        $export = '/api/aviation/quotes/9/export';
        $this->withToken('fixture-token')->postJson($export)->assertStatus(502);
        $this->withToken('fixture-token')->postJson($export)->assertOk()
            ->assertJsonPath('quote_id', 9)->assertJsonStructure(['gmail' => ['message' => ['raw']]]);
        $this->withToken('fixture-token')->postJson('/api/aviation/quotes/9/gmail-draft', ['gmail_draft_id' => 'r-fixture'])
            ->assertOk()->assertJsonPath('gmail_draft_id', 'r-fixture');
        $this->withToken('fixture-token')->postJson($export)->assertOk()
            ->assertExactJson(['quote_id' => 9, 'gmail_draft_id' => 'r-fixture']);
        Http::assertSentCount(6);
        $created = Http::recorded(fn ($request) => $request->url() === $origin.'/api/v1/quotes');
        $this->assertCount(1, $created);
        $this->assertSame('Supply 2 unit(s) of TEST-123 in OH condition.', $created->first()[0]->data()['line_items'][0]['notes']);
    }

    public function test_marks_the_emailed_quote_sent_in_invoice_ninja_without_an_invoice_ninja_email(): void
    {
        $origin = 'https://new.fourislands.net';
        config(['aviation.quote_token_sha256' => hash('sha256', 'fixture-token'),
            'aviation.invoice_ninja_origin' => $origin, 'aviation.invoice_ninja_token' => 'fixture-ninja-token']);
        $database = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->andReturn($database);
        $database->shouldReceive('selectOne')->with('SELECT * FROM aviation.customer_quote_to_mark_sent(?)', [9])
            ->twice()->andReturn((object) ['invoice_ninja_quote_id' => 'fixtureQuote', 'client_id' => 'fixtureClient',
                'quote_number' => 'FI-8-V2', 'price' => '327.82'], null);
        $database->shouldReceive('selectOne')->with('SELECT aviation.record_customer_quote_marked_sent(?) AS id', [9])
            ->once()->andReturn((object) ['id' => 9]);

        Http::preventStrayRequests();
        $quote = ['id' => 'fixtureQuote', 'client_id' => 'fixtureClient', 'number' => 'FI-8-V2', 'amount' => '327.82', 'status_id' => '1'];
        Http::fake([
            $origin.'/api/v1/quotes/bulk' => Http::response(['data' => []]),
            $origin.'/api/v1/quotes/fixtureQuote' => Http::sequence()->push(['data' => $quote])->push(['data' => [...$quote, 'status_id' => '2']]),
        ]);

        $this->withToken('fixture-token')->postJson('/api/aviation/quotes/9/mark-sent')->assertOk()->assertJsonPath('sent', true);
        $this->withToken('fixture-token')->postJson('/api/aviation/quotes/9/mark-sent')->assertStatus(409);
        $this->postJson('/api/aviation/quotes/9/mark-sent', [], ['Authorization' => 'Bearer wrong'])->assertUnauthorized();
        Http::assertSent(fn ($request) => $request->url() === $origin.'/api/v1/quotes/bulk'
            && $request->data() === ['action' => 'mark_sent', 'ids' => ['fixtureQuote']]);
    }

    public function test_first_quote_for_a_buyer_maps_the_client_and_an_unapproved_quote_is_refused(): void
    {
        $origin = 'https://new.fourislands.net';
        config(['aviation.quote_token_sha256' => hash('sha256', 'fixture-token'),
            'aviation.invoice_ninja_origin' => $origin, 'aviation.invoice_ninja_token' => 'fixture-ninja-token']);
        $database = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->andReturn($database);
        $database->shouldReceive('selectOne')->with('SELECT * FROM aviation.customer_quote_export_input(?)', [9])->once()->andReturn(null);
        $database->shouldReceive('selectOne')->with('SELECT * FROM aviation.approved_quote_target(?)', [9])
            ->once()->andReturn((object) ['deal_id' => 8, 'currency' => 'USD']);
        // map_panel_quote_client returns nothing unless an operator approved the quote.
        $database->shouldReceive('selectOne')->with('SELECT aviation.map_panel_quote_client(?, ?, ?, ?) AS id', [8, 9, null, '1'])
            ->once()->andReturn(null);
        Http::preventStrayRequests();
        Http::fake([$origin.'/api/v1/statics*' => Http::response(['currencies' => [['id' => '1', 'code' => 'USD']]])]);

        $this->withToken('fixture-token')->postJson('/api/aviation/quotes/9/export')->assertUnprocessable();
    }
}
