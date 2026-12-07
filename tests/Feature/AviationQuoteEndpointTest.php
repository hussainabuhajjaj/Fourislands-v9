<?php

namespace Tests\Feature;

use Illuminate\Support\Facades\DB;
use App\Http\Middleware\RequireAviationAgentDraftMode;
use Tests\TestCase;

class AviationQuoteEndpointTest extends TestCase
{
    protected function setUp(): void
    {
        parent::setUp();
        // Agent mode is covered by AviationAgentControlTest.
        $this->withoutMiddleware(RequireAviationAgentDraftMode::class);
    }

    private const PATH = '/api/aviation/quotes';

    public function test_endpoint_is_disabled_until_an_operator_sets_a_token_hash(): void
    {
        config(['aviation.quote_token_sha256' => '']);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->never();

        $this->postJson(self::PATH)->assertNotFound();
    }

    public function test_endpoint_requires_the_correct_bearer_token_before_database_access(): void
    {
        config(['aviation.quote_token_sha256' => hash('sha256', 'fixture-token')]);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->never();

        $this->withToken('invalid-fixture')->postJson(self::PATH)->assertUnauthorized();
        $this->withToken('fixture-token')->postJson(self::PATH)->assertUnprocessable();
    }

    public function test_existing_quote_is_returned_without_recalculating_and_mismatched_replay_is_rejected(): void
    {
        config(['aviation.quote_token_sha256' => hash('sha256', 'fixture-token')]);
        $input = [
            'deal_id' => 8, 'supplier_quote_id' => 3, 'request_key' => 'stored-draft',
            'quote_currency' => 'USD', 'currency_places' => 2, 'exchange_rate_id' => 4,
        ];
        $query = 'SELECT * FROM aviation.existing_customer_quote(?, ?)';
        $stored = (object) [
            'id' => 5, 'version' => 1, 'currency' => 'USD', 'currency_places' => 2,
            'supplier_quote_id' => 3, 'exchange_rate_id' => 4, 'price' => '327.82',
        ];
        DB::partialMock()->shouldReceive('connection')->with('aviation')->twice()->andReturnSelf();
        DB::shouldReceive('selectOne')->with($query, [8, 'stored-draft'])->twice()->andReturn($stored);

        $this->withToken('fixture-token')->postJson(self::PATH, $input)
            ->assertOk()->assertJsonPath('id', 5)->assertJsonPath('price', '327.82');
        $this->withToken('fixture-token')->postJson(self::PATH, [...$input, 'currency_places' => 3])
            ->assertConflict();
    }
}
