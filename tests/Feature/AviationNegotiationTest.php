<?php

namespace Tests\Feature;

use App\Models\Admin;
use Illuminate\Database\ConnectionInterface;
use Illuminate\Support\Facades\DB;
use Spatie\Permission\Middleware\PermissionMiddleware;
use Tests\TestCase;

class AviationNegotiationTest extends TestCase
{
    public function test_counter_offer_is_proposed_for_approval_and_bad_input_is_refused(): void
    {
        $aviation = \Mockery::mock(ConnectionInterface::class);
        $aviation->shouldReceive('selectOne')
            ->with('SELECT * FROM aviation.propose_negotiation(?, ?, CAST(? AS numeric), ?)', [9, 4, '1000.50', 'admin:7'])
            ->twice()->andReturn(
                (object) ['id' => 1, 'decision' => 'counter', 'proposed_price' => '1150.00', 'quote_id' => 12],
                (object) ['id' => null],
            );
        DB::partialMock()->shouldReceive('connection')->with('aviation')->twice()->andReturn($aviation);
        $admin = tap(new Admin, fn ($a) => $a->id = 7);
        $panel = $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class);

        $panel->post('/panel/aviation-deals/9/quotes/4/negotiate', ['buyer_offer' => '1000.50'])
            ->assertRedirect('/panel/aviation-deals/9')
            ->assertSessionHas('marketplace_saved', 'The offer is below cost + 15%. Counter-offer 1150.00 is ready for your approval.');
        $panel->from('/panel/aviation-deals/9')->post('/panel/aviation-deals/9/quotes/4/negotiate', ['buyer_offer' => '1000.50'])
            ->assertSessionHasErrors('quote', null, 'pricing');
        $panel->post('/panel/aviation-deals/9/quotes/4/negotiate', ['buyer_offer' => '1e3'])->assertSessionHasErrors('buyer_offer');
        $this->assertContains('permission:manage_aviation_deals,admin',
            app('router')->getRoutes()->getByName('panel.aviation-deals.quotes.negotiate')->gatherMiddleware());
    }

    public function test_operator_accepts_a_colleague_sender_once(): void
    {
        $aviation = \Mockery::mock(ConnectionInterface::class);
        $aviation->shouldReceive('selectOne')->with('SELECT aviation.accept_offer_sender(?, ?, ?) AS id', [10, 2, 'admin:7'])
            ->twice()->andReturn((object) ['id' => 2], (object) ['id' => null]);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->twice()->andReturn($aviation);
        $admin = tap(new Admin, fn ($a) => $a->id = 7);
        $panel = $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class);

        $panel->post('/panel/aviation-deals/10/offers/2/accept-sender')
            ->assertRedirect('/panel/aviation-deals/10')->assertSessionHas('marketplace_saved', 'Sender accepted for this offer.');
        $panel->from('/panel/aviation-deals/10')->post('/panel/aviation-deals/10/offers/2/accept-sender')
            ->assertSessionHasErrors('quote', null, 'pricing');
        $this->assertContains('permission:manage_aviation_deals,admin',
            app('router')->getRoutes()->getByName('panel.aviation-deals.offers.accept-sender')->gatherMiddleware());
    }
}
