package sys

import "core:mem"
import "core:net"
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

@(private="file")
wv_is_blocked_ip4 :: proc(ip4: net.IP4_Address) -> bool {
	a := ip4[0]
	b := ip4[1]
	c := ip4[2]
	if a == 0 || a == 127 || a == 10 || a >= 224 {
		return true
	}
	if a == 172 && b >= 16 && b <= 31 {
		return true
	}
	if a == 192 && b == 168 {
		return true
	}
	if a == 100 && b >= 64 && b <= 127 {
		return true
	}
	if a == 169 && b == 254 {
		return true
	}
	if a == 192 && b == 0 && (c == 0 || c == 2) {
		return true
	}
	if a == 198 && (b == 18 || b == 19) {
		return true
	}
	if a == 198 && b == 51 && c == 100 {
		return true
	}
	if a == 203 && b == 0 && c == 113 {
		return true
	}
	return false
}

@(private="file")
wv_is_blocked_ip :: proc(addr: net.Address) -> bool {
	switch a in addr {
	case net.IP4_Address:
		return wv_is_blocked_ip4(a)
	case net.IP6_Address:
		bytes := transmute([16]u8)a
		all_zero := true
		for v in bytes {
			if v != 0 { all_zero = false; break }
		}
		if all_zero { return true }
		is_v6_loop := true
		for i in 0 ..< 15 {
			if bytes[i] != 0 { is_v6_loop = false; break }
		}
		if is_v6_loop && bytes[15] == 1 { return true }
		is_v4_mapped := true
		for i in 0 ..< 10 {
			if bytes[i] != 0 { is_v4_mapped = false; break }
		}
		if is_v4_mapped && bytes[10] == 0xff && bytes[11] == 0xff {
			return wv_is_blocked_ip4(net.IP4_Address{bytes[12], bytes[13], bytes[14], bytes[15]})
		}
		is_v4_compat := true
		for i in 0 ..< 12 {
			if bytes[i] != 0 { is_v4_compat = false; break }
		}
		if is_v4_compat { return true }
		if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xff && bytes[3] == 0x9b {
			return true
		}
		if (bytes[0] & 0xfe) == 0xfc { return true }
		if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 { return true }
		if bytes[0] == 0xff { return true }
		if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0d && bytes[3] == 0xb8 { return true }
		if bytes[0] == 0x20 && bytes[1] == 0x02 { return true }
		return net.classify_address(addr) != .Global_Unicast
	}
	return true
}

@(private="file")
wv_ascii_lower :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

@(private="file")
wv_has_suffix_ci :: proc(s: string, suffix_lower: string) -> bool {
	if len(s) < len(suffix_lower) {
		return false
	}
	off := len(s) - len(suffix_lower)
	for i in 0 ..< len(suffix_lower) {
		if wv_ascii_lower(s[off + i]) != suffix_lower[i] {
			return false
		}
	}
	return true
}

@(private="file")
wv_equal_ci :: proc(a: string, b_lower: string) -> bool {
	if len(a) != len(b_lower) {
		return false
	}
	for i in 0 ..< len(a) {
		if wv_ascii_lower(a[i]) != b_lower[i] {
			return false
		}
	}
	return true
}

@(private="file")
wv_looks_non_canon_ip4 :: proc(host: string) -> bool {
	if len(host) == 0 {
		return false
	}
	part_count := 0
	all_num := true
	non_canon := false
	start := 0
	for i := 0; i <= len(host); i += 1 {
		if i < len(host) && host[i] != '.' {
			continue
		}
		part := host[start:i]
		start = i + 1
		part_count += 1
		if part_count > 4 {
			return false
		}
		if len(part) == 0 {
			return true
		}
		if len(part) >= 2 && part[0] == '0' && (part[1] == 'x' || part[1] == 'X') {
			if len(part) > 2 {
				hex_ok := true
				for j in 2 ..< len(part) {
					c := part[j]
					if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) {
						hex_ok = false
						break
					}
				}
				if hex_ok {
					non_canon = true
					continue
				}
			}
			all_num = false
			break
		}
		for j in 0 ..< len(part) {
			if part[j] < '0' || part[j] > '9' {
				all_num = false
				break
			}
		}
		if !all_num {
			break
		}
		if len(part) > 1 && part[0] == '0' {
			non_canon = true
		}
	}
	if part_count != 4 {
		non_canon = true
	}
	return all_num && non_canon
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
	if !wv_equal_ci(t[:8], "https://") {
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
		if ch == '@' || ch == '\\' || ch <= 0x20 || ch >= 0x7F {
			return false
		}
	}

	host := authority
	is_bracketed := authority[0] == '['
	if is_bracketed {
		close_idx := strings.index_byte(authority, ']')
		if close_idx <= 1 {
			return false
		}
		host = authority[1:close_idx]
		tail := authority[close_idx + 1:]
		if len(tail) > 0 {
			if tail[0] != ':' {
				return false
			}
			port_part := tail[1:]
			if len(port_part) == 0 || len(port_part) > 5 {
				return false
			}
			for i in 0 ..< len(port_part) {
				if port_part[i] < '0' || port_part[i] > '9' {
					return false
				}
			}
		}
	} else {
		if strings.index_byte(authority, '[') >= 0 || strings.index_byte(authority, ']') >= 0 {
			return false
		}
		if colon := strings.index_byte(authority, ':'); colon >= 0 {
			host = authority[:colon]
			port_part := authority[colon + 1:]
			if len(port_part) == 0 || len(port_part) > 5 {
				return false
			}
			for i in 0 ..< len(port_part) {
				if port_part[i] < '0' || port_part[i] > '9' {
					return false
				}
			}
		}
	}

	if len(host) == 0 || len(host) > 253 || host[len(host) - 1] == '.' {
		return false
	}
	if wv_equal_ci(host, "localhost") ||
		wv_has_suffix_ci(host, ".localhost") ||
		wv_has_suffix_ci(host, ".local") ||
		wv_has_suffix_ci(host, ".internal") {
		return false
	}
	if !is_bracketed && wv_looks_non_canon_ip4(host) {
		return false
	}
	host_buf: [256]u8
	for i in 0 ..< len(host) {
		host_buf[i] = wv_ascii_lower(host[i])
	}
	host_lower := string(host_buf[:len(host)])
	addr := net.parse_address(host_lower)
	if is_bracketed {
		if addr == nil {
			return false
		}
		if _, is_v6 := addr.(net.IP6_Address); !is_v6 {
			return false
		}
		if wv_is_blocked_ip(addr) {
			return false
		}
	} else if addr != nil {
		if wv_is_blocked_ip(addr) {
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
