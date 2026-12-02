<!DOCTYPE html>

<html dir="rtl" lang="ar">
<head>
    <meta charset="utf-8" />
    <title>تسجيل الدخول · {{ getSetting('site_name') ?: 'Four Islands' }}</title>
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta name="csrf-token" content="{{ csrf_token() }}">
    <link rel="preconnect" href="https://fonts.googleapis.com">
    <link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
    <link href="https://fonts.googleapis.com/css2?family=IBM+Plex+Sans+Arabic:wght@400;500;600&family=Plus+Jakarta+Sans:wght@400;500;600&display=swap" rel="stylesheet">

    <link href="{{ asset('panelAssets/css/style.bundle.rtl.css') }}" rel="stylesheet" type="text/css" />
    <link href="{{ asset('panelAssets/css/@fortawesome/fontawesome-free/css/all.min.css') }}" rel="stylesheet" type="text/css"/>
    <link href="{{ asset('panelAssets/css/modern-theme.css') }}?v={{ filemtime(public_path('panelAssets/css/modern-theme.css')) }}" rel="stylesheet" type="text/css" />

    <link rel="shortcut icon" href="{{ asset('favicon.ico') }}" />
</head>

@php($siteName = getSetting('site_name') ?: 'Four Islands')
<body class="fi-login">
    <aside class="fi-login__side">
        <span class="fi-brand">
            <span class="fi-brand__mark" aria-hidden="true">{{ mb_substr($siteName, 0, 1) }}</span>
            <span class="fi-brand__name"><bdi>{{ $siteName }}</bdi></span>
        </span>
        <div class="fi-login__lede">
            <h1>لوحة التحكم</h1>
            <p>صفقات الطيران وطلبات الأسعار والرسائل ومحتوى الموقع في مكان واحد.</p>
        </div>
        <span class="fi-login__foot">© {{ date('Y') }} <bdi>{{ $siteName }}</bdi></span>
    </aside>

    <main class="fi-login__main">
        <form id="login-form" class="fi-login__form" action="{{ route('panel.login') }}" method="post" novalidate>
            @csrf
            <h2>تسجيل الدخول</h2>
            <p>أدخل بريدك الإلكتروني وكلمة المرور للمتابعة</p>

            <div class="form-group">
                <label for="login-email">البريد الإلكتروني</label>
                <input class="form-control" id="login-email" type="email" name="email" dir="ltr" style="text-align: end" autocomplete="username" autofocus required>
            </div>

            <div class="form-group">
                <label for="login-password">كلمة المرور</label>
                <input class="form-control" id="login-password" type="password" name="password" dir="ltr" style="text-align: end" autocomplete="current-password" required>
            </div>

            <div class="fi-login__row">
                <label><input type="checkbox" name="remember"> تذكرني</label>
            </div>

            <button type="submit" class="btn btn-brand" id="login-submit">تسجيل الدخول</button>
            <div id="login-error" class="alert alert-danger fi-login__error" role="alert"></div>
        </form>
    </main>

<script src="{{ asset('panelAssets/js/jquery.js') }}" type="text/javascript"></script>
<script src="{{ asset('panelAssets/js/sweetalert2.min.js') }}" type="text/javascript"></script>
<script>
    $.ajaxSetup({
        headers: {
            'X-CSRF-TOKEN': $('meta[name="csrf-token"]').attr('content')
        }
    });

    var Toast = Swal.mixin({
        toast: true, position: 'top-end', showConfirmButton: false, timer: 4000, timerProgressBar: true,
        didOpen: (toast) => { toast.addEventListener('mouseenter', Swal.stopTimer); toast.addEventListener('mouseleave', Swal.resumeTimer); }
    });

    $(document).ready(function () {
        $('#login-form').on('submit', function (e) {
            e.preventDefault();
            var btn = $('#login-submit');
            var errorDiv = $('#login-error');
            var form = $(this);

            btn.html('<i class="fa fa-spinner fa-pulse fa-fw"></i>').prop('disabled', true);
            errorDiv.hide().text('');

            $.ajax({
                url: form.attr('action'),
                method: 'POST',
                data: form.serialize(),
                success: function (response) {
                    if (response.redirectUrl) {
                        window.location.href = response.redirectUrl;
                    } else {
                        window.location.reload();
                    }
                },
                error: function (jqXhr) {
                    btn.html('تسجيل الدخول').prop('disabled', false);
                    var msg = '';
                    if (jqXhr.responseJSON) {
                        msg = jqXhr.responseJSON.msg || jqXhr.responseJSON.message || '';
                        if (jqXhr.responseJSON.errors) {
                            var errors = jqXhr.responseJSON.errors;
                            for (var key in errors) {
                                if (errors.hasOwnProperty(key)) {
                                    msg += (msg ? '\n' : '') + errors[key][0];
                                    $('[name="' + key + '"]').addClass('is-invalid');
                                }
                            }
                        }
                    }
                    if (!msg) msg = 'حدث خطأ غير متوقع';
                    errorDiv.text(msg).show();
                }
            });
        });

        $(document).on('input', '.is-invalid', function () {
            $(this).removeClass('is-invalid');
        });
    });
</script>

</body>
</html>