package sys

import "core:mem"
import "core:strings"
import "jatelo:platform"

WebView_Rect :: struct {
	x, y, w, h: f32,
}

WebView_State :: struct {
	available:      bool,
	visible:        bool,
	loading:        bool,
	can_go_back:    bool,
	can_go_forward: bool,
	current_url:    string,
}

WebView_Ops :: struct {
	user:          rawptr,
	attach_window: proc(user: rawptr, win: platform.Window_Handle) -> bool,
	sync_rect:     proc(user: rawptr, rect: WebView_Rect),
	set_visible:   proc(user: rawptr, visible: bool),
	navigate:      proc(user: rawptr, url: string) -> bool,
	go_back:       proc(user: rawptr),
	go_forward:    proc(user: rawptr),
	reload:        proc(user: rawptr),
	poll_state:    proc(user: rawptr, allocator: mem.Allocator) -> WebView_State,
	destroy:       proc(user: rawptr),
}

validate_webview_url :: proc(raw_url: string) -> bool {
	t := strings.trim_space(raw_url)
	if len(t) < 9 || len(t) > 4096 {
		return false
	}
	for i in 0 ..< len(t) {
		ch := t[i]
		if ch <= 0x20 || ch == 0x7F {
			return false
		}
	}
	lower_prefix := strings.to_lower(t[:8], context.temp_allocator)
	if lower_prefix != "https://" {
		return false
	}
	rest := t[8:]
	auth_end := len(rest)
	for i in 0 ..< len(rest) {
		ch := rest[i]
		if ch == '/' || ch == '?' || ch == '#' {
			auth_end = i
			break
		}
	}
	authority := rest[:auth_end]
	if len(authority) == 0 || authority[0] == ':' || authority[0] == '.' {
		return false
	}
	for i in 0 ..< len(authority) {
		ch := authority[i]
		if ch == '@' || ch == '\\' {
			return false
		}
	}
	return true
}

production_webview_ops :: proc(allocator := context.allocator) -> WebView_Ops {
	return os_webview_ops(allocator)
}

Mock_WebView :: struct {
	available:      bool,
	attached:       bool,
	visible:        bool,
	loading:        bool,
	last_rect:      WebView_Rect,
	history:        [dynamic]string,
	history_idx:    int,
	navigated_urls: [dynamic]string,
	back_count:     int,
	forward_count:  int,
	reload_count:   int,
	visible_calls:  int,
	allocator:      mem.Allocator,
}

mock_webview_init :: proc(m: ^Mock_WebView, allocator := context.allocator) {
	if m == nil {
		return
	}
	m^ = Mock_WebView{
		available      = true,
		history        = make([dynamic]string, 0, 8, allocator),
		history_idx    = -1,
		navigated_urls = make([dynamic]string, 0, 8, allocator),
		allocator      = allocator,
	}
}

mock_webview_destroy :: proc(m: ^Mock_WebView) {
	if m == nil {
		return
	}
	alloc := m.allocator
	for u in m.history { delete(u, alloc) }
	delete(m.history)
	for u in m.navigated_urls { delete(u, alloc) }
	delete(m.navigated_urls)
	m^ = {}
}

@(private="file")
mock_wv_attach :: proc(user: rawptr, win: platform.Window_Handle) -> bool {
	_ = win
	m := cast(^Mock_WebView)user
	if m == nil { return false }
	m.attached = true
	return m.available
}

@(private="file")
mock_wv_sync_rect :: proc(user: rawptr, rect: WebView_Rect) {
	m := cast(^Mock_WebView)user
	if m == nil { return }
	m.last_rect = rect
}

@(private="file")
mock_wv_set_visible :: proc(user: rawptr, visible: bool) {
	m := cast(^Mock_WebView)user
	if m == nil { return }
	m.visible = visible
	m.visible_calls += 1
}

@(private="file")
mock_wv_navigate :: proc(user: rawptr, url: string) -> bool {
	m := cast(^Mock_WebView)user
	if m == nil || !m.available { return false }
	if !validate_webview_url(url) {
		return false
	}
	if m.history_idx >= 0 && m.history_idx + 1 < len(m.history) {
		for i := m.history_idx + 1; i < len(m.history); i += 1 {
			delete(m.history[i], m.allocator)
		}
		resize(&m.history, m.history_idx + 1)
	}
	append(&m.history, strings.clone(url, m.allocator))
	m.history_idx = len(m.history) - 1
	append(&m.navigated_urls, strings.clone(url, m.allocator))
	return true
}

@(private="file")
mock_wv_back :: proc(user: rawptr) {
	m := cast(^Mock_WebView)user
	if m == nil { return }
	m.back_count += 1
	if m.history_idx > 0 {
		m.history_idx -= 1
	}
}

@(private="file")
mock_wv_forward :: proc(user: rawptr) {
	m := cast(^Mock_WebView)user
	if m == nil { return }
	m.forward_count += 1
	if m.history_idx >= 0 && m.history_idx + 1 < len(m.history) {
		m.history_idx += 1
	}
}

@(private="file")
mock_wv_reload :: proc(user: rawptr) {
	m := cast(^Mock_WebView)user
	if m == nil { return }
	m.reload_count += 1
}

@(private="file")
mock_wv_poll :: proc(user: rawptr, allocator: mem.Allocator) -> WebView_State {
	m := cast(^Mock_WebView)user
	if m == nil { return {} }
	cur := ""
	if m.history_idx >= 0 && m.history_idx < len(m.history) {
		cur = strings.clone(m.history[m.history_idx], allocator)
	}
	return WebView_State{
		available      = m.available,
		visible        = m.visible,
		loading        = m.loading,
		can_go_back    = m.history_idx > 0,
		can_go_forward = m.history_idx >= 0 && m.history_idx + 1 < len(m.history),
		current_url    = cur,
	}
}

@(private="file")
mock_wv_destroy_noop :: proc(user: rawptr) {
	_ = user
}

mock_webview_ops :: proc(m: ^Mock_WebView) -> WebView_Ops {
	return WebView_Ops{
		user          = m,
		attach_window = mock_wv_attach,
		sync_rect     = mock_wv_sync_rect,
		set_visible   = mock_wv_set_visible,
		navigate      = mock_wv_navigate,
		go_back       = mock_wv_back,
		go_forward    = mock_wv_forward,
		reload        = mock_wv_reload,
		poll_state    = mock_wv_poll,
		destroy       = mock_wv_destroy_noop,
	}
}
