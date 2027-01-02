@extends('panel.layout.master', ['title' => 'Aviation Deals'])
@include('panel.aviation-deals._ui')

@php
    $stages = \App\Http\Controllers\Panel\AviationDealController::STAGES;
    $mode = $control->mode ?? 'paused';
    $modes = [
        'paused' => ['Paused', 'Kill switch. Every agent stops.'],
        'shadow' => ['Shadow', 'Reads and records new requests for review. No labels, drafts or emails.'],
        'draft' => ['Draft', 'Prepares unsent drafts only.'],
        'send' => ['Send', 'Sends approved messages and the routine types ticked below.'],
    ];
@endphp

@section('content')
@if ($errors->any())
    <div class="alert alert-danger" role="alert">
        <ul class="mb-0">
            @foreach ($errors->all() as $error)
                <li>{{ $error }}</li>
            @endforeach
        </ul>
    </div>
@endif

<div class="row">
    <div class="col-xl-7">
        <section class="kt-portlet" aria-labelledby="deals-title">
            <div class="kt-portlet__head">
                <div class="kt-portlet__head-label"><h2 class="kt-portlet__head-title" id="deals-title">Deals ({{ count($deals) }})</h2></div>
                <a class="fi-card-link" href="{{ route('panel.aviation-deals.board') }}">Agent board</a>
                <a class="fi-card-link" href="{{ route('panel.aviation-deals.reports') }}">Reports</a>
            </div>
            @if ($deals)
                <table class="table fi-rows">
                    <thead><tr><th scope="col">Part</th><th scope="col">Buyer</th><th scope="col">Stage</th></tr></thead>
                    <tbody>
                        @foreach ($deals as $deal)
                            <tr>
                                <td data-label="Part">
                                    <a href="{{ route('panel.aviation-deals.show', $deal->id) }}"><strong><bdi>{{ $deal->part_number }}</bdi></strong></a>
                                    <span class="d-block fi-muted fi-num">#{{ $deal->id }} · {{ $deal->quantity }} × {{ $deal->condition }}</span>
                                </td>
                                <td data-label="Buyer"><bdi>{{ $deal->buyer_company }}</bdi></td>
                                <td data-label="Stage">
                                    <span class="fi-stage {{ $deal->status === 'needs_review' ? 'fi-stage--you' : '' }}">{{ $stages[$deal->status][0] ?? ucfirst(str_replace('_', ' ', $deal->status)) }}</span>
                                </td>
                            </tr>
                        @endforeach
                    </tbody>
                </table>
            @else
                <p class="fi-empty-state m-4">No aviation deals yet. Add one from a verified marketplace request.</p>
            @endif
        </section>
    </div>

    <div class="col-xl-5">
        <section class="kt-portlet" aria-labelledby="new-deal-title">
            <div class="kt-portlet__head">
                <div class="kt-portlet__head-label"><h2 class="kt-portlet__head-title" id="new-deal-title">New marketplace deal</h2></div>
            </div>
            <div class="kt-portlet__body">
                <p class="fi-muted">Enter one part from a StockMarket.aero request after verifying the buyer’s email.</p>
                <form method="POST" action="{{ route('panel.aviation-deals.store') }}">
                    @csrf
                    @foreach (['reference' => ['Listing reference', 160], 'company' => ['Buyer company', 160], 'email' => ['Verified buyer email', 254], 'part' => ['Part number', 100]] as $name => [$label, $limit])
                        <div class="form-group">
                            <label for="marketplace-{{ $name }}">{{ $label }}</label>
                            <input class="form-control @error($name) is-invalid @enderror" id="marketplace-{{ $name }}" name="{{ $name }}" type="{{ $name === 'email' ? 'email' : 'text' }}" maxlength="{{ $limit }}" value="{{ old($name) }}" @if ($name === 'email') dir="ltr" autocomplete="off" @endif required>
                        </div>
                    @endforeach
                    <div class="form-row">
                        <div class="form-group col-6">
                            <label for="marketplace-quantity">Quantity</label>
                            <input class="form-control @error('quantity') is-invalid @enderror" id="marketplace-quantity" type="number" inputmode="numeric" name="quantity" min="1" max="2147483647" value="{{ old('quantity') }}" required>
                        </div>
                        <div class="form-group col-6">
                            <label for="marketplace-condition">Condition</label>
                            <select class="form-control @error('condition') is-invalid @enderror" id="marketplace-condition" name="condition" required>
                                <option value="">Select</option>
                                @foreach (['NE' => 'NE · New', 'NS' => 'NS · New surplus', 'OH' => 'OH · Overhauled', 'SV' => 'SV · Serviceable', 'AR' => 'AR · As removed'] as $condition => $label)
                                    <option value="{{ $condition }}" @selected(old('condition') === $condition)>{{ $label }}</option>
                                @endforeach
                            </select>
                        </div>
                    </div>
                    <div class="form-group">
                        <label for="marketplace-certificates">Certificates</label>
                        <input class="form-control" id="marketplace-certificates" name="certificates" maxlength="300" value="{{ old('certificates') }}" aria-describedby="marketplace-certificates-help">
                        <small class="form-text" id="marketplace-certificates-help">Separate with commas, for example 8130-3, EASA Form 1</small>
                    </div>
                    <button type="submit" class="btn btn-primary">Save for review</button>
                </form>
            </div>
        </section>
    </div>
</div>

<section class="kt-portlet" aria-labelledby="agent-control-title">
    <div class="kt-portlet__head">
        <div class="kt-portlet__head-label"><h2 class="kt-portlet__head-title" id="agent-control-title">Agent control</h2></div>
        <span class="fi-agent">
            <span class="fi-dot fi-dot--{{ $mode }}" aria-hidden="true"></span>
            <span>Agents are <strong>{{ $mode }}</strong></span>
        </span>
    </div>
    <div class="kt-portlet__body">
        @if ($control?->changed_by)
            <p class="fi-muted">Changed by {{ $control->changed_by }} at <span class="fi-num">{{ $control->changed_at ? \Carbon\Carbon::parse($control->changed_at)->format('j M Y, H:i') : '' }}</span></p>
        @endif
        @if (session('agents_saved'))
            <div class="alert alert-success" role="status">{{ session('agents_saved') }}</div>
        @endif
        @if ($errors->agents->any())
            <div class="alert alert-danger" role="alert">{{ $errors->agents->first() }}</div>
        @endif
        <form method="POST" action="{{ route('panel.aviation-deals.agent-control.update') }}">
            @csrf
            @method('PATCH')
            <fieldset class="fi-modes">
                <legend>Mode</legend>
                @foreach ($modes as $value => [$label, $help])
                    <label class="fi-mode">
                        <input type="radio" name="mode" value="{{ $value }}" @checked(old('mode', $mode) === $value) required>
                        <strong>{{ $label }}</strong>
                        <span>{{ $help }}</span>
                    </label>
                @endforeach
            </fieldset>
            <p class="fi-muted">In Send mode the agents send buyer quotes and counter-offers up to your limit. Larger ones wait for you on the Agent Board. Prices always come from your margin rules.</p>

            <div class="form-row">
                <fieldset class="form-group col-md-6 fi-plain">
                    <legend class="col-form-label pt-0">Send automatically in Send mode</legend>
                    @foreach (['intake_acknowledgement' => 'Buyer acknowledgements', 'supplier_rfq' => 'Supplier RFQs', 'supplier_follow_up' => 'Supplier follow-up questions', 'supplier_chase' => 'Reminders to suppliers who have not replied', 'buyer_condition_question' => 'Asking the buyer about the condition suppliers offer', 'buyer_quote_reminder' => 'Reminders to buyers who have not answered a quote'] as $type => $label)
                        <div class="form-check">
                            <input class="form-check-input" type="checkbox" id="auto-{{ $type }}" name="auto_send_types[]" value="{{ $type }}"
                                @checked(in_array($type, old('auto_send_types', isset($control->auto_send_types) ? explode(',', trim($control->auto_send_types, '{}')) : []), true))>
                            <label class="form-check-label" for="auto-{{ $type }}">{{ $label }}</label>
                        </div>
                    @endforeach
                </fieldset>
                <div class="form-group col-md-6">
                    <label for="agent-reviewer">Reviewer email for agent notifications</label>
                    <input class="form-control" id="agent-reviewer" name="reviewer_email" type="email" dir="ltr" maxlength="254" value="{{ old('reviewer_email', $control->reviewer_email ?? '') }}">
                </div>
            </div>
            <div class="form-row">
                @foreach (['quote_limit' => 'Buyer quotes without my approval, up to (USD)', 'order_limit' => 'Supplier orders without my approval, up to (USD)'] as $field => $label)
                    <div class="form-group col-md-6">
                        <label for="agent-{{ $field }}">{{ $label }}</label>
                        <input class="form-control" id="agent-{{ $field }}" name="{{ $field }}" type="number" min="0.01" step="0.01" dir="ltr" value="{{ old($field, $limits->$field ?? '') }}">
                        <small class="form-text">Total per {{ $field === 'quote_limit' ? 'quote' : 'order' }}. Leave empty to approve every one yourself.</small>
                    </div>
                @endforeach
            </div>
            <div class="form-group">
                <label for="agent-allowlist">Only send to</label>
                <textarea class="form-control" id="agent-allowlist" name="recipient_allowlist" rows="3" maxlength="2000" dir="ltr" aria-describedby="agent-allowlist-help">{{ old('recipient_allowlist', isset($control->recipient_allowlist) ? str_replace(',', "\n", trim($control->recipient_allowlist, '{}')) : '') }}</textarea>
                <small class="form-text" id="agent-allowlist-help">One address or @domain per line. Leave empty to allow any recipient.</small>
            </div>
            <button type="submit" class="btn btn-primary">Save agent settings</button>
        </form>

        <h3 class="h5 mt-4" id="mailbox-title">Mailbox</h3>
        <p class="fi-muted">The agents read, label and draft in your Gmail. Connect it once in
            <a href="{{ rtrim(config('aviation.n8n_url'), '/') }}/home/credentials" target="_blank" rel="noopener">n8n credentials</a>
            with <strong>Sign in with Google</strong> on the Gmail credential. Your password is never stored here or in n8n.</p>
        @if (session('mailbox_saved'))
            <div class="alert alert-success" role="status">{{ session('mailbox_saved') }}</div>
        @endif
        @if ($errors->mailbox->any())
            <div class="alert alert-danger" role="alert">{{ $errors->mailbox->first() }}</div>
        @endif
        <form method="POST" action="{{ route('panel.aviation-deals.agent-mailbox.update') }}" aria-labelledby="mailbox-title">
            @csrf
            @method('PATCH')
            <div class="form-row">
                <div class="form-group col-md-6">
                    <label for="mailbox-address">Live mailbox address</label>
                    <input class="form-control" id="mailbox-address" name="mailbox_address" type="email" dir="ltr" maxlength="254" value="{{ old('mailbox_address', $control->mailbox_address ?? '') }}">
                </div>
                <div class="form-group col-md-6">
                    <label for="mailbox-sender">Sender name</label>
                    <input class="form-control" id="mailbox-sender" name="sender_name" maxlength="120" value="{{ old('sender_name', $control->sender_name ?? '') }}">
                </div>
            </div>
            <div class="form-group">
                <label for="mailbox-signature">Signature</label>
                <textarea class="form-control" id="mailbox-signature" name="signature" rows="4" maxlength="2000">{{ old('signature', $control->signature ?? '') }}</textarea>
            </div>
            <button type="submit" class="btn btn-primary">Save mailbox</button>
        </form>
    </div>
</section>
@endsection
