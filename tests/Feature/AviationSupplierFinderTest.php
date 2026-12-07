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
        DB::partialMock()->shouldReceive('connection')->with('aviation')->times(4)->andReturn($aviation);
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

        foreach (['rfqs.decline', 'suppliers.search'] as $route) {
            $this->assertContains('permission:manage_aviation_deals,admin',
                app('router')->getRoutes()->getByName('panel.aviation-deals.'.$route)->gatherMiddleware());
        }
    }
}
