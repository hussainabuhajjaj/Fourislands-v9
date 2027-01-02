<?php

namespace Tests\Feature;

use App\Models\Admin;
use Illuminate\Database\ConnectionInterface;
use Illuminate\Support\Facades\DB;
use Spatie\Permission\Middleware\PermissionMiddleware;
use Tests\TestCase;

class AviationSupplierFinderTest extends TestCase
{
    public function test_declines_and_supplier_searches_are_recorded_as_the_admin(): void
    {
        $aviation = \Mockery::mock(ConnectionInterface::class);
        $aviation->shouldReceive('selectOne')
            ->with('SELECT aviation.record_panel_rfq_decline(?, ?, ?, ?) AS id', [10, 7, 'out_of_stock', 'admin:3'])
            ->twice()->andReturn((object) ['id' => 7], (object) ['id' => null]);
        $aviation->shouldReceive('selectOne')
            ->with('SELECT aviation.request_supplier_search(?, ?) AS id', [10, 'admin:3'])
            ->twice()->andReturn((object) ['id' => 4], (object) ['id' => null]);
        $aviation->shouldReceive('selectOne')
            ->with('SELECT aviation.close_deal_lost(?, ?, ?) AS id', [10, 'buyer declined our price', 'admin:3'])
            ->twice()->andReturn((object) ['id' => 10], (object) ['id' => null]);
        $aviation->shouldReceive('selectOne')
            ->with('SELECT aviation.set_deal_buyer_email(?, ?, ?) AS id', [10, 'buyer@fero.test', 'admin:3'])
            ->twice()->andReturn((object) ['id' => 10], (object) ['id' => null]);
        $aviation->shouldReceive('selectOne')
            ->with('SELECT aviation.retry_failed_send(?, ?) AS id', [14, 'admin:3'])
            ->twice()->andReturn((object) ['id' => 14], (object) ['id' => null]);
        DB::partialMock()->shouldReceive('connection')->with('aviation')->times(10)->andReturn($aviation);
        $admin = tap(new Admin, fn ($a) => $a->id = 3);
        $panel = $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class)->from('/panel/aviation-deals/10');

        $panel->post('/panel/aviation-deals/10/rfqs/7/decline', ['outcome' => 'out_of_stock'])
            ->assertRedirect('/panel/aviation-deals/10')->assertSessionHasNoErrors();
        $panel->post('/panel/aviation-deals/10/rfqs/7/decline', ['outcome' => 'out_of_stock'])
            ->assertSessionHasErrors('supplier', null, 'supplier');
        $panel->post('/panel/aviation-deals/10/rfqs/7/decline', ['outcome' => 'sold'])->assertSessionHasErrors('outcome');

        $panel->post('/panel/aviation-deals/10/supplier-search')->assertRedirect('/panel/aviation-deals/10')
            ->assertSessionHas('marketplace_saved');
        $panel->post('/panel/aviation-deals/10/supplier-search')->assertSessionHasErrors('supplier', null, 'supplier');

        $panel->post('/panel/aviation-deals/10/close', ['reason' => 'buyer declined our price'])
            ->assertRedirect('/panel/aviation-deals/10')->assertSessionHas('marketplace_saved', 'Deal #10 closed as lost.');
        $panel->post('/panel/aviation-deals/10/close', ['reason' => 'buyer declined our price'])->assertSessionHasErrors('close', null, 'close');
        $panel->post('/panel/aviation-deals/10/close', ['reason' => ''])->assertSessionHasErrors('reason');

        $panel->post('/panel/aviation-deals/10/buyer-email', ['email' => 'buyer@fero.test'])
            ->assertRedirect('/panel/aviation-deals/10')->assertSessionHas('marketplace_saved', 'Buyer email saved for deal #10.');
        $panel->post('/panel/aviation-deals/10/buyer-email', ['email' => 'buyer@fero.test'])->assertSessionHasErrors('email', null, 'buyer');
        $panel->post('/panel/aviation-deals/10/buyer-email', ['email' => 'nope'])->assertSessionHasErrors('email');

        $panel->post('/panel/aviation-deals/10/failed-sends/14/retry')
            ->assertRedirect('/panel/aviation-deals/10')->assertSessionHas('marketplace_saved');
        $panel->post('/panel/aviation-deals/10/failed-sends/14/retry')->assertSessionHasErrors('retry', null, 'retry');

        foreach (['rfqs.decline', 'suppliers.search', 'close', 'buyer-email', 'retry-send'] as $route) {
            $this->assertContains('permission:manage_aviation_deals,admin',
                app('router')->getRoutes()->getByName('panel.aviation-deals.'.$route)->gatherMiddleware());
        }
    }
}
