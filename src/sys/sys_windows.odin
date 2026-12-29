#+build windows
package sys

import "core:os"
import "core:strings"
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
