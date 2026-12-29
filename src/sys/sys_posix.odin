#+build darwin, linux, freebsd, openbsd, netbsd
package sys

import "base:runtime"
import "core:os"
import "core:strings"
import "core:thread"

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
