<?php

namespace App\Services\Aviation;

use Illuminate\Support\Facades\DB;
use RuntimeException;

final class SupplierRfqVendor
{
    public function map(int $deal, int $rfq, InvoiceNinjaQuotes $ninja, ?string $vendorId = null): void
    {
        $db = DB::connection('aviation');
        $db->transaction(function () use ($db, $deal, $rfq, $ninja, $vendorId) {
            $registration = $db->selectOne('SELECT * FROM aviation.lock_panel_rfq_registration(?, ?)', [$deal, $rfq]);
            if ($registration === null) {
                throw new RuntimeException('RFQ is no longer eligible for vendor registration.');
            }

            $vendorId ??= $registration->vendor_id;
            if ($vendorId === null) {
                $vendorId = $ninja->getOrRegisterSupplierVendor($registration->company, $registration->email);
            } else {
                $ninja->verifySupplierVendor($vendorId, $registration->email);
            }
            if ($db->selectOne('SELECT * FROM aviation.panel_rfq_vendor(?, ?, ?)', [$deal, $rfq, $vendorId]) === null) {
                throw new RuntimeException('The listing no longer qualifies, or the RFQ is already mapped.');
            }
        });
    }
}
