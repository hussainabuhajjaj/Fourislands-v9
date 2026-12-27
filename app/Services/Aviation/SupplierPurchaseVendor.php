<?php

namespace App\Services\Aviation;

use Illuminate\Support\Facades\DB;

final class SupplierPurchaseVendor
{
    /** @return array{string, string} the verified Invoice Ninja vendor and currency IDs */
    public function resolve(object $order, InvoiceNinjaQuotes $ninja, ?string $vendor = null): array
    {
        $currency = $ninja->currencyId($order->currency);
        $vendor ??= $order->vendor_id;
        if ($vendor === null) {
            $db = DB::connection('aviation');
            $vendor = $db->transaction(function () use ($db, $order, $ninja, $currency) {
                $db->selectOne('SELECT pg_advisory_xact_lock(hashtextextended(?, 70291))', [$order->supplier_email]);

                return $ninja->getOrRegisterSupplierVendor($order->supplier_name, $order->supplier_email, $currency);
            });
        } else {
            $ninja->useCurrencyForRegisteredVendor($vendor, $currency);
        }
        $ninja->verifySupplierVendor($vendor, $order->supplier_email, $currency);

        return [$vendor, $currency];
    }
}
