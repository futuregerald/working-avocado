package sys

import "core:testing"
import "jatelo:platform"

@(test)
test_validate_webview_url_strict_https :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	testing.expect(t, validate_webview_url("https://jobs.ashbyhq.com/acme/123?utm_source=x"))
	testing.expect(t, validate_webview_url("https://boards.greenhouse.io/harbor-labs/jobs/42#apply"))
	testing.expect(t, validate_webview_url("https://blog.example.com/@team/careers"))

	blocked := [?]string{
		"",
		"http://example.com/jobs",
		"file:///etc/passwd",
		"javascript:alert(1)",
		"data:text/html,<h1>hi</h1>",
		"blob:https://example.com/123",
		"about:blank",
		"https://user@example.com/jobs",
		"https://example.com\\@evil.example.com/jobs",
		"https://example.com/has space",
		"https://example.com/\nnewline",
		"https://",
		"https://:443/path",
		"https://127.0.0.1/admin",
		"https://localhost/admin",
		"https://sub.localhost/admin",
		"https://169.254.169.254/latest/meta-data",
		"https://10.0.0.1/internal",
		"https://[::1]/local",
		"https://printer.local/jobs",
		"https://svc.internal/jobs",
		"https://127.1/jobs",
		"https://2130706433/jobs",
		"https://example.com./jobs",
		"https://[fe80::1%25en0]/",
		"https://[::1%25lo0]/",
		"https://[not-an-ip]/jobs",
		"https://[2606:2800:220:1:248:1893:25c8:1946]:abc/jobs",
		"https://exa]mple.com/jobs",
	}
	for u in blocked {
		testing.expectf(t, !validate_webview_url(u), "expected webview URL %q to be blocked", u)
	}
}

@(test)
test_mock_webview_navigation_history_and_rect_sync :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mv: Mock_WebView
	mock_webview_init(&mv)
	defer mock_webview_destroy(&mv)

	ops := mock_webview_ops(&mv)
	testing.expect(t, ops.attach_window(ops.user, platform.Window_Handle{}))

	st0 := ops.poll_state(ops.user, context.temp_allocator)
	testing.expect(t, st0.available)
	testing.expect(t, !st0.visible)
	testing.expect(t, !st0.can_go_back)
	testing.expect(t, !st0.can_go_forward)

	testing.expect(t, !ops.navigate(ops.user, "javascript:alert(1)"))
	testing.expect(t, !ops.navigate(ops.user, "file:///etc/passwd"))
	testing.expect(t, !ops.navigate(ops.user, "http://example.com/jobs"))

	testing.expect(t, ops.navigate(ops.user, "https://jobs.ashbyhq.com/acme/1"))
	testing.expect(t, ops.navigate(ops.user, "https://jobs.ashbyhq.com/acme/2"))

	ops.sync_rect(ops.user, WebView_Rect{x = 400, y = 120, w = 620, h = 480})
	ops.set_visible(ops.user, true)

	st1 := ops.poll_state(ops.user, context.temp_allocator)
	testing.expect(t, st1.visible)
	testing.expect(t, st1.can_go_back)
	testing.expect(t, !st1.can_go_forward)
	testing.expect_value(t, st1.current_url, "https://jobs.ashbyhq.com/acme/2")
	testing.expect_value(t, mv.last_rect.w, f32(620))

	ops.go_back(ops.user)
	st2 := ops.poll_state(ops.user, context.temp_allocator)
	testing.expect(t, !st2.can_go_back)
	testing.expect(t, st2.can_go_forward)
	testing.expect_value(t, st2.current_url, "https://jobs.ashbyhq.com/acme/1")

	ops.go_forward(ops.user)
	ops.reload(ops.user)
	st3 := ops.poll_state(ops.user, context.temp_allocator)
	testing.expect_value(t, st3.current_url, "https://jobs.ashbyhq.com/acme/2")
	testing.expect_value(t, mv.back_count, 1)
	testing.expect_value(t, mv.forward_count, 1)
	testing.expect_value(t, mv.reload_count, 1)

	ops.set_visible(ops.user, false)
	st4 := ops.poll_state(ops.user, context.temp_allocator)
	testing.expect(t, !st4.visible)
}

@(test)
test_production_webview_ops_headless_lifecycle :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	ops := production_webview_ops(context.allocator)
	defer if ops.destroy != nil { ops.destroy(ops.user) }

	attached := ops.attach_window(ops.user, platform.Window_Handle{})
	testing.expect(t, !attached)
	ops.sync_rect(ops.user, WebView_Rect{x = 10, y = 20, w = 300, h = 200})
	ops.set_visible(ops.user, false)
	_ = ops.navigate(ops.user, "https://example.com/jobs")
	ops.go_back(ops.user)
	ops.go_forward(ops.user)
	ops.reload(ops.user)
	st := ops.poll_state(ops.user, context.temp_allocator)
	testing.expect(t, !st.available)
}
