<head>
	<base href="">
	<meta charset="utf-8"/>

	<meta name="description" content="Four Islands control panel">
	<meta name="viewport" content="width=device-width, initial-scale=1, shrink-to-fit=no">
	<meta name="csrf-token" content="{{ csrf_token() }}">

	<link rel="preconnect" href="https://fonts.googleapis.com">
	<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
	<link href="https://fonts.googleapis.com/css2?family=IBM+Plex+Sans+Arabic:wght@400;500;600&family=Plus+Jakarta+Sans:wght@400;500;600;700&display=swap" rel="stylesheet">

	<!--begin:: Vendor Plugins -->
	<link href="{{ asset('panelAssets/css/perfect-scrollbar.css') }}" rel="stylesheet" type="text/css"/>
    <link href="{{ asset('panelAssets/css/flaticon2/flaticon.css') }}" rel="stylesheet" type="text/css"/>
	<link href="{{ asset('panelAssets/css/line-awesome/css/line-awesome.css') }}" rel="stylesheet" type="text/css"/>
	<link href="{{ asset('panelAssets/css/@fortawesome/fontawesome-free/css/all.min.css') }}" rel="stylesheet" type="text/css"/>
	<link href="{{ asset('panelAssets/css/style.bundle.min.css') }}" rel="stylesheet" type="text/css"/>
	<link href="{{ asset('panelAssets/css/jquery-ui.min.css') }}" rel="stylesheet" type="text/css"/>
	<link href="{{ asset('panelAssets/css/skins/header/base/light.min.css') }}" rel="stylesheet" type="text/css"/>
	<link href="{{ asset('panelAssets/css/skins/header/menu/light.min.css') }}" rel="stylesheet" type="text/css"/>
	<link href="{{ asset('panelAssets/css/skins/brand/dark.min.css') }}" rel="stylesheet" type="text/css"/>
	<link href="{{ asset('panelAssets/css/skins/aside/dark.min.css') }}" rel="stylesheet" type="text/css"/>
	<link href="{{ asset('panelAssets/css/sweetalert2.css') }}" rel="stylesheet" type="text/css" />
    <link href="{{ asset('panelAssets/js/summernote/dist/summernote.css') }}" rel="stylesheet" type="text/css"/>
    <link href="{{ asset('panelAssets/css/custom-style.css') }}?v={{ filemtime(public_path('panelAssets/css/custom-style.css')) }}" rel="stylesheet" type="text/css" />
    <link href="{{ asset('panelAssets/css/modern-theme.css') }}?v={{ filemtime(public_path('panelAssets/css/modern-theme.css')) }}" rel="stylesheet" type="text/css" />

	<link rel="shortcut icon" href="{{ asset('favicon.ico') }}"/>

</head>
