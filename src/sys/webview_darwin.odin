#+build darwin
package sys

import "base:runtime"
import "core:c"
import "core:math"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import objc "core:sys/darwin/ObjectiveC"
import "jatelo:platform"

@(ignore_duplicates)
foreign import objc_lib "system:objc"

@(ignore_duplicates)
foreign import foundation_lib "system:Foundation.framework"

@(ignore_duplicates)
foreign import appkit_lib "system:AppKit.framework"

@(ignore_duplicates)
foreign import webkit_lib "system:WebKit.framework"

@(private="file")
WV_NSPoint :: struct {
	x: f64,
	y: f64,
}

@(private="file")
WV_NSSize :: struct {
	w: f64,
	h: f64,
}

@(private="file")
WV_NSRect :: struct {
	origin: WV_NSPoint,
	size:   WV_NSSize,
}

@(private="file")
ObjC_Block_Literal :: struct {
	isa:        rawptr,
	flags:      c.int,
	reserved:   c.int,
	invoke:     proc "c" (block: rawptr, policy: c.long),
	descriptor: rawptr,
}

@(default_calling_convention="c")
foreign objc_lib {
	objc_msgSend             :: proc(self: objc.id, op: objc.SEL, #c_vararg args: ..any) ---
	objc_autoreleasePoolPush :: proc() -> rawptr ---
	objc_autoreleasePoolPop  :: proc(pool: rawptr) ---
}

when ODIN_ARCH == .amd64 {
	@(default_calling_convention="c")
	foreign objc_lib {
		objc_msgSend_stret :: proc(self: objc.id, op: objc.SEL, #c_vararg args: ..any) ---
	}
}

@(default_calling_convention="c")
foreign appkit_lib {
	NSWindowWillCloseNotification : objc.id
}

@(default_calling_convention="c")
foreign webkit_lib {
	WKErrorDomain : objc.id
}

@(private="package")
Darwin_WebView :: struct {
	cocoa_window:     objc.id,
	content_view:     objc.id,
	web_view:         objc.id,
	delegate:         objc.id,
	window_closed:    bool,
	available:        bool,
	visible:          bool,
	has_frame:        bool,
	last_frame:       WV_NSRect,
	pending_rect:     WebView_Rect,
	has_pending_rect: bool,
	allocator:        mem.Allocator,
}

@(private="package")
g_wv_mu: sync.Mutex

@(private="file")
g_wv_delegate_cls: objc.Class

@(private="package")
g_wv_delegates: map[uintptr]^Darwin_WebView

@(private="package")
wv_sel :: proc(name: cstring) -> objc.SEL {
	return objc.sel_registerName(name)
}

@(private="file")
wv_cls :: proc(name: cstring) -> objc.id {
	return cast(objc.id)objc.objc_getClass(name)
}

@(private="package")
wv_msg_id :: proc(obj: objc.id, sel: objc.SEL) -> objc.id {
	fn := cast(proc "c" (objc.id, objc.SEL) -> objc.id)objc_msgSend
	return fn(obj, sel)
}

@(private="package")
wv_msg_void :: proc(obj: objc.id, sel: objc.SEL) {
	fn := cast(proc "c" (objc.id, objc.SEL))objc_msgSend
	fn(obj, sel)
}

@(private="file")
wv_msg_bool :: proc(obj: objc.id, sel: objc.SEL) -> bool {
	fn := cast(proc "c" (objc.id, objc.SEL) -> objc.BOOL)objc_msgSend
	return bool(fn(obj, sel))
}

@(private="file")
wv_msg_cstr :: proc(obj: objc.id, sel: objc.SEL) -> cstring {
	fn := cast(proc "c" (objc.id, objc.SEL) -> cstring)objc_msgSend
	return fn(obj, sel)
}

@(private="file")
wv_msg_id_id :: proc(obj: objc.id, sel: objc.SEL, a0: objc.id) -> objc.id {
	fn := cast(proc "c" (objc.id, objc.SEL, objc.id) -> objc.id)objc_msgSend
	return fn(obj, sel, a0)
}

@(private="file")
wv_msg_id_cstr :: proc(obj: objc.id, sel: objc.SEL, a0: cstring) -> objc.id {
	fn := cast(proc "c" (objc.id, objc.SEL, cstring) -> objc.id)objc_msgSend
	return fn(obj, sel, a0)
}

@(private="file")
wv_msg_void_id :: proc(obj: objc.id, sel: objc.SEL, a0: objc.id) {
	fn := cast(proc "c" (objc.id, objc.SEL, objc.id))objc_msgSend
	fn(obj, sel, a0)
}

@(private="file")
wv_msg_void_bool :: proc(obj: objc.id, sel: objc.SEL, a0: objc.BOOL) {
	fn := cast(proc "c" (objc.id, objc.SEL, objc.BOOL))objc_msgSend
	fn(obj, sel, a0)
}

@(private="file")
wv_msg_nsrect :: proc(obj: objc.id, sel: objc.SEL) -> WV_NSRect {
	when ODIN_ARCH == .amd64 {
		fn := cast(proc "c" (objc.id, objc.SEL) -> WV_NSRect)objc_msgSend_stret
		return fn(obj, sel)
	} else {
		fn := cast(proc "c" (objc.id, objc.SEL) -> WV_NSRect)objc_msgSend
		return fn(obj, sel)
	}
}

@(private="file")
wv_msg_void_nsrect :: proc(obj: objc.id, sel: objc.SEL, r: WV_NSRect) {
	fn := cast(proc "c" (objc.id, objc.SEL, WV_NSRect))objc_msgSend
	fn(obj, sel, r)
}

@(private="file")
wv_msg_init_frame_cfg :: proc(obj: objc.id, sel: objc.SEL, r: WV_NSRect, cfg: objc.id) -> objc.id {
	fn := cast(proc "c" (objc.id, objc.SEL, WV_NSRect, objc.id) -> objc.id)objc_msgSend
	return fn(obj, sel, r, cfg)
}

@(private="file")
wv_msg_add_observer :: proc(obj: objc.id, sel: objc.SEL, obs: objc.id, cb: objc.SEL, name: objc.id, target: objc.id) {
	fn := cast(proc "c" (objc.id, objc.SEL, objc.id, objc.SEL, objc.id, objc.id))objc_msgSend
	fn(obj, sel, obs, cb, name, target)
}

@(private="file")
wv_ns_string :: proc(s: string) -> objc.id {
	cs := strings.clone_to_cstring(s, context.temp_allocator)
	return wv_msg_id_cstr(wv_cls("NSString"), wv_sel("stringWithUTF8String:"), cs)
}

@(private="package")
wv_is_main_thread :: proc() -> bool {
	cls := wv_cls("NSThread")
	if cls == nil {
		return false
	}
	return wv_msg_bool(cls, wv_sel("isMainThread"))
}

@(private="file")
darwin_webview_gui_available :: proc() -> bool {
	if os.get_env("JATELO_HEADLESS", context.temp_allocator) == "1" {
		return false
	}
	if len(os.get_env("JATELO_SMOKE_FRAMES", context.temp_allocator)) > 0 {
		return false
	}
	if len(os.get_env("JATELO_BENCH_FRAMES", context.temp_allocator)) > 0 {
		return false
	}
	ns_app_cls := wv_cls("NSApplication")
	return ns_app_cls != nil && wv_msg_id(ns_app_cls, wv_sel("sharedApplication")) != nil
}

@(private="file")
wv_decide_policy_imp :: proc "c" (
	self: objc.id,
	_cmd: objc.SEL,
	web_view: objc.id,
	navigation_action: objc.id,
	decision_handler: rawptr,
) {
	_ = self
	_ = _cmd
	context = runtime.default_context()
	pool := objc_autoreleasePoolPush()
	defer objc_autoreleasePoolPop(pool)

	policy: c.long = 0
	if navigation_action != nil {
		req := wv_msg_id(navigation_action, wv_sel("request"))
		if req != nil {
			url_obj := wv_msg_id(req, wv_sel("URL"))
			if url_obj != nil {
				abs_str := wv_msg_id(url_obj, wv_sel("absoluteString"))
				if abs_str != nil {
					utf8_c := wv_msg_cstr(abs_str, wv_sel("UTF8String"))
					if utf8_c != nil {
						url_str := string(utf8_c)
						if validate_webview_url(url_str) {
							target_frame := wv_msg_id(navigation_action, wv_sel("targetFrame"))
							if target_frame == nil {
								if web_view != nil {
									_ = wv_msg_id_id(web_view, wv_sel("loadRequest:"), req)
								}
								policy = 0
							} else {
								policy = 1
							}
						}
					}
				}
			}
		}
	}

	if decision_handler != nil {
		blk := cast(^ObjC_Block_Literal)decision_handler
		if blk.invoke != nil {
			blk.invoke(decision_handler, policy)
		}
	}
}

@(private="file")
wv_window_will_close_imp :: proc "c" (self: objc.id, _cmd: objc.SEL, notif: objc.id) {
	_ = _cmd
	_ = notif
	context = runtime.default_context()
	pool := objc_autoreleasePoolPush()
	defer objc_autoreleasePoolPop(pool)

	wv: ^Darwin_WebView
	sync.mutex_lock(&g_wv_mu)
	if found, ok := g_wv_delegates[uintptr(self)]; ok {
		wv = found
	}
	sync.mutex_unlock(&g_wv_mu)

	if wv == nil {
		return
	}
	wv.window_closed = true
	wv.available = false
	wv.visible = false
	wv.has_pending_rect = false
	if wv.web_view != nil {
		wv_msg_void_bool(wv.web_view, wv_sel("setHidden:"), objc.BOOL(true))
		wv_msg_void_id(wv.web_view, wv_sel("setNavigationDelegate:"), nil)
		wv_msg_void(wv.web_view, wv_sel("removeFromSuperview"))
	}
	wv.content_view = nil
	wv.cocoa_window = nil
}

@(private="package")
ensure_wv_delegate_class :: proc() -> objc.Class {
	sync.mutex_lock(&g_wv_mu)
	defer sync.mutex_unlock(&g_wv_mu)
	if g_wv_delegate_cls != nil {
		return g_wv_delegate_cls
	}
	existing := objc.objc_lookUpClass("WorkingAvocadoWebNavDelegate")
	if existing != nil {
		g_wv_delegate_cls = existing
		return existing
	}
	super := objc.objc_getClass("NSObject")
	if super == nil {
		return nil
	}
	cls := objc.objc_allocateClassPair(super, "WorkingAvocadoWebNavDelegate", 0)
	if cls == nil {
		return nil
	}
	_ = objc.class_addMethod(
		cls,
		wv_sel("webView:decidePolicyForNavigationAction:decisionHandler:"),
		cast(objc.IMP)wv_decide_policy_imp,
		"v@:@@?",
	)
	_ = objc.class_addMethod(
		cls,
		wv_sel("windowWillClose:"),
		cast(objc.IMP)wv_window_will_close_imp,
		"v@:@",
	)
	objc.objc_registerClassPair(cls)
	g_wv_delegate_cls = cls
	return cls
}

@(private="package")
darwin_wv_attach :: proc(user: rawptr, win: platform.Window_Handle) -> bool {
	wv := cast(^Darwin_WebView)user
	if wv == nil || !darwin_webview_gui_available() || win.cocoa_window == nil {
		return false
	}
	pool := objc_autoreleasePoolPush()
	defer objc_autoreleasePoolPop(pool)
	if !wv_is_main_thread() {
		return false
	}
	if WKErrorDomain == nil {
		return false
	}

	ns_win := cast(objc.id)win.cocoa_window
	content_view := wv_msg_id(ns_win, wv_sel("contentView"))
	if content_view == nil {
		return false
	}

	wk_cls := wv_cls("WKWebView")
	cfg_cls := wv_cls("WKWebViewConfiguration")
	del_cls := ensure_wv_delegate_class()
	if wk_cls == nil || cfg_cls == nil || del_cls == nil {
		return false
	}

	del_obj := wv_msg_id(wv_msg_id(cast(objc.id)del_cls, wv_sel("alloc")), wv_sel("init"))
	if del_obj == nil {
		return false
	}

	sync.mutex_lock(&g_wv_mu)
	g_wv_delegates[uintptr(del_obj)] = wv
	sync.mutex_unlock(&g_wv_mu)

	nc := wv_msg_id(wv_cls("NSNotificationCenter"), wv_sel("defaultCenter"))
	if nc != nil && NSWindowWillCloseNotification != nil {
		wv_msg_add_observer(nc, wv_sel("addObserver:selector:name:object:"), del_obj, wv_sel("windowWillClose:"), NSWindowWillCloseNotification, ns_win)
	}

	wv.cocoa_window = ns_win
	wv.content_view = content_view
	wv.web_view = nil
	wv.delegate = del_obj
	wv.window_closed = false
	wv.available = true
	wv.visible = false
	wv.has_frame = false
	wv.has_pending_rect = false
	return true
}

@(private="file")
darwin_wv_apply_rect :: proc(wv: ^Darwin_WebView, rect: WebView_Rect) {
	if wv == nil || wv.web_view == nil || wv.content_view == nil {
		return
	}
	view_bounds := wv_msg_nsrect(wv.content_view, wv_sel("bounds"))
	is_flipped := wv_msg_bool(wv.content_view, wv_sel("isFlipped"))
	cocoa_y := f64(rect.y)
	if !is_flipped {
		cocoa_y = view_bounds.size.h - (f64(rect.y) + f64(rect.h))
	}
	frame := WV_NSRect{
		origin = WV_NSPoint{x = f64(rect.x), y = cocoa_y},
		size   = WV_NSSize{w = max(f64(0), f64(rect.w)), h = max(f64(0), f64(rect.h))},
	}
	if wv.has_frame &&
		math.abs(frame.origin.x - wv.last_frame.origin.x) < 0.5 &&
		math.abs(frame.origin.y - wv.last_frame.origin.y) < 0.5 &&
		math.abs(frame.size.w - wv.last_frame.size.w) < 0.5 &&
		math.abs(frame.size.h - wv.last_frame.size.h) < 0.5 {
		return
	}
	wv_msg_void_nsrect(wv.web_view, wv_sel("setFrame:"), frame)
	wv.last_frame = frame
	wv.has_frame = true
}

@(private="package")
darwin_wv_ensure_realized :: proc(wv: ^Darwin_WebView) -> bool {
	if wv == nil || !wv.available || wv.window_closed {
		return false
	}
	if wv.web_view != nil {
		return true
	}
	if wv.cocoa_window == nil || wv.content_view == nil || wv.delegate == nil || !wv_is_main_thread() {
		return false
	}

	wk_cls := wv_cls("WKWebView")
	cfg_cls := wv_cls("WKWebViewConfiguration")
	if wk_cls == nil || cfg_cls == nil {
		return false
	}

	cfg := wv_msg_id(wv_msg_id(cfg_cls, wv_sel("alloc")), wv_sel("init"))
	if cfg == nil {
		return false
	}
	defer wv_msg_void(cfg, wv_sel("release"))

	prefs := wv_msg_id(cfg, wv_sel("preferences"))
	if prefs != nil {
		wv_msg_void_bool(prefs, wv_sel("setJavaScriptCanOpenWindowsAutomatically:"), objc.BOOL(false))
	}

	zero_rect := WV_NSRect{}
	view := wv_msg_init_frame_cfg(wv_msg_id(wk_cls, wv_sel("alloc")), wv_sel("initWithFrame:configuration:"), zero_rect, cfg)
	if view == nil {
		return false
	}

	wv_msg_void_id(view, wv_sel("setNavigationDelegate:"), wv.delegate)
	wv_msg_void_bool(view, wv_sel("setHidden:"), objc.BOOL(true))
	wv_msg_void_id(wv.content_view, wv_sel("addSubview:"), view)
	wv.web_view = view

	if wv.has_pending_rect {
		darwin_wv_apply_rect(wv, wv.pending_rect)
	}
	return true
}

@(private="package")
darwin_wv_sync_rect :: proc(user: rawptr, rect: WebView_Rect) {
	wv := cast(^Darwin_WebView)user
	if wv == nil || !wv.available || wv.window_closed {
		return
	}
	if wv.web_view == nil {
		wv.pending_rect = rect
		wv.has_pending_rect = true
		return
	}
	if wv.content_view == nil {
		return
	}
	pool := objc_autoreleasePoolPush()
	defer objc_autoreleasePoolPop(pool)
	if !wv_is_main_thread() {
		return
	}
	darwin_wv_apply_rect(wv, rect)
}

@(private="package")
darwin_wv_set_visible :: proc(user: rawptr, visible: bool) {
	wv := cast(^Darwin_WebView)user
	if wv == nil || !wv.available || wv.window_closed {
		return
	}
	if !visible && wv.web_view == nil {
		wv.visible = false
		return
	}
	if wv.visible == visible && wv.web_view != nil {
		return
	}
	pool := objc_autoreleasePoolPush()
	defer objc_autoreleasePoolPop(pool)
	if !wv_is_main_thread() {
		return
	}
	if visible && !darwin_wv_ensure_realized(wv) {
		return
	}
	if wv.web_view == nil {
		return
	}
	wv_msg_void_bool(wv.web_view, wv_sel("setHidden:"), objc.BOOL(!visible))
	wv.visible = visible
}

@(private="package")
darwin_wv_navigate :: proc(user: rawptr, url: string) -> bool {
	wv := cast(^Darwin_WebView)user
	if wv == nil || !wv.available || wv.window_closed {
		return false
	}
	trimmed := strings.trim_space(url)
	if !validate_webview_url(trimmed) {
		return false
	}
	pool := objc_autoreleasePoolPush()
	defer objc_autoreleasePoolPop(pool)
	if !wv_is_main_thread() {
		return false
	}
	ns_str := wv_ns_string(trimmed)
	if ns_str == nil {
		return false
	}
	ns_url := wv_msg_id_id(wv_cls("NSURL"), wv_sel("URLWithString:"), ns_str)
	if ns_url == nil {
		return false
	}
	req := wv_msg_id_id(wv_cls("NSURLRequest"), wv_sel("requestWithURL:"), ns_url)
	if req == nil {
		return false
	}
	if !darwin_wv_ensure_realized(wv) {
		return false
	}
	_ = wv_msg_id_id(wv.web_view, wv_sel("loadRequest:"), req)
	return true
}

@(private="package")
darwin_wv_go_back :: proc(user: rawptr) {
	wv := cast(^Darwin_WebView)user
	if wv == nil || !wv.available || wv.window_closed || wv.web_view == nil {
		return
	}
	pool := objc_autoreleasePoolPush()
	defer objc_autoreleasePoolPop(pool)
	if !wv_is_main_thread() { return }
	_ = wv_msg_id(wv.web_view, wv_sel("goBack"))
}

@(private="package")
darwin_wv_go_forward :: proc(user: rawptr) {
	wv := cast(^Darwin_WebView)user
	if wv == nil || !wv.available || wv.window_closed || wv.web_view == nil {
		return
	}
	pool := objc_autoreleasePoolPush()
	defer objc_autoreleasePoolPop(pool)
	if !wv_is_main_thread() { return }
	_ = wv_msg_id(wv.web_view, wv_sel("goForward"))
}

@(private="package")
darwin_wv_reload :: proc(user: rawptr) {
	wv := cast(^Darwin_WebView)user
	if wv == nil || !wv.available || wv.window_closed || wv.web_view == nil {
		return
	}
	pool := objc_autoreleasePoolPush()
	defer objc_autoreleasePoolPop(pool)
	if !wv_is_main_thread() { return }
	_ = wv_msg_id(wv.web_view, wv_sel("reload"))
}

@(private="package")
darwin_wv_poll_state :: proc(user: rawptr, allocator: mem.Allocator) -> WebView_State {
	wv := cast(^Darwin_WebView)user
	if wv == nil || !wv.available || wv.window_closed {
		return WebView_State{available = false}
	}
	if wv.web_view == nil {
		return WebView_State{available = true, visible = false}
	}
	pool := objc_autoreleasePoolPush()
	defer objc_autoreleasePoolPop(pool)
	if !wv_is_main_thread() {
		return WebView_State{available = wv.available, visible = wv.visible}
	}
	cur_url := ""
	url_obj := wv_msg_id(wv.web_view, wv_sel("URL"))
	if url_obj != nil {
		abs_str := wv_msg_id(url_obj, wv_sel("absoluteString"))
		if abs_str != nil {
			utf8_c := wv_msg_cstr(abs_str, wv_sel("UTF8String"))
			if utf8_c != nil {
				cur_url = strings.clone(string(utf8_c), allocator)
			}
		}
	}
	return WebView_State{
		available      = true,
		visible        = wv.visible,
		loading        = wv_msg_bool(wv.web_view, wv_sel("isLoading")),
		can_go_back    = wv_msg_bool(wv.web_view, wv_sel("canGoBack")),
		can_go_forward = wv_msg_bool(wv.web_view, wv_sel("canGoForward")),
		current_url    = cur_url,
	}
}

@(private="package")
darwin_wv_destroy :: proc(user: rawptr) {
	wv := cast(^Darwin_WebView)user
	if wv == nil {
		return
	}
	alloc := wv.allocator
	if wv.delegate != nil {
		sync.mutex_lock(&g_wv_mu)
		delete_key(&g_wv_delegates, uintptr(wv.delegate))
		sync.mutex_unlock(&g_wv_mu)
	}
	if wv.web_view != nil || wv.delegate != nil {
		pool := objc_autoreleasePoolPush()
		defer objc_autoreleasePoolPop(pool)
		if wv_is_main_thread() {
			if wv.delegate != nil {
				nc := wv_msg_id(wv_cls("NSNotificationCenter"), wv_sel("defaultCenter"))
				if nc != nil {
					wv_msg_void_id(nc, wv_sel("removeObserver:"), wv.delegate)
				}
			}
			if wv.web_view != nil {
				wv_msg_void_bool(wv.web_view, wv_sel("setHidden:"), objc.BOOL(true))
				wv_msg_void_id(wv.web_view, wv_sel("setNavigationDelegate:"), nil)
				if !wv.window_closed {
					wv_msg_void(wv.web_view, wv_sel("removeFromSuperview"))
				}
				wv_msg_void(wv.web_view, wv_sel("release"))
			}
			if wv.delegate != nil {
				wv_msg_void(wv.delegate, wv_sel("release"))
			}
		}
	}
	wv.web_view = nil
	wv.delegate = nil
	wv.content_view = nil
	wv.cocoa_window = nil
	wv.available = false
	free(wv, alloc)
}

os_webview_ops :: proc(allocator := context.allocator) -> WebView_Ops {
	wv := new(Darwin_WebView, allocator)
	wv^ = Darwin_WebView{allocator = allocator}
	return WebView_Ops{
		user          = wv,
		attach_window = darwin_wv_attach,
		sync_rect     = darwin_wv_sync_rect,
		set_visible   = darwin_wv_set_visible,
		navigate      = darwin_wv_navigate,
		go_back       = darwin_wv_go_back,
		go_forward    = darwin_wv_go_forward,
		reload        = darwin_wv_reload,
		poll_state    = darwin_wv_poll_state,
		destroy       = darwin_wv_destroy,
	}
}
