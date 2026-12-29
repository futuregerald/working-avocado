#+build darwin
package sys

import "core:testing"

@(test)
test_darwin_webview_lazy_unrealized_state_transitions :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	wv := new(Darwin_WebView, context.allocator)
	wv^ = Darwin_WebView{
		available = true,
		allocator = context.allocator,
	}
	defer darwin_wv_destroy(wv)

	st0 := darwin_wv_poll_state(wv, context.temp_allocator)
	testing.expect(t, st0.available)
	testing.expect(t, !st0.visible)
	testing.expect(t, !st0.loading)
	testing.expect(t, !st0.can_go_back)
	testing.expect(t, !st0.can_go_forward)
	testing.expect(t, wv.web_view == nil)

	darwin_wv_set_visible(wv, false)
	testing.expect(t, wv.web_view == nil)
	testing.expect(t, !wv.visible)

	rect := WebView_Rect{x = 40, y = 80, w = 640, h = 420}
	darwin_wv_sync_rect(wv, rect)
	testing.expect(t, wv.web_view == nil)
	testing.expect(t, wv.has_pending_rect)
	testing.expect_value(t, wv.pending_rect, rect)

	testing.expect(t, !darwin_wv_navigate(wv, "http://blocked.example/jobs"))
	testing.expect(t, !darwin_wv_navigate(wv, "javascript:alert(1)"))
	testing.expect(t, !darwin_wv_navigate(wv, "https://127.0.0.1/admin"))
	testing.expect(t, wv.web_view == nil)

	darwin_wv_go_back(wv)
	darwin_wv_go_forward(wv)
	darwin_wv_reload(wv)
	testing.expect(t, wv.web_view == nil)

	wv.window_closed = true
	st_closed := darwin_wv_poll_state(wv, context.temp_allocator)
	testing.expect(t, !st_closed.available)
	testing.expect(t, !darwin_wv_ensure_realized(wv))
}
