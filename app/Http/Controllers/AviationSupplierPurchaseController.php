<?php

namespace App\Http\Controllers;

use App\Services\Aviation\InvoiceNinjaQuotes;
use App\Services\Aviation\SupplierPurchaseVendor;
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

    // The order agent: approves a routine purchase within the operator's limit, creates its Invoice Ninja PO and returns the email.
    public function issue(int $supplierPurchase, InvoiceNinjaQuotes $ninja, SupplierPurchaseVendor $vendors): JsonResponse
    {
        $db = DB::connection('aviation');
        $order = $db->selectOne('SELECT * FROM aviation.agent_supplier_order(?)', [$supplierPurchase]);
        abort_if($order === null, 409, 'This supplier order waits for the operator.');

        try {
            if (! $order->approved) {
                [$vendor, $currency] = $vendors->resolve($order, $ninja);
                abort_if($db->selectOne('SELECT aviation.approve_panel_supplier_purchase(?, ?, ?, ?, ?) AS id', [
                    $order->deal_id, $supplierPurchase, $vendor, $currency, 'agent:auto',
                ])?->id === null, 409, 'This supplier order is no longer eligible.');
            }
            $externalId = $order->purchase_order_id ?? $this($supplierPurchase, $ninja)->getData()->invoice_ninja_purchase_order_id;
            $gmail = $ninja->supplierOrderDraft(config('aviation.gmail_sender'), $order,
                $ninja->downloadSupplierPurchasePdf($externalId), $db->selectOne('SELECT signature FROM aviation.agent_control()')?->signature);
        } catch (InvalidArgumentException|RuntimeException $exception) {
            if ($exception instanceof \Symfony\Component\HttpKernel\Exception\HttpExceptionInterface
                || $exception instanceof \Illuminate\Database\QueryException) {
                throw $exception;
            }
            abort(502, 'Invoice Ninja supplier order requires review.');
        }

        return response()->json(['supplier_purchase_id' => $supplierPurchase, 'gmail' => $gmail]);
    }
}
