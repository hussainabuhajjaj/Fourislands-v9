@extends('panel.layout.master' , ['title' => __('Dashboard')])

@php
    $stats = [
        ['Quote requests', $quotes_count, $pending_quotes . ' pending', 'panel.quote-requests.index', 'show_quote-requests'],
        ['Inbox', $contacts_count, 'Contact form messages', 'panel.contacts.index', 'show_contacts'],
        ['Products', $product_Count, 'Listed on the website', 'panel.products.index', 'show_products'],
        ['Services', $service_Count, 'Listed on the website', 'panel.services.index', 'show_services'],
        ['Users', $users_count, 'Registered accounts', 'panel.users.index', 'show_users'],
    ];
@endphp

@section('content')
    <div class="fi-stats">
        @foreach ($stats as [$label, $value, $hint, $route, $perm])
            @can($perm)
                <a class="fi-stat" href="{{ route($route) }}">
                    <span class="fi-stat__label">{{ $label }} <i class="fa fa-arrow-right" aria-hidden="true"></i></span>
                    <span class="fi-stat__value">{{ number_format($value) }}</span>
                    <span class="fi-stat__hint">{{ $hint }}</span>
                </a>
            @else
                <div class="fi-stat">
                    <span class="fi-stat__label">{{ $label }}</span>
                    <span class="fi-stat__value">{{ number_format($value) }}</span>
                    <span class="fi-stat__hint">{{ $hint }}</span>
                </div>
            @endcan
        @endforeach
    </div>
@endsection
