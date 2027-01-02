package sys

import "base:runtime"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import "core:time/timezone"
import "jatelo:platform"

File_Pick_Target_Kind :: enum u8 {
	None,
	Resume,
	Base_Cover_Letter,
	Cover_Letter,
	Offer_Vault,
	Import_CSV,
	Import_Spreadsheet,
	Import_JSON,
	Export_CSV,
	Export_JSON,
	Backup_Folder,
	Restore_Backup,
}

File_Pick_Callback :: platform.File_Dialog_Callback

Platform_Ops :: struct {
	user:                   rawptr,
	open_url:               proc(user: rawptr, url: string) -> bool,
	reveal_in_file_manager: proc(user: rawptr, path: string) -> bool,
	pick_file:              proc(user: rawptr, title: string, default_dir: string, cb: File_Pick_Callback, cb_user: rawptr) -> bool,
	pick_folder:            proc(user: rawptr, title: string, default_dir: string, cb: File_Pick_Callback, cb_user: rawptr) -> bool,
	save_file:              proc(user: rawptr, title: string, default_path: string, cb: File_Pick_Callback, cb_user: rawptr) -> bool,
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
	generation:        u64,
	pending:           bool,
	ok:                bool,
	target_kind:       File_Pick_Target_Kind,
	target_profile_id: i64,
	target_role_id:    i64,
	path_buf:          [4096]u8,
	path_len:          int,
}

File_Pick_Token :: struct {
	slot:       ^File_Pick_Slot,
	generation: u64,
}

validate_external_url       :: platform.validate_external_url
has_control_bytes           :: platform.has_control_bytes
has_dotdot_segment          :: platform.has_dotdot_segment
is_safe_single_filename     :: platform.is_safe_single_filename
is_macos_bundle_path        :: platform.is_macos_bundle_path
validate_windows_local_path :: platform.validate_windows_local_path
expand_home_path            :: platform.expand_home_path
open_url_os                 :: platform.open_url
reveal_in_file_manager_os   :: platform.reveal_in_file_manager
ensure_private_dir          :: platform.ensure_private_dir
path_has_private_perms      :: platform.path_has_private_perms
validate_backup_folder      :: platform.validate_safe_dir
write_private_file_atomic   :: platform.write_private_file_atomic
read_regular_file_bounded   :: platform.read_regular_file_bounded
secure_wipe_and_remove_file :: platform.secure_wipe_and_remove_file
find_executable_in_path     :: platform.find_executable_in_path
run_subprocess_bounded      :: platform.run_subprocess_bounded

portable_basename :: proc(path: string) -> string {
	trimmed := strings.trim_right(strings.trim_space(path), "/\\")
	if len(trimmed) == 0 {
		return ""
	}
	slash := strings.last_index_byte(trimmed, '/')
	bslash := strings.last_index_byte(trimmed, '\\')
	cut := max(slash, bslash)
	if cut >= 0 && cut + 1 < len(trimmed) {
		return trimmed[cut + 1:]
	}
	return trimmed
}

shortcut_mod_k :: proc() -> string {
	when ODIN_OS == .Darwin {
		return "Cmd+K"
	} else {
		return "Ctrl+K"
	}
}

shortcut_mod_shift_v :: proc() -> string {
	when ODIN_OS == .Darwin {
		return "Cmd+Shift+V"
	} else {
		return "Ctrl+Shift+V"
	}
}

local_timezone_info :: proc(allocator := context.temp_allocator) -> (offset_min: int, label: string) {
	reg, ok := timezone.region_load("local", context.temp_allocator)
	if !ok || reg == nil {
		return 0, strings.clone("UTC", allocator)
	}
	defer timezone.region_destroy(reg, context.temp_allocator)

	now_t := time.now()
	utc_dt, utc_ok := time.time_to_datetime(now_t)
	if !utc_ok {
		return 0, strings.clone("UTC", allocator)
	}
	loc_dt, loc_ok := timezone.datetime_to_tz(utc_dt, reg)
	if !loc_ok {
		return 0, strings.clone("UTC", allocator)
	}

	loc_no_tz := loc_dt
	loc_no_tz.tz = nil
	loc_as_utc, t_ok := time.datetime_to_time(loc_no_tz)
	if !t_ok {
		return 0, strings.clone("UTC", allocator)
	}

	diff_sec := time.to_unix_seconds(loc_as_utc) - time.to_unix_seconds(now_t)
	off_min := clamp(int(diff_sec / 60), -720, 840)

	sn, sn_ok := timezone.shortname(loc_dt)
	lbl := strings.trim_space(sn) if sn_ok else ""
	if len(lbl) == 0 {
		lbl = "UTC"
	}
	cloned := strings.clone(lbl, allocator)
	return off_min, cloned
}

file_pick_arm :: proc(slot: ^File_Pick_Slot, kind: File_Pick_Target_Kind, profile_id: i64, role_id: i64) -> u64 {
	if slot == nil {
		return 0
	}
	sync.mutex_lock(&slot.mu)
	defer sync.mutex_unlock(&slot.mu)
	slot.generation += 1
	slot.pending = false
	slot.ok = false
	slot.target_kind = kind
	slot.target_profile_id = profile_id
	slot.target_role_id = role_id
	slot.path_len = 0
	return slot.generation
}

file_pick_deliver_gen :: proc(slot: ^File_Pick_Slot, gen: u64, path: string, ok: bool) {
	if slot == nil {
		return
	}
	sync.mutex_lock(&slot.mu)
	defer sync.mutex_unlock(&slot.mu)
	if gen != 0 && gen != slot.generation {
		return
	}
	slot.pending = true
	if ok && len(path) > 0 && len(path) <= len(slot.path_buf) {
		slot.ok = true
		copy(slot.path_buf[:len(path)], path)
		slot.path_len = len(path)
	} else {
		slot.ok = false
		slot.path_len = 0
	}
}

file_pick_deliver :: proc(user: rawptr, path: string, ok: bool) {
	slot := cast(^File_Pick_Slot)user
	file_pick_deliver_gen(slot, 0, path, ok)
}

@(private="file")
file_pick_deliver_token :: proc(user: rawptr, path: string, ok: bool) {
	tok := cast(^File_Pick_Token)user
	if tok == nil {
		return
	}
	slot := tok.slot
	gen := tok.generation
	free(tok, runtime.default_context().allocator)
	file_pick_deliver_gen(slot, gen, path, ok)
}

pick_file_for_slot :: proc(
	ops: Platform_Ops,
	slot: ^File_Pick_Slot,
	kind: File_Pick_Target_Kind,
	profile_id: i64,
	role_id: i64,
	title: string,
	default_dir: string,
) -> bool {
	if slot == nil || ops.pick_file == nil {
		return false
	}
	gen := file_pick_arm(slot, kind, profile_id, role_id)
	tok := new(File_Pick_Token, runtime.default_context().allocator)
	tok^ = File_Pick_Token{
		slot       = slot,
		generation = gen,
	}
	if !ops.pick_file(ops.user, title, default_dir, file_pick_deliver_token, tok) {
		free(tok, runtime.default_context().allocator)
		return false
	}
	return true
}

pick_folder_for_slot :: proc(
	ops: Platform_Ops,
	slot: ^File_Pick_Slot,
	kind: File_Pick_Target_Kind,
	profile_id: i64,
	title: string,
	default_dir: string,
) -> bool {
	if slot == nil || ops.pick_folder == nil {
		return false
	}
	gen := file_pick_arm(slot, kind, profile_id, 0)
	tok := new(File_Pick_Token, runtime.default_context().allocator)
	tok^ = File_Pick_Token{
		slot       = slot,
		generation = gen,
	}
	if !ops.pick_folder(ops.user, title, default_dir, file_pick_deliver_token, tok) {
		free(tok, runtime.default_context().allocator)
		return false
	}
	return true
}

save_file_for_slot :: proc(
	ops: Platform_Ops,
	slot: ^File_Pick_Slot,
	kind: File_Pick_Target_Kind,
	profile_id: i64,
	title: string,
	default_path: string,
) -> bool {
	if slot == nil || ops.save_file == nil {
		return false
	}
	gen := file_pick_arm(slot, kind, profile_id, 0)
	tok := new(File_Pick_Token, runtime.default_context().allocator)
	tok^ = File_Pick_Token{
		slot       = slot,
		generation = gen,
	}
	if !ops.save_file(ops.user, title, default_path, file_pick_deliver_token, tok) {
		free(tok, runtime.default_context().allocator)
		return false
	}
	return true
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

default_app_data_dir :: proc(allocator := context.allocator) -> (string, bool) {
	return platform.default_app_data_dir("WorkingAvocado", "WorkingAvocado", "WORKING_AVOCADO_DATA_DIR", allocator)
}

ensure_db_parent_dir :: proc(path: string) -> bool {
	if len(path) == 0 || path == "." {
		return true
	}
	trimmed := strings.trim_right(path, "/")
	if trimmed == "/tmp" || trimmed == "/private/tmp" || trimmed == "/var/tmp" || trimmed == "/private/var/tmp" {
		fi, err := os.stat(path, context.temp_allocator)
		if err != nil {
			return false
		}
		defer os.file_info_delete(fi, context.temp_allocator)
		return fi.type == .Directory
	}
	return platform.ensure_private_dir(path)
}

prepare_private_db_path :: proc(path: string) -> bool {
	if len(path) == 0 || platform.has_control_bytes(path) {
		return false
	}
	wal := strings.concatenate([]string{path, "-wal"}, context.temp_allocator)
	shm := strings.concatenate([]string{path, "-shm"}, context.temp_allocator)
	if !platform.enforce_private_file_perms(wal) || !platform.enforce_private_file_perms(shm) {
		return false
	}
	return platform.prepare_private_file(path)
}

ensure_private_file :: proc(path: string) -> bool {
	if len(path) == 0 || platform.has_control_bytes(path) {
		return false
	}
	wal := strings.concatenate([]string{path, "-wal"}, context.temp_allocator)
	shm := strings.concatenate([]string{path, "-shm"}, context.temp_allocator)
	return platform.enforce_private_file_perms(path) &&
		platform.enforce_private_file_perms(wal) &&
		platform.enforce_private_file_perms(shm)
}

pick_file_os :: proc(title: string, default_dir: string, cb: File_Pick_Callback, cb_user: rawptr) -> bool {
	return platform.show_open_file_dialog(cb, cb_user, nil, nil, default_dir, title)
}

pick_folder_os :: proc(title: string, default_dir: string, cb: File_Pick_Callback, cb_user: rawptr) -> bool {
	return platform.show_open_folder_dialog(cb, cb_user, nil, default_dir, title)
}

save_file_os :: proc(title: string, default_path: string, cb: File_Pick_Callback, cb_user: rawptr) -> bool {
	return platform.show_save_file_dialog(cb, cb_user, nil, nil, default_path, title)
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

@(private="file")
prod_pick_folder :: proc(_: rawptr, title: string, default_dir: string, cb: File_Pick_Callback, cb_user: rawptr) -> bool {
	return pick_folder_os(title, default_dir, cb, cb_user)
}

@(private="file")
prod_save_file :: proc(_: rawptr, title: string, default_path: string, cb: File_Pick_Callback, cb_user: rawptr) -> bool {
	return save_file_os(title, default_path, cb, cb_user)
}

production_platform_ops :: proc() -> Platform_Ops {
	return Platform_Ops{
		open_url               = prod_open_url,
		reveal_in_file_manager = prod_reveal,
		pick_file              = prod_pick,
		pick_folder            = prod_pick_folder,
		save_file              = prod_save_file,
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
		pick_folder            = mock_pick,
		save_file              = mock_pick,
	}
}
