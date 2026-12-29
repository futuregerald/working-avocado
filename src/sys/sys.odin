package sys

import "base:runtime"
import "core:c"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "vendor:sdl3"

File_Pick_Target_Kind :: enum u8 {
	None,
	Resume,
	Offer_Vault,
}

File_Pick_Callback :: #type proc(user: rawptr, path: string, ok: bool)

Platform_Ops :: struct {
	user:                   rawptr,
	open_url:               proc(user: rawptr, url: string) -> bool,
	reveal_in_file_manager: proc(user: rawptr, path: string) -> bool,
	pick_file:              proc(user: rawptr, title: string, default_dir: string, cb: File_Pick_Callback, cb_user: rawptr) -> bool,
}

File_Pick_Result :: struct {
	ok:                bool,
	target_kind:       File_Pick_Target_Kind,
	target_profile_id: i64,
	target_role_id:    i64,
	path:              string,
}

File_Pick_Slot :: struct {
	mu:                sync.Mutex,
	pending:           bool,
	ok:                bool,
	target_kind:       File_Pick_Target_Kind,
	target_profile_id: i64,
	target_role_id:    i64,
	path_buf:          [4096]u8,
	path_len:          int,
}

file_pick_arm :: proc(slot: ^File_Pick_Slot, kind: File_Pick_Target_Kind, profile_id: i64, role_id: i64) {
	if slot == nil {
		return
	}
	sync.mutex_lock(&slot.mu)
	defer sync.mutex_unlock(&slot.mu)
	slot.pending = false
	slot.ok = false
	slot.target_kind = kind
	slot.target_profile_id = profile_id
	slot.target_role_id = role_id
	slot.path_len = 0
}

file_pick_deliver :: proc(user: rawptr, path: string, ok: bool) {
	slot := cast(^File_Pick_Slot)user
	if slot == nil {
		return
	}
	sync.mutex_lock(&slot.mu)
	defer sync.mutex_unlock(&slot.mu)
	slot.pending = true
	slot.ok = ok && len(path) > 0
	if slot.ok {
		n := min(len(path), len(slot.path_buf))
		copy(slot.path_buf[:n], path[:n])
		slot.path_len = n
	} else {
		slot.path_len = 0
	}
}

file_pick_poll :: proc(slot: ^File_Pick_Slot, allocator := context.temp_allocator) -> (File_Pick_Result, bool) {
	if slot == nil {
		return {}, false
	}
	sync.mutex_lock(&slot.mu)
	defer sync.mutex_unlock(&slot.mu)
	if !slot.pending {
		return {}, false
	}
	res := File_Pick_Result{
		ok                = slot.ok,
		target_kind       = slot.target_kind,
		target_profile_id = slot.target_profile_id,
		target_role_id    = slot.target_role_id,
	}
	if slot.ok && slot.path_len > 0 {
		n := min(slot.path_len, len(slot.path_buf))
		res.path = strings.clone(string(slot.path_buf[:n]), allocator)
	}
	slot.pending = false
	slot.ok = false
	slot.path_len = 0
	return res, true
}

validate_external_url :: proc(url: string) -> bool {
	t := strings.trim_space(url)
	if len(t) < 8 {
		return false
	}
	for i in 0 ..< len(t) {
		ch := t[i]
		if ch <= 0x20 || ch == 0x7F {
			return false
		}
	}
	lower := strings.to_lower(t, context.temp_allocator)
	rest: string
	if strings.has_prefix(lower, "https://") {
		rest = t[8:]
	} else if strings.has_prefix(lower, "http://") {
		rest = t[7:]
	} else {
		return false
	}
	if len(rest) == 0 || rest[0] == '/' || rest[0] == '?' || rest[0] == '#' {
		return false
	}
	return true
}

expand_home_path :: proc(path: string, allocator := context.temp_allocator) -> string {
	t := strings.trim_space(path)
	if len(t) == 0 {
		return ""
	}
	if strings.has_prefix(t, "~/") || strings.has_prefix(t, `~\`) {
		home := os.get_env("HOME", context.temp_allocator)
		if len(home) == 0 {
			home = os.get_env("USERPROFILE", context.temp_allocator)
		}
		if len(home) > 0 {
			joined, err := os.join_path([]string{home, t[2:]}, allocator)
			if err == nil {
				return joined
			}
		}
	}
	return strings.clone(t, allocator)
}

default_app_data_dir :: proc(allocator := context.allocator) -> (string, bool) {
	override := strings.trim_space(os.get_env("WORKING_AVOCADO_DATA_DIR", context.temp_allocator))
	if len(override) > 0 {
		expanded := expand_home_path(override, allocator)
		if !ensure_private_dir(expanded) {
			delete(expanded, allocator)
			return "", false
		}
		return expanded, true
	}

	raw := sdl3.GetPrefPath("WorkingAvocado", "WorkingAvocado")
	if raw == nil {
		return "", false
	}
	defer sdl3.free(rawptr(raw))

	s := string(cstring(raw))
	trimmed := strings.trim_right(s, `/\`)
	if len(trimmed) == 0 {
		return "", false
	}
	out := strings.clone(trimmed, allocator)
	if !ensure_private_dir(out) {
		delete(out, allocator)
		return "", false
	}
	return out, true
}

open_url_os :: proc(url: string) -> bool {
	if !validate_external_url(url) {
		return false
	}
	c_url := strings.clone_to_cstring(strings.trim_space(url), context.temp_allocator)
	return sdl3.OpenURL(c_url)
}

@(private="file")
SDL_Pick_Bridge :: struct {
	cb:      File_Pick_Callback,
	cb_user: rawptr,
}

@(private="file")
sdl_open_dialog_cb :: proc "c" (userdata: rawptr, filelist: [^]cstring, filter: c.int) {
	_ = filter
	context = runtime.default_context()
	bridge := cast(^SDL_Pick_Bridge)userdata
	if bridge == nil {
		return
	}
	cb := bridge.cb
	cb_user := bridge.cb_user
	free(bridge)

	if cb == nil {
		return
	}
	if filelist == nil || filelist[0] == nil {
		cb(cb_user, "", false)
		return
	}
	picked := string(filelist[0])
	if len(picked) == 0 {
		cb(cb_user, "", false)
		return
	}
	cb(cb_user, picked, true)
}

pick_file_os :: proc(title: string, default_dir: string, cb: File_Pick_Callback, cb_user: rawptr) -> bool {
	_ = title
	if cb == nil {
		return false
	}
	bridge := new(SDL_Pick_Bridge)
	bridge^ = SDL_Pick_Bridge{
		cb      = cb,
		cb_user = cb_user,
	}
	def_cstr: cstring = nil
	if len(strings.trim_space(default_dir)) > 0 {
		expanded := expand_home_path(default_dir, context.temp_allocator)
		def_cstr = strings.clone_to_cstring(expanded, context.temp_allocator)
	}
	sdl3.ShowOpenFileDialog(sdl_open_dialog_cb, bridge, nil, nil, 0, def_cstr, false)
	return true
}

@(private="file")
prod_open_url :: proc(_: rawptr, url: string) -> bool {
	return open_url_os(url)
}

@(private="file")
prod_reveal :: proc(_: rawptr, path: string) -> bool {
	return reveal_in_file_manager_os(path)
}

@(private="file")
prod_pick :: proc(_: rawptr, title: string, default_dir: string, cb: File_Pick_Callback, cb_user: rawptr) -> bool {
	return pick_file_os(title, default_dir, cb, cb_user)
}

production_platform_ops :: proc() -> Platform_Ops {
	return Platform_Ops{
		open_url               = prod_open_url,
		reveal_in_file_manager = prod_reveal,
		pick_file              = prod_pick,
	}
}

Mock_Platform_Ops :: struct {
	opened_urls:      [dynamic]string,
	revealed_paths:   [dynamic]string,
	next_picked_file: string,
	pick_count:       int,
	allocator:        mem.Allocator,
}

mock_platform_init :: proc(m: ^Mock_Platform_Ops, allocator := context.allocator) {
	if m == nil {
		return
	}
	m^ = Mock_Platform_Ops{
		opened_urls    = make([dynamic]string, 0, 4, allocator),
		revealed_paths = make([dynamic]string, 0, 4, allocator),
		allocator      = allocator,
	}
}

mock_platform_destroy :: proc(m: ^Mock_Platform_Ops) {
	if m == nil {
		return
	}
	for u in m.opened_urls {
		delete(u, m.allocator)
	}
	delete(m.opened_urls)
	for p in m.revealed_paths {
		delete(p, m.allocator)
	}
	delete(m.revealed_paths)
	if len(m.next_picked_file) > 0 {
		delete(m.next_picked_file, m.allocator)
	}
	m^ = {}
}

mock_platform_set_next_pick :: proc(m: ^Mock_Platform_Ops, path: string) {
	if m == nil {
		return
	}
	if len(m.next_picked_file) > 0 {
		delete(m.next_picked_file, m.allocator)
		m.next_picked_file = ""
	}
	if len(path) > 0 {
		m.next_picked_file = strings.clone(path, m.allocator)
	}
}

@(private="file")
mock_open_url :: proc(user: rawptr, url: string) -> bool {
	m := cast(^Mock_Platform_Ops)user
	if m == nil || !validate_external_url(url) {
		return false
	}
	append(&m.opened_urls, strings.clone(strings.trim_space(url), m.allocator))
	return true
}

@(private="file")
mock_reveal :: proc(user: rawptr, path: string) -> bool {
	m := cast(^Mock_Platform_Ops)user
	if m == nil || len(strings.trim_space(path)) == 0 {
		return false
	}
	append(&m.revealed_paths, strings.clone(strings.trim_space(path), m.allocator))
	return true
}

@(private="file")
mock_pick :: proc(user: rawptr, title: string, default_dir: string, cb: File_Pick_Callback, cb_user: rawptr) -> bool {
	_ = title
	_ = default_dir
	m := cast(^Mock_Platform_Ops)user
	if m == nil || cb == nil {
		return false
	}
	m.pick_count += 1
	if len(m.next_picked_file) > 0 {
		cb(cb_user, m.next_picked_file, true)
		return true
	}
	cb(cb_user, "", false)
	return true
}

mock_platform_ops :: proc(m: ^Mock_Platform_Ops) -> Platform_Ops {
	return Platform_Ops{
		user                   = m,
		open_url               = mock_open_url,
		reveal_in_file_manager = mock_reveal,
		pick_file              = mock_pick,
	}
}
