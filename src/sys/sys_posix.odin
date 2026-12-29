#+build darwin, linux, freebsd, openbsd, netbsd
package sys

import "base:runtime"
import "core:crypto"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"

ensure_private_dir :: proc(path: string) -> bool {
	if len(path) == 0 || has_control_bytes(path) {
		return false
	}
	if err := os.make_directory_all(path, os.perm(0o700)); err != nil && err != .Exist {
		return false
	}
	fi, lerr := os.lstat(path, context.temp_allocator)
	if lerr != nil {
		return false
	}
	defer os.file_info_delete(fi, context.temp_allocator)
	if fi.type != .Directory {
		return false
	}
	if cerr := os.chmod(path, os.perm(0o700)); cerr != nil {
		return false
	}
	return true
}

ensure_db_parent_dir :: proc(path: string) -> bool {
	if len(path) == 0 || path == "." {
		return true
	}
	if path == "/tmp" || path == "/private/tmp" || path == "/var/tmp" || path == "/private/var/tmp" {
		fi, err := os.stat(path, context.temp_allocator)
		if err != nil {
			return false
		}
		defer os.file_info_delete(fi, context.temp_allocator)
		return fi.type == .Directory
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
	if !is_absent_or_regular(path) || !is_absent_or_regular(wal) || !is_absent_or_regular(shm) {
		return false
	}
	if !os.exists(path) {
		f, oerr := os.open(path, {.Read, .Write, .Create, .Excl}, os.perm(0o600))
		if oerr == nil {
			_ = os.close(f)
		} else if oerr != .Exist {
			return false
		}
	}
	return ensure_private_file(path)
}

@(private="file")
chmod_regular_if_exists :: proc(path: string) -> bool {
	fi, lerr := os.lstat(path, context.temp_allocator)
	if lerr != nil {
		return lerr == .Not_Exist
	}
	defer os.file_info_delete(fi, context.temp_allocator)
	if fi.type != .Regular {
		return false
	}
	return os.chmod(path, os.perm(0o600)) == nil
}

ensure_private_file :: proc(path: string) -> bool {
	if len(path) == 0 || has_control_bytes(path) {
		return false
	}
	wal := strings.concatenate([]string{path, "-wal"}, context.temp_allocator)
	shm := strings.concatenate([]string{path, "-shm"}, context.temp_allocator)
	return chmod_regular_if_exists(path) && chmod_regular_if_exists(wal) && chmod_regular_if_exists(shm)
}

path_has_private_perms :: proc(path: string, expect_dir: bool) -> bool {
	fi, err := os.lstat(path, context.temp_allocator)
	if err != nil {
		return false
	}
	defer os.file_info_delete(fi, context.temp_allocator)
	if expect_dir {
		return fi.type == .Directory && fi.mode == os.perm(0o700)
	}
	return fi.type == .Regular && fi.mode == os.perm(0o600)
}

validate_reveal_target_posix :: proc(path: string, allocator := context.temp_allocator) -> (target: string, is_dir: bool, ok: bool) {
	t := strings.trim_space(path)
	if len(t) == 0 || has_control_bytes(t) || has_dotdot_segment(t) {
		return "", false, false
	}
	resolved := expand_home_path(t, allocator)
	if len(resolved) == 0 || resolved[0] != '/' || has_dotdot_segment(resolved) {
		return "", false, false
	}
	if fi, lerr := os.lstat(resolved, context.temp_allocator); lerr == nil {
		ftype := fi.type
		os.file_info_delete(fi, context.temp_allocator)
		if ftype == .Regular {
			return resolved, false, true
		}
		if ftype == .Directory {
			return resolved, true, true
		}
		return "", false, false
	} else if lerr != .Not_Exist {
		return "", false, false
	}
	parent := os.dir(resolved)
	if len(parent) == 0 || parent[0] != '/' || has_dotdot_segment(parent) {
		return "", false, false
	}
	pfi, perr := os.lstat(parent, context.temp_allocator)
	if perr != nil {
		return "", false, false
	}
	ptype := pfi.type
	os.file_info_delete(pfi, context.temp_allocator)
	if ptype != .Directory {
		return "", false, false
	}
	return strings.clone(parent, allocator), true, true
}

@(private="file")
reap_process_async :: proc(data: rawptr) {
	p := cast(^os.Process)data
	if p == nil {
		return
	}
	_, _ = os.process_wait(p^)
	free(p, runtime.default_context().allocator)
}

reveal_in_file_manager_os :: proc(path: string) -> bool {
	target, is_dir, ok := validate_reveal_target_posix(path, context.temp_allocator)
	if !ok {
		return false
	}

	when ODIN_OS == .Darwin {
		reveal_in_parent := !is_dir || is_macos_bundle_path(target)
		cmd_file := [3]string{"open", "-R", target}
		cmd_dir := [3]string{"open", "--", target}
		cmd := cmd_file[:] if reveal_in_parent else cmd_dir[:]
		p, err := os.process_start(os.Process_Desc{command = cmd})
		if err != nil {
			return false
		}
		_, _ = os.process_wait(p)
		return true
	} else {
		open_dir := target if is_dir else os.dir(target)
		if len(open_dir) == 0 || open_dir[0] != '/' {
			return false
		}
		cmd := [2]string{"xdg-open", open_dir}
		p, err := os.process_start(os.Process_Desc{command = cmd[:]})
		if err != nil {
			return false
		}
		boxed := new(os.Process, runtime.default_context().allocator)
		boxed^ = p
		if thread.create_and_start_with_data(boxed, reap_process_async, self_cleanup = true) == nil {
			_, _ = os.process_wait(p)
			free(boxed, runtime.default_context().allocator)
		}
		return true
	}
}

@(private="file")
is_macos_root_symlink_prefix :: proc(prefix: string) -> bool {
	when ODIN_OS == .Darwin {
		return prefix == "/tmp" || prefix == "/var" || prefix == "/etc"
	} else {
		_ = prefix
		return false
	}
}

validate_backup_folder :: proc(raw_dir: string, allocator := context.temp_allocator) -> (string, bool) {
	t := strings.trim_space(raw_dir)
	if len(t) == 0 || has_control_bytes(t) || has_dotdot_segment(t) {
		return "", false
	}
	expanded := expand_home_path(t, context.temp_allocator)
	if len(expanded) == 0 || expanded[0] != '/' || has_control_bytes(expanded) || has_dotdot_segment(expanded) {
		return "", false
	}
	clean := strings.trim_right(expanded, "/")
	if len(clean) == 0 {
		clean = "/"
	}
	when ODIN_OS == .Darwin {
		if clean == "/tmp" {
			clean = "/private/tmp"
		} else if strings.has_prefix(clean, "/tmp/") {
			clean = strings.concatenate([]string{"/private", clean}, context.temp_allocator)
		} else if clean == "/var" {
			clean = "/private/var"
		} else if strings.has_prefix(clean, "/var/") {
			clean = strings.concatenate([]string{"/private", clean}, context.temp_allocator)
		}
	}

	for i := 1; i <= len(clean); i += 1 {
		if i == len(clean) || clean[i] == '/' {
			prefix := clean[:i]
			if len(prefix) == 0 || is_macos_root_symlink_prefix(prefix) {
				continue
			}
			fi, lerr := os.lstat(prefix, context.temp_allocator)
			if lerr != nil {
				return "", false
			}
			ftype := fi.type
			os.file_info_delete(fi, context.temp_allocator)
			if ftype != .Directory {
				return "", false
			}
		}
	}

	fi_final, ferr := os.lstat(clean, context.temp_allocator)
	if ferr != nil {
		return "", false
	}
	defer os.file_info_delete(fi_final, context.temp_allocator)
	if fi_final.type != .Directory {
		return "", false
	}
	return strings.clone(clean, allocator), true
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
	c_dir := strings.clone_to_cstring(resolved_dir, context.temp_allocator)
	dir_fd := posix.open(c_dir, {.DIRECTORY, .NOFOLLOW, .CLOEXEC})
	if dir_fd < 0 {
		return "", false
	}
	defer posix.close(dir_fd)

	rnd: [8]u8
	crypto.rand_bytes(rnd[:])
	hex_rnd := string(hex.encode(rnd[:], context.temp_allocator))
	tmp_name := fmt.tprintf(".wabak-%s.tmp", hex_rnd)
	c_tmp := strings.clone_to_cstring(tmp_name, context.temp_allocator)
	c_dst := strings.clone_to_cstring(filename, context.temp_allocator)

	mode_0600 :: posix.mode_t{.IRUSR, .IWUSR}
	tmp_fd := posix.openat(dir_fd, c_tmp, {.WRONLY, .CREAT, .EXCL, .NOFOLLOW, .CLOEXEC}, mode_0600)
	if tmp_fd < 0 {
		return "", false
	}
	cleanup_tmp := true
	defer {
		if cleanup_tmp {
			_ = posix.unlinkat(dir_fd, c_tmp, {})
		}
	}

	if posix.fchmod(tmp_fd, mode_0600) != .OK {
		_ = posix.close(tmp_fd)
		return "", false
	}

	written := 0
	for written < len(data) {
		rem := len(data) - written
		n := posix.write(tmp_fd, raw_data(data[written:]), uint(rem))
		if n <= 0 {
			_ = posix.close(tmp_fd)
			return "", false
		}
		written += int(n)
	}

	if posix.fsync(tmp_fd) != .OK {
		_ = posix.close(tmp_fd)
		return "", false
	}
	if posix.close(tmp_fd) != .OK {
		return "", false
	}

	dst_stat: posix.stat_t
	if posix.fstatat(dir_fd, c_dst, &dst_stat, {.SYMLINK_NOFOLLOW}) == .OK {
		if !posix.S_ISREG(dst_stat.st_mode) {
			return "", false
		}
	}

	if posix.renameat(dir_fd, c_tmp, dir_fd, c_dst) != .OK {
		return "", false
	}
	cleanup_tmp = false

	joined, jerr := os.join_path([]string{resolved_dir, filename}, allocator)
	if jerr != nil {
		return "", false
	}
	return joined, true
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
	if len(expanded) == 0 || expanded[0] != '/' || has_control_bytes(expanded) || has_dotdot_segment(expanded) {
		return nil, false
	}

	c_path := strings.clone_to_cstring(expanded, context.temp_allocator)
	fd := posix.open(c_path, {.NOFOLLOW, .CLOEXEC, .NONBLOCK})
	if fd < 0 {
		return nil, false
	}
	defer posix.close(fd)

	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK || !posix.S_ISREG(st.st_mode) {
		return nil, false
	}
	if i64(st.st_size) > i64(max_bytes) {
		return nil, false
	}

	init_cap := int(st.st_size) if i64(st.st_size) > 0 && i64(st.st_size) <= i64(max_bytes) else 256
	buf := make([dynamic]u8, 0, init_cap, allocator)
	chunk: [4096]u8
	for {
		n := posix.read(fd, raw_data(chunk[:]), len(chunk))
		if n < 0 {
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
	if len(expanded) == 0 || expanded[0] != '/' || has_control_bytes(expanded) || has_dotdot_segment(expanded) {
		return false
	}
	c_path := strings.clone_to_cstring(expanded, context.temp_allocator)
	fd := posix.open(c_path, {.WRONLY, .NOFOLLOW, .CLOEXEC, .NONBLOCK})
	if fd < 0 {
		return false
	}
	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK || !posix.S_ISREG(st.st_mode) {
		_ = posix.close(fd)
		return false
	}
	zeros: [4096]u8
	rem := i64(st.st_size)
	for rem > 0 {
		chunk_len := min(rem, i64(len(zeros)))
		n := posix.write(fd, raw_data(zeros[:]), uint(chunk_len))
		if n <= 0 {
			break
		}
		rem -= i64(n)
	}
	_ = posix.fsync(fd)
	_ = posix.close(fd)
	return posix.unlink(c_path) == .OK
}

find_executable_in_path :: proc(candidates: []string, allocator := context.allocator) -> (string, bool) {
	for cand in candidates {
		trimmed := strings.trim_space(cand)
		if len(trimmed) == 0 || has_control_bytes(trimmed) || has_dotdot_segment(trimmed) {
			continue
		}
		if strings.index_byte(trimmed, '/') >= 0 {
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
		path_env := os.get_env("PATH", context.temp_allocator)
		dirs := make([dynamic]string, 0, 16, context.temp_allocator)
		if len(path_env) > 0 {
			for d in strings.split(path_env, ":", context.temp_allocator) {
				if len(d) > 0 {
					append(&dirs, d)
				}
			}
		}
		append(&dirs, "/opt/homebrew/bin")
		append(&dirs, "/usr/local/bin")
		append(&dirs, "/usr/bin")
		for dir in dirs {
			joined, jerr := os.join_path([]string{dir, trimmed}, context.temp_allocator)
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
	return "", false
}

@(private="file")
stop_subprocess_posix :: proc(p: os.Process) {
	_ = os.process_terminate(p)
	if _, err := os.process_wait(p, 250 * time.Millisecond); err == nil {
		return
	}
	_ = os.process_kill(p)
	_, _ = os.process_wait(p, 1 * time.Second)
}

@(private="file")
g_subproc_posix_mu: sync.Mutex

@(private="file")
set_fd_cloexec_posix :: proc(f: ^os.File) {
	if f == nil {
		return
	}
	_ = posix.fcntl(posix.FD(os.fd(f)), .SETFD, posix.FD_CLOEXEC)
}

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

	sync.mutex_lock(&g_subproc_posix_mu)
	in_r, in_w, perr0 := os.pipe()
	if perr0 != nil {
		sync.mutex_unlock(&g_subproc_posix_mu)
		return "", -1, false, strings.clone("Failed to create subprocess stdin pipe", allocator)
	}
	out_r, out_w, perr1 := os.pipe()
	if perr1 != nil {
		_ = os.close(in_r)
		_ = os.close(in_w)
		sync.mutex_unlock(&g_subproc_posix_mu)
		return "", -1, false, strings.clone("Failed to create subprocess stdout pipe", allocator)
	}
	err_r, err_w, perr2 := os.pipe()
	if perr2 != nil {
		_ = os.close(in_r)
		_ = os.close(in_w)
		_ = os.close(out_r)
		_ = os.close(out_w)
		sync.mutex_unlock(&g_subproc_posix_mu)
		return "", -1, false, strings.clone("Failed to create subprocess stderr pipe", allocator)
	}

	set_fd_cloexec_posix(in_w)
	set_fd_cloexec_posix(out_r)
	set_fd_cloexec_posix(err_r)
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
	sync.mutex_unlock(&g_subproc_posix_mu)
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
			stop_subprocess_posix(p)
			delete(out_buf)
			return "", -1, false, strings.clone("Subprocess cancelled", allocator)
		}
		if int(time.duration_milliseconds(time.tick_since(start))) > int(eff_timeout) {
			stop_subprocess_posix(p)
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
			stop_subprocess_posix(p)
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
