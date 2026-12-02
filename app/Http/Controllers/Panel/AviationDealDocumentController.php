<?php

namespace App\Http\Controllers\Panel;

use App\Http\Controllers\AviationPurchaseOrderController;
use App\Http\Controllers\AviationQuoteExportController;
use App\Http\Controllers\AviationSupplierPurchaseController;
use App\Services\Aviation\InvoiceNinjaQuotes;
use Brick\Math\BigDecimal;
use Illuminate\Http\RedirectResponse;
use Illuminate\Http\Request;
use Illuminate\Http\Response;
use Illuminate\Http\Client\ConnectionException;
use Illuminate\Database\QueryException;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Http;
use Illuminate\Validation\ValidationException;
use InvalidArgumentException;
use RuntimeException;
use Symfony\Component\HttpKernel\Exception\HttpExceptionInterface;

final class AviationDealDocumentController
{
    public function requestBuyerDraft(int $deal, int $quote): RedirectResponse
    {
        $db = DB::connection('aviation');
        $candidate = $db->selectOne('SELECT * FROM aviation.panel_quote_document(?, ?)', [$deal, $quote]);
        if ($candidate?->invoice_ninja_quote_id === null || $candidate->client_id === null) {
            return $this->problem('Create the approved Invoice Ninja quote before preparing its Gmail draft.');
        }
        $mode = $db->selectOne('SELECT mode FROM aviation.agent_control()')?->mode;
        if (! in_array($mode, ['draft', 'send'], true)) {
            return $this->problem('Agents are '.($mode ?? 'paused').'. Switch them to draft mode on Aviation Deals to prepare Gmail drafts.');
        }

        $token = config('aviation.gmail_draft_webhook_token');
        if (! is_string($token) || $token === '') {
            return $this->problem('The Gmail draft workflow is not configured.');
        }

        try {
            $response = Http::acceptJson()->withoutRedirecting()->timeout(8)
                ->withHeaders(['X-Fourislands-Draft-Token' => $token])
                ->post(config('aviation.gmail_draft_webhook_url'), ['quote_id' => $quote]);
        } catch (ConnectionException) {
            return $this->problem('Gmail draft status is unknown. Check the deal and Gmail Drafts before retrying.');
        }

        if (! $response->successful() || ! str_contains($response->header('Content-Type') ?? '', 'application/json')) {
            return $this->problem('The Gmail draft workflow did not acknowledge the request. Check its status before retrying.');
        }

        return $this->done($deal, 'Gmail draft requested. Refresh this deal to check for the saved draft.');
    }

    public function quotePdf(
        Request $request, int $deal, int $quote, InvoiceNinjaQuotes $ninja, AviationQuoteExportController $export
    ): Response|RedirectResponse {
        $data = $request->validateWithBag('pricing', ['client_id' => ['nullable', 'regex:/\A[A-Za-z0-9_-]{1,128}\z/']]);
        $db = DB::connection('aviation');
        $candidate = $db->selectOne('SELECT * FROM aviation.panel_quote_document(?, ?)', [$deal, $quote]);
        if ($candidate === null) {
            return $this->problem('Approve a quote version on this deal before exporting it.');
        }

        $client = $data['client_id'] ?? $candidate->client_id;
        try {
            $currency = $ninja->currencyId($candidate->currency);
            if ($client !== null) {
                $ninja->verifyClient($client, $candidate->buyer_email, $currency);
            }
        } catch (InvalidArgumentException|RuntimeException) {
            return $this->problem('Verify the Invoice Ninja client email, active status, and quote currency.');
        }

        if ($db->selectOne('SELECT aviation.map_panel_quote_client(?, ?, ?, ?) AS id', [$deal, $quote, $client, $currency])?->id === null) {
            return $this->problem('The client mapping conflicts with an existing mapping or the quote is no longer eligible.');
        }

        try {
            return $export->document($quote, $ninja);
        } catch (ValidationException|HttpExceptionInterface $exception) {
            return $this->problem($exception->getMessage());
        }
    }

    public function verifyQuoteSent(Request $request, int $deal, int $quote, InvoiceNinjaQuotes $ninja): RedirectResponse
    {
        $db = DB::connection('aviation');
        $candidate = $db->selectOne('SELECT * FROM aviation.panel_quote_document(?, ?)', [$deal, $quote]);
        if ($candidate?->invoice_ninja_quote_id === null || $candidate->client_id === null) {
            return $this->problem('This version has no exported Invoice Ninja quote to verify.');
        }

        try {
            $sent = $ninja->buyerQuoteWasSent($candidate->invoice_ninja_quote_id, $candidate->client_id,
                "FI-{$deal}-V{$candidate->version}", BigDecimal::of($candidate->price));
        } catch (InvalidArgumentException|RuntimeException) {
            return $this->problem('Invoice Ninja could not verify this quote.');
        }
        if (! $sent || $db->selectOne('SELECT aviation.mark_panel_quote_sent(?, ?, ?, ?) AS id', [
            $deal, $quote, $candidate->invoice_ninja_quote_id, 'admin:'.$request->user('admin')->getAuthIdentifier(),
        ])?->id === null) {
            return $this->problem('Invoice Ninja has not confirmed the expected quote as sent or accepted.');
        }

        return $this->done($deal, 'Buyer quote send verified.');
    }

    public function recordBuyerPo(Request $request, int $deal, int $quote): RedirectResponse
    {
        $data = $request->validateWithBag('pricing', [
            'po_number' => 'required|string|max:160',
            'gmail_id' => ['required', 'regex:/\A[A-Za-z0-9_-]{1,128}\z/'],
            'verified' => 'accepted',
        ]);
        $po = DB::connection('aviation')->selectOne('SELECT aviation.record_panel_buyer_po(?, ?, ?, ?, ?) AS id', [
            $deal, $quote, $data['po_number'], $data['gmail_id'], 'admin:'.$request->user('admin')->getAuthIdentifier(),
        ]);

        return $po?->id === null ? $this->problem('The PO conflicts with a recorded order or this version is ineligible.')
            : $this->done($deal, 'Buyer PO recorded against the sent quote version.');
    }

    public function createInvoice(int $deal, int $po, InvoiceNinjaQuotes $ninja, AviationPurchaseOrderController $convert): RedirectResponse
    {
        $order = DB::connection('aviation')->selectOne('SELECT * FROM aviation.panel_deal_orders(?)', [$deal]);
        if ($order === null || (int) $order->buyer_po_id !== $po) {
            return $this->problem('This buyer PO does not belong to the deal.');
        }

        try {
            $convert($po, $ninja);
        } catch (HttpExceptionInterface $exception) {
            return $this->problem($exception->getMessage());
        }

        return $this->done($deal, 'Invoice Ninja buyer invoice recorded. Review billing terms before sending.');
    }

    public function supplierPo(
        Request $request, int $deal, int $purchase, InvoiceNinjaQuotes $ninja, AviationSupplierPurchaseController $export
    ): RedirectResponse {
        $data = $request->validateWithBag('pricing', [
            'vendor_id' => ['nullable', 'regex:/\A[A-Za-z0-9_-]{1,128}\z/'],
            'verified' => 'accepted',
        ]);
        $db = DB::connection('aviation');
        $order = $db->selectOne('SELECT * FROM aviation.panel_deal_orders(?)', [$deal]);
        if ($order?->supplier_purchase_id === null || (int) $order->supplier_purchase_id !== $purchase) {
            return $this->problem('This supplier purchase does not belong to the deal.');
        }

        if ($order->purchase_order_id === null) {
            try {
                $currency = $ninja->currencyId($order->currency);
                $vendor = $data['vendor_id'] ?? $order->vendor_id;
                if ($vendor === null) {
                    $vendor = $db->transaction(function () use ($db, $order, $ninja, $currency) {
                        $db->selectOne('SELECT pg_advisory_xact_lock(hashtextextended(?, 70291))', [$order->supplier_email]);

                        return $ninja->getOrRegisterSupplierVendor($order->supplier_name, $order->supplier_email, $currency);
                    });
                } else {
                    $ninja->useCurrencyForRegisteredVendor($vendor, $currency);
                }
                $ninja->verifySupplierVendor($vendor, $order->supplier_email, $currency);
            } catch (InvalidArgumentException|RuntimeException) {
                return $this->problem('Verify the Invoice Ninja vendor email, active status, and supplier currency.');
            }
            if ($db->selectOne('SELECT aviation.approve_panel_supplier_purchase(?, ?, ?, ?, ?) AS id', [
                $deal, $purchase, $vendor, $currency, 'admin:'.$request->user('admin')->getAuthIdentifier(),
            ])?->id === null) {
                return $this->problem('This purchase conflicts with an existing approval or is no longer eligible.');
            }

            try {
                $export($purchase, $ninja);
            } catch (HttpExceptionInterface $exception) {
                return $this->problem($exception->getMessage());
            }
        }

        return $this->done($deal, 'Unsent supplier PO draft recorded in Invoice Ninja.');
    }

    public function updateFulfillment(Request $request, int $deal): RedirectResponse
    {
        $data = $request->validateWithBag('pricing', [
            'acknowledgment' => 'nullable|string|max:160',
            'shipment_reference' => 'nullable|string|max:160',
            'delivery_reference' => 'nullable|string|max:160',
            'certificate_reference' => 'nullable|string|max:160',
            'supplier_bill_reference' => 'nullable|string|max:160',
            'buyer_payment_reference' => 'nullable|string|max:160',
        ]);
        try {
            $result = DB::connection('aviation')->selectOne('SELECT aviation.save_panel_fulfillment(?, CAST(? AS jsonb), ?) AS id', [
                $deal, json_encode($data, JSON_THROW_ON_ERROR), $this->reviewer($request),
            ]);
        } catch (QueryException $exception) {
            if ($exception->getCode() !== '23514') {
                throw $exception;
            }

            return match (true) {
                str_contains($exception->getMessage(), 'Shipping checklist or evidence incomplete')
                    => $this->problem('Shipment is blocked. Resolve the shipping checklist exceptions and record supplier acknowledgment.'),
                str_contains($exception->getMessage(), 'Tracking reference belongs to an existing shipment'),
                str_contains($exception->getMessage(), 'Recorded tracking reference cannot be replaced')
                    => $this->problem('The tracking reference conflicts with a recorded shipment.'),
                default => throw $exception,
            };
        }
        if ($result?->id === null) {
            return $this->problem('Keep existing shipment and delivery references and enter acknowledgment before shipment.');
        }

        return $this->done($deal, 'Fulfillment references saved.');
    }

    public function saveShippingChecklist(Request $request, int $deal): RedirectResponse
    {
        $fields = $request->validateWithBag('shipping', [
            'ship_to' => 'required|string|max:160',
            'carrier' => 'required|string|max:160',
            'incoterm' => 'required|in:EXW,FCA,CPT,CIP,DAP,DPU,DDP,FAS,FOB,CFR,CIF',
            'payment_status' => 'required|in:cleared,approved_terms',
            'payment_reference' => 'required|string|max:160',
            'verified' => 'accepted',
        ]);
        unset($fields['verified']);
        $result = DB::connection('aviation')->selectOne('SELECT aviation.save_shipping_checklist(?, CAST(? AS jsonb), ?) AS id',
            [$deal, json_encode($fields, JSON_THROW_ON_ERROR), $this->reviewer($request)]);

        return $result?->id === null ? $this->shippingProblem('This deal is unavailable for checklist approval.')
            : $this->done($deal, 'Shipping checklist approved.');
    }

    public function submitShippingDocument(Request $request, int $deal): RedirectResponse
    {
        $fields = $request->validateWithBag('shipping', [
            'type' => 'required|in:8130-3,EASA Form 1,CoC,packing list,invoice',
            'version' => 'required|integer|min:1|max:10000',
            'reference' => 'required|string|max:160',
            'file_link' => 'required|url:https|max:2048',
            'certificate_part' => 'nullable|required_if:type,8130-3,EASA Form 1,CoC|string|max:100',
            'expires_on' => 'nullable|date_format:Y-m-d',
        ]);
        $result = DB::connection('aviation')->selectOne('SELECT aviation.submit_shipping_document(?, CAST(? AS jsonb), ?) AS id',
            [$deal, json_encode($fields, JSON_THROW_ON_ERROR), $this->reviewer($request)]);

        return $result?->id === null ? $this->shippingProblem('Document submission conflicts with an existing version or is invalid for this deal.')
            : $this->done($deal, 'Document version saved for review.');
    }

    public function reviewShippingDocument(Request $request, int $deal, int $document): RedirectResponse
    {
        $fields = $request->validateWithBag('shipping', ['decision' => 'required|in:approved,rejected', 'verified' => 'accepted']);
        $result = DB::connection('aviation')->selectOne('SELECT aviation.review_shipping_document(?, ?, ?, ?) AS id',
            [$deal, $document, $fields['decision'], $this->reviewer($request)]);

        return $result?->id === null ? $this->shippingProblem('This version cannot be reviewed. Check the deal, expiry, certificate part and existing decision.')
            : $this->done($deal, 'Document decision recorded.');
    }

    private function shippingProblem(string $message): RedirectResponse
    {
        return back()->withErrors(['document' => $message], 'shipping');
    }

    private function reviewer(Request $request): string
    {
        return 'admin:'.$request->user('admin')->getAuthIdentifier();
    }

    private function problem(string $message): RedirectResponse
    {
        return back()->withErrors(['quote' => $message], 'pricing');
    }

    private function done(int $deal, string $message): RedirectResponse
    {
        return redirect()->route('panel.aviation-deals.show', $deal)->with('marketplace_saved', $message);
    }
}
