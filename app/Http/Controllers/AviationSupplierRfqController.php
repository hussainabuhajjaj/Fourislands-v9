<?php

namespace App\Http\Controllers;

use App\Services\Aviation\InvoiceNinjaQuotes;
use App\Services\Aviation\SupplierRfqVendor;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use InvalidArgumentException;
use RuntimeException;

final class AviationSupplierRfqController
{
    public function __invoke(Request $request, int $supplierRfq, InvoiceNinjaQuotes $ninja, SupplierRfqVendor $vendors): JsonResponse
    {
        $input = $request->validate([
            'deal_id' => ['sometimes', 'required', 'integer', 'min:1'],
            'with_pdf' => ['sometimes', 'boolean'],
        ]);
        if (isset($input['deal_id'])) {
            $deal = (int) $input['deal_id'];
            $candidate = DB::connection('aviation')->selectOne(
                'SELECT * FROM aviation.panel_rfq_vendor(?, ?, NULL::text)', [$deal, $supplierRfq],
            );
            abort_if($candidate === null || $candidate->export_in_progress, 409,
                'This RFQ is unavailable or its export requires reconciliation.');

            if ($candidate->external_id === null) {
                try {
                    $vendors->map($deal, $supplierRfq, $ninja);
                } catch (InvalidArgumentException|RuntimeException) {
                    abort(409, 'The supplier listing or Invoice Ninja vendor mapping could not be verified.');
                }
            }
        }

        return $this->export($supplierRfq, $ninja, $request->boolean('with_pdf'));
    }

    public function export(int $supplierRfq, InvoiceNinjaQuotes $ninja, bool $withPdf = false): JsonResponse
    {
        $db = DB::connection('aviation');
        $rfq = $db->selectOne('SELECT * FROM aviation.claim_supplier_rfq_export(?)', [$supplierRfq]);
        abort_if($rfq === null, 409, 'Supplier RFQ requires a reviewed vendor mapping or export reconciliation.');

        $externalId = $rfq->external_id;
        if ($externalId === null) {
            try {
                $externalId = $ninja->createSupplierRfqDraft(
                    $rfq->vendor_id, $rfq->rfq_number, $rfq->part_number, (int) $rfq->quantity, $rfq->requirements,
                );
            } catch (InvalidArgumentException|RuntimeException) {
                abort(502, 'Invoice Ninja supplier RFQ export requires reconciliation before retrying.');
            }

            $record = $db->selectOne('SELECT aviation.record_supplier_rfq_export(?, ?) AS id', [$supplierRfq, $externalId]);
            abort_if($record?->id === null, 409, 'Supplier RFQ reference requires reconciliation.');
        }

        $exported = ['rfq_id' => $supplierRfq, 'invoice_ninja_rfq_id' => $externalId];
        if ($withPdf) {
            // The RFQ agent attaches this document to the supplier email.
            try {
                $exported['pdf'] = base64_encode($ninja->downloadSupplierRfqPdf($externalId));
            } catch (InvalidArgumentException|RuntimeException) {
                abort(502, 'Invoice Ninja RFQ PDF is unavailable.');
            }
        }

        return response()->json($exported);
    }
}
