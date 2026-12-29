#+build windows
package sys

import "core:crypto"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import win32 "core:sys/windows"
import "core:time"

ensure_private_dir :: proc(path: string) -> bool {
	if len(path) == 0 || has_control_bytes(path) {
		return false
	}
	if err := os.make_directory_all(path); err != nil && err != .Exist {
		return false
	}
	fi, lerr := os.lstat(path, context.temp_allocator)
	if lerr != nil {
		return false
	}
	defer os.file_info_delete(fi, context.temp_allocator)
	return fi.type == .Directory
}

ensure_db_parent_dir :: proc(path: string) -> bool {
	if len(path) == 0 || path == "." {
		return true
	}
	return ensure_private_dir(path)
}

@(private="file")
is_absent_or_regular :: proc(path: string) -> bool {
	fi, lerr := os.lstat(path, context.temp_allocator)
	if lerr != nil {
		return lerr == .Not_Exist
	}
	defer os.file_info_delete(fi, context.temp_allocator)
	return fi.type == .Regular
}

prepare_private_db_path :: proc(path: string) -> bool {
	if len(path) == 0 || has_control_bytes(path) {
		return false
	}
	wal := strings.concatenate([]string{path, "-wal"}, context.temp_allocator)
	shm := strings.concatenate([]string{path, "-shm"}, context.temp_allocator)
	return is_absent_or_regular(path) && is_absent_or_regular(wal) && is_absent_or_regular(shm)
}

ensure_private_file :: proc(path: string) -> bool {
	if len(path) == 0 || has_control_bytes(path) {
		return false
	}
	wal := strings.concatenate([]string{path, "-wal"}, context.temp_allocator)
	shm := strings.concatenate([]string{path, "-shm"}, context.temp_allocator)
	return is_absent_or_regular(path) && is_absent_or_regular(wal) && is_absent_or_regular(shm)
}

path_has_private_perms :: proc(path: string, expect_dir: bool) -> bool {
	fi, err := os.lstat(path, context.temp_allocator)
	if err != nil {
		return false
	}
	defer os.file_info_delete(fi, context.temp_allocator)
	if expect_dir {
		return fi.type == .Directory
	}
	return fi.type == .Regular
}

reveal_in_file_manager_os :: proc(path: string) -> bool {
	t := strings.trim_space(path)
	if len(t) == 0 || has_control_bytes(t) {
		return false
	}
	resolved := expand_home_path(t, context.temp_allocator)
	if !validate_windows_local_path(resolved) {
		return false
	}
	target := resolved
	is_dir := false
	if fi, lerr := os.lstat(resolved, context.temp_allocator); lerr == nil {
		ftype := fi.type
		os.file_info_delete(fi, context.temp_allocator)
		if ftype == .Directory {
			is_dir = true
		} else if ftype != .Regular {
			return false
		}
	} else if lerr == .Not_Exist {
		parent := os.dir(resolved)
		if !validate_windows_local_path(parent) {
			return false
		}
		pfi, perr := os.lstat(parent, context.temp_allocator)
		if perr != nil {
			return false
		}
		ptype := pfi.type
		os.file_info_delete(pfi, context.temp_allocator)
		if ptype != .Directory {
			return false
		}
		target = parent
		is_dir = true
	} else {
		return false
	}

	p: os.Process
	err: os.Error
	if is_dir {
		cmd := [2]string{"explorer.exe", target}
		p, err = os.process_start(os.Process_Desc{command = cmd[:]})
	} else {
		arg := strings.concatenate([]string{"/select,", target}, context.temp_allocator)
		cmd := [2]string{"explorer.exe", arg}
		p, err = os.process_start(os.Process_Desc{command = cmd[:]})
	}
	if err != nil {
		return false
	}
	_, werr := os.process_wait(p, 500 * time.Millisecond)
	if werr == .Timeout && p.handle != 0 {
		win32.CloseHandle(win32.HANDLE(p.handle))
	}
	return true
}

validate_backup_folder :: proc(raw_dir: string, allocator := context.temp_allocator) -> (string, bool) {
	t := strings.trim_space(raw_dir)
	if len(t) == 0 || has_control_bytes(t) || has_dotdot_segment(t) {
		return "", false
	}
	expanded := expand_home_path(t, context.temp_allocator)
	if !validate_windows_local_path(expanded) {
		return "", false
	}
	norm := strings.trim_right(expanded, `/\`)
	if len(norm) == 2 && norm[1] == ':' {
		norm = strings.concatenate([]string{norm, `\`}, context.temp_allocator)
	}
	if !validate_windows_local_path(norm) {
		return "", false
	}

	if len(norm) > 3 {
		for i := 3; i <= len(norm); i += 1 {
			if i == len(norm) || norm[i] == '\\' || norm[i] == '/' {
				prefix := norm[:i]
				pfi, perr := os.lstat(prefix, context.temp_allocator)
				if perr != nil {
					return "", false
				}
				ptype := pfi.type
				os.file_info_delete(pfi, context.temp_allocator)
				if ptype != .Directory {
					return "", false
				}
			}
		}
	}

	fi, lerr := os.lstat(norm, context.temp_allocator)
	if lerr != nil {
		return "", false
	}
	defer os.file_info_delete(fi, context.temp_allocator)
	if fi.type != .Directory {
		return "", false
	}
	return strings.clone(norm, allocator), true
}

write_private_file_atomic :: proc(
	dir: string,
	filename: string,
	data: []u8,
	allocator := context.allocator,
) -> (string, bool) {
	if !is_safe_single_filename(filename) {
		return "", false
	}
	resolved_dir, dok := validate_backup_folder(dir, context.temp_allocator)
	if !dok {
		return "", false
	}

	rnd: [8]u8
	crypto.rand_bytes(rnd[:])
	hex_rnd := string(hex.encode(rnd[:], context.temp_allocator))
	tmp_name := fmt.tprintf(".wabak-%s.tmp", hex_rnd)
	tmp_path, terr := os.join_path([]string{resolved_dir, tmp_name}, context.temp_allocator)
	if terr != nil {
		return "", false
	}
	final_path, ferr := os.join_path([]string{resolved_dir, filename}, allocator)
	if ferr != nil {
		return "", false
	}

	if dfi, dlerr := os.lstat(final_path, context.temp_allocator); dlerr == nil {
		dtype := dfi.type
		os.file_info_delete(dfi, context.temp_allocator)
		if dtype != .Regular {
			delete(final_path, allocator)
			return "", false
		}
	} else if dlerr != .Not_Exist {
		delete(final_path, allocator)
		return "", false
	}

	f, oerr := os.open(tmp_path, {.Write, .Create, .Excl})
	if oerr != nil {
		delete(final_path, allocator)
		return "", false
	}
	cleanup_tmp := true
	defer {
		if cleanup_tmp {
			_ = os.remove(tmp_path)
		}
	}

	written := 0
	for written < len(data) {
		n, werr := os.write(f, data[written:])
		if werr != nil || n <= 0 {
			_ = os.close(f)
			delete(final_path, allocator)
			return "", false
		}
		written += n
	}
	_ = os.sync(f)
	if cerr := os.close(f); cerr != nil {
		delete(final_path, allocator)
		return "", false
	}
	if rerr := os.rename(tmp_path, final_path); rerr != nil {
		delete(final_path, allocator)
		return "", false
	}
	cleanup_tmp = false
	return final_path, true
}

read_regular_file_bounded :: proc(
	path: string,
	max_bytes: int,
	allocator := context.allocator,
) -> ([]u8, bool) {
	if max_bytes <= 0 {
		return nil, false
	}
	t := strings.trim_space(path)
	if len(t) == 0 || has_control_bytes(t) || has_dotdot_segment(t) {
		return nil, false
	}
	expanded := expand_home_path(t, context.temp_allocator)
	if !validate_windows_local_path(expanded) {
		return nil, false
	}
	wpath := win32.utf8_to_wstring(expanded, context.temp_allocator)
	h := win32.CreateFileW(
		wpath,
		win32.GENERIC_READ,
		win32.FILE_SHARE_READ,
		nil,
		win32.OPEN_EXISTING,
		win32.FILE_FLAG_OPEN_REPARSE_POINT,
		nil,
	)
	if h == win32.INVALID_HANDLE_VALUE {
		return nil, false
	}
	defer win32.CloseHandle(h)

	if win32.GetFileType(h) != win32.FILE_TYPE_DISK {
		return nil, false
	}
	info: win32.BY_HANDLE_FILE_INFORMATION
	if !win32.GetFileInformationByHandle(h, &info) {
		return nil, false
	}
	if (info.dwFileAttributes & (win32.FILE_ATTRIBUTE_REPARSE_POINT | win32.FILE_ATTRIBUTE_DIRECTORY)) != 0 {
		return nil, false
	}
	fsize := (u64(info.nFileSizeHigh) << 32) | u64(info.nFileSizeLow)
	if fsize > u64(max_bytes) {
		return nil, false
	}

	init_cap := int(fsize) if fsize > 0 && fsize <= u64(max_bytes) else 256
	buf := make([dynamic]u8, 0, init_cap, allocator)
	chunk: [4096]u8
	for {
		n: win32.DWORD = 0
		ok := win32.ReadFile(h, raw_data(chunk[:]), win32.DWORD(len(chunk)), &n, nil)
		if !ok {
			delete(buf)
			return nil, false
		}
		if n == 0 {
			break
		}
		if len(buf) + int(n) > max_bytes {
			delete(buf)
			return nil, false
		}
		append(&buf, ..chunk[:int(n)])
	}
	return buf[:], true
}

secure_wipe_and_remove_file :: proc(path: string) -> bool {
	t := strings.trim_space(path)
	if len(t) == 0 || has_control_bytes(t) || has_dotdot_segment(t) {
		return false
	}
	expanded := expand_home_path(t, context.temp_allocator)
	if !validate_windows_local_path(expanded) {
		return false
	}
	wpath := win32.utf8_to_wstring(expanded, context.temp_allocator)
	h := win32.CreateFileW(
		wpath,
		win32.GENERIC_WRITE,
		0,
		nil,
		win32.OPEN_EXISTING,
		win32.FILE_FLAG_OPEN_REPARSE_POINT,
		nil,
	)
	if h == win32.INVALID_HANDLE_VALUE {
		return false
	}
	ok_reg := win32.GetFileType(h) == win32.FILE_TYPE_DISK
	info: win32.BY_HANDLE_FILE_INFORMATION
	if !ok_reg || !win32.GetFileInformationByHandle(h, &info) || (info.dwFileAttributes & (win32.FILE_ATTRIBUTE_REPARSE_POINT | win32.FILE_ATTRIBUTE_DIRECTORY)) != 0 {
		win32.CloseHandle(h)
		return false
	}
	rem := (u64(info.nFileSizeHigh) << 32) | u64(info.nFileSizeLow)
	zeros: [4096]u8
	for rem > 0 {
		chunk := min(rem, u64(len(zeros)))
		written: win32.DWORD = 0
		if !win32.WriteFile(h, raw_data(zeros[:]), win32.DWORD(chunk), &written, nil) || written == 0 {
			break
		}
		rem -= u64(written)
	}
	_ = win32.FlushFileBuffers(h)
	win32.CloseHandle(h)
	return os.remove(expanded) == nil
}

find_executable_in_path :: proc(candidates: []string, allocator := context.allocator) -> (string, bool) {
	for cand in candidates {
		trimmed := strings.trim_space(cand)
		if len(trimmed) == 0 || has_control_bytes(trimmed) || has_dotdot_segment(trimmed) {
			continue
		}
		if strings.index_byte(trimmed, '\\') >= 0 || strings.index_byte(trimmed, '/') >= 0 {
			expanded := expand_home_path(trimmed, context.temp_allocator)
			if fi, err := os.stat(expanded, context.temp_allocator); err == nil {
				is_reg := fi.type == .Regular
				os.file_info_delete(fi, context.temp_allocator)
				if is_reg {
					return strings.clone(expanded, allocator), true
				}
			}
			continue
		}
		exe_name := trimmed
		if !strings.has_suffix(strings.to_lower(trimmed, context.temp_allocator), ".exe") {
			exe_name = strings.concatenate([]string{trimmed, ".exe"}, context.temp_allocator)
		}
		path_env := os.get_env("PATH", context.temp_allocator)
		if len(path_env) > 0 {
			for dir in strings.split(path_env, ";", context.temp_allocator) {
				if len(dir) == 0 {
					continue
				}
				joined, jerr := os.join_path([]string{dir, exe_name}, context.temp_allocator)
				if jerr != nil {
					continue
				}
				if fi, err := os.stat(joined, context.temp_allocator); err == nil {
					is_reg := fi.type == .Regular
					os.file_info_delete(fi, context.temp_allocator)
					if is_reg {
						return strings.clone(joined, allocator), true
					}
				}
			}
		}
	}
	return "", false
}

@(private="file")
stop_subprocess_windows :: proc(p: os.Process) {
	_ = os.process_kill(p)
	_, _ = os.process_wait(p, 1 * time.Second)
}

@(private="file")
g_subproc_win_mu: sync.Mutex

run_subprocess_bounded :: proc(
	argv: []string,
	timeout_ms: i32,
	max_stdout: int,
	cancel_flag: ^bool,
	allocator := context.allocator,
) -> (stdout: string, exit_code: int, ok: bool, err_msg: string) {
	if len(argv) == 0 || len(strings.trim_space(argv[0])) == 0 {
		return "", -1, false, strings.clone("Empty subprocess command", allocator)
	}
	eff_max := max_stdout if max_stdout > 0 else 256 * 1024
	eff_timeout := timeout_ms if timeout_ms > 0 else 45_000

	sync.mutex_lock(&g_subproc_win_mu)
	in_r, in_w, perr0 := os.pipe()
	if perr0 != nil {
		sync.mutex_unlock(&g_subproc_win_mu)
		return "", -1, false, strings.clone("Failed to create subprocess stdin pipe", allocator)
	}
	out_r, out_w, perr1 := os.pipe()
	if perr1 != nil {
		_ = os.close(in_r)
		_ = os.close(in_w)
		sync.mutex_unlock(&g_subproc_win_mu)
		return "", -1, false, strings.clone("Failed to create subprocess stdout pipe", allocator)
	}
	err_r, err_w, perr2 := os.pipe()
	if perr2 != nil {
		_ = os.close(in_r)
		_ = os.close(in_w)
		_ = os.close(out_r)
		_ = os.close(out_w)
		sync.mutex_unlock(&g_subproc_win_mu)
		return "", -1, false, strings.clone("Failed to create subprocess stderr pipe", allocator)
	}
	_ = win32.SetHandleInformation(win32.HANDLE(os.fd(in_w)), win32.HANDLE_FLAG_INHERIT, 0)
	_ = win32.SetHandleInformation(win32.HANDLE(os.fd(out_r)), win32.HANDLE_FLAG_INHERIT, 0)
	_ = win32.SetHandleInformation(win32.HANDLE(os.fd(err_r)), win32.HANDLE_FLAG_INHERIT, 0)
	_ = os.close(in_w)

	p, serr := os.process_start(os.Process_Desc{
		command = argv,
		stdin   = in_r,
		stdout  = out_w,
		stderr  = err_w,
	})
	_ = os.close(in_r)
	_ = os.close(out_w)
	_ = os.close(err_w)
	sync.mutex_unlock(&g_subproc_win_mu)
	if serr != nil {
		_ = os.close(out_r)
		_ = os.close(err_r)
		if serr == os.General_Error.Not_Exist {
			return "", -1, false, fmt.aprintf("Executable %q was not found", argv[0], allocator = allocator)
		}
		return "", -1, false, fmt.aprintf("Failed to start %q", argv[0], allocator = allocator)
	}

	defer _ = os.close(out_r)
	defer _ = os.close(err_r)

	out_buf := make([dynamic]u8, 0, 1024, allocator)
	out_eof := false
	err_eof := false
	tmp: [4096]u8
	start := time.tick_now()
	reaped := false
	code := -1

	for !(out_eof && err_eof) {
		if cancel_flag != nil && sync.atomic_load(cancel_flag) {
			stop_subprocess_windows(p)
			delete(out_buf)
			return "", -1, false, strings.clone("Subprocess cancelled", allocator)
		}
		if int(time.duration_milliseconds(time.tick_since(start))) > int(eff_timeout) {
			stop_subprocess_windows(p)
			delete(out_buf)
			return "", -1, false, strings.clone("Subprocess timed out", allocator)
		}

		progressed := false
		if !out_eof {
			has_o, ho_err := os.pipe_has_data(out_r)
			if ho_err != nil {
				out_eof = true
			} else if has_o {
				n, rerr := os.read(out_r, tmp[:])
				if n > 0 {
					progressed = true
					if len(out_buf) < eff_max {
						take := min(n, eff_max - len(out_buf))
						append(&out_buf, ..tmp[:take])
					}
				}
				if rerr != nil || n == 0 {
					out_eof = true
				}
			}
		}
		if !err_eof {
			has_e, he_err := os.pipe_has_data(err_r)
			if he_err != nil {
				err_eof = true
			} else if has_e {
				n, rerr := os.read(err_r, tmp[:])
				if n > 0 {
					progressed = true
				}
				if rerr != nil || n == 0 {
					err_eof = true
				}
			}
		}

		if !progressed {
			if !reaped {
				if state, werr := os.process_wait(p, 5 * time.Millisecond); werr == nil {
					reaped = true
					code = state.exit_code
				}
			} else {
				time.sleep(5 * time.Millisecond)
			}
		}
	}

	if !reaped {
		rem_ms := int(eff_timeout) - int(time.duration_milliseconds(time.tick_since(start)))
		if rem_ms < 50 {
			rem_ms = 50
		}
		state, werr := os.process_wait(p, time.Duration(rem_ms) * time.Millisecond)
		if werr != nil {
			stop_subprocess_windows(p)
			delete(out_buf)
			return "", -1, false, strings.clone("Subprocess timed out waiting for exit", allocator)
		}
		code = state.exit_code
	}

	out_str := string(out_buf[:])
	if code != 0 {
		delete(out_buf)
		return "", code, false, fmt.aprintf("Subprocess exited with code %d", code, allocator = allocator)
	}
	return out_str, code, true, ""
}
