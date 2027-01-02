#+build !darwin
#+build !linux
#+build !freebsd
#+build !netbsd
#+build !openbsd
#+build !windows
package sys

import "core:mem"
import "core:os"
import "core:strings"

IPC_Platform_Server :: struct {}

@(private="package")
ipc_platform_server_start :: proc(srv: ^IPC_Server) -> bool {
	_ = srv
	return false
}

@(private="package")
ipc_platform_server_stop :: proc(srv: ^IPC_Server) {
	_ = srv
}

@(private="package")
ipc_platform_client_call :: proc(
	address: string,
	request_line: string,
	timeout_ms: int,
	cancel_flag: ^bool,
	allocator: mem.Allocator,
) -> (string, bool) {
	_ = address
	_ = request_line
	_ = timeout_ms
	_ = cancel_flag
	_ = allocator
	return "", false
}

@(private="package")
ipc_platform_current_executable_path :: proc(allocator: mem.Allocator) -> (string, bool) {
	if len(os.args) > 0 && len(os.args[0]) > 0 {
		return strings.clone(os.args[0], allocator), true
	}
	return "", false
}

@(private="package")
ipc_platform_verify_private_perms :: proc(dir_path: string, addr_path: string) -> bool {
	_ = dir_path
	_ = addr_path
	return false
}
