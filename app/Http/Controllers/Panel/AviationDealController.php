<?php

namespace App\Http\Controllers\Panel;

use App\Http\Controllers\AviationQuoteController;
use App\Http\Controllers\Controller;
use App\Http\Controllers\AviationSupplierRfqController;
use App\Http\Controllers\AviationSupplierQuoteController;
use App\Services\Aviation\InvoiceNinjaQuotes;
use App\Services\Aviation\QuoteMarginCalculator;
use App\Services\Aviation\SupplierRfqVendor;
use App\Services\Aviation\SupplierQuoteParser;
use Illuminate\Database\QueryException;
use Illuminate\Http\RedirectResponse;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\ValidationException;
use Illuminate\View\View;
use InvalidArgumentException;
use RuntimeException;
use Symfony\Component\HttpKernel\Exception\HttpExceptionInterface;

final class AviationDealController extends Controller
{
    public function index(): View
    {
        $db = DB::connection('aviation');
        $deals = $db->select('SELECT * FROM aviation.panel_deals(NULL::bigint)');
        $control = $db->selectOne('SELECT * FROM aviation.agent_control()');

        return view('panel.aviation-deals.index', compact('deals', 'control'));
    }

    public function updateAgentControl(Request $request): RedirectResponse
    {
        $data = $request->validateWithBag('agents', [
            'mode' => 'required|in:paused,shadow,draft',
            'reviewer_email' => 'nullable|email:rfc|max:254',
        ]);
        $mode = DB::connection('aviation')->selectOne('SELECT aviation.set_agent_control(?, ?, ?) AS mode', [
            $data['mode'], $data['reviewer_email'] ?? null, 'admin:'.$request->user('admin')->getAuthIdentifier(),
        ])?->mode;
        if ($mode === null) {
            return back()->withErrors(['mode' => 'The agent control was not changed.'], 'agents');
        }

        return redirect()->route('panel.aviation-deals.index')->with('agents_saved', 'Agents are now '.$mode.'.');
    }

    public function show(Request $request, int $deal): View
    {
        $db = DB::connection('aviation');
        $deal = $db->selectOne('SELECT * FROM aviation.panel_deals(?)', [$deal]);
        abort_if($deal === null, 404);

        $suppliers = $db->select(
            'SELECT s.*, r.external_id, r.export_in_progress, state.status AS rfq_status, state.sent_at
             FROM aviation.panel_supplier_listings(?) s
             LEFT JOIN LATERAL aviation.panel_rfq_vendor(?, s.rfq_id, NULL::text) r ON true
             LEFT JOIN aviation.panel_rfq_status(?, NULL::bigint) state ON state.rfq_id = s.rfq_id',
            [$deal->id, $deal->id, $deal->id],
        );

        $offers = $db->select('SELECT * FROM aviation.panel_supplier_offers(?)', [$deal->id]);

        $quotes = $db->select('SELECT * FROM aviation.panel_buyer_quotes(?)', [$deal->id]);
        $rates = $db->select('SELECT * FROM aviation.panel_offer_exchange_rates(?)', [$deal->id]);

        $order = $db->selectOne('SELECT * FROM aviation.panel_deal_orders(?)', [$deal->id]);

        $fulfillment = $order ? $db->selectOne('SELECT * FROM aviation.panel_fulfillment(?)', [$deal->id]) : null;
        $shipping = $db->selectOne('SELECT * FROM aviation.panel_shipping_checklist(?)', [$deal->id]);
        $documents = $db->select('SELECT * FROM aviation.panel_shipping_documents(?)', [$deal->id]);
        $shippingIssues = $deal->status === 'po_received'
            ? $db->select('SELECT * FROM aviation.shipping_readiness(?)', [$deal->id]) : [];
        $timelineKinds = ['exceptions', 'email', 'rfq', 'offer', 'quote', 'approval', 'order', 'document', 'shipment', 'activity'];
        $timelineKind = $request->query('activity');
        $timelineKind = in_array($timelineKind, $timelineKinds, true) ? $timelineKind : null;
        $timelinePage = max(1, min(10000, $request->integer('activity_page', 1)));
        $timeline = $db->select('SELECT * FROM aviation.panel_deal_timeline(?, ?, ?)',
            [$deal->id, $timelineKind, ($timelinePage - 1) * 50]);

        return view('panel.aviation-deals.show', compact('deal', 'suppliers', 'offers', 'quotes', 'rates', 'order', 'fulfillment',
            'shipping', 'documents', 'shippingIssues', 'timelineKinds', 'timelineKind', 'timelinePage', 'timeline'));
    }

    public function storeSupplier(Request $request, int $deal, ?int $listing = null): RedirectResponse
    {
        $data = $request->validateWithBag('supplier', [
            'company' => 'required|string|max:160',
            'email' => 'required|email|max:254',
            'part' => ['required', 'string', 'max:100', 'regex:/\A[\pL\pN.\/_ ‐‑–—-]+\z/u'],
            'condition' => 'required|in:NE,NS,OH,SV,AR',
            'quantity' => 'required|integer|min:1|max:2147483647',
        ]);

        $values = [$data['company'], strtolower($data['email']), $data['part'], $data['condition'], (int) $data['quantity']];
        $db = DB::connection('aviation');
        $result = $listing === null
            ? $db->selectOne('SELECT aviation.record_deal_supplier_listing(?, ?, ?, ?, ?, ?) AS id', [$deal, ...$values])
            : $db->selectOne('SELECT aviation.edit_panel_supplier_listing(?, ?, ?, ?, ?, ?, ?, ?) AS id',
                [$deal, $listing, ...$values, 'admin:'.$request->user('admin')->getAuthIdentifier()]);
        if ($result?->id === null) {
            return back()->withInput()->withErrors(['supplier' => 'Check the part, supplier email, and deal status.'], 'supplier');
        }

        return redirect()->route('panel.aviation-deals.show', $deal)->with('marketplace_saved', 'Supplier listing saved.');
    }

    public function updateBuyer(Request $request, int $deal): RedirectResponse
    {
        $data = $request->validateWithBag('buyer', [
            'company' => 'required|string|max:160',
            'email' => 'required|email|max:254',
        ]);
        $result = DB::connection('aviation')->selectOne(
            'SELECT aviation.edit_panel_buyer(?, ?, ?, ?) AS id',
            [$deal, $data['company'], strtolower($data['email']), 'admin:'.$request->user('admin')->getAuthIdentifier()],
        );
        if ($result?->id === null) {
            return back()->withErrors(['buyer' => 'Buyer details could not be changed. Check the deal status and whether that contact is shared with another deal.'], 'buyer');
        }

        return redirect()->route('panel.aviation-deals.show', $deal)->with('marketplace_saved', 'Buyer details saved.');
    }

    public function removeSupplier(Request $request, int $deal, int $listing): RedirectResponse
    {
        return $this->removeSourcingRecord($request, $deal, $listing, 'listing');
    }

    public function removeRfq(Request $request, int $deal, int $rfq): RedirectResponse
    {
        return $this->removeSourcingRecord($request, $deal, $rfq, 'rfq');
    }

    private function removeSourcingRecord(Request $request, int $deal, int $record, string $type): RedirectResponse
    {
        $query = $type === 'listing'
            ? "SELECT aviation.remove_panel_sourcing_record(?, ?, 'listing', ?) AS id"
            : "SELECT aviation.remove_panel_sourcing_record(?, ?, 'rfq', ?) AS id";
        $result = DB::connection('aviation')->selectOne(
            $query, [$deal, $record, 'admin:'.$request->user('admin')->getAuthIdentifier()],
        );
        if ($result?->id === null) {
            return back()->withErrors(['supplier' => 'This record is unavailable or already linked to an RFQ, export, or reply.'], 'supplier');
        }

        return redirect()->route('panel.aviation-deals.show', $deal)->with('marketplace_saved', 'Unused sourcing record removed.');
    }

    public function approveSupplier(Request $request, int $deal, int $listing): RedirectResponse
    {
        $result = DB::connection('aviation')->selectOne(
            'SELECT aviation.approve_deal_supplier_listing(?, ?, ?) AS id',
            [$deal, $listing, 'admin:'.$request->user('admin')->getAuthIdentifier()],
        );
        if ($result?->id === null) {
            return back()->withErrors(['supplier' => 'This listing no longer qualifies for an RFQ or the deal has moved past sourcing.'], 'supplier');
        }

        return redirect()->route('panel.aviation-deals.show', $deal)
            ->with('marketplace_saved', 'Supplier approved. RFQ #'.$result->id.' is ready for drafting.');
    }

    public function recordSupplierReply(
        Request $request, int $deal, int $rfq, SupplierQuoteParser $parser, AviationSupplierQuoteController $record
    ): RedirectResponse {
        $linked = DB::connection('aviation')->selectOne('SELECT * FROM aviation.panel_rfq_status(?, ?)', [$deal, $rfq]);
        if ($linked?->sent_at === null || ! in_array($linked->status, ['sent', 'quoted'], true)) {
            return back()->withErrors(['supplier' => 'Select a sent RFQ belonging to this deal.'], 'supplier');
        }

        $request->merge(['rfq_id' => $rfq]);
        try {
            $result = $record($request, $parser)->getData();
        } catch (ValidationException $exception) {
            throw $exception->errorBag('supplier_reply');
        }

        return redirect()->route('panel.aviation-deals.show', $deal)->with(
            'marketplace_saved',
            $result->needs_review ? 'Supplier offer recorded for review. Check its flags below.' : 'Supplier offer recorded.',
        );
    }

    public function syncRfq(Request $request, int $deal, int $rfq, InvoiceNinjaQuotes $ninja): RedirectResponse
    {
        $db = DB::connection('aviation');
        $linked = $db->selectOne('SELECT * FROM aviation.panel_rfq_status(?, ?)', [$deal, $rfq]);
        if ($linked?->external_id === null || $linked->vendor_id === null) {
            return back()->withErrors(['supplier' => 'This RFQ has no Invoice Ninja document to verify.'], 'supplier');
        }

        if ($linked->sent_at === null) {
            try {
                $sent = $ninja->supplierRfqWasSent($linked->external_id, $linked->vendor_id, 'FI-RFQ-'.$rfq);
            } catch (InvalidArgumentException|RuntimeException) {
                return back()->withErrors(['supplier' => 'Could not verify the RFQ in Invoice Ninja. Try again after checking its status.'], 'supplier');
            }

            if (! $sent) {
                return back()->withErrors(['supplier' => 'Invoice Ninja has not confirmed this RFQ as sent.'], 'supplier');
            }
            $result = $db->selectOne('SELECT aviation.sync_panel_sent_rfq(?, ?, ?, ?) AS id', [
                $deal, $rfq, $linked->external_id, 'admin:'.$request->user('admin')->getAuthIdentifier(),
            ]);
            if ($result?->id === null) {
                return back()->withErrors(['supplier' => 'This RFQ is no longer eligible for send-status synchronization.'], 'supplier');
            }
        }

        return redirect()->route('panel.aviation-deals.show', $deal)->with('marketplace_saved', 'Invoice Ninja RFQ send verified.');
    }

    public function exportRfq(
        Request $request, int $deal, int $rfq, InvoiceNinjaQuotes $ninja, AviationSupplierRfqController $export, SupplierRfqVendor $vendors
    ): RedirectResponse {
        $data = $request->validateWithBag('supplier', [
            'vendor_id' => ['nullable', 'string', 'regex:/\A[A-Za-z0-9_-]{1,128}\z/'],
        ]);
        $db = DB::connection('aviation');
        $vendor = $db->selectOne('SELECT * FROM aviation.panel_rfq_vendor(?, ?, NULL::text)', [$deal, $rfq]);
        if ($vendor === null || $vendor->export_in_progress) {
            return back()->withErrors(['supplier' => 'This RFQ is unavailable or its export requires reconciliation.'], 'supplier');
        }

        if ($vendor->external_id === null) {
            try {
                $vendors->map($deal, $rfq, $ninja, $data['vendor_id'] ?? null);
            } catch (InvalidArgumentException|RuntimeException) {
                return back()->withErrors(['supplier' => 'Check that the Invoice Ninja vendor is active and has the verified supplier email.'], 'supplier');
            }

            try {
                $export->export($rfq, $ninja);
            } catch (HttpExceptionInterface $exception) {
                if (! in_array($exception->getStatusCode(), [409, 502], true)) {
                    throw $exception;
                }

                return back()->withErrors(['supplier' => 'The Invoice Ninja draft requires reconciliation. Check RFQ FI-RFQ-'.$rfq.' before retrying.'], 'supplier');
            }
        }

        return redirect()->route('panel.aviation-deals.show', $deal)
            ->with('marketplace_saved', 'Unsent Invoice Ninja RFQ draft is ready for review.');
    }

    public function priceOffer(
        Request $request, int $deal, int $offer, QuoteMarginCalculator $calculator, AviationQuoteController $price
    ): RedirectResponse {
        $data = $request->validateWithBag('pricing', [
            'request_key' => ['required', 'string', 'regex:/\A[A-Za-z0-9_-]{1,128}\z/'],
            'quote_currency' => ['required', 'string', 'regex:/\A[A-Z]{3}\z/'],
            'currency_places' => 'required|integer|between:0,4',
            'exchange_rate_id' => 'nullable|integer|min:1',
        ]);
        $request->merge([
            'deal_id' => $deal, 'supplier_quote_id' => $offer, 'offer_id' => $offer,
            'currency_places' => (int) $data['currency_places'],
            'exchange_rate_id' => isset($data['exchange_rate_id']) ? (int) $data['exchange_rate_id'] : null,
        ]);

        try {
            $quote = $price($request, $calculator)->getData();
        } catch (ValidationException $exception) {
            throw $exception->errorBag('pricing');
        } catch (HttpExceptionInterface $exception) {
            if ($exception->getStatusCode() !== 409) {
                throw $exception;
            }

            return back()->withErrors(['quote' => $exception->getMessage()], 'pricing')->withInput();
        }

        return redirect()->route('panel.aviation-deals.show', $deal)
            ->with('marketplace_saved', 'Buyer quote version '.$quote->version.' is ready for review.');
    }

    public function approveBuyerQuote(Request $request, int $deal, int $quote): RedirectResponse
    {
        $result = DB::connection('aviation')->selectOne(
            'SELECT aviation.approve_panel_buyer_quote(?, ?, ?) AS id',
            [$deal, $quote, 'admin:'.$request->user('admin')->getAuthIdentifier()],
        );
        if ($result?->id === null) {
            return back()->withErrors(['quote' => 'This version is unavailable, or its offer or pricing rule is no longer eligible.'], 'pricing');
        }

        return redirect()->route('panel.aviation-deals.show', $deal)
            ->with('marketplace_saved', 'Buyer quote version approved for export.');
    }

    public function store(Request $request): RedirectResponse
    {
        $data = $request->validate([
            'reference' => 'required|string|max:160',
            'company' => 'required|string|max:160',
            'email' => 'required|email|max:254',
            'part' => ['required', 'string', 'max:100', 'regex:/\A[\pL\pN.\/_ ‐‑–—-]+\z/u'],
            'quantity' => 'required|integer|min:1|max:2147483647',
            'condition' => 'required|in:NE,NS,OH,SV,AR',
            'certificates' => 'nullable|string|max:300',
        ]);

        try {
            $deal = DB::connection('aviation')->selectOne(
                'SELECT aviation.create_marketplace_deal(?, ?, ?, ?, ?, ?, ?, ?) AS id',
                [
                    $data['reference'], $data['company'], strtolower($data['email']), $data['part'],
                    (int) $data['quantity'], $data['condition'], $data['certificates'] ?? null,
                    'admin:'.$request->user('admin')->getAuthIdentifier(),
                ],
            );
        } catch (QueryException $exception) {
            if ((string) $exception->getCode() !== '22023') {
                throw $exception;
            }

            throw ValidationException::withMessages([
                'reference' => 'Check the part number and whether this reference already has different deal details.',
            ]);
        }

        return redirect()->route('panel.aviation-deals.show', $deal->id)->with('marketplace_saved', 'Marketplace deal saved for review.');
    }
}
