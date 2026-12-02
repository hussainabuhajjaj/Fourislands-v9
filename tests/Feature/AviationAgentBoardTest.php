<?php

namespace Tests\Feature;

use App\Models\Admin;
use Illuminate\Database\ConnectionInterface;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\DB;
use Spatie\Permission\Middleware\PermissionMiddleware;
use Tests\TestCase;

class AviationAgentBoardTest extends TestCase
{
    use RefreshDatabase;

    public function test_board_shows_open_deals_and_decisions_waiting_for_the_operator(): void
    {
        $aviation = \Mockery::mock(ConnectionInterface::class);
        $aviation->shouldReceive('select')->with('SELECT * FROM aviation.panel_agent_board()')->once()->andReturn([(object) [
            'id' => 9, 'part_number' => 'TEST-PN-0001', 'buyer_company' => 'Synthetic Buyer', 'status' => 'rfq_sent',
            'last_action' => 'supplier_rfq_send_verified', 'last_actor' => 'admin:1', 'last_at' => '2026-12-01 15:27', 'pending_approvals' => 1,
        ]]);
        $aviation->shouldReceive('select')->with('SELECT * FROM aviation.panel_pending_approvals()')->once()->andReturn([(object) [
            'id' => 4, 'deal_id' => 9, 'part_number' => 'TEST-PN-0001', 'message_type' => 'intake_acknowledgement',
            'gmail_draft_id' => 'r-123', 'requested_at' => '2026-12-01 15:10',
        ]]);
        $aviation->shouldReceive('selectOne')->with('SELECT * FROM aviation.agent_control()')->once()->andReturn((object) ['mode' => 'shadow']);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->once()->andReturn($aviation);

        $this->actingAs($this->admin(), 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->get('/panel/aviation-deals/board')->assertOk()
            ->assertSee('Waiting for you (1)')->assertSee('Intake acknowledgement')
            ->assertSee('#drafts/r-123', false)->assertSee('/panel/aviation-deals/approvals/4/decide', false)
            ->assertSee('Supplier rfq send verified')->assertSee('Wait for supplier offers and follow up')
            ->assertSee('1 waiting')->assertSee('Agents are <strong>shadow</strong>', false);
    }

    public function test_operator_decision_is_recorded_once(): void
    {
        $aviation = \Mockery::mock(ConnectionInterface::class);
        $aviation->shouldReceive('selectOne')->with('SELECT aviation.decide_panel_approval(?, ?, ?) AS id', [4, 'approved', 'admin:7'])
            ->twice()->andReturn((object) ['id' => 4], (object) ['id' => null]);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->twice()->andReturn($aviation);
        $panel = $this->actingAs($this->admin(), 'admin')->withoutMiddleware(PermissionMiddleware::class);

        $panel->post('/panel/aviation-deals/approvals/4/decide', ['decision' => 'approved'])
            ->assertRedirect('/panel/aviation-deals/board')->assertSessionHas('agents_saved', 'Decision recorded: approved.');
        $panel->from('/panel/aviation-deals/board')->post('/panel/aviation-deals/approvals/4/decide', ['decision' => 'approved'])
            ->assertRedirect('/panel/aviation-deals/board')->assertSessionHasErrors('approval');
    }

    public function test_board_routes_require_the_aviation_permission(): void
    {
        foreach (['panel.aviation-deals.board', 'panel.aviation-deals.approvals.decide'] as $route) {
            $this->assertContains('permission:manage_aviation_deals,admin', app('router')->getRoutes()->getByName($route)->gatherMiddleware());
        }
        $this->post('/panel/aviation-deals/approvals/4/decide', ['decision' => 'send'])->assertRedirect(route('panel.showLogin'));
    }

    private function admin(): Admin
    {
        $admin = new Admin;
        $admin->id = 7;

        return $admin;
    }
}
