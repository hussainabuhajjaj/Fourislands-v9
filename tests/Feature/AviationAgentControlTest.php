<?php

namespace Tests\Feature;

use App\Models\Admin;
use Illuminate\Database\ConnectionInterface;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Http;
use PHPUnit\Framework\Attributes\DataProvider;
use Spatie\Permission\Middleware\PermissionMiddleware;
use Tests\TestCase;

class AviationAgentControlTest extends TestCase
{
    public static function closedModes(): array
    {
        return [['paused'], ['shadow'], [null]];
    }

    #[DataProvider('closedModes')]
    public function test_agent_api_is_locked_unless_agents_are_in_draft_mode(?string $mode): void
    {
        config(['aviation.quote_token_sha256' => hash('sha256', 'fixture-token')]);
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->once()->andReturn($db);
        $db->shouldReceive('selectOne')->with('SELECT mode FROM aviation.agent_control()')
            ->once()->andReturn($mode === null ? null : (object) ['mode' => $mode]);

        $this->withToken('fixture-token')->postJson('/api/aviation/supplier-quotes', [])->assertStatus(423);
    }

    public function test_unauthenticated_agent_call_is_rejected_before_reading_the_control(): void
    {
        config(['aviation.quote_token_sha256' => hash('sha256', 'fixture-token')]);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->never();

        $this->withToken('wrong')->postJson('/api/aviation/supplier-quotes', [])->assertUnauthorized();
    }

    public function test_panel_blocks_gmail_draft_request_outside_draft_mode(): void
    {
        config(['aviation.gmail_draft_webhook_token' => 'fixture-webhook-token']);
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->once()->andReturn($db);
        $db->shouldReceive('selectOne')->with('SELECT * FROM aviation.panel_quote_document(?, ?)', [42, 81])
            ->once()->andReturn((object) ['invoice_ninja_quote_id' => 'fixtureQuote', 'client_id' => 'fixtureClient']);
        $db->shouldReceive('selectOne')->with('SELECT mode FROM aviation.agent_control()')
            ->once()->andReturn((object) ['mode' => 'shadow']);
        Http::preventStrayRequests();

        $this->actingAs($this->admin(), 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->from('/panel/aviation-deals/42')
            ->post('/panel/aviation-deals/42/quotes/81/gmail-draft')
            ->assertRedirect('/panel/aviation-deals/42')->assertSessionHasErrorsIn('pricing', 'quote');
        Http::assertNothingSent();
    }

    public function test_panel_changes_agent_mode_as_the_signed_in_admin(): void
    {
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->once()->andReturn($db);
        $db->shouldReceive('selectOne')->with('SELECT aviation.set_agent_control(?, ?, ?) AS mode', ['shadow', 'reviewer@example.test', 'admin:7'])
            ->once()->andReturn((object) ['mode' => 'shadow']);

        $this->actingAs($this->admin(), 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->patch('/panel/aviation-deals/agent-control', ['mode' => 'shadow', 'reviewer_email' => 'reviewer@example.test'])
            ->assertRedirect('/panel/aviation-deals')->assertSessionHas('agents_saved', 'Agents are now shadow.');
    }

    public function test_panel_rejects_unknown_agent_mode_without_touching_the_database(): void
    {
        DB::partialMock()->shouldReceive('connection')->with('aviation')->never();

        $this->actingAs($this->admin(), 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->from('/panel/aviation-deals')
            ->patch('/panel/aviation-deals/agent-control', ['mode' => 'send'])
            ->assertRedirect('/panel/aviation-deals')->assertSessionHasErrorsIn('agents', 'mode');
    }

    public function test_agent_control_route_requires_the_aviation_permission(): void
    {
        $this->assertContains(
            'permission:manage_aviation_deals,admin',
            app('router')->getRoutes()->getByName('panel.aviation-deals.agent-control.update')->gatherMiddleware()
        );
    }

    private function admin(): Admin
    {
        $admin = new Admin;
        $admin->id = 7;

        return $admin;
    }
}
