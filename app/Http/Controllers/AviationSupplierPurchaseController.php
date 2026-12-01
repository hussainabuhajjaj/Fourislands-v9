<?php

namespace App\Http\Controllers;

use App\Services\Aviation\InvoiceNinjaQuotes;
use Brick\Math\BigDecimal;
use Illuminate\Http\JsonResponse;
use Illuminate\Support\Facades\DB;
use InvalidArgumentException;
use RuntimeException;

final class AviationSupplierPurchaseController
{
    public function __invoke(int $supplierPurchase, InvoiceNinjaQuotes $ninja): JsonResponse
    {
        $db = DB::connection('aviation');
        $purchase = $db->selectOne('SELECT * FROM aviation.claim_supplier_purchase_export(?)', [$supplierPurchase]);
        abort_if($purchase === null, 409, 'Supplier purchase is unapproved, ineligible, or already claimed.');

        $externalId = $purchase->external_id;
        if ($externalId === null) {
            try {
                $externalId = $ninja->createSupplierPurchaseDraft(
                    $purchase->vendor_id,
                    $purchase->purchase_number,
                    $purchase->currency_id,
                    $purchase->part_number,
                    (int) $purchase->quantity,
                    BigDecimal::of($purchase->unit_cost),
                );
            } catch (InvalidArgumentException|RuntimeException) {
                abort(502, 'Invoice Ninja supplier purchase export requires reconciliation before retrying.');
            }

            $record = $db->selectOne('SELECT aviation.record_supplier_purchase_export(?, ?) AS id', [
                $supplierPurchase, $externalId,
            ]);
            abort_if($record?->id === null, 409, 'Supplier purchase reference requires reconciliation.');
        }

        return response()->json([
            'supplier_purchase_id' => $supplierPurchase,
            'invoice_ninja_purchase_order_id' => $externalId,
        ]);
    }
}
