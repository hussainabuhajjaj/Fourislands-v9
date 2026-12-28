@extends('panel.layout.master', ['title' => 'Aviation Deal '.$deal->id])

@include('panel.aviation-deals._ui')
@php
    $phases = \App\Http\Controllers\Panel\AviationDealController::PHASES;
    $stage = \App\Http\Controllers\Panel\AviationDealController::STAGES[$deal->status] ?? null;
    $phase = $stage[2] ?? -1;
@endphp

@section('content')
<a href="{{ route('panel.aviation-deals.index') }}" class="d-inline-flex align-items-center mb-3 fi-card-link"><i class="fa fa-arrow-left mr-2" aria-hidden="true"></i>All deals</a>
@if (session('marketplace_saved'))
    <div class="alert alert-success" role="status">{{ session('marketplace_saved') }}</div>
@endif
<section class="card">
    <div class="card-body">
        <div class="fi-head">
            <div>
                <h2 class="h4 mb-0"><bdi>{{ $deal->part_number }}</bdi> <span class="text-muted">· Deal #{{ $deal->id }}</span></h2>
                <p class="mb-0"><bdi>{{ $deal->buyer_company }}</bdi> · <span class="fi-num">{{ $deal->quantity }} × {{ $deal->condition }}</span></p>
            </div>
            <span class="fi-stage {{ $deal->status === 'needs_review' ? 'fi-stage--you' : '' }}">{{ $stage[0] ?? ucfirst(str_replace('_', ' ', $deal->status)) }}</span>
        </div>
        @if ($stage)
            <ol class="fi-track" aria-label="Deal progress">
                @foreach ($phases as $i => $name)
                    <li class="{{ $i < $phase ? 'is-done' : ($i === $phase ? 'is-now' : '') }}" @if ($i === $phase) aria-current="step" @endif>{{ $name }}</li>
                @endforeach
            </ol>
            <p class="fi-track-now">Step {{ $phase + 1 }} of {{ count($phases) }} · {{ $phases[$phase] }}</p>
            <div class="fi-next" role="status">
                <i class="fa fa-arrow-right" aria-hidden="true"></i>
                <div><strong>Next step</strong>{{ $nextStep ?? $stage[1] }}</div>
            </div>
        @endif
        @if (in_array($deal->status, ['new', 'needs_review', 'sourcing', 'rfq_sent', 'quotes_received', 'quoted'], true))
            {{-- The buyer said no, or the part cannot be supplied: the operator ends the deal. --}}
            <form method="POST" action="{{ route('panel.aviation-deals.close', $deal->id) }}" class="form-inline mb-3">
                @csrf
                <label class="sr-only" for="close-reason">Reason for closing deal {{ $deal->id }} as lost</label>
                <input id="close-reason" name="reason" class="form-control form-control-sm mr-2" required minlength="3" maxlength="300"
                    placeholder="Reason, e.g. buyer declined our price" aria-describedby="close-help">
                <button type="submit" class="btn btn-outline-danger btn-sm">Close as lost</button>
                <small id="close-help" class="fi-muted ml-2">Final: the agents stop working on this deal.</small>
                @if ($errors->close->any())
                    <span class="text-danger ml-2" role="alert">{{ $errors->close->first() }}</span>
                @endif
            </form>
        @endif
        @if ($failedSends)
            <section class="mb-3" aria-labelledby="failed-sends-title">
                <h3 class="h6" id="failed-sends-title">Emails that could not be sent</h3>
                <ul class="list-unstyled mb-0">
                    @foreach ($failedSends as $failed)
                        <li class="mb-1">
                            <form method="POST" action="{{ route('panel.aviation-deals.retry-send', [$deal->id, $failed->id]) }}" class="form-inline">
                                @csrf
                                <span class="mr-2">{{ $failed->label }} · <span class="text-warning">{{ $failed->error }}</span></span>
                                <button type="submit" class="btn btn-outline-primary btn-sm">Retry send</button>
                            </form>
                        </li>
                    @endforeach
                </ul>
                @if ($errors->retry->any())
                    <span class="text-danger" role="alert">{{ $errors->retry->first() }}</span>
                @endif
            </section>
        @endif
        @if (str_ends_with((string) $deal->buyer_email, '@email-needed.invalid'))
            {{-- StockMarket digests name the buyer but not its email (053); quoting waits for it. --}}
            <form method="POST" action="{{ route('panel.aviation-deals.buyer-email', $deal->id) }}" class="form-inline mb-3">
                @csrf
                <label class="mr-2" for="buyer-email">Buyer email</label>
                <input id="buyer-email" name="email" type="email" class="form-control form-control-sm mr-2" required maxlength="254"
                    dir="ltr" autocomplete="off" aria-describedby="buyer-email-help">
                <button type="submit" class="btn btn-primary btn-sm">Save buyer email</button>
                <small id="buyer-email-help" class="fi-muted ml-2">From the request on StockMarket. The agent quotes the buyer once it is set.</small>
                @if ($errors->buyer->any())
                    <span class="text-danger ml-2" role="alert">{{ $errors->buyer->first() }}</span>
                @endif
            </form>
        @endif
        <dl class="fi-facts">
            @foreach (['Buyer email' => str_ends_with((string) $deal->buyer_email, '@email-needed.invalid') ? '' : $deal->buyer_email, 'Certificates' => $deal->certificates, 'Also accepts' => implode(', ', $terms['alternates']), 'Urgency' => $terms['aog'] ? 'AOG' : '', 'Source' => $deal->source, 'Reference' => $deal->reference] as $label => $value)
                <div><dt>{{ $label }}</dt><dd><bdi>{{ $value ?: '—' }}</bdi></dd></div>
            @endforeach
        </dl>
        <nav class="fi-jump" aria-label="Sections on this page">
            @foreach (['deal-suppliers' => 'Suppliers', 'deal-offers' => 'Offers', 'deal-quotes' => 'Quotes', 'deal-order' => 'Order', 'deal-timeline' => 'Timeline'] as $anchor => $label)
                <a href="#{{ $anchor }}">{{ $label }}</a>
            @endforeach
        </nav>
        @if (in_array($deal->status, ['new', 'needs_review', 'sourcing', 'rfq_sent', 'quotes_received'], true))
            <details class="mt-3" @if($errors->terms->any()) open @endif>
                <summary>Accepted conditions and urgency</summary>
                <form class="mt-3" action="{{ route('panel.aviation-deals.terms.update', $deal->id) }}" method="POST">
                    @csrf
                    @method('PATCH')
                    @foreach ($errors->terms->all() as $error)
                        <p class="text-danger" role="alert">{{ $error }}</p>
                    @endforeach
                    {{-- A group, not a fieldset: the panel stylesheet squeezes <legend> to one letter per line. --}}
                    <div class="form-group" role="group" aria-labelledby="terms-alternates">
                        <p class="mb-2" id="terms-alternates">Besides {{ $deal->condition ?: 'the requested condition' }}, the buyer also accepts</p>
                        @foreach (['NE' => 'New', 'NS' => 'New surplus', 'OH' => 'Overhauled', 'SV' => 'Serviceable', 'AR' => 'As removed'] as $code => $name)
                            @continue($code === strtoupper((string) $deal->condition))
                            <div class="form-check form-check-inline">
                                <input class="form-check-input" type="checkbox" id="terms-{{ $code }}" name="alternates[]" value="{{ $code }}" @checked(in_array($code, $terms['alternates'], true))>
                                <label class="form-check-label" for="terms-{{ $code }}">{{ $code }} · {{ $name }}</label>
                            </div>
                        @endforeach
                    </div>
                    <div class="form-check mb-3">
                        <input type="hidden" name="aog" value="0">
                        <input class="form-check-input" type="checkbox" id="terms-aog" name="aog" value="1" @checked($terms['aog'])>
                        <label class="form-check-label" for="terms-aog">AOG · urgent, RFQs ask sellers to reply as soon as possible</label>
                    </div>
                    <p class="text-muted small">Used in RFQs drafted from now on. Sellers listing an accepted condition can be approved. Tick a condition only if the buyer accepts it: offers in it can then be quoted, and quotes up to your limit go out without your approval.</p>
                    <button type="submit" class="btn btn-outline-primary">Save conditions and urgency</button>
                </form>
            </details>
        @endif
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

<section class="card mt-4" id="deal-suppliers">
    <div class="card-body">
        <h2 class="h4">Supplier shortlist</h2>
        <p class="text-muted">Use the quantity listed for a single condition. Approval requires an exact part, the requested or an accepted condition, and enough units for the full request.</p>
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
        @php($canSource = in_array($deal->status, ['new', 'needs_review', 'sourcing', 'rfq_sent', 'quotes_received'], true))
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
        @if (in_array($deal->status, ['needs_review', 'sourcing', 'rfq_sent', 'quotes_received'], true))
            <div class="d-flex flex-wrap align-items-center mb-3">
                <form class="mr-3 mb-2" method="POST" action="{{ route('panel.aviation-deals.suppliers.search', $deal->id) }}">
                    @csrf
                    <button class="btn btn-outline-primary btn-sm" type="submit" @disabled(in_array($supplierSearch?->status, ['queued', 'claimed'], true))>Find more suppliers</button>
                </form>
                <small class="text-muted mb-2">
                    @if (! $supplierSearch)
                        The agent searches outside the marketplace by itself once every seller has declined or stayed silent for 3 days.
                    @elseif (in_array($supplierSearch->status, ['queued', 'claimed'], true))
                        Agent search in progress.
                    @elseif ($supplierSearch->status === 'failed')
                        Last agent search failed: {{ $supplierSearch->note }}. Try again or source manually.
                    @else
                        Last agent search found {{ $supplierSearch->found }} {{ \Illuminate\Support\Str::plural('supplier', $supplierSearch->found) }}.
                        @if ($supplierSearch->note)
                            <span class="d-block">Agent notes: {{ $supplierSearch->note }}.</span>
                        @endif
                    @endif
                </small>
            </div>
            @if ($leads)
                <details class="mb-3">
                    <summary>Companies the agent found but could not use ({{ count($leads) }})</summary>
                    <p class="text-muted small mt-2">From web searches, not checked. Look up the sales email yourself, then add the company with Save listing.</p>
                    <ul class="mb-0">
                        @foreach ($leads as $lead)
                            <li><bdi>{{ $lead->company }}</bdi> · {{ $lead->reason }}
                                @if ($lead->source_url) · <a href="{{ $lead->source_url }}" target="_blank" rel="noopener noreferrer nofollow">Listing<span class="sr-only"> of {{ $lead->company }}</span></a>@endif
                                @if ($lead->website) · <a href="https://{{ $lead->website }}/" target="_blank" rel="noopener noreferrer nofollow">{{ $lead->website }}</a>@endif
                            </li>
                        @endforeach
                    </ul>
                </details>
            @endif
        @endif
        <div class="table-responsive">
            <table class="table fi-rows">
                <thead><tr><th scope="col">Supplier</th><th scope="col">Part</th><th scope="col">Condition</th><th scope="col">Stock</th><th scope="col">RFQ</th></tr></thead>
                <tbody>
                    @forelse ($suppliers as $supplier)
                        <tr>
                            <td data-label="Supplier">{{ $supplier->company }}<small class="d-block text-muted">{{ $supplier->email }}</small>@if ($supplier->found_by)<small class="d-block text-info">Found by agent, not confirmed · <a href="{{ $supplier->source_url }}" target="_blank" rel="noopener noreferrer nofollow">source</a></small>@endif</td>
                            <td data-label="Part">{{ $supplier->part_number }}@unless($supplier->part_matches)<small class="d-block text-danger">Different part</small>@endunless</td>
                            <td data-label="Condition">{{ $supplier->condition }}@unless($supplier->condition_matches)<small class="d-block text-danger">Condition mismatch</small>@endunless</td>
                            <td data-label="Stock">{{ $supplier->quantity ?? 'Ask in RFQ' }}@unless($supplier->quantity_covers)<small class="d-block text-danger">Insufficient stock</small>@endunless</td>
                            <td data-label="RFQ">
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
                                    @elseif ($deal->status === 'sourcing' && $supplier->part_matches && $supplier->condition_matches && $supplier->quantity_covers)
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
                                @if (in_array($supplier->rfq_status, ['out_of_stock', 'no_bid'], true))
                                    <span class="d-block text-danger">Declined: {{ $supplier->rfq_status === 'out_of_stock' ? 'no stock' : 'will not quote' }}</span>
                                @elseif ($supplier->rfq_id && $supplier->sent_at && $supplier->rfq_status === 'sent')
                                    <details class="mt-2">
                                        <summary>Seller declined</summary>
                                        <form class="mt-2" method="POST" action="{{ route('panel.aviation-deals.rfqs.decline', [$deal->id, $supplier->rfq_id]) }}">
                                            @csrf
                                            <button class="btn btn-outline-danger btn-sm mb-1" name="outcome" value="out_of_stock" type="submit">No stock</button>
                                            <button class="btn btn-outline-danger btn-sm mb-1" name="outcome" value="no_bid" type="submit">Will not quote</button>
                                        </form>
                                    </details>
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
<section class="card mt-4" id="deal-offers">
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
            <table class="table fi-rows">
                <thead><tr><th scope="col">Supplier</th><th scope="col">Unit price</th><th scope="col">Condition</th><th scope="col">Lead time</th><th scope="col">Certificates</th><th scope="col">Minimum order</th><th scope="col">Valid until</th><th scope="col">Review</th></tr></thead>
                <tbody>
                    @forelse ($offers as $offer)
                        <tr>
                            <td data-label="Supplier">{{ $offer->supplier }} <small class="d-block text-muted">RFQ #{{ $offer->rfq_id }}</small></td>
                            <td data-label="Unit price">{{ $offer->price !== null ? $offer->currency.' '.$offer->price : '—' }}</td>
                            <td data-label="Condition">{{ $offer->condition ?: '—' }}</td>
                            <td data-label="Lead time">{{ $offer->lead_time_days !== null ? $offer->lead_time_days.' days' : '—' }}</td>
                            <td data-label="Certificates">{{ $offer->certificates ?: '—' }}</td>
                            <td data-label="Minimum order">{{ $offer->moq ?? '—' }}</td>
                            <td data-label="Valid until">{{ $offer->valid_until ?: '—' }}</td>
                            <td data-label="Review">
                                {{ $offer->review_reasons ?: 'No parser flags' }}
                                @if (str_contains((string) $offer->review_reasons, 'colleague_address'))
                                    <form class="mt-2" method="POST" action="{{ route('panel.aviation-deals.offers.accept-sender', [$deal->id, $offer->id]) }}">
                                        @csrf
                                        <button type="submit" class="btn btn-outline-secondary btn-sm">Accept sender for this supplier</button>
                                    </form>
                                @endif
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
<section class="card mt-4" id="deal-quotes">
    <div class="card-body">
        <h2 class="h4">Buyer quote versions</h2>
        @if (in_array($deal->status, ['new', 'needs_review', 'sourcing', 'rfq_sent', 'quotes_received', 'quoted'], true))
            <form method="POST" action="{{ route('panel.aviation-deals.markup.update', $deal->id) }}" class="form-inline mb-3">
                @csrf
                @method('PATCH')
                <label class="mr-2" for="deal-markup">Markup for this deal (%)</label>
                <input id="deal-markup" name="percent" type="number" min="15" max="99" step="0.01" class="form-control form-control-sm mr-2"
                    value="{{ $errors->markup->any() ? old('percent') : $markup }}" placeholder="Standard" aria-describedby="deal-markup-help">
                <button type="submit" class="btn btn-outline-primary btn-sm">Save markup</button>
                <small id="deal-markup-help" class="fi-muted ml-2">Leave empty for the standard markup. A quote waiting for your approval is priced again.</small>
                @if ($errors->markup->any())
                    <span class="text-danger ml-2" role="alert">{{ $errors->markup->first() }}</span>
                @endif
            </form>
        @endif
        <div class="table-responsive">
            <table class="table fi-rows">
                <thead><tr><th scope="col">Version</th><th scope="col">Cost</th><th scope="col">Margin</th><th scope="col">Buyer total</th><th scope="col">Status</th><th scope="col">Review</th></tr></thead>
                <tbody>
                    @forelse ($quotes as $quote)
                        <tr>
                            <td data-label="Version">V{{ $quote->version }}</td>
                            <td data-label="Cost">{{ $quote->currency }} {{ $quote->cost }}</td>
                            <td data-label="Margin">{{ $quote->currency }} {{ $quote->margin }}</td>
                            <td data-label="Buyer total">{{ $quote->currency }} {{ $quote->price }}</td>
                            <td data-label="Status">{{ ucfirst(str_replace('_', ' ', $quote->status)) }}</td>
                            <td data-label="Review">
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
                                @elseif ($canPrice && $quote->status === 'draft' && $quote->blocked)
                                    <span>Cannot be approved yet. {{ $quote->blocked }}</span>
                                @elseif ($canPrice && $quote->status === 'draft')
                                    <form method="POST" action="{{ route('panel.aviation-deals.quotes.approve', [$deal->id, $quote->id]) }}">
                                        @csrf
                                        <button type="submit" class="btn btn-outline-primary btn-sm">Approve V{{ $quote->version }} and send to buyer</button>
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
                <table class="table table-sm fi-rows">
                    <thead><tr><th scope="col">On</th><th scope="col">Buyer offer</th><th scope="col">Floor</th><th scope="col">Proposal</th><th scope="col">New version</th><th scope="col">By</th></tr></thead>
                    <tbody>
                        @foreach ($negotiations as $round)
                            <tr>
                                <td data-label="On">V{{ $round->base_version }}</td>
                                <td data-label="Buyer offer">{{ $round->buyer_offer }}</td>
                                <td data-label="Floor">{{ $round->floor_price }}</td>
                                <td data-label="Proposal">{{ $round->decision === 'refer' ? 'Your decision' : ucfirst($round->decision).' at '.$round->proposed_price }}</td>
                                <td data-label="New version">{{ $round->quote_version ? 'V'.$round->quote_version : '—' }}</td>
                                <td data-label="By">{{ $round->actor }}</td>
                            </tr>
                        @endforeach
                    </tbody>
                </table>
            </div>
        @endif
    </div>
</section>
<section class="card mt-4" id="deal-order">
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
