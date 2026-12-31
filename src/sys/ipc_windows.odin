#+build windows
package sys

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/windows"
import "core:thread"

IPC_Platform_Server :: struct {
	pipe_handle: windows.HANDLE,
}

@(private="file")
SDDL_REVISION_1 :: windows.DWORD(1)

foreign import wa_advapi32 "system:Advapi32.lib"

@(default_calling_convention="system")
foreign wa_advapi32 {
	ConvertStringSecurityDescriptorToSecurityDescriptorW :: proc(
		StringSecurityDescriptor: windows.LPCWSTR,
		StringSDRevision: windows.DWORD,
		SecurityDescriptor: ^windows.LPVOID,
		SecurityDescriptorSize: ^windows.ULONG,
	) -> windows.BOOL ---
}

@(private="file")
ipc_win_build_owner_sddl :: proc(allocator := context.temp_allocator) -> (string, bool) {
	tok: windows.HANDLE
	if !windows.OpenProcessToken(windows.GetCurrentProcess(), windows.TOKEN_QUERY, &tok) {
		return "", false
	}
	defer windows.CloseHandle(tok)

	needed: windows.DWORD = 0
	_ = windows.GetTokenInformation(tok, .TokenUser, nil, 0, &needed)
	if needed == 0 || needed > 65536 {
		return "", false
	}
	buf := make([]u8, int(needed), context.temp_allocator)
	if !windows.GetTokenInformation(tok, .TokenUser, raw_data(buf), needed, &needed) {
		return "", false
	}
	tu := cast(^windows.TOKEN_USER)raw_data(buf)
	sid_w: windows.wstring
	if !windows.ConvertSidToStringSidW(cast(^windows.SID)tu.User.Sid, &sid_w) || sid_w == nil {
		return "", false
	}
	defer windows.LocalFree(rawptr(sid_w))

	sid_str, err := windows.wstring_to_utf8_alloc(sid_w, -1, context.temp_allocator)
	if err != nil || len(sid_str) == 0 {
		return "", false
	}
	return fmt.aprintf("D:P(A;;GA;;;%s)", sid_str, allocator = allocator), true
}

@(private="file")
ipc_win_write_all :: proc(h: windows.HANDLE, data: []u8) -> bool {
	off := 0
	for off < len(data) {
		written: windows.DWORD = 0
		if !windows.WriteFile(h, raw_data(data[off:]), windows.DWORD(len(data) - off), &written, nil) {
			return false
		}
		if written == 0 {
			return false
		}
		off += int(written)
	}
	return true
}

@(private="file")
ipc_win_read_line :: proc(h: windows.HANDLE, allocator: mem.Allocator) -> (string, bool) {
	buf := make([dynamic]u8, 0, 1024, allocator)
	tmp: [4096]u8
	for {
		n: windows.DWORD = 0
		if !windows.ReadFile(h, raw_data(tmp[:]), windows.DWORD(len(tmp)), &n, nil) {
			if len(buf) > 0 {
				return string(buf[:]), true
			}
			delete(buf)
			return "", false
		}
		if n == 0 {
			if len(buf) == 0 {
				delete(buf)
				return "", false
			}
			return string(buf[:]), true
		}
		for b in tmp[:int(n)] {
			if b == '\n' {
				return string(buf[:]), true
			}
			if b == '\r' {
				continue
			}
			if len(buf) >= IPC_MAX_LINE_BYTES {
				delete(buf)
				return "", false
			}
			append(&buf, b)
		}
	}
}

@(private="file")
ipc_win_worker_proc :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	srv := cast(^IPC_Server)t.data
	if srv == nil {
		return
	}
	h := srv.platform.pipe_handle
	for !sync.atomic_load(&srv.stop_flag) {
		connected := windows.ConnectNamedPipe(h, nil)
		if !connected && windows.GetLastError() != windows.ERROR_PIPE_CONNECTED {
			if sync.atomic_load(&srv.stop_flag) {
				break
			}
			continue
		}
		if sync.atomic_load(&srv.stop_flag) {
			_ = windows.DisconnectNamedPipe(h)
			break
		}
		line, rok := ipc_win_read_line(h, context.temp_allocator)
		if rok && len(line) > 0 && srv.handler != nil {
			reply := srv.handler(srv.handler_user, line, context.temp_allocator)
			if len(reply) > 0 && len(reply) <= IPC_MAX_LINE_BYTES {
				out := strings.concatenate([]string{reply, "\n"}, context.temp_allocator)
				_ = ipc_win_write_all(h, transmute([]u8)out)
				_ = windows.FlushFileBuffers(h)
			}
		}
		_ = windows.DisconnectNamedPipe(h)
		free_all(context.temp_allocator)
	}
}

@(private="package")
ipc_platform_server_start :: proc(srv: ^IPC_Server) -> bool {
	sddl, sok := ipc_win_build_owner_sddl(context.temp_allocator)
	if !sok {
		return false
	}
	sddl_w := windows.utf8_to_wstring(sddl, context.temp_allocator)
	sd: windows.LPVOID
	sd_sz: windows.ULONG = 0
	if !ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl_w, SDDL_REVISION_1, &sd, &sd_sz) || sd == nil {
		return false
	}
	defer windows.LocalFree(sd)

	sa := windows.SECURITY_ATTRIBUTES{
		nLength              = size_of(windows.SECURITY_ATTRIBUTES),
		lpSecurityDescriptor = sd,
		bInheritHandle       = false,
	}

	pid := os.get_pid()
	rand_hex, rok := ipc_generate_hex(8, context.temp_allocator)
	if !rok {
		return false
	}
	pipe_name := fmt.tprintf(`\\.\pipe\working-avocado-mcp-%d-%s`, pid, rand_hex)
	pipe_w := windows.utf8_to_wstring(pipe_name, context.temp_allocator)

	open_mode := windows.PIPE_ACCESS_DUPLEX | windows.FILE_FLAG_FIRST_PIPE_INSTANCE
	pipe_mode := windows.PIPE_TYPE_BYTE | windows.PIPE_READMODE_BYTE | windows.PIPE_WAIT | windows.PIPE_REJECT_REMOTE_CLIENTS
	h := windows.CreateNamedPipeW(
		pipe_w,
		open_mode,
		pipe_mode,
		1,
		65536,
		65536,
		windows.DWORD(IPC_DEFAULT_TIMEOUT_MS),
		&sa,
	)
	if h == windows.INVALID_HANDLE_VALUE {
		return false
	}

	srv.platform.pipe_handle = h
	srv.address = strings.clone(pipe_name, srv.allocator)
	sync.atomic_store(&srv.stop_flag, false)

	w := thread.create(ipc_win_worker_proc)
	if w == nil {
		windows.CloseHandle(h)
		srv.platform.pipe_handle = windows.INVALID_HANDLE_VALUE
		return false
	}
	w.data = srv
	srv.worker = w
	thread.start(w)
	return true
}

@(private="package")
ipc_platform_server_stop :: proc(srv: ^IPC_Server) {
	sync.atomic_store(&srv.stop_flag, true)
	if len(srv.address) > 0 {
		pipe_w := windows.utf8_to_wstring(srv.address, context.temp_allocator)
		wake_h := windows.CreateFileW(
			pipe_w,
			windows.GENERIC_READ | windows.GENERIC_WRITE,
			0,
			nil,
			windows.OPEN_EXISTING,
			0,
			nil,
		)
		if wake_h != windows.INVALID_HANDLE_VALUE {
			windows.CloseHandle(wake_h)
		}
	}
	if srv.worker != nil {
		thread.join(srv.worker)
		thread.destroy(srv.worker)
		srv.worker = nil
	}
	if srv.platform.pipe_handle != windows.INVALID_HANDLE_VALUE && srv.platform.pipe_handle != nil {
		windows.CloseHandle(srv.platform.pipe_handle)
		srv.platform.pipe_handle = windows.INVALID_HANDLE_VALUE
	}
}

@(private="package")
ipc_platform_client_call :: proc(
	address: string,
	request_line: string,
	timeout_ms: int,
	cancel_flag: ^bool,
	allocator: mem.Allocator,
) -> (string, bool) {
	if cancel_flag != nil && sync.atomic_load(cancel_flag) {
		return "", false
	}
	pipe_w := windows.utf8_to_wstring(address, context.temp_allocator)
	h := windows.INVALID_HANDLE_VALUE
	for attempt in 0 ..< 8 {
		h = windows.CreateFileW(
			pipe_w,
			windows.GENERIC_READ | windows.GENERIC_WRITE,
			0,
			nil,
			windows.OPEN_EXISTING,
			0,
			nil,
		)
		if h != windows.INVALID_HANDLE_VALUE {
			break
		}
		if windows.GetLastError() != windows.ERROR_PIPE_BUSY || attempt == 7 {
			return "", false
		}
		if !windows.WaitNamedPipeW(pipe_w, windows.DWORD(min(timeout_ms, 5000))) {
			return "", false
		}
	}
	defer windows.CloseHandle(h)

	payload := strings.concatenate([]string{request_line, "\n"}, context.temp_allocator)
	if !ipc_win_write_all(h, transmute([]u8)payload) {
		return "", false
	}
	return ipc_win_read_line(h, allocator)
}

@(private="package")
ipc_platform_current_executable_path :: proc(allocator: mem.Allocator) -> (string, bool) {
	buf: [4096]u16
	n := windows.GetModuleFileNameW(nil, raw_data(buf[:]), windows.DWORD(len(buf)))
	if n > 0 && int(n) < len(buf) {
		s, err := windows.utf16_to_utf8_alloc(buf[:int(n)], allocator)
		if err == nil && len(s) > 0 {
			return s, true
		}
	}
	if len(os.args) > 0 && len(os.args[0]) > 0 {
		return strings.clone(os.args[0], allocator), true
	}
	return "", false
}

@(private="package")
ipc_platform_verify_private_perms :: proc(dir_path: string, addr_path: string) -> bool {
	_ = dir_path
	_ = addr_path
	return true
}
