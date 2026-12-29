#+build windows
package sys

import "core:mem"
import "jatelo:platform"

@(private="file")
win_noop_attach :: proc(user: rawptr, win: platform.Window_Handle) -> bool {
	_ = user
	_ = win
	return false
}

@(private="file")
win_noop_sync_rect :: proc(user: rawptr, rect: WebView_Rect) {
	_ = user
	_ = rect
}

@(private="file")
win_noop_set_visible :: proc(user: rawptr, visible: bool) {
	_ = user
	_ = visible
}

@(private="file")
win_noop_navigate :: proc(user: rawptr, url: string) -> bool {
	_ = user
	_ = url
	return false
}

@(private="file")
win_noop_action :: proc(user: rawptr) {
	_ = user
}

@(private="file")
win_noop_poll :: proc(user: rawptr, allocator: mem.Allocator) -> WebView_State {
	_ = user
	_ = allocator
	return WebView_State{available = false}
}

os_webview_ops :: proc(allocator := context.allocator) -> WebView_Ops {
	_ = allocator
	return WebView_Ops{
		user          = nil,
		attach_window = win_noop_attach,
		sync_rect     = win_noop_sync_rect,
		set_visible   = win_noop_set_visible,
		navigate      = win_noop_navigate,
		go_back       = win_noop_action,
		go_forward    = win_noop_action,
		reload        = win_noop_action,
		poll_state    = win_noop_poll,
		destroy       = win_noop_action,
	}
}
