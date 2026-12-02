@extends('panel.layout.master', ['title' => 'Agent Board'])

@php
    // What the agents (or you) do next at each stage.
    $next = [
        'new' => 'Classify the request and check part, quantity and condition',
        'needs_review' => 'You: review the request details',
        'sourcing' => 'Shortlist suppliers and draft RFQs',
        'rfq_sent' => 'Wait for supplier offers and follow up',
        'quotes_received' => 'Price the best offer and prepare the buyer quote',
        'quoted' => 'Wait for the buyer PO and answer questions',
        'po_received' => 'Invoice the buyer, order from the supplier, prepare shipping',
        'shipping' => 'Track the shipment and update the buyer',
    ];
@endphp

@section('content')
<section class="card mb-4" aria-labelledby="board-decisions">
    <div class="card-body">
        <div class="d-flex justify-content-between align-items-center flex-wrap">
            <h1 class="h4 mb-2" id="board-decisions">Waiting for you ({{ count($approvals) }})</h1>
            <span class="mb-2">Agents are <strong>{{ $control->mode ?? 'paused' }}</strong> ·
                <a href="{{ route('panel.aviation-deals.index') }}#agent-control-title">change</a></span>
        </div>
        @if (session('agents_saved'))
            <div class="alert alert-success" role="status">{{ session('agents_saved') }}</div>
        @endif
        @if ($errors->any())
            <div class="alert alert-danger" role="alert">{{ $errors->first() }}</div>
        @endif
        <div class="table-responsive">
            <table class="table">
                <thead><tr><th scope="col">Deal</th><th scope="col">Waiting since</th><th scope="col">What</th><th scope="col">Draft</th><th scope="col">Decision</th></tr></thead>
                <tbody>
                    @forelse ($approvals as $approval)
                        <tr>
                            <td><a href="{{ route('panel.aviation-deals.show', $approval->deal_id) }}">{{ $approval->part_number }} · #{{ $approval->deal_id }}</a></td>
                            <td>{{ $approval->requested_at }}</td>
                            <td>{{ ucfirst(str_replace('_', ' ', $approval->message_type)) }}</td>
                            <td><a href="https://mail.google.com/mail/u/0/#drafts/{{ rawurlencode($approval->gmail_draft_id) }}" target="_blank" rel="noopener">Open draft</a></td>
                            <td>
                                @foreach (['approved' => ['Approve', 'btn-success'], 'rejected' => ['Reject', 'btn-outline-danger']] as $decision => [$label, $class])
                                    <form method="POST" action="{{ route('panel.aviation-deals.approvals.decide', $approval->id) }}" class="d-inline">
                                        @csrf
                                        <input type="hidden" name="decision" value="{{ $decision }}">
                                        <button type="submit" class="btn btn-sm {{ $class }}">{{ $label }}</button>
                                    </form>
                                @endforeach
                            </td>
                        </tr>
                    @empty
                        <tr><td colspan="5">Nothing is waiting for you.</td></tr>
                    @endforelse
                </tbody>
            </table>
        </div>
    </div>
</section>

<section class="card" aria-labelledby="board-deals">
    <div class="card-body">
        <h2 class="h4" id="board-deals">Open deals ({{ count($deals) }})</h2>
        <div class="table-responsive">
            <table class="table">
                <thead><tr><th scope="col">Deal</th><th scope="col">Buyer</th><th scope="col">Stage</th><th scope="col">Last action</th><th scope="col">Next step</th></tr></thead>
                <tbody>
                    @forelse ($deals as $deal)
                        <tr>
                            <td><a href="{{ route('panel.aviation-deals.show', $deal->id) }}">{{ $deal->part_number }} · #{{ $deal->id }}</a></td>
                            <td>{{ $deal->buyer_company }}</td>
                            <td>{{ ucfirst(str_replace('_', ' ', $deal->status)) }}
                                @if ($deal->pending_approvals > 0)
                                    <span class="badge badge-warning">{{ $deal->pending_approvals }} waiting</span>
                                @endif
                            </td>
                            <td>
                                @if ($deal->last_action)
                                    {{ ucfirst(str_replace('_', ' ', $deal->last_action)) }}
                                    <span class="text-muted small d-block">{{ $deal->last_actor }} · {{ $deal->last_at }}</span>
                                @else
                                    <span class="text-muted">No activity recorded</span>
                                @endif
                            </td>
                            <td>{{ $next[$deal->status] ?? '—' }}</td>
                        </tr>
                    @empty
                        <tr><td colspan="5">No open deals.</td></tr>
                    @endforelse
                </tbody>
            </table>
        </div>
    </div>
</section>
@endsection
