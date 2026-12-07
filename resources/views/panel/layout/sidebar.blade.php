@php
    // One row per page. 'can' gates the row; 'show'/'add' pick where it links:
    // the list when the admin may see it, otherwise the create form.
    $nav = [
        '' => [
            ['Dashboard', 'fa-home', 'panel.index', 'match' => 'panel.index'],
        ],
        'Aviation' => [
            ['Deals', 'fa-plane', 'panel.aviation-deals.index', 'can' => 'manage_aviation_deals', 'match' => 'panel.aviation-deals.*', 'except' => ['panel.aviation-deals.board', 'panel.aviation-deals.reports']],
            ['Agent board', 'fa-columns', 'panel.aviation-deals.board', 'can' => 'manage_aviation_deals', 'match' => 'panel.aviation-deals.board'],
            ['Reports', 'fa-chart-bar', 'panel.aviation-deals.reports', 'can' => 'manage_aviation_deals', 'match' => 'panel.aviation-deals.reports'],
            ['Quote requests', 'fa-file-invoice', 'panel.quote-requests.index', 'can' => 'show_quote-requests', 'match' => 'panel.quote-requests.*'],
        ],
        'Messages' => [
            ['Inbox', 'fa-inbox', 'panel.contacts.index', 'can' => 'show_contacts', 'match' => 'panel.contacts.*', 'count' => $contacts_count ?? null],
            ['Subscribers', 'fa-at', 'panel.subscribers.index', 'can' => 'show_subscribers', 'match' => 'panel.subscribers.*'],
            ['Promotional emails', 'fa-paper-plane', 'promotional-emails', 'crud' => 'promotional-emails'],
        ],
        'Catalog' => [
            ['Products', 'fa-cube', 'products', 'crud' => 'products'],
            ['Services', 'fa-concierge-bell', 'services', 'crud' => 'services'],
            ['Categories', 'fa-tags', 'categories', 'crud' => 'categories'],
            ['Partners & clients', 'fa-handshake', 'partners', 'crud' => 'partners'],
        ],
        'Website' => [
            ['Pages', 'fa-file', 'panel.pages.index', 'can' => 'manage_pages', 'match' => 'panel.pages.*'],
            ['Posts', 'fa-newspaper', 'posts', 'crud' => 'posts'],
            ['Slider', 'fa-images', 'sliders', 'crud' => 'sliders'],
            ['Testimonials', 'fa-quote-left', 'testimonials', 'crud' => 'testimonials'],
            ['FAQ', 'fa-question-circle', 'panel.faq.index', 'can' => 'manage_faqs', 'match' => 'panel.faq.*'],
            ['Addresses', 'fa-map-marker-alt', 'addresses', 'crud' => 'addresses'],
            ['Settings', 'fa-cog', 'panel.settings.index', 'can' => 'show_settings', 'match' => 'panel.settings.*'],
        ],
        'Access' => [
            ['Admins', 'fa-user-shield', 'admins', 'crud' => 'admins'],
            ['Users', 'fa-users', 'users', 'crud' => 'users'],
            ['Roles & permissions', 'fa-lock', 'panel.permission.index', 'can' => 'add_roles', 'match' => 'panel.permission.*'],
        ],
    ];

    $user = auth()->user();
    $rows = [];
    foreach ($nav as $section => $items) {
        foreach ($items as $item) {
            [$label, $icon, $route] = $item;
            if (isset($item['crud'])) {
                $res = $item['crud'];
                $canShow = $user->can("show_$res");
                if (! $canShow && ! $user->can("add_$res")) continue;
                $route = "panel.$res." . ($canShow ? 'index' : 'create');
                $item['match'] = "panel.$res.*";
            } elseif (isset($item['can']) && ! $user->can($item['can'])) {
                continue;
            }
            $active = request()->routeIs($item['match'])
                && ! (isset($item['except']) && request()->routeIs(...(array) $item['except']));
            $rows[$section][] = compact('label', 'icon', 'route', 'active') + ['count' => $item['count'] ?? null];
        }
    }
    $siteName = getSetting('site_name') ?: 'Four Islands';
@endphp
<div class="kt-aside kt-aside--fixed kt-grid__item kt-grid kt-grid--desktop kt-grid--hor-desktop" id="kt_aside">

    <div class="kt-aside__brand kt-grid__item" id="kt_aside_brand">
        <a href="{{ route('panel.index') }}" class="fi-brand" title="{{ $siteName }}">
            <span class="fi-brand__mark" aria-hidden="true">{{ mb_substr($siteName, 0, 1) }}</span>
            <span class="fi-brand__name">{{ $siteName }}</span>
        </a>
        <button type="button" class="fi-rail-btn" id="kt_aside_toggler" aria-label="Collapse sidebar" title="Collapse sidebar">
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3.5" y="4.5" width="17" height="15" rx="2.5"/><path d="M9.5 4.5v15"/></svg>
        </button>
    </div>

    <nav class="kt-aside-menu-wrapper kt-grid__item kt-grid__item--fluid" id="kt_aside_menu_wrapper" aria-label="Panel">
        <div id="kt_aside_menu" class="kt-aside-menu">
            <ul class="kt-menu__nav">
                @foreach ($rows as $section => $items)
                    @if ($section)
                        <li class="kt-menu__section"><h4 class="kt-menu__section-text">{{ $section }}</h4></li>
                    @endif
                    @foreach ($items as $row)
                        <li class="kt-menu__item {{ $row['active'] ? 'kt-menu__item--active' : '' }}">
                            <a href="{{ route($row['route']) }}" class="kt-menu__link" title="{{ $row['label'] }}" @if ($row['active']) aria-current="page" @endif>
                                <i class="kt-menu__link-icon fa {{ $row['icon'] }}" aria-hidden="true"></i>
                                <span class="kt-menu__link-text">{{ $row['label'] }}</span>
                                @if ($row['count'])
                                    <span class="fi-count">{{ number_format($row['count']) }}</span>
                                @endif
                            </a>
                        </li>
                    @endforeach
                @endforeach
            </ul>
        </div>
    </nav>

</div>
