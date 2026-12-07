{{-- Styles shared by the aviation deal pages. --}}
@push('css')
<style>
    .fi-head { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 12px; margin-bottom: 16px; }
    .fi-head h2 { margin: 0; font-size: 16px; font-weight: 600; }
    .fi-head p { margin: 4px 0 0; color: var(--text-3); font-size: 13px; }
    .fi-num { font-variant-numeric: tabular-nums; }
    .fi-muted { color: var(--text-3); font-size: 13px; }

    /* Agent mode line */
    .fi-agent { display: inline-flex; align-items: center; gap: 8px; padding: 6px 12px; border: 1px solid var(--line); border-radius: var(--r-control); background: var(--card); font-size: 14px; }
    .fi-dot { width: 8px; height: 8px; border-radius: 50%; background: var(--text-3); flex: none; }
    .fi-dot--shadow { background: var(--info); }
    .fi-dot--draft { background: #c58a1a; }
    .fi-dot--send { background: var(--ok); }

    /* Stage label */
    .fi-stage { display: inline-flex; align-items: center; gap: 6px; font-size: 13px; color: var(--text-2); white-space: nowrap; }
    .fi-stage::before { content: ''; width: 6px; height: 6px; border-radius: 50%; background: var(--text-3); }
    .fi-stage--you::before { background: #c58a1a; }

    /* Progress tracker */
    .fi-track { display: grid; grid-template-columns: repeat(6, minmax(0, 1fr)); gap: 4px; list-style: none; margin: 0 0 16px; padding: 0; counter-reset: phase; }
    .fi-track li { position: relative; padding-top: 12px; font-size: 13px; color: var(--text-3); }
    .fi-track li::before { content: ''; position: absolute; inset: 0 0 auto 0; height: 4px; border-radius: 2px; background: var(--raised); }
    .fi-track li.is-done { color: var(--text-2); }
    .fi-track li.is-done::before { background: var(--navy); }
    .fi-track li.is-now { color: var(--text); font-weight: 600; }
    .fi-track li.is-now::before { background: var(--gold); }

    .fi-track-now { display: none; margin: 0 0 12px; font-size: 13px; font-weight: 600; }
    .fi-jump { display: flex; gap: 4px; overflow-x: auto; margin: 20px -24px -24px; padding: 8px 24px; border-top: 1px solid var(--line); scrollbar-width: none; }
    .fi-jump a { flex: none; padding: 6px 10px; border-radius: var(--r-sm); color: var(--text-2); font-size: 13px; font-weight: 500; text-decoration: none; }
    .fi-jump a:hover { background: var(--raised); color: var(--text); }
    [id^="deal-"] { scroll-margin-top: 80px; }

    .fi-next { display: flex; gap: 12px; align-items: flex-start; padding: 12px 16px; border-radius: var(--r-control); background: var(--gold-soft); color: #4e3d1d; font-size: 14px; }
    .fi-next i { margin-top: 3px; color: var(--gold-ink); }
    .fi-next strong { display: block; font-weight: 600; }

    .fi-facts { display: grid; grid-template-columns: repeat(auto-fill, minmax(180px, 1fr)); gap: 16px 24px; margin: 20px 0 0; }
    .fi-facts dt { font-size: 12px; font-weight: 500; color: var(--text-3); margin: 0 0 2px; }
    .fi-facts dd { margin: 0; font-size: 14px; overflow-wrap: anywhere; }

    /* Approval cards */
    .fi-approvals { display: grid; gap: 12px; }
    .fi-approval { display: flex; flex-wrap: wrap; align-items: center; gap: 12px 24px; padding: 16px; border: 1px solid var(--line); border-radius: var(--r-card); background: var(--card); }
    .fi-approval__main { flex: 1 1 260px; min-width: 0; }
    .fi-approval__what { font-weight: 600; font-size: 15px; }
    .fi-approval__meta { color: var(--text-3); font-size: 13px; margin-top: 2px; }
    .fi-approval__actions { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; }
    .fi-approval__actions form { margin: 0; }
    .fi-empty-state { padding: 24px; border: 1px dashed var(--line-strong); border-radius: var(--r-card); color: var(--text-3); text-align: center; }

    /* Agent mode radio cards */
    .fi-modes { display: grid; grid-template-columns: repeat(auto-fit, minmax(200px, 1fr)); gap: 8px; margin: 0 0 20px; padding: 0; border: 0 !important; }
    .fi-modes legend { font-size: 13px; font-weight: 500; color: var(--text-2); padding: 0; margin-bottom: 6px; background: none; }
    .fi-mode { position: relative; display: block; margin: 0; padding: 12px 12px 12px 36px; border: 1px solid var(--line-strong); border-radius: var(--r-control); cursor: pointer; font-weight: 400 !important; transition: border-color var(--fast) var(--ease), background-color var(--fast) var(--ease); }
    .fi-mode input { position: absolute; left: 12px; top: 15px; }
    .fi-mode strong { display: block; color: var(--text); font-size: 14px; font-weight: 600; }
    .fi-mode span { display: block; color: var(--text-3); font-size: 13px; line-height: 1.45; margin-top: 2px; }
    .fi-mode:has(input:checked) { border-color: var(--navy); background: #f3f5f9; }
    .fi-mode:has(input:focus-visible) { outline: 2px solid var(--gold); outline-offset: 2px; }

    fieldset.fi-plain { border: 0 !important; padding: 0 5px !important; }
    fieldset.fi-plain legend, .fi-modes legend { width: auto; background: none; padding: 0; }

    details > summary { cursor: pointer; color: var(--text-2); font-size: 13px; font-weight: 500; }
    details > summary:hover { color: var(--text); }
    details[open] > summary { color: var(--text); }

    /* Tables become stacked cards on phones */
    @media (max-width: 767px) {
        .fi-rows thead { display: none; }
        .fi-rows, .fi-rows tbody, .fi-rows tr, .fi-rows td { display: block; width: 100%; }
        .fi-rows tr { padding: 12px 0; border-bottom: 1px solid var(--line); }
        .fi-rows tr { display: grid; grid-template-columns: 1fr 1fr; column-gap: 16px; }
        .fi-rows td:first-child, .fi-rows td:last-child, .fi-rows td[colspan] { grid-column: 1 / -1; }
        .fi-rows tr:last-child { border-bottom: 0; }
        .fi-rows td { border: 0 !important; padding: 4px 0 !important; }
        .fi-rows td[data-label]::before { content: attr(data-label); display: block; font-size: 12px; color: var(--text-3); }
        .fi-rows td .btn { min-height: 40px; }
        .fi-rows td:first-child::before { display: none !important; }
        .kt-portlet > .fi-rows tr { padding-inline: 16px; }
        .fi-approval__actions > a.btn { flex: 1 1 100%; }
        .fi-track { margin-bottom: 8px; }
        .fi-track li { font-size: 0; padding-top: 4px; }
        .fi-track-now { display: block; }
        .fi-jump { margin: 16px -16px -24px; padding: 8px 16px; }
        .fi-approval__actions { width: 100%; }
        .fi-approval__actions form, .fi-approval__actions .btn { flex: 1; }
        .fi-approval__actions .btn { width: 100%; min-height: 44px; }
    }
</style>
@endpush
