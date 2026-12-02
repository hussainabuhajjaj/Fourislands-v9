<!DOCTYPE html>

<html lang="en">
<!-- begin::Head -->
    <title>{{ $title ?? '' }} · {{ getSetting('site_name') ?: 'Four Islands' }}</title>
    @include('panel.layout.head')
    @stack('css')
<!-- end::Head -->

{{-- The aside toggler stores its state in a plain JS cookie, so read it raw --}}
<body class="kt-header--fixed kt-header-mobile--fixed kt-subheader--enabled kt-aside--enabled kt-aside--fixed kt-page--loading {{ ($_COOKIE['kt_aside_toggle_state'] ?? '') === 'on' ? 'kt-aside--minimize' : '' }}">

<a href="#kt_content" class="sr-only sr-only-focusable fi-skip">Skip to content</a>

<!-- begin:: Header Mobile -->
<div id="kt_header_mobile" class="kt-header-mobile kt-header-mobile--fixed">
    <a href="{{ route('panel.index') }}" class="fi-brand">
        <span class="fi-brand__mark" aria-hidden="true">{{ mb_substr(getSetting('site_name') ?: 'Four Islands', 0, 1) }}</span>
        <span class="fi-brand__name">{{ getSetting('site_name') ?: 'Four Islands' }}</span>
    </a>
    <div class="kt-header-mobile__toolbar">
        <button type="button" class="fi-rail-btn" id="kt_aside_mobile_toggler" aria-label="Open menu" aria-controls="kt_aside">
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" aria-hidden="true"><path d="M4 7h16M4 12h16M4 17h16"/></svg>
        </button>
    </div>
</div>

<!-- end:: Header Mobile -->
<div class="kt-grid kt-grid--hor kt-grid--root">
    <div class="kt-grid__item kt-grid__item--fluid kt-grid kt-grid--ver kt-page">

        @include('panel.layout.sidebar')

        <div class="kt-grid__item kt-grid__item--fluid kt-grid kt-grid--hor kt-wrapper" id="kt_wrapper">

            <!-- begin:: Header -->
                @include('panel.layout.header')
            <!-- end:: Header -->
            <main class="kt-content kt-grid__item kt-grid__item--fluid kt-grid kt-grid--hor" id="kt_content" tabindex="-1">

                <!-- begin:: Content Head -->
                @yield('content_head')

                <!-- end:: Content Head -->

                <!-- begin:: Content -->
                <div class="kt-container kt-container--fluid kt-grid__item kt-grid__item--fluid">

                    @yield('content')

                </div>

                <!-- end:: Content -->
            </main>

        </div>
    </div>
</div>

<!-- end:: Page -->

<!-- begin::Scrolltop -->
<div id="kt_scrolltop" class="kt-scrolltop" role="button" aria-label="Back to top">
    <i class="fa fa-arrow-up" aria-hidden="true"></i>
</div>
<!-- end::Scrolltop -->


@include('panel.layout.scripts')
@stack('js')

<script>
$(document).ready(function () {
    $('.kt-page--loading').removeClass('kt-page--loading');

    // Clear validation state on input
    $(document).on('input', '.is-invalid', function () {
        $(this).removeClass('is-invalid');
    });

    // Override jQuery Validate submitHandler for #form to use AJAX
    var $form = $('#form');
    if ($form.length) {
        var validator = $form.validate();
        if (validator) {
            validator.settings.submitHandler = function (form) {
                var $f = $(form);
                $('.summernote').each(function () {
                    $(this).summernote("code",
                        $(this).summernote('code')
                            .replace(/(<div)/igm, '<p')
                            .replace(/<\/div>/igm, '</p>')
                            .replace(/<p><\/p>/igm, '')
                    );
                });

                if (!window.is_all_images_uploaded) {
                    swal('warning', 'Please Wait Until Uploading the images', '');
                    return;
                }

                var saveBtn = $('#m_login_signin_submit');
                var saveLabel = saveBtn.html();
                saveBtn.html('<i class="fa fa-spinner fa-pulse fa-fw"></i>').prop('disabled', true);
                var formData = new FormData(form);
                var url = $f.attr('action');
                var redirectUrl = $f.attr('to');
                var method = $f.attr('method');

                if (window.images !== undefined && window.images !== null) {
                    formData.append('images', JSON.stringify(window.images));
                }
                if (window.repeater) {
                    formData.append('list', JSON.stringify($('#m_repeater_1').repeaterVal()['']));
                }

                $.ajax({
                    url: url,
                    method: method,
                    data: formData,
                    processData: false,
                    contentType: false,
                    success: function (response) {
                        saveBtn.html(saveLabel).prop('disabled', false);
                        if (response.status) {
                            Toast.fire({ icon: 'success', title: response.message });
                            setTimeout(function () {
                                window.location = redirectUrl;
                            }, 1000);
                        } else {
                            Toast.fire({ icon: 'error', title: response.message });
                        }
                    },
                    error: function (jqXhr) {
                        saveBtn.html(saveLabel).prop('disabled', false);
                        getErrors(jqXhr, '/panel/index');
                    }
                });
            };
        }
    }
});
</script>
</body>

<!-- end::Body -->
</html>
