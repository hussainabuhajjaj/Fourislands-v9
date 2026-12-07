<?php

namespace App\Http\Controllers;

use App\Services\Aviation\InvoiceNinjaQuotes;
use Brick\Math\BigDecimal;
use Illuminate\Http\JsonResponse;
use Illuminate\Support\Facades\DB;
use InvalidArgumentException;
use RuntimeException;

final class AviationPurchaseOrderController
{
    public function __invoke(int $purchaseOrder, InvoiceNinjaQuotes $ninja): JsonResponse
    {
        $db = DB::connection('aviation');
        $po = $db->selectOne('SELECT * FROM aviation.claim_verified_buyer_po(?)', [$purchaseOrder]);
        abort_if($po === null, 409, 'Verified purchase order is ineligible or conversion requires reconciliation.');

        $invoiceId = $po->invoice_ninja_invoice_id;
        if ($invoiceId === null) {
            try {
                $invoiceId = $ninja->convertAcceptedQuote(
                    $po->invoice_ninja_quote_id, $po->client_id, $po->quote_number, BigDecimal::of($po->price)
                );
            } catch (InvalidArgumentException|RuntimeException) {
                abort(502, 'Invoice Ninja conversion requires reconciliation before retrying.');
            }
            $db->selectOne('SELECT aviation.complete_verified_buyer_po(?, ?) AS deal_id', [$purchaseOrder, $invoiceId]);
        }

        return response()->json(['deal_id' => (int) $po->deal_id, 'invoice_ninja_invoice_id' => $invoiceId]);
    }
}
