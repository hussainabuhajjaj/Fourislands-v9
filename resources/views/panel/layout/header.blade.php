@php($admin = auth()->user())
<header id="kt_header" class="kt-header kt-grid__item kt-header--fixed">
    <div class="fi-header">
        <h1 class="fi-header__title"><bdi>{{ $title ?? '' }}</bdi></h1>

        <div class="dropdown">
            <button type="button" class="fi-user" data-toggle="dropdown" aria-haspopup="true" aria-expanded="false">
                <span class="fi-avatar" aria-hidden="true">{{ mb_strtoupper(mb_substr($admin->name, 0, 1)) }}</span>
                <span class="fi-user__name"><bdi>{{ $admin->name }}</bdi></span>
                <i class="fa fa-chevron-down fi-user__chev" aria-hidden="true"></i>
            </button>
            <div class="dropdown-menu dropdown-menu-right fi-menu">
                <div class="fi-menu__meta">
                    <strong><bdi>{{ $admin->name }}</bdi></strong>
                    <span><bdi>{{ $admin->email }}</bdi></span>
                </div>
                @can('show_settings')
                    <a class="dropdown-item" href="{{ route('panel.settings.index') }}"><i class="fa fa-cog" aria-hidden="true"></i>Settings</a>
                @endcan
                <a class="dropdown-item" href="{{ url('/') }}" target="_blank" rel="noopener"><i class="fa fa-external-link-alt" aria-hidden="true"></i>View website</a>
                <div class="dropdown-divider"></div>
                <a class="dropdown-item text-danger" href="{{ route('panel.logout') }}"><i class="fa fa-sign-out-alt" aria-hidden="true"></i>Sign out</a>
            </div>
        </div>
    </div>
</header>
