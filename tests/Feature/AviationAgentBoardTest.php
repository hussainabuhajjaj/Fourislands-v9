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
            'next_step' => null,
        ], (object) [
            'id' => 10, 'part_number' => 'TEST-PN-0002', 'buyer_company' => 'Synthetic Buyer', 'status' => 'quoted',
            'last_action' => 'buyer_target_waived', 'last_actor' => 'agent:supplier_finder', 'last_at' => '2026-12-02 10:00',
            'pending_approvals' => 0, 'next_step' => 'Buyer: answer our best price; the agent closes the deal as lost after 7 days without a reply',
        ], (object) [
            'id' => 11, 'part_number' => 'TEST-PN-0003', 'buyer_company' => 'Synthetic Buyer', 'status' => 'needs_review',
            'last_action' => null, 'last_actor' => null, 'last_at' => null, 'pending_approvals' => 0, 'next_step' => null,
        ]]);
        $aviation->shouldReceive('select')->with('SELECT * FROM aviation.panel_pending_approvals()')->once()->andReturn([(object) [
            'id' => 4, 'deal_id' => 9, 'part_number' => 'TEST-PN-0001', 'message_type' => 'intake_acknowledgement',
            'gmail_draft_id' => 'r-123', 'requested_at' => '2026-12-01 15:10',
        ]]);
        $aviation->shouldReceive('selectOne')->with('SELECT * FROM aviation.agent_control()')->once()->andReturn((object) ['mode' => 'shadow']);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->once()->andReturn($aviation);

        $this->actingAs($this->admin(), 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->get('/panel/aviation-deals/board')->assertOk()
            ->assertSee('Waiting for you (2)')->assertSee('Intake acknowledgement')
            ->assertSeeInOrder(['review the request details', 'TEST-PN-0003', 'Deal #11 · Needs your review', 'Open deal'])
            ->assertSee('#drafts/r-123', false)->assertSee('/panel/aviation-deals/approvals/4/decide', false)
            ->assertSee('Supplier rfq send verified')->assertSee('Wait for supplier offers and follow up')
            ->assertSee('Buyer: answer our best price')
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

    public function test_reports_page_shows_the_chosen_period(): void
    {
        $report = [
            'period' => 'week', 'from' => '2026-11-30 00:00:00+00', 'to' => '2026-12-07 00:00:00+00',
            'deals' => ['new' => [['id' => 10, 'part' => '1221235-17', 'buyer' => 'AOG Global', 'status' => 'rfq_sent']],
                'status_changes' => ['rfq_sent' => 1], 'won' => 0, 'lost' => 0, 'open_by_status' => ['rfq_sent' => 1], 'stuck' => []],
            'suppliers' => ['rfqs_sent' => 5, 'rfqs_answered' => 1, 'declined' => 0, 'suggested' => 3, 'no_reply_3_days' => 4,
                'offers' => [['deal_id' => 10, 'supplier' => 'Multiflight', 'price' => 8695, 'currency' => 'USD', 'condition' => 'NE', 'lead_time_days' => 90]]],
            'money' => ['quotes_sent' => [], 'orders_won' => [], 'open_supplier_purchases' => 0],
            'agents' => ['actions' => ['agent:supplier-replies' => 2], 'drafts_made' => ['supplier_follow_up' => 2], 'messages_sent' => 0,
                'pending_approvals' => 1, 'problem_count' => 1, 'problems' => [['occurred_at' => '2026-12-07 15:09', 'deal_id' => null,
                    'actor' => 'n8n:Aviation Intake', 'action' => 'workflow_error', 'note' => 'Get Message: Gmail returned 401']]],
        ];
        $aviation = \Mockery::mock(ConnectionInterface::class);
        $aviation->shouldReceive('selectOne')->with('SELECT aviation.agent_report(?) AS report', ['week'])->once()
            ->andReturn((object) ['report' => json_encode($report)]);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->once()->andReturn($aviation);

        \Illuminate\Support\Facades\Gate::before(fn ($user, $ability) => $ability === 'manage_aviation_deals' ?: null);

        $page = $this->actingAs($this->admin(), 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->get('/panel/aviation-deals/reports?period=week')->assertOk()
            ->assertSee('Agent report · Last 7 days')->assertSee('Multiflight')->assertSee('USD 8,695.00')
            ->assertSee('Workflow error')->assertSee('Get Message: Gmail returned 401')->assertSee('Supplier follow up: 2')
            ->assertSee('30 Nov 2026, 00:00')  // shown in UTC
            ->assertSeeInOrder(['title="Reports"', 'aria-current="page"'], false);
        $this->assertStringContainsString('title="Reports"  aria-current="page"', $page->getContent());
        $this->assertStringNotContainsString('title="Deals"  aria-current="page"', $page->getContent(), 'Deals is not marked current');
    }

    public function test_board_routes_require_the_aviation_permission(): void
    {
        foreach (['panel.aviation-deals.board', 'panel.aviation-deals.reports', 'panel.aviation-deals.approvals.decide'] as $route) {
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

    public function test_the_deal_page_shows_the_same_next_step_as_the_board(): void
    {
        $db = \Mockery::mock(\Illuminate\Database\ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->andReturn($db);
        $db->shouldReceive('selectOne')->andReturnUsing(fn ($sql) => match (true) {
            str_contains($sql, 'panel_deals(') => (object) ['id' => 28, 'part_number' => '23700-7', 'buyer_company' => 'Fixture Buyer',
                'buyer_email' => 'buyer@example.test', 'quantity' => 1, 'condition' => 'NE', 'status' => 'rfq_sent', 'certificates' => '',
                'source' => 'fixture', 'reference' => 'r-28'],
            str_contains($sql, 'panel_agent_board()') => (object) ['next_step' => 'You: check the flagged message (last action)'],
            default => null,
        });
        $db->shouldReceive('select')->andReturn([]);
        $admin = new Admin;
        $admin->id = 7;
        $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class)->get('/panel/aviation-deals/28')->assertOk()
            ->assertSee('You: check the flagged message (last action)')->assertDontSee('Wait for supplier offers and follow up');
    }

    public function test_a_blocked_quote_shows_its_reason_instead_of_the_approve_button(): void
    {
        $quote = fn (int $id, ?string $blocked) => (object) ['id' => $id, 'version' => $id, 'currency' => 'USD', 'cost' => '12100.00', 'price' => '15730.00',
            'margin' => '3630.00', 'status' => 'draft', 'export_approved_at' => null, 'invoice_ninja_quote_id' => null, 'gmail_draft_id' => null, 'blocked' => $blocked];
        $db = \Mockery::mock(ConnectionInterface::class);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->andReturn($db);
        $db->shouldReceive('selectOne')->andReturnUsing(fn ($sql) => match (true) {
            str_contains($sql, 'panel_deals(') => (object) ['id' => 16, 'part_number' => '5080-107', 'buyer_company' => 'Fixture Buyer',
                'buyer_email' => 'buyer@example.test', 'quantity' => 1, 'condition' => 'AR', 'status' => 'quotes_received', 'certificates' => '',
                'source' => 'fixture', 'reference' => 'r-16'],
            str_contains($sql, 'panel_quote_block(') => (object) ['reason' => 'The supplier offers condition OH.'],
            default => null,
        });
        $db->shouldReceive('select')->andReturnUsing(fn ($sql) => match (true) {
            str_contains($sql, 'panel_buyer_quotes(') => [$quote(2, null), $quote(1, 'The supplier offers condition OH.')],
            str_contains($sql, 'panel_supplier_leads(') => [(object) ['company' => 'Lead <Co>', 'source_url' => 'https://lead.test/p',
                'website' => 'lead.test', 'reason' => 'no sales email on the company website']],
            default => [],
        });
        $admin = new Admin;
        $admin->id = 7;
        $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class);

        $this->get('/panel/aviation-deals/16')->assertOk()->assertSee('Cannot be approved yet. The supplier offers condition OH.')
            ->assertSee('Approve V2 and send to buyer')->assertDontSee('Approve V1 and send to buyer')->assertSee('Accepted conditions and urgency')
            ->assertSee('Find more suppliers')->assertSee('Lead <Co>')->assertSee('href="https://lead.test/p"', false);
        $this->post(route('panel.aviation-deals.quotes.approve', [16, 1]))
            ->assertSessionHasErrorsIn('pricing', ['quote' => 'This version cannot be approved. The supplier offers condition OH.']);
    }
}
