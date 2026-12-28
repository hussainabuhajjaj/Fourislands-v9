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
    /** Phases shown in the deal progress tracker; each status maps to one by index. */
    public const PHASES = ['Request', 'Sourcing', 'Quote', 'Order', 'Shipping', 'Delivered'];

    /** status => [label, what happens next, phase index] */
    public const STAGES = [
        'new' => ['New request', 'Classify the request and check part, quantity and condition', 0],
        'needs_review' => ['Needs your review', 'You: review the request details', 0],
        'sourcing' => ['Sourcing', 'Shortlist suppliers and draft RFQs', 1],
        'rfq_sent' => ['RFQ sent', 'Wait for supplier offers and follow up', 1],
        'quotes_received' => ['Offers received', 'Price the best offer and prepare the buyer quote', 2],
        'quoted' => ['Quoted', 'Wait for the buyer PO and answer questions', 2],
        'po_received' => ['PO received', 'Invoice the buyer, order from the supplier, prepare shipping', 3],
        'shipping' => ['Shipping', 'Track the shipment and update the buyer', 4],
        'delivered' => ['Delivered', 'Record delivery, supplier bill and buyer payment references', 5],
    ];

    public function index(): View
    {
        $db = DB::connection('aviation');
        $deals = $db->select('SELECT * FROM aviation.panel_deals(NULL::bigint)');
        $control = $db->selectOne('SELECT * FROM aviation.agent_control()');

        $limits = $db->selectOne('SELECT * FROM aviation.agent_limits()');

        return view('panel.aviation-deals.index', compact('deals', 'control', 'limits'));
    }

    public function board(): View
    {
        $db = DB::connection('aviation');

        return view('panel.aviation-deals.board', [
            'deals' => $db->select('SELECT * FROM aviation.panel_agent_board()'),
            'approvals' => $db->select('SELECT * FROM aviation.panel_pending_approvals()'),
            'control' => $db->selectOne('SELECT * FROM aviation.agent_control()'),
        ]);
    }

    public function reports(Request $request): View
    {
        $period = in_array($request->query('period'), ['day', 'week', 'month'], true) ? $request->query('period') : 'day';
        $report = DB::connection('aviation')->selectOne('SELECT aviation.agent_report(?) AS report', [$period])->report;

        return view('panel.aviation-deals.reports', ['period' => $period, 'report' => json_decode($report, true)]);
    }

    public function decideApproval(Request $request, int $approval): RedirectResponse
    {
        $data = $request->validate(['decision' => 'required|in:approved,rejected']);
        $id = DB::connection('aviation')->selectOne('SELECT aviation.decide_panel_approval(?, ?, ?) AS id', [
            $approval, $data['decision'], 'admin:'.$request->user('admin')->getAuthIdentifier(),
        ])?->id;

        return $id === null
            ? back()->withErrors(['approval' => 'This decision was already made or the item no longer exists.'])
            : redirect()->route('panel.aviation-deals.board')->with('agents_saved', 'Decision recorded: '.$data['decision'].'.');
    }

    public function updateAgentMailbox(Request $request): RedirectResponse
    {
        $data = $request->validateWithBag('mailbox', [
            'mailbox_address' => 'nullable|email:rfc|max:254',
            'sender_name' => 'nullable|string|max:120',
            'signature' => 'nullable|string|max:2000',
        ]);
        $ok = DB::connection('aviation')->selectOne('SELECT aviation.set_agent_mailbox(?, ?, ?, ?) AS ok', [
            $data['mailbox_address'] ?? null, $data['sender_name'] ?? null, $data['signature'] ?? null,
            'admin:'.$request->user('admin')->getAuthIdentifier(),
        ])?->ok;

        return $ok
            ? redirect()->route('panel.aviation-deals.index')->with('mailbox_saved', 'Mailbox settings saved.')
            : back()->withInput()->withErrors(['mailbox_address' => 'The mailbox settings were not saved.'], 'mailbox');
    }

    public function updateAgentControl(Request $request): RedirectResponse
    {
        $data = $request->validateWithBag('agents', [
            'mode' => 'required|in:paused,shadow,draft,send',
            'reviewer_email' => 'nullable|email:rfc|max:254',
            'auto_send_types' => 'array',
            'auto_send_types.*' => 'in:intake_acknowledgement,supplier_rfq,supplier_follow_up,supplier_chase,buyer_condition_question,buyer_quote_reminder',
            'recipient_allowlist' => ['nullable', 'string', 'max:2000'],
            'quote_limit' => 'nullable|numeric|decimal:0,2|gt:0|max:9999999',
            'order_limit' => 'nullable|numeric|decimal:0,2|gt:0|max:9999999',
        ]);
        // One entry per line or comma: a full address or @domain.
        $allowlist = preg_split('/[\s,]+/', strtolower($data['recipient_allowlist'] ?? ''), -1, PREG_SPLIT_NO_EMPTY);
        if (array_filter($allowlist, fn ($entry) => ! preg_match('/\A[a-z0-9._%+-]*@[a-z0-9.-]+\.[a-z]{2,}\z/', $entry))) {
            return back()->withInput()->withErrors(['recipient_allowlist' => 'Use full addresses or @domain entries only.'], 'agents');
        }
        $actor = 'admin:'.$request->user('admin')->getAuthIdentifier();
        $db = DB::connection('aviation');
        try {
            $mode = $db->transaction(function () use ($db, $data, $allowlist, $actor) {
                $mode = $db->selectOne('SELECT aviation.set_agent_control(?, ?, ?) AS mode', [$data['mode'], $data['reviewer_email'] ?? null, $actor])?->mode;
                $policy = $db->selectOne('SELECT aviation.set_agent_send_policy(CAST(? AS text[]), CAST(? AS text[]), ?) AS ok', [
                    '{'.implode(',', $data['auto_send_types'] ?? []).'}', '{'.implode(',', $allowlist).'}', $actor,
                ])?->ok;
                $limits = $db->selectOne('SELECT aviation.set_agent_limits(CAST(? AS numeric), CAST(? AS numeric), ?) AS ok',
                    [$data['quote_limit'] ?? null, $data['order_limit'] ?? null, $actor])?->ok;
                if ($mode === null || ! $policy || ! $limits) {
                    throw new InvalidArgumentException('Agent control rejected.');
                }

                return $mode;
            });
        } catch (InvalidArgumentException) {
            $mode = null;
        }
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

        $terms = $db->selectOne('SELECT array_to_json(alternate_conditions) AS alternates, aog FROM aviation.panel_deal_terms(?)', [$deal->id]);
        $terms = ['alternates' => json_decode($terms->alternates ?? '[]', true), 'aog' => (bool) ($terms->aog ?? false)];
        $supplierSearch = $db->selectOne('SELECT * FROM aviation.panel_supplier_search(?)', [$deal->id]);
        $leads = $db->select('SELECT * FROM aviation.panel_supplier_leads(?)', [$deal->id]);
        $offers = $db->select('SELECT * FROM aviation.panel_supplier_offers(?)', [$deal->id]);

        $quotes = $db->select('SELECT q.*, aviation.panel_quote_block(q.id) AS blocked FROM aviation.panel_buyer_quotes(?) q', [$deal->id]);
        $markup = $db->selectOne('SELECT aviation.panel_deal_markup(?) AS percent', [$deal->id])?->percent;
        $negotiations = $db->select('SELECT * FROM aviation.panel_negotiation_rounds(?)', [$deal->id]);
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
        $failedSends = $db->select('SELECT * FROM aviation.panel_failed_sends(?)', [$deal->id]);
        $nextStep = $db->selectOne('SELECT next_step FROM aviation.panel_agent_board() WHERE id = ?', [$deal->id])?->next_step;

        return view('panel.aviation-deals.show', compact('deal', 'terms', 'suppliers', 'supplierSearch', 'leads', 'offers', 'quotes', 'markup', 'negotiations', 'rates', 'order', 'fulfillment',
            'shipping', 'documents', 'shippingIssues', 'timelineKinds', 'timelineKind', 'timelinePage', 'timeline', 'failedSends', 'nextStep'));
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

    public function updateTerms(Request $request, int $deal): RedirectResponse
    {
        $data = $request->validateWithBag('terms', [
            'alternates' => 'array',
            'alternates.*' => 'in:NE,NS,OH,SV,AR',
            'aog' => 'boolean',
        ]);
        $result = DB::connection('aviation')->selectOne(
            'SELECT aviation.set_panel_deal_terms(?, CAST(? AS text[]), CAST(? AS boolean), ?) AS id',
            [$deal, '{'.implode(',', $data['alternates'] ?? []).'}', $request->boolean('aog'),
                'admin:'.$request->user('admin')->getAuthIdentifier()],
        );
        if ($result?->id === null) {
            return back()->withErrors(['terms' => 'Accepted conditions and urgency can only change while the deal is being sourced.'], 'terms');
        }

        return redirect()->route('panel.aviation-deals.show', $deal)->with('marketplace_saved', 'Accepted conditions and urgency saved.');
    }

    public function updateMarkup(
        Request $request, int $deal, QuoteMarginCalculator $calculator, AviationQuoteController $price
    ): RedirectResponse {
        $percent = $request->validateWithBag('markup', [
            'percent' => ['nullable', 'numeric', 'decimal:0,2', 'min:15', 'max:99'],
        ])['percent'] ?? null;
        $saved = DB::connection('aviation')->selectOne('SELECT * FROM aviation.set_deal_markup(?, CAST(? AS numeric), ?)',
            [$deal, $percent, 'admin:'.$request->user('admin')->getAuthIdentifier()]);
        if ($saved === null) {
            return back()->withErrors(['percent' => 'The markup can only change before the buyer orders.'], 'markup');
        }
        if ($saved->quote_id !== null) {
            $request->merge(['request_key' => 'markup-'.$saved->quote_id, 'quote_currency' => $saved->currency,
                'currency_places' => $saved->currency_places, 'exchange_rate_id' => $saved->exchange_rate_id]);

            return $this->priceOffer($request, $deal, (int) $saved->supplier_quote_id, $calculator, $price);
        }

        return redirect()->route('panel.aviation-deals.show', $deal)->with('marketplace_saved',
            $percent === null ? 'This deal uses the standard markup.' : "Markup for this deal set to {$percent}%.");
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

    public function acceptOfferSender(Request $request, int $deal, int $offer): RedirectResponse
    {
        $result = DB::connection('aviation')->selectOne(
            'SELECT aviation.accept_offer_sender(?, ?, ?) AS id',
            [$deal, $offer, 'admin:'.$request->user('admin')->getAuthIdentifier()],
        );
        if ($result?->id === null) {
            return back()->withErrors(['quote' => 'This offer has no sender to accept.'], 'pricing');
        }

        return redirect()->route('panel.aviation-deals.show', $deal)
            ->with('marketplace_saved', 'Sender accepted for this offer.');
    }

    public function approveBuyerQuote(Request $request, int $deal, int $quote): RedirectResponse
    {
        $result = DB::connection('aviation')->selectOne(
            'SELECT aviation.approve_panel_buyer_quote(?, ?, ?) AS id',
            [$deal, $quote, 'admin:'.$request->user('admin')->getAuthIdentifier()],
        );
        if ($result?->id === null) {
            $reason = DB::connection('aviation')->selectOne('SELECT aviation.panel_quote_block(?) AS reason', [$quote])?->reason;

            return back()->withErrors(['quote' => 'This version cannot be approved. '.$reason], 'pricing');
        }

        return redirect()->route('panel.aviation-deals.show', $deal)
            ->with('marketplace_saved', 'Approved. The agent issues the Invoice Ninja quote and emails it to the buyer within a few minutes.');
    }

    public function negotiate(Request $request, int $deal, int $quote): RedirectResponse
    {
        $offer = $request->validate(['buyer_offer' => ['required', 'string', 'regex:/\A\d{1,14}(?:\.\d{1,4})?\z/']])['buyer_offer'];
        $round = DB::connection('aviation')->selectOne(
            'SELECT * FROM aviation.propose_negotiation(?, ?, CAST(? AS numeric), ?)',
            [$deal, $quote, $offer, 'admin:'.$request->user('admin')->getAuthIdentifier()],
        );
        if ($round?->id === null) {
            return back()->withErrors(['quote' => 'Counter-offers apply only to a quote the buyer received while the deal is quoted.'], 'pricing');
        }

        $message = match (true) {
            $round->decision === 'refer' => 'This quote is already below cost + 15%. Decide the reply yourself.',
            $round->quote_id === null => 'The buyer offer meets the quoted price. No new version is needed.',
            $round->decision === 'accept' => "The offer {$round->proposed_price} is inside the 15–30% band. A new version is ready for your approval.",
            default => "The offer is below cost + 15%. Counter-offer {$round->proposed_price} is ready for your approval.",
        };

        return redirect()->route('panel.aviation-deals.show', $deal)->with('marketplace_saved', $message);
    }

    public function declineRfq(Request $request, int $deal, int $rfq): RedirectResponse
    {
        $outcome = $request->validate(['outcome' => 'required|in:out_of_stock,no_bid'])['outcome'];
        $declined = DB::connection('aviation')->selectOne('SELECT aviation.record_panel_rfq_decline(?, ?, ?, ?) AS id',
            [$deal, $rfq, $outcome, 'admin:'.$request->user('admin')->getAuthIdentifier()]);
        if ($declined?->id === null) {
            return back()->withErrors(['supplier' => 'Only a sent RFQ without a recorded offer can be marked as declined.'], 'supplier');
        }

        return redirect()->route('panel.aviation-deals.show', $deal)->with('marketplace_saved',
            'RFQ #'.$rfq.' marked as declined. When every seller has declined, the supplier finder searches for more.');
    }

    public function closeLost(Request $request, int $deal): RedirectResponse
    {
        $reason = $request->validate(['reason' => 'required|string|min:3|max:300'])['reason'];
        $closed = DB::connection('aviation')->selectOne('SELECT aviation.close_deal_lost(?, ?, ?) AS id',
            [$deal, $reason, 'admin:'.$request->user('admin')->getAuthIdentifier()]);
        if ($closed?->id === null) {
            return back()->withErrors(['close' => 'Only an open deal before the buyer PO can be closed as lost.'], 'close');
        }

        return redirect()->route('panel.aviation-deals.show', $deal)->with('marketplace_saved', 'Deal #'.$deal.' closed as lost.');
    }

    public function setBuyerEmail(Request $request, int $deal): RedirectResponse
    {
        $email = $request->validate(['email' => 'required|email|max:254'])['email'];
        $saved = DB::connection('aviation')->selectOne('SELECT aviation.set_deal_buyer_email(?, ?, ?) AS id',
            [$deal, $email, 'admin:'.$request->user('admin')->getAuthIdentifier()]);
        if ($saved?->id === null) {
            return back()->withErrors(['email' => 'Only a StockMarket deal still missing the buyer email can be updated here.'], 'buyer');
        }

        return redirect()->route('panel.aviation-deals.show', $deal)->with('marketplace_saved', 'Buyer email saved for deal #'.$deal.'.');
    }

    public function retryFailedSend(Request $request, int $deal, int $approval): RedirectResponse
    {
        $retried = DB::connection('aviation')->selectOne('SELECT aviation.retry_failed_send(?, ?) AS id',
            [$approval, 'admin:'.$request->user('admin')->getAuthIdentifier()]);
        if ($retried?->id === null) {
            return back()->withErrors(['retry' => 'That email cannot be retried: it was already retried, sent, or replaced.'], 'retry');
        }

        return redirect()->route('panel.aviation-deals.show', $deal)->with('marketplace_saved',
            'Retry queued. The agent sends it within a few minutes while agents are in send mode, if the recipient is allowed.');
    }

    public function findSuppliers(Request $request, int $deal): RedirectResponse
    {
        $search = DB::connection('aviation')->selectOne('SELECT aviation.request_supplier_search(?, ?) AS id',
            [$deal, 'admin:'.$request->user('admin')->getAuthIdentifier()]);
        if ($search?->id === null) {
            return back()->withErrors(['supplier' => 'Supplier search is available while the deal is in review, sourcing or waiting on RFQs, with a condition set.'], 'supplier');
        }

        return redirect()->route('panel.aviation-deals.show', $deal)->with('marketplace_saved',
            'Supplier search queued. The agent adds what it finds to the shortlist within about 10 minutes while agents are in draft or send mode.');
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
