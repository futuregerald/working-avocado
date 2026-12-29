#+build linux, freebsd, openbsd, netbsd
package sys

import "core:mem"
import "jatelo:platform"

@(private="file")
noop_attach :: proc(user: rawptr, win: platform.Window_Handle) -> bool {
	_ = user
	_ = win
	return false
}

@(private="file")
noop_sync_rect :: proc(user: rawptr, rect: WebView_Rect) {
	_ = user
	_ = rect
}

@(private="file")
noop_set_visible :: proc(user: rawptr, visible: bool) {
	_ = user
	_ = visible
}

@(private="file")
noop_navigate :: proc(user: rawptr, url: string) -> bool {
	_ = user
	_ = url
	return false
}

@(private="file")
noop_action :: proc(user: rawptr) {
	_ = user
}

@(private="file")
noop_poll :: proc(user: rawptr, allocator: mem.Allocator) -> WebView_State {
	_ = user
	_ = allocator
	return WebView_State{available = false}
}

os_webview_ops :: proc(allocator := context.allocator) -> WebView_Ops {
	_ = allocator
	return WebView_Ops{
		user          = nil,
		attach_window = noop_attach,
		sync_rect     = noop_sync_rect,
		set_visible   = noop_set_visible,
		navigate      = noop_navigate,
		go_back       = noop_action,
		go_forward    = noop_action,
		reload        = noop_action,
		poll_state    = noop_poll,
		destroy       = noop_action,
	}
}
