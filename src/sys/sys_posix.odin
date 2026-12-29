#+build darwin, linux, freebsd, openbsd, netbsd
package sys

import "core:os"
import "core:strings"

ensure_private_dir :: proc(path: string) -> bool {
	if len(path) == 0 {
		return false
	}
	for i in 0 ..< len(path) {
		if path[i] == 0 {
			return false
		}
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
	if len(path) == 0 {
		return false
	}
	if !chmod_regular_if_exists(path) {
		return false
	}
	wal := strings.concatenate([]string{path, "-wal"}, context.temp_allocator)
	shm := strings.concatenate([]string{path, "-shm"}, context.temp_allocator)
	_ = chmod_regular_if_exists(wal)
	_ = chmod_regular_if_exists(shm)
	return true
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

reveal_in_file_manager_os :: proc(path: string) -> bool {
	t := strings.trim_space(path)
	if len(t) == 0 {
		return false
	}
	for i in 0 ..< len(t) {
		if t[i] == 0 {
			return false
		}
	}
	resolved := expand_home_path(t, context.temp_allocator)
	target := resolved
	is_dir := false
	if fi, lerr := os.lstat(resolved, context.temp_allocator); lerr == nil {
		is_dir = fi.type == .Directory
		os.file_info_delete(fi, context.temp_allocator)
	} else {
		parent := os.dir(resolved)
		if len(parent) == 0 || !os.exists(parent) {
			return false
		}
		target = parent
		is_dir = true
	}

	when ODIN_OS == .Darwin {
		cmd: []string
		cmd_file := [3]string{"open", "-R", target}
		cmd_dir := [2]string{"open", target}
		cmd = cmd_dir[:] if is_dir else cmd_file[:]
		p, err := os.process_start(os.Process_Desc{command = cmd})
		if err != nil {
			return false
		}
		_, _ = os.process_wait(p)
		return true
	} else {
		open_dir := target if is_dir else os.dir(target)
		if len(open_dir) == 0 {
			open_dir = "."
		}
		cmd := [2]string{"xdg-open", open_dir}
		p, err := os.process_start(os.Process_Desc{command = cmd[:]})
		if err != nil {
			return false
		}
		_, _ = os.process_wait(p)
		return true
	}
}
