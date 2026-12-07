<section class="card mt-4" id="deal-timeline">
    <div class="card-body">
        <h2 class="h4">Deal timeline</h2>
        <form method="GET" action="{{ route('panel.aviation-deals.show', $deal->id) }}#deal-timeline" class="form-inline mb-3">
            <label for="deal-activity" class="mr-2">Activity type</label>
            <select class="form-control mr-2" id="deal-activity" name="activity">
                <option value="">All activity</option>
                @foreach ($timelineKinds as $kind)
                    <option value="{{ $kind }}" @selected($timelineKind === $kind)>{{ ucfirst($kind) }}</option>
                @endforeach
            </select>
            <button type="submit" class="btn btn-outline-primary">Apply filter</button>
        </form>
        @if ($timeline)
            <div class="table-responsive">
                <table class="table table-sm fi-rows">
                    <thead><tr><th scope="col">Recorded time</th><th scope="col">Activity</th><th scope="col">Reference</th><th scope="col">Status</th></tr></thead>
                    <tbody>
                    @foreach (array_slice($timeline, 0, 50) as $event)
                        <tr>
                            <td data-label="Recorded time">{{ $event->occurred_at ? \Carbon\Carbon::parse($event->occurred_at)->format('j M Y, H:i') : '—' }}</td>
                            <td data-label="Activity">{{ $event->label }}</td>
                            <td data-label="Reference">{{ $event->reference }}</td>
                            <td data-label="Status">
                                @if (in_array($event->state, ['needs review', 'exception', 'rejected', 'pending', 'unreviewed'], true))
                                    <strong class="text-warning">{{ ucfirst($event->state) }}</strong>
                                @else
                                    {{ ucfirst($event->state) }}
                                @endif
                            </td>
                        </tr>
                    @endforeach
                    </tbody>
                </table>
            </div>
        @else
            <p class="text-muted">No activity matches this filter.</p>
        @endif
        <nav aria-label="Deal timeline pages">
            @if ($timelinePage > 1)
                <a class="mr-3" href="{{ route('panel.aviation-deals.show', ['deal' => $deal->id, 'activity' => $timelineKind, 'activity_page' => $timelinePage - 1]) }}#deal-timeline">Previous</a>
            @endif
            @if (count($timeline) > 50 && $timelinePage < 10000)
                <a href="{{ route('panel.aviation-deals.show', ['deal' => $deal->id, 'activity' => $timelineKind, 'activity_page' => $timelinePage + 1]) }}#deal-timeline">Next</a>
            @endif
        </nav>
    </div>
</section>
