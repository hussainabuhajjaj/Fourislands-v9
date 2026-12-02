@extends('panel.layout.master', ['title' => 'Aviation Deal '.$deal->id])

@section('content')
<a href="{{ route('panel.aviation-deals.index') }}" class="d-inline-block mb-3">Back to Aviation Deals</a>
@if (session('marketplace_saved'))
    <div class="alert alert-success" role="status">{{ session('marketplace_saved') }}</div>
@endif
<section class="card">
    <div class="card-body">
        <h1 class="h4">{{ $deal->part_number }} <span class="text-muted">· Deal #{{ $deal->id }}</span></h1>
        <dl class="row mb-0">
            @foreach (['Buyer' => $deal->buyer_company, 'Buyer email' => $deal->buyer_email, 'Quantity' => $deal->quantity, 'Condition' => $deal->condition, 'Certificates' => $deal->certificates, 'Source' => $deal->source, 'Reference' => $deal->reference, 'Status' => ucfirst(str_replace('_', ' ', $deal->status))] as $label => $value)
                <dt class="col-sm-4 col-md-3">{{ $label }}</dt>
                <dd class="col-sm-8 col-md-9">{{ $value ?: '—' }}</dd>
            @endforeach
        </dl>
        @if ($deal->source === 'stockmarket.aero' && in_array($deal->status, ['new', 'needs_review'], true))
            <details class="mt-3" @if($errors->buyer->any()) open @endif>
                <summary>Edit buyer details</summary>
                <form class="mt-3" action="{{ route('panel.aviation-deals.buyer.update', $deal->id) }}" method="POST">
                    @csrf
                    @method('PATCH')
                    @foreach ($errors->buyer->all() as $error)
                        <p class="text-danger" role="alert">{{ $error }}</p>
                    @endforeach
                    <div class="form-row">
                        <div class="form-group col-md-6">
                            <label for="edit-buyer-company">Buyer company</label>
                            <input class="form-control" id="edit-buyer-company" name="company" maxlength="160" value="{{ $errors->buyer->any() ? old('company', $deal->buyer_company) : $deal->buyer_company }}" required>
                        </div>
                        <div class="form-group col-md-6">
                            <label for="edit-buyer-email">Verified buyer email</label>
                            <input class="form-control" id="edit-buyer-email" name="email" type="email" maxlength="254" value="{{ $errors->buyer->any() ? old('email', $deal->buyer_email) : $deal->buyer_email }}" required>
                        </div>
                    </div>
                    <button type="submit" class="btn btn-outline-primary">Save buyer details</button>
                </form>
            </details>
        @endif
    </div>
</section>

<section class="card mt-4">
    <div class="card-body">
        <h2 class="h4">Supplier shortlist</h2>
        <p class="text-muted">Use the quantity listed for a single condition. Approval requires an exact part and condition match and enough units for the full request.</p>
        @if ($errors->supplier->any())
            <div class="alert alert-danger" role="alert">
                <ul class="mb-0">
                    @foreach ($errors->supplier->all() as $error)
                        <li>{{ $error }}</li>
                    @endforeach
                </ul>
            </div>
        @endif
        @if ($errors->supplier_reply->any())
            <div class="alert alert-danger" role="alert">
                <ul class="mb-0">
                    @foreach ($errors->supplier_reply->all() as $error)
                        <li>{{ $error }}</li>
                    @endforeach
                </ul>
            </div>
        @endif
        @php($canSource = in_array($deal->status, ['new', 'needs_review', 'sourcing'], true))
        @if ($canSource)
            <form class="mb-4" method="POST" action="{{ route('panel.aviation-deals.suppliers.store', $deal->id) }}">
                @csrf
                <div class="form-row">
                    <div class="form-group col-md-6">
                        <label for="supplier-company">Supplier company</label>
                        <input class="form-control" id="supplier-company" name="company" maxlength="160" value="{{ old('company') }}" required>
                    </div>
                    <div class="form-group col-md-6">
                        <label for="supplier-email">Verified supplier email</label>
                        <input class="form-control" id="supplier-email" name="email" type="email" maxlength="254" value="{{ old('email') }}" required>
                    </div>
                    <div class="form-group col-md-6">
                        <label for="supplier-part">Listed part number</label>
                        <input class="form-control" id="supplier-part" name="part" maxlength="100" value="{{ old('part', $deal->part_number) }}" required>
                    </div>
                    <div class="form-group col-md-3">
                        <label for="supplier-condition">Listed condition</label>
                        <select class="form-control" id="supplier-condition" name="condition" required>
                            <option value="">Select</option>
                            @foreach (['NE', 'NS', 'OH', 'SV', 'AR'] as $condition)
                                <option value="{{ $condition }}" @selected(old('condition') === $condition)>{{ $condition }}</option>
                            @endforeach
                        </select>
                    </div>
                    <div class="form-group col-md-3">
                        <label for="supplier-quantity">Listed quantity</label>
                        <input class="form-control" id="supplier-quantity" name="quantity" type="number" min="1" max="2147483647" value="{{ old('quantity') }}" required>
                    </div>
                </div>
                <button class="btn btn-primary" type="submit">Save listing</button>
            </form>
        @endif
        <div class="table-responsive">
            <table class="table">
                <thead><tr><th scope="col">Supplier</th><th scope="col">Part</th><th scope="col">Condition</th><th scope="col">Stock</th><th scope="col">RFQ</th></tr></thead>
                <tbody>
                    @forelse ($suppliers as $supplier)
                        <tr>
                            <td>{{ $supplier->company }}<small class="d-block text-muted">{{ $supplier->email }}</small></td>
                            <td>{{ $supplier->part_number }}@unless($supplier->part_matches)<small class="d-block text-danger">Different part</small>@endunless</td>
                            <td>{{ $supplier->condition }}@unless($supplier->condition_matches)<small class="d-block text-danger">Condition mismatch</small>@endunless</td>
                            <td>{{ $supplier->quantity }}@unless($supplier->quantity_covers)<small class="d-block text-danger">Insufficient stock</small>@endunless</td>
                            <td>
                                @if ($supplier->rfq_id)
                                    <span class="d-block mb-2">RFQ #{{ $supplier->rfq_id }}</span>
                                    @if ($supplier->external_id)
                                        <a href="{{ rtrim(config('aviation.invoice_ninja_origin'), '/') }}/rfqs/{{ rawurlencode($supplier->external_id) }}/edit">Open Invoice Ninja draft</a>
                                        @if ($supplier->sent_at)
                                            <span class="d-block text-success">Send verified</span>
                                        @else
                                            <form class="mt-2" method="POST" action="{{ route('panel.aviation-deals.rfqs.sync', [$deal->id, $supplier->rfq_id]) }}">
                                                @csrf
                                                <button class="btn btn-outline-primary btn-sm" type="submit">Verify sent in Invoice Ninja</button>
                                            </form>
                                        @endif
                                    @elseif ($supplier->export_in_progress)
                                        <small class="text-muted">Check Invoice Ninja for FI-RFQ-{{ $supplier->rfq_id }} before retrying.</small>
                                    @elseif ($canSource && $supplier->part_matches && $supplier->condition_matches && $supplier->quantity_covers)
                                        <form method="POST" action="{{ route('panel.aviation-deals.rfqs.export', [$deal->id, $supplier->rfq_id]) }}">
                                            @csrf
                                            <button class="btn btn-outline-primary btn-sm" type="submit">Create unsent RFQ draft</button>
                                        </form>
                                    @endif
                                @elseif ($canSource && $supplier->part_matches && $supplier->condition_matches && $supplier->quantity_covers)
                                    <form method="POST" action="{{ route('panel.aviation-deals.suppliers.approve', [$deal->id, $supplier->id]) }}">
                                        @csrf
                                        <button class="btn btn-outline-primary btn-sm" type="submit">Approve for RFQ</button>
                                    </form>
                                @else
                                    —
                                @endif
                                @if ($supplier->rfq_id && $supplier->sent_at && in_array($supplier->rfq_status, ['sent', 'quoted'], true))
                                    <details class="mt-2" @if(old('rfq_id') == $supplier->rfq_id && $errors->supplier_reply->any()) open @endif>
                                        <summary>Record supplier reply</summary>
                                        <form class="mt-2" method="POST" action="{{ route('panel.aviation-deals.rfqs.replies.store', [$deal->id, $supplier->rfq_id]) }}">
                                            @csrf
                                            @foreach (['gmail_id' => 'Gmail message ID', 'thread_id' => 'Gmail thread ID', 'sender' => 'Verified sender email'] as $field => $label)
                                                <label for="reply-{{ $field }}-{{ $supplier->id }}">{{ $label }}</label>
                                                <input class="form-control form-control-sm mb-2" id="reply-{{ $field }}-{{ $supplier->id }}" name="{{ $field }}" type="{{ $field === 'sender' ? 'email' : 'text' }}" maxlength="{{ $field === 'sender' ? 254 : 128 }}"
                                                       value="{{ old('rfq_id') == $supplier->rfq_id ? old($field) : ($field === 'sender' ? $supplier->email : '') }}" required>
                                            @endforeach
                                            <label for="reply-body-{{ $supplier->id }}">Supplier quotation text</label>
                                            <textarea class="form-control form-control-sm mb-2" id="reply-body-{{ $supplier->id }}" name="reply_text" rows="5" maxlength="16000" required>{{ old('rfq_id') == $supplier->rfq_id ? old('reply_text') : '' }}</textarea>
                                            <p class="small text-muted">Use the original Gmail message and thread IDs. Paste the quotation or enter its verified terms on labeled lines: Unit price (USD 100.00), Condition, Certificates, MOQ, and Valid until UTC (YYYY-MM-DD HH:MM).</p>
                                            <button type="submit" class="btn btn-outline-primary btn-sm">Record offer</button>
                                        </form>
                                    </details>
                                @endif
                                @if ($canSource && ! $supplier->rfq_id)
                                    <details class="mt-2">
                                        <summary>Edit listing or supplier</summary>
                                        <form class="mt-2" method="POST" action="{{ route('panel.aviation-deals.suppliers.update', [$deal->id, $supplier->id]) }}">
                                            @csrf
                                            @method('PATCH')
                                            @foreach (['company' => ['Supplier company', $supplier->company, 'text', 160], 'email' => ['Verified supplier email', $supplier->email, 'email', 254], 'part' => ['Part number', $supplier->part_number, 'text', 100]] as $field => [$label, $value, $type, $limit])
                                                <label for="edit-{{ $field }}-{{ $supplier->id }}">{{ $label }}</label>
                                                <input class="form-control form-control-sm mb-2" id="edit-{{ $field }}-{{ $supplier->id }}" name="{{ $field }}" type="{{ $type }}" maxlength="{{ $limit }}" value="{{ $value }}" required>
                                            @endforeach
                                            <label for="edit-condition-{{ $supplier->id }}">Condition</label>
                                            <select class="form-control form-control-sm mb-2" id="edit-condition-{{ $supplier->id }}" name="condition" required>
                                                @foreach (['NE', 'NS', 'OH', 'SV', 'AR'] as $condition)
                                                    <option value="{{ $condition }}" @selected($supplier->condition === $condition)>{{ $condition }}</option>
                                                @endforeach
                                            </select>
                                            <label for="edit-quantity-{{ $supplier->id }}">Quantity</label>
                                            <input class="form-control form-control-sm mb-2" id="edit-quantity-{{ $supplier->id }}" name="quantity" type="number" min="1" max="2147483647" value="{{ $supplier->quantity }}" required>
                                            <button type="submit" class="btn btn-outline-primary btn-sm">Save changes</button>
                                        </form>
                                    </details>
                                    <details class="mt-2">
                                        <summary>Remove listing</summary>
                                        <form method="POST" action="{{ route('panel.aviation-deals.suppliers.delete', [$deal->id, $supplier->id]) }}">
                                            @csrf
                                            @method('DELETE')
                                            <button type="submit" class="btn btn-outline-danger btn-sm mt-2">Confirm removal</button>
                                        </form>
                                    </details>
                                @elseif ($canSource && $supplier->rfq_id && ! $supplier->external_id && ! $supplier->export_in_progress)
                                    <details class="mt-2">
                                        <summary>Remove internal RFQ</summary>
                                        <form method="POST" action="{{ route('panel.aviation-deals.rfqs.delete', [$deal->id, $supplier->rfq_id]) }}">
                                            @csrf
                                            @method('DELETE')
                                            <button type="submit" class="btn btn-outline-danger btn-sm mt-2">Confirm removal</button>
                                        </form>
                                    </details>
                                @endif
                            </td>
                        </tr>
                    @empty
                        <tr><td colspan="5">No supplier listings added.</td></tr>
                    @endforelse
                </tbody>
            </table>
        </div>
    </div>
</section>
<section class="card mt-4">
    <div class="card-body">
        <h2 class="h4">Supplier offers</h2>
        @if ($errors->pricing->any())
            <div class="alert alert-danger" role="alert">
                @foreach ($errors->pricing->all() as $error)
                    <div>{{ $error }}</div>
                @endforeach
            </div>
        @endif
        @php($canPrice = in_array($deal->status, ['quotes_received', 'quoted'], true))
        <div class="table-responsive">
            <table class="table">
                <thead><tr><th scope="col">Supplier</th><th scope="col">Unit price</th><th scope="col">Condition</th><th scope="col">Lead time</th><th scope="col">Certificates</th><th scope="col">Minimum order</th><th scope="col">Valid until</th><th scope="col">Review</th></tr></thead>
                <tbody>
                    @forelse ($offers as $offer)
                        <tr>
                            <td>{{ $offer->supplier }} <small class="d-block text-muted">RFQ #{{ $offer->rfq_id }}</small></td>
                            <td>{{ $offer->price !== null ? $offer->currency.' '.$offer->price : '—' }}</td>
                            <td>{{ $offer->condition ?: '—' }}</td>
                            <td>{{ $offer->lead_time_days !== null ? $offer->lead_time_days.' days' : '—' }}</td>
                            <td>{{ $offer->certificates ?: '—' }}</td>
                            <td>{{ $offer->moq ?? '—' }}</td>
                            <td>{{ $offer->valid_until ?: '—' }}</td>
                            <td>
                                {{ $offer->review_reasons ?: 'No parser flags' }}
                                @if ($canPrice && ! $offer->review_reasons && $offer->currency)
                                    @php($editingOffer = old('offer_id') == $offer->id && $errors->pricing->any())
                                    <details class="mt-2" @if($editingOffer) open @endif>
                                        <summary>Price buyer quote</summary>
                                        <form class="mt-2" method="POST" action="{{ route('panel.aviation-deals.offers.price', [$deal->id, $offer->id]) }}">
                                            @csrf
                                            <input type="hidden" name="offer_id" value="{{ $offer->id }}">
                                            <input type="hidden" name="request_key" value="{{ $editingOffer ? old('request_key') : (string) \Illuminate\Support\Str::uuid() }}">
                                            <label for="quote-currency-{{ $offer->id }}">Buyer currency</label>
                                            <input class="form-control form-control-sm mb-2" id="quote-currency-{{ $offer->id }}" name="quote_currency" maxlength="3" pattern="[A-Z]{3}" value="{{ $editingOffer ? old('quote_currency', $offer->currency) : $offer->currency }}" required>
                                            <label for="quote-precision-{{ $offer->id }}">Currency decimal places</label>
                                            <input class="form-control form-control-sm mb-2" id="quote-precision-{{ $offer->id }}" type="number" min="0" max="4" name="currency_places" value="{{ $editingOffer ? old('currency_places', 2) : 2 }}" required>
                                            @if (collect($rates)->contains('base', $offer->currency))
                                                <label for="quote-rate-{{ $offer->id }}">Exchange rate</label>
                                                <select class="form-control form-control-sm mb-2" id="quote-rate-{{ $offer->id }}" name="exchange_rate_id">
                                                    <option value="">Same currency</option>
                                                    @foreach (collect($rates)->where('base', $offer->currency) as $rate)
                                                        <option value="{{ $rate->id }}" @selected($editingOffer && old('exchange_rate_id') == $rate->id)>{{ $rate->base }} → {{ $rate->quote }} · {{ $rate->rate }} · {{ substr($rate->observed_at, 0, 10) }}</option>
                                                    @endforeach
                                                </select>
                                            @endif
                                            <button type="submit" class="btn btn-outline-primary btn-sm">Calculate draft</button>
                                        </form>
                                    </details>
                                @endif
                            </td>
                        </tr>
                    @empty
                        <tr><td colspan="8">No supplier offers recorded for this deal.</td></tr>
                    @endforelse
                </tbody>
            </table>
        </div>
    </div>
</section>
<section class="card mt-4">
    <div class="card-body">
        <h2 class="h4">Buyer quote versions</h2>
        <div class="table-responsive">
            <table class="table">
                <thead><tr><th scope="col">Version</th><th scope="col">Cost</th><th scope="col">Margin</th><th scope="col">Buyer total</th><th scope="col">Status</th><th scope="col">Review</th></tr></thead>
                <tbody>
                    @forelse ($quotes as $quote)
                        <tr>
                            <td>V{{ $quote->version }}</td>
                            <td>{{ $quote->currency }} {{ $quote->cost }}</td>
                            <td>{{ $quote->currency }} {{ $quote->margin }}</td>
                            <td>{{ $quote->currency }} {{ $quote->price }}</td>
                            <td>{{ ucfirst(str_replace('_', ' ', $quote->status)) }}</td>
                            <td>
                                @if ($quote->invoice_ninja_quote_id)
                                    <a href="{{ rtrim(config('aviation.invoice_ninja_origin'), '/') }}/quotes/{{ rawurlencode($quote->invoice_ninja_quote_id) }}/edit">Open Invoice Ninja quote</a>
                                    @if ($quote->gmail_draft_id)
                                        <span class="d-block text-success">Gmail draft recorded</span>
                                    @elseif ($canPrice && $quote->status === 'draft' && config('aviation.gmail_draft_webhook_token'))
                                        <form class="mt-2" method="POST" action="{{ route('panel.aviation-deals.quotes.gmail-draft', [$deal->id, $quote->id]) }}">
                                            @csrf
                                            <button type="submit" class="btn btn-outline-primary btn-sm">Create unsent Gmail draft</button>
                                        </form>
                                    @endif
                                    @if ($canPrice && $quote->status === 'draft')
                                        <form class="mt-2" method="POST" action="{{ route('panel.aviation-deals.quotes.sent', [$deal->id, $quote->id]) }}">
                                            @csrf
                                            <button type="submit" class="btn btn-outline-primary btn-sm">Verify quote sent</button>
                                        </form>
                                    @endif
                                @elseif ($quote->export_approved_at)
                                    @if ($canPrice && $quote->status === 'draft')
                                        <form method="POST" action="{{ route('panel.aviation-deals.quotes.document', [$deal->id, $quote->id]) }}">
                                            @csrf
                                            <button type="submit" class="btn btn-outline-primary btn-sm">Create quote and download PDF</button>
                                        </form>
                                    @endif
                                @elseif ($canPrice && $quote->status === 'draft')
                                    <form method="POST" action="{{ route('panel.aviation-deals.quotes.approve', [$deal->id, $quote->id]) }}">
                                        @csrf
                                        <button type="submit" class="btn btn-outline-primary btn-sm">Approve version {{ $quote->version }}</button>
                                    </form>
                                @endif
                                @if ($quote->status === 'sent' && $deal->status === 'quoted' && ! $order)
                                    <details class="mt-2">
                                        <summary>Record verified buyer PO</summary>
                                        <form class="mt-2" method="POST" action="{{ route('panel.aviation-deals.orders.store', [$deal->id, $quote->id]) }}">
                                            @csrf
                                            <label for="buyer-po-{{ $quote->id }}">Buyer PO number</label>
                                            <input class="form-control form-control-sm mb-2" id="buyer-po-{{ $quote->id }}" name="po_number" maxlength="160" required>
                                            <label for="buyer-po-gmail-{{ $quote->id }}">Original Gmail message ID</label>
                                            <input class="form-control form-control-sm mb-2" id="buyer-po-gmail-{{ $quote->id }}" name="gmail_id" maxlength="128" required>
                                            <label class="d-block"><input type="checkbox" name="verified" value="1" required> I verified the original buyer PO against this quote version and its terms.</label>
                                            <button type="submit" class="btn btn-outline-primary btn-sm">Record PO</button>
                                        </form>
                                    </details>
                                    @if ($canPrice)
                                        <details class="mt-2">
                                            <summary>Record buyer counter-offer</summary>
                                            <form class="mt-2" method="POST" action="{{ route('panel.aviation-deals.quotes.negotiate', [$deal->id, $quote->id]) }}">
                                                @csrf
                                                <label for="buyer-offer-{{ $quote->id }}">Buyer offer ({{ $quote->currency }}, total)</label>
                                                <input class="form-control form-control-sm mb-2" id="buyer-offer-{{ $quote->id }}" name="buyer_offer" inputmode="decimal" pattern="\d{1,14}(\.\d{1,4})?" required>
                                                <button type="submit" class="btn btn-outline-primary btn-sm">Propose reply</button>
                                            </form>
                                        </details>
                                    @endif
                                @endif
                            </td>
                        </tr>
                    @empty
                        <tr><td colspan="6">No buyer quote drafts yet.</td></tr>
                    @endforelse
                </tbody>
            </table>
        </div>
        @if ($negotiations)
            <h3 class="h5 mt-3">Negotiation</h3>
            <p class="text-muted small">Counter-offers stay between cost + 15% and cost + 30%. Every new price still needs your approval above.</p>
            <div class="table-responsive">
                <table class="table table-sm">
                    <thead><tr><th scope="col">On</th><th scope="col">Buyer offer</th><th scope="col">Floor</th><th scope="col">Proposal</th><th scope="col">New version</th><th scope="col">By</th></tr></thead>
                    <tbody>
                        @foreach ($negotiations as $round)
                            <tr>
                                <td>V{{ $round->base_version }}</td>
                                <td>{{ $round->buyer_offer }}</td>
                                <td>{{ $round->floor_price }}</td>
                                <td>{{ $round->decision === 'refer' ? 'Your decision' : ucfirst($round->decision).' at '.$round->proposed_price }}</td>
                                <td>{{ $round->quote_version ? 'V'.$round->quote_version : '—' }}</td>
                                <td>{{ $round->actor }}</td>
                            </tr>
                        @endforeach
                    </tbody>
                </table>
            </div>
        @endif
    </div>
</section>
<section class="card mt-4">
    <div class="card-body">
        <h2 class="h4">Orders and invoice</h2>
        @if ($order)
            <p>Buyer PO <strong>{{ $order->po_number }}</strong> · Quote V{{ $order->quote_version }}</p>
            @if ($order->invoice_id)
                <p><a href="{{ rtrim(config('aviation.invoice_ninja_origin'), '/') }}/invoices/{{ rawurlencode($order->invoice_id) }}/edit">Open buyer invoice</a></p>
            @else
                <form method="POST" action="{{ route('panel.aviation-deals.orders.invoice', [$deal->id, $order->buyer_po_id]) }}">
                    @csrf
                    <button type="submit" class="btn btn-outline-primary">Create buyer invoice</button>
                </form>
            @endif
            @if ($order->supplier_purchase_id)
                <hr>
                <h3 class="h6">Supplier purchase</h3>
                <p>{{ $order->supplier_name }} · {{ $order->quantity }} × {{ $order->currency }} {{ $order->unit_cost }}</p>
                @if ($order->purchase_order_id)
                    <a href="{{ rtrim(config('aviation.invoice_ninja_origin'), '/') }}/purchase_orders/{{ rawurlencode($order->purchase_order_id) }}/edit">Open supplier PO</a>
                @elseif ($deal->status === 'po_received')
                    <form method="POST" action="{{ route('panel.aviation-deals.orders.supplier-po', [$deal->id, $order->supplier_purchase_id]) }}">
                        @csrf
                        <label class="d-block"><input type="checkbox" name="verified" value="1" required> I verified supplier availability, cost, currency, and terms.</label>
                        <button type="submit" class="btn btn-outline-primary">Approve and create unsent supplier PO</button>
                    </form>
                @endif
            @endif
        @else
            <p class="mb-0">No verified buyer PO recorded.</p>
        @endif
    </div>
</section>
@if (in_array($deal->status, ['po_received', 'shipping', 'delivered'], true))
    @include('panel.aviation-deals.shipping')
@endif
@if ($order?->purchase_order_id && $order->invoice_id && in_array($deal->status, ['po_received', 'shipping', 'delivered'], true))
    <section class="card mt-4">
        <div class="card-body">
            <h2 class="h4">Fulfillment</h2>
            <form method="POST" action="{{ route('panel.aviation-deals.fulfillment.update', $deal->id) }}">
                @csrf
                @method('PATCH')
                <div class="form-row">
                    @foreach (['acknowledgment' => 'Supplier acknowledgment', 'shipment_reference' => 'Shipment or tracking reference', 'delivery_reference' => 'Delivery confirmation reference', 'certificate_reference' => 'Certificate reference', 'supplier_bill_reference' => 'Supplier bill reference', 'buyer_payment_reference' => 'Buyer payment reference'] as $field => $label)
                        <div class="form-group col-md-6">
                            <label for="fulfillment-{{ $field }}">{{ $label }}</label>
                            <input class="form-control" id="fulfillment-{{ $field }}" name="{{ $field }}" maxlength="160" value="{{ $fulfillment?->{$field} }}">
                        </div>
                    @endforeach
                </div>
                <button class="btn btn-outline-primary" type="submit">Save fulfillment references</button>
            </form>
        </div>
    </section>
@endif
@include('panel.aviation-deals.timeline')
@endsection
