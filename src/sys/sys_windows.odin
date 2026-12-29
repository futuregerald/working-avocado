#+build windows
package sys

import "core:crypto"
import "core:encoding/hex"
import "core:fmt"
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
