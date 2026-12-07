@extends('panel.layout.master', ['title' => 'Agent Reports'])
@include('panel.aviation-deals._ui')

@php
    $stages = \App\Http\Controllers\Panel\AviationDealController::STAGES;
    $humanize = fn ($value) => ucfirst(str_replace(['_', ':'], [' ', ': '], (string) $value));
    $stage = fn ($status) => $stages[$status][0] ?? $humanize($status);
    $when = fn ($value) => $value ? \Carbon\Carbon::parse($value)->utc()->format('j M Y, H:i') : '—';
    $deals = $report['deals'];
    $suppliers = $report['suppliers'];
    $money = $report['money'];
    $agents = $report['agents'];
    $labels = ['day' => 'Last 24 hours', 'week' => 'Last 7 days', 'month' => 'Last month'];
@endphp

@section('content')
<div class="fi-head">
    <div>
        <h1 class="h3">Agent report · {{ $labels[$period] }}</h1>
        <p class="fi-muted mb-0"><span class="fi-num">{{ $when($report['from']) }}</span> to <span class="fi-num">{{ $when($report['to']) }}</span> UTC. Figures come from recorded data only.</p>
    </div>
    <nav aria-label="Report period">
        @foreach ($labels as $key => $label)
            <a class="btn btn-sm {{ $key === $period ? 'btn-primary' : 'btn-secondary' }}" href="{{ route('panel.aviation-deals.reports', ['period' => $key]) }}"
               @if ($key === $period) aria-current="page" @endif>{{ ucfirst($key) }}</a>
        @endforeach
        <a class="btn btn-sm btn-secondary" href="{{ route('panel.aviation-deals.board') }}">Agent board</a>
    </nav>
</div>

<div class="row">
    <div class="col-xl-6">
        <section class="kt-portlet" aria-labelledby="report-deals">
            <div class="kt-portlet__head"><div class="kt-portlet__head-label"><h2 class="kt-portlet__head-title" id="report-deals">Deals</h2></div></div>
            <div class="kt-portlet__body">
                <p>New: <strong>{{ count($deals['new']) }}</strong> · Won (PO received): <strong>{{ $deals['won'] }}</strong> · Lost or cancelled: <strong>{{ $deals['lost'] }}</strong></p>
                @foreach ($deals['new'] as $deal)
                    <div><a href="{{ route('panel.aviation-deals.show', $deal['id']) }}">#{{ $deal['id'] }} <bdi>{{ $deal['part'] }}</bdi></a> · <bdi>{{ $deal['buyer'] }}</bdi> · {{ $stage($deal['status']) }}</div>
                @endforeach
                <h3 class="h6 mt-3">Moved to</h3>
                <p>@forelse ($deals['status_changes'] as $status => $count) {{ $stage($status) }}: <strong>{{ $count }}</strong>@if (! $loop->last) · @endif @empty <span class="fi-muted">No status changes.</span> @endforelse</p>
                <h3 class="h6">Open now</h3>
                <p>@forelse ($deals['open_by_status'] as $status => $count) {{ $stage($status) }}: <strong>{{ $count }}</strong>@if (! $loop->last) · @endif @empty <span class="fi-muted">No open deals.</span> @endforelse</p>
                <h3 class="h6">No activity for 3 days</h3>
                @forelse ($deals['stuck'] as $deal)
                    <div><a href="{{ route('panel.aviation-deals.show', $deal['id']) }}">#{{ $deal['id'] }} <bdi>{{ $deal['part'] }}</bdi></a> · {{ $stage($deal['status']) }} · last activity <span class="fi-num">{{ $when($deal['last_activity']) }}</span></div>
                @empty
                    <p class="fi-muted">None.</p>
                @endforelse
            </div>
        </section>

        <section class="kt-portlet" aria-labelledby="report-money">
            <div class="kt-portlet__head"><div class="kt-portlet__head-label"><h2 class="kt-portlet__head-title" id="report-money">Money</h2></div></div>
            <div class="kt-portlet__body">
                @foreach (['quotes_sent' => 'Quotes sent to buyers', 'orders_won' => 'Orders won (buyer PO)'] as $key => $title)
                    <h3 class="h6">{{ $title }}</h3>
                    @forelse ($money[$key] as $row)
                        <p><strong>{{ $row['count'] }}</strong> · value <span class="fi-num">{{ $row['currency'] }} {{ number_format((float) $row['value'], 2) }}</span> · margin <span class="fi-num">{{ $row['currency'] }} {{ number_format((float) $row['margin'], 2) }}</span></p>
                    @empty
                        <p class="fi-muted">None.</p>
                    @endforelse
                @endforeach
                <p class="mb-0">Supplier POs still in draft: <strong>{{ $money['open_supplier_purchases'] }}</strong></p>
            </div>
        </section>
    </div>

    <div class="col-xl-6">
        <section class="kt-portlet" aria-labelledby="report-suppliers">
            <div class="kt-portlet__head"><div class="kt-portlet__head-label"><h2 class="kt-portlet__head-title" id="report-suppliers">Suppliers and RFQs</h2></div></div>
            <div class="kt-portlet__body">
                <p>RFQs sent: <strong>{{ $suppliers['rfqs_sent'] }}</strong> (answered {{ $suppliers['rfqs_answered'] }}) · Declined: <strong>{{ $suppliers['declined'] }}</strong> · Suppliers suggested: <strong>{{ $suppliers['suggested'] }}</strong> · No reply after 3 days: <strong>{{ $suppliers['no_reply_3_days'] }}</strong></p>
                <h3 class="h6">Offers received</h3>
                @forelse ($suppliers['offers'] as $offer)
                    <div><a href="{{ route('panel.aviation-deals.show', $offer['deal_id']) }}">Deal #{{ $offer['deal_id'] }}</a> · <bdi>{{ $offer['supplier'] }}</bdi> ·
                        <span class="fi-num">{{ $offer['price'] === null ? 'no price' : $offer['currency'].' '.number_format((float) $offer['price'], 2) }}</span>
                        · {{ $offer['condition'] ?? '—' }}@if ($offer['lead_time_days'] !== null) · {{ $offer['lead_time_days'] }} days @endif</div>
                @empty
                    <p class="fi-muted">None.</p>
                @endforelse
            </div>
        </section>

        <section class="kt-portlet" aria-labelledby="report-agents">
            <div class="kt-portlet__head"><div class="kt-portlet__head-label"><h2 class="kt-portlet__head-title" id="report-agents">Agents</h2></div></div>
            <div class="kt-portlet__body">
                <p>Drafts made: <strong>{{ array_sum($agents['drafts_made']) }}</strong> · Messages sent: <strong>{{ $agents['messages_sent'] }}</strong> ·
                    <a href="{{ route('panel.aviation-deals.board') }}">Waiting for you: <strong>{{ $agents['pending_approvals'] }}</strong></a></p>
                <p>@foreach ($agents['drafts_made'] as $type => $count) {{ $humanize($type) }}: {{ $count }}@if (! $loop->last) · @endif @endforeach</p>
                <h3 class="h6">Actions by agent</h3>
                <p>@forelse ($agents['actions'] as $actor => $count) {{ $humanize($actor) }}: <strong>{{ $count }}</strong>@if (! $loop->last) · @endif @empty <span class="fi-muted">No recorded actions.</span> @endforelse</p>
                <h3 class="h6">Errors and items needing review ({{ $agents['problem_count'] }})</h3>
                @if ($agents['problems'])
                    <table class="table fi-rows">
                        <thead><tr><th scope="col">When</th><th scope="col">What</th><th scope="col">Details</th></tr></thead>
                        <tbody>
                            @foreach ($agents['problems'] as $problem)
                                <tr>
                                    <td data-label="When" class="fi-num">{{ $when($problem['occurred_at']) }}</td>
                                    <td data-label="What">{{ $humanize($problem['action']) }}
                                        <span class="d-block fi-muted">{{ $problem['actor'] }}@if ($problem['deal_id']) · <a href="{{ route('panel.aviation-deals.show', $problem['deal_id']) }}">Deal #{{ $problem['deal_id'] }}</a>@endif</span></td>
                                    <td data-label="Details">{{ $problem['note'] ?: '—' }}</td>
                                </tr>
                            @endforeach
                        </tbody>
                    </table>
                    @if ($agents['problem_count'] > count($agents['problems']))
                        <p class="fi-muted mb-0">Showing the latest {{ count($agents['problems']) }}.</p>
                    @endif
                @else
                    <p class="fi-muted mb-0">No errors or failures.</p>
                @endif
            </div>
        </section>
    </div>
</div>
@endsection
