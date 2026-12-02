<?php

namespace Tests\Feature;

use App\Models\Admin;
use App\Models\PromotionalEmail;
use App\Models\User;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Gate;
use Illuminate\Support\Facades\Mail;
use Spatie\Permission\Middleware\PermissionMiddleware;
use Tests\TestCase;

class PromotionalEmailSendTest extends TestCase
{
    use RefreshDatabase;

    public function test_campaign_is_sent_only_when_every_recipient_got_it(): void
    {
        foreach (['ok@example.com', 'bad@example.com'] as $email) {
            User::forceCreate(['name' => $email, 'email' => $email, 'password' => 'x']);
        }
        Gate::before(fn () => true);
        $panel = $this->actingAs(tap(new Admin, fn ($a) => $a->id = 7), 'admin')->withoutMiddleware(PermissionMiddleware::class);
        $send = fn (array $to) => $panel->postJson('/panel/promotional-emails/create', ['subject' => 'S', 'message' => 'M', 'recipients' => $to]);

        Mail::shouldReceive('to')->andReturnUsing(fn ($to) => \Mockery::mock()->shouldReceive('send')
            ->andReturnUsing(fn () => $to === 'bad@example.com' ? throw new \RuntimeException('smtp down') : null)->getMock());

        $send(['ok@example.com', 'bad@example.com'])->assertStatus(500)->assertSee('bad@example.com');
        $this->assertSame(PromotionalEmail::STATUS_PENDING, PromotionalEmail::latest('id')->first()->status);

        $send(['ok@example.com'])->assertOk();
        $this->assertSame(PromotionalEmail::STATUS_SENT, PromotionalEmail::latest('id')->first()->status);
        $this->assertNotNull(PromotionalEmail::latest('id')->first()->sent_at);
    }
}
