#+build windows
package sys

import "core:os"
import "core:strings"
import "core:time"

ensure_private_dir :: proc(path: string) -> bool {
	if len(path) == 0 {
		return false
	}
	for i in 0 ..< len(path) {
		if path[i] == 0 {
			return false
		}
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

ensure_private_file :: proc(path: string) -> bool {
	if len(path) == 0 {
		return false
	}
	fi, lerr := os.lstat(path, context.temp_allocator)
	if lerr != nil {
		return lerr == .Not_Exist
	}
	defer os.file_info_delete(fi, context.temp_allocator)
	return fi.type == .Regular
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

	if is_dir {
		cmd := [2]string{"explorer.exe", target}
		p, err := os.process_start(os.Process_Desc{command = cmd[:]})
		if err != nil {
			return false
		}
		_, _ = os.process_wait(p, 500 * time.Millisecond)
		return true
	}
	arg := strings.concatenate([]string{"/select,", target}, context.temp_allocator)
	cmd := [2]string{"explorer.exe", arg}
	p, err := os.process_start(os.Process_Desc{command = cmd[:]})
	if err != nil {
		return false
	}
	_, _ = os.process_wait(p, 500 * time.Millisecond)
	return true
}
