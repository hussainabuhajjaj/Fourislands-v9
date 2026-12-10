@extends('panel.layout.master', ['title' => 'Agent Board'])
@include('panel.aviation-deals._ui')

@php
    $stages = \App\Http\Controllers\Panel\AviationDealController::STAGES;
    $mode = $control->mode ?? 'paused';
    $modeHelp = [
        'paused' => 'Agents are stopped. Nothing is read or sent.',
        'shadow' => 'Agents read and record new requests only.',
        'draft' => 'Agents prepare drafts. Nothing is sent.',
        'send' => 'Agents send approved and routine messages.',
    ];
    $humanize = fn ($value) => ucfirst(str_replace('_', ' ', (string) $value));
    $messageType = fn ($type) => ['supplier_rfq' => 'Supplier RFQ'][$type] ?? $humanize($type);
    $nextStep = fn ($deal) => $deal->next_step ?? $stages[$deal->status][1] ?? '—';
    // Deals with a draft are already listed by their draft.
    $todo = array_filter($deals, fn ($deal) => $deal->pending_approvals == 0 && str_starts_with($nextStep($deal), 'You:'));
@endphp

@section('content')
<div class="fi-head">
    <span class="fi-agent">
        <span class="fi-dot fi-dot--{{ $mode }}" aria-hidden="true"></span>
        <span>Agents are <strong>{{ $mode }}</strong> <span class="fi-muted">· {{ $modeHelp[$mode] ?? '' }}</span></span>
    </span>
    <a class="btn btn-secondary btn-sm" href="{{ route('panel.aviation-deals.index') }}#agent-control-title">Change mode</a>
</div>

@if (session('agents_saved'))
    <div class="alert alert-success" role="status">{{ session('agents_saved') }}</div>
@endif
@if ($errors->any())
    <div class="alert alert-danger" role="alert">{{ $errors->first() }}</div>
@endif

<section class="mb-4" aria-labelledby="board-decisions">
    <div class="fi-head">
        <div>
            <h2 id="board-decisions">Waiting for you ({{ count($approvals) + count($todo) }})</h2>
            <p>Check each Gmail draft, then approve or reject it. Each decision is final. Deals below the drafts need you on the deal page.</p>
        </div>
    </div>
    @if ($approvals || $todo)
        <div class="fi-approvals">
            @foreach ($approvals as $approval)
                <article class="fi-approval">
                    <div class="fi-approval__main">
                        <div class="fi-approval__what">{{ $messageType($approval->message_type) }}</div>
                        <div class="fi-approval__meta">
                            <a href="{{ route('panel.aviation-deals.show', $approval->deal_id) }}"><bdi>{{ $approval->part_number }}</bdi> · Deal #{{ $approval->deal_id }}</a>
                            · waiting since <span class="fi-num">{{ \Carbon\Carbon::parse($approval->requested_at)->format('j M Y, H:i') }}</span>
                        </div>
                    </div>
                    <div class="fi-approval__actions">
                        <a class="btn btn-secondary" href="https://mail.google.com/mail/u/0/#drafts/{{ rawurlencode($approval->gmail_draft_id) }}" target="_blank" rel="noopener">
                            Open draft <i class="fa fa-external-link-alt" aria-hidden="true"></i>
                        </a>
                        @foreach (['rejected' => ['Reject', 'btn-outline-danger'], 'approved' => ['Approve', 'btn-success']] as $decision => [$label, $class])
                            <form method="POST" action="{{ route('panel.aviation-deals.approvals.decide', $approval->id) }}">
                                @csrf
                                <input type="hidden" name="decision" value="{{ $decision }}">
                                <button type="submit" class="btn {{ $class }}" aria-label="{{ $label }} {{ $messageType($approval->message_type) }} for deal {{ $approval->deal_id }}">{{ $label }}</button>
                            </form>
                        @endforeach
                    </div>
                </article>
            @endforeach
            @foreach ($todo as $deal)
                <article class="fi-approval">
                    <div class="fi-approval__main">
                        <div class="fi-approval__what">{{ \Illuminate\Support\Str::after($nextStep($deal), 'You: ') }}</div>
                        <div class="fi-approval__meta"><bdi>{{ $deal->part_number }}</bdi> · Deal #{{ $deal->id }} · {{ $stages[$deal->status][0] ?? $humanize($deal->status) }}</div>
                    </div>
                    <div class="fi-approval__actions">
                        <a class="btn btn-primary" href="{{ route('panel.aviation-deals.show', $deal->id) }}" aria-label="Open deal {{ $deal->id }}">Open deal</a>
                    </div>
                </article>
            @endforeach
        </div>
    @else
        <p class="fi-empty-state mb-0">Nothing is waiting for you. New drafts that need a decision appear here.</p>
    @endif
</section>

<section class="kt-portlet" aria-labelledby="board-deals">
    <div class="kt-portlet__head">
        <div class="kt-portlet__head-label"><h2 class="kt-portlet__head-title" id="board-deals">Open deals ({{ count($deals) }})</h2></div>
        <a class="fi-card-link" href="{{ route('panel.aviation-deals.index') }}">All deals</a>
        <a class="fi-card-link" href="{{ route('panel.aviation-deals.reports') }}">Reports</a>
    </div>
    @if ($deals)
        <table class="table fi-rows">
            <thead><tr><th scope="col">Deal</th><th scope="col">Stage</th><th scope="col">Next step</th><th scope="col">Last action</th></tr></thead>
            <tbody>
                @foreach ($deals as $deal)
                    <tr>
                        <td data-label="Deal">
                            <a href="{{ route('panel.aviation-deals.show', $deal->id) }}"><strong><bdi>{{ $deal->part_number }}</bdi></strong></a>
                            <span class="d-block fi-muted"><bdi>{{ $deal->buyer_company }}</bdi> · #{{ $deal->id }}</span>
                        </td>
                        <td data-label="Stage">
                            <span class="fi-stage {{ $deal->status === 'needs_review' ? 'fi-stage--you' : '' }}">{{ $stages[$deal->status][0] ?? $humanize($deal->status) }}</span>
                            @if ($deal->pending_approvals > 0)
                                <span class="badge badge-warning">{{ $deal->pending_approvals }} waiting</span>
                            @endif
                        </td>
                        <td data-label="Next step">{{ $nextStep($deal) }}</td>
                        <td data-label="Last action">
                            @if ($deal->last_action)
                                {{ $humanize($deal->last_action) }}
                                <span class="d-block fi-muted">{{ $deal->last_actor }} · <span class="fi-num">{{ $deal->last_at ? \Carbon\Carbon::parse($deal->last_at)->format('j M Y, H:i') : '' }}</span></span>
                            @else
                                <span class="fi-muted">No activity recorded</span>
                            @endif
                        </td>
                    </tr>
                @endforeach
            </tbody>
        </table>
    @else
        <p class="fi-empty-state m-4">No open deals.</p>
    @endif
</section>
@endsection
