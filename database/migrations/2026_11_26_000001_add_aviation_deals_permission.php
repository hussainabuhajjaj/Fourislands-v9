<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Support\Facades\DB;
use Spatie\Permission\PermissionRegistrar;

return new class extends Migration
{
    public function up(): void
    {
        DB::table(config('permission.table_names.permissions'))->insertOrIgnore([
            'name' => 'manage_aviation_deals',
            'guard_name' => 'admin',
            'created_at' => now(),
            'updated_at' => now(),
        ]);

        app(PermissionRegistrar::class)->forgetCachedPermissions();
    }

    public function down(): void
    {
        DB::table(config('permission.table_names.permissions'))
            ->where('name', 'manage_aviation_deals')
            ->where('guard_name', 'admin')
            ->delete();

        app(PermissionRegistrar::class)->forgetCachedPermissions();
    }
};
