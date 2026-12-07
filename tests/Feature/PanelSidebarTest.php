<?php

namespace Tests\Feature;

use App\Models\Admin;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Gate;
use Spatie\Permission\Middleware\PermissionMiddleware;
use Tests\TestCase;

class PanelSidebarTest extends TestCase
{
    use RefreshDatabase;

    public function test_sidebar_shows_only_permitted_pages_and_links_to_create_without_list_access(): void
    {
        $granted = ['manage_faqs', 'add_products'];
        Gate::before(fn ($user, $ability) => in_array($ability, $granted, true) ?: null);

        $admin = new Admin;
        $admin->id = 7;

        $this->actingAs($admin, 'admin')->withoutMiddleware(PermissionMiddleware::class)
            ->get(route('panel.faq.index'))->assertOk()
            // Current page is marked
            ->assertSeeInOrder(['title="FAQ"', 'aria-current="page"'], false)
            // add-only permission links to the create form, not the list
            ->assertSee('href="'.route('panel.products.create').'"', false)
            ->assertDontSee('href="'.route('panel.products.index').'"', false)
            // no permission, no item
            ->assertDontSee('title="Services"', false)
            ->assertDontSee('title="Admins"', false);
    }
}
