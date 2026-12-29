#+build darwin
package sys

import "core:sync"
import "core:testing"
import objc "core:sys/darwin/ObjectiveC"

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

	wv.cocoa_window = cast(objc.id)uintptr(1)
	wv.content_view = cast(objc.id)uintptr(1)
	wv.delegate = nil
	testing.expect(t, !darwin_wv_ensure_realized(wv))
	wv.cocoa_window = nil
	wv.content_view = nil

	wv.window_closed = true
	st_closed := darwin_wv_poll_state(wv, context.temp_allocator)
	testing.expect(t, !st_closed.available)
	testing.expect(t, !darwin_wv_ensure_realized(wv))
}

@(test)
test_darwin_webview_destroy_clears_delegate_map_off_main_thread :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	del_cls := ensure_wv_delegate_class()
	if del_cls == nil {
		return
	}
	del_obj := wv_msg_id(wv_msg_id(cast(objc.id)del_cls, wv_sel("alloc")), wv_sel("init"))
	testing.expect(t, del_obj != nil)
	del_key := uintptr(del_obj)
	was_main := wv_is_main_thread()

	wv := new(Darwin_WebView, context.allocator)
	wv^ = Darwin_WebView{
		delegate  = del_obj,
		available = true,
		allocator = context.allocator,
	}

	sync.mutex_lock(&g_wv_mu)
	g_wv_delegates[del_key] = wv
	sync.mutex_unlock(&g_wv_mu)

	darwin_wv_destroy(wv)

	sync.mutex_lock(&g_wv_mu)
	_, still_present := g_wv_delegates[del_key]
	if len(g_wv_delegates) == 0 {
		delete(g_wv_delegates)
		g_wv_delegates = nil
	}
	sync.mutex_unlock(&g_wv_mu)
	testing.expect(t, !still_present)

	if !was_main {
		wv_msg_void(del_obj, wv_sel("release"))
	}
}
