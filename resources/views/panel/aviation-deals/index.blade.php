@extends('panel.layout.master', ['title' => 'Aviation Deals'])

@section('content')
<section class="card mb-4" aria-labelledby="agent-control-title">
    <div class="card-body">
        <h2 class="h4" id="agent-control-title">Agent control</h2>
        <p class="mb-2">
            Agents are <strong>{{ $control->mode ?? 'paused' }}</strong>.
            @if ($control?->changed_by)
                <span class="text-muted">Changed by {{ $control->changed_by }} at {{ $control->changed_at }}.</span>
            @endif
        </p>
        <p class="text-muted small">Paused stops every agent. Shadow reads and records intake for review without labels, drafts or emails. Draft allows unsent drafts only. Nothing is ever sent automatically.</p>
        @if (session('agents_saved'))
            <div class="alert alert-success" role="status">{{ session('agents_saved') }}</div>
        @endif
        @if ($errors->agents->any())
            <div class="alert alert-danger" role="alert">{{ $errors->agents->first() }}</div>
        @endif
        <form method="POST" action="{{ route('panel.aviation-deals.agent-control.update') }}" class="form-row align-items-end">
            @csrf
            @method('PATCH')
            <div class="form-group col-md-3">
                <label for="agent-mode">Mode</label>
                <select class="form-control" id="agent-mode" name="mode" required>
                    @foreach (['paused' => 'Paused (kill switch)', 'shadow' => 'Shadow (read and record only)', 'draft' => 'Draft (unsent drafts only)'] as $value => $label)
                        <option value="{{ $value }}" @selected(old('mode', $control->mode ?? 'paused') === $value)>{{ $label }}</option>
                    @endforeach
                </select>
            </div>
            <div class="form-group col-md-5">
                <label for="agent-reviewer">Reviewer email for agent notifications</label>
                <input class="form-control" id="agent-reviewer" name="reviewer_email" type="email" maxlength="254" value="{{ old('reviewer_email', $control->reviewer_email ?? '') }}">
            </div>
            <div class="form-group col-md-2">
                <button type="submit" class="btn btn-primary">Save</button>
            </div>
        </form>
    </div>
</section>
<div class="row">
    <div class="col-lg-5">
        <section class="card mb-4">
            <div class="card-body">
                <h1 class="h4">New Marketplace Deal</h1>
                <p class="text-muted">Enter one part from a StockMarket.aero request after verifying the buyer’s email.</p>
                @if ($errors->any())
                    <div class="alert alert-danger" role="alert">
                        <ul class="mb-0">
                            @foreach ($errors->all() as $error)
                                <li>{{ $error }}</li>
                            @endforeach
                        </ul>
                    </div>
                @endif
                <form method="POST" action="{{ route('panel.aviation-deals.store') }}">
                    @csrf
                    @foreach (['reference' => ['Listing reference', 160], 'company' => ['Buyer company', 160], 'email' => ['Verified buyer email', 254], 'part' => ['Part number', 100]] as $name => [$label, $limit])
                        <div class="form-group">
                            <label for="marketplace-{{ $name }}">{{ $label }}</label>
                            <input class="form-control" id="marketplace-{{ $name }}" name="{{ $name }}" type="{{ $name === 'email' ? 'email' : 'text' }}" maxlength="{{ $limit }}" value="{{ old($name) }}" required>
                        </div>
                    @endforeach
                    <div class="form-row">
                        <div class="form-group col">
                            <label for="marketplace-quantity">Quantity</label>
                            <input class="form-control" id="marketplace-quantity" type="number" name="quantity" min="1" max="2147483647" value="{{ old('quantity') }}" required>
                        </div>
                        <div class="form-group col">
                            <label for="marketplace-condition">Condition</label>
                            <select class="form-control" id="marketplace-condition" name="condition" required>
                                <option value="">Select</option>
                                @foreach (['NE', 'NS', 'OH', 'SV', 'AR'] as $condition)
                                    <option value="{{ $condition }}" @selected(old('condition') === $condition)>{{ $condition }}</option>
                                @endforeach
                            </select>
                        </div>
                    </div>
                    <div class="form-group">
                        <label for="marketplace-certificates">Certificates <span class="text-muted">(comma separated)</span></label>
                        <input class="form-control" id="marketplace-certificates" name="certificates" maxlength="300" value="{{ old('certificates') }}">
                    </div>
                    <button type="submit" class="btn btn-primary">Save for review</button>
                </form>
            </div>
        </section>
    </div>
    <div class="col-lg-7">
        <section class="card">
            <div class="card-body">
                <h2 class="h4">Recent Deals</h2>
                <div class="table-responsive">
                    <table class="table">
                        <thead><tr><th scope="col">Part</th><th scope="col">Buyer</th><th scope="col">Status</th></tr></thead>
                        <tbody>
                            @forelse ($deals as $deal)
                                <tr>
                                    <td><a href="{{ route('panel.aviation-deals.show', $deal->id) }}">{{ $deal->part_number }}</a></td>
                                    <td>{{ $deal->buyer_company }}</td>
                                    <td>{{ ucfirst(str_replace('_', ' ', $deal->status)) }}</td>
                                </tr>
                            @empty
                                <tr><td colspan="3">No aviation deals yet.</td></tr>
                            @endforelse
                        </tbody>
                    </table>
                </div>
            </div>
        </section>
    </div>
</div>
@endsection
