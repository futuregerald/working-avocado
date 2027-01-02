package sys

import "core:crypto"
import "core:encoding/hex"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:thread"

IPC_MAX_LINE_BYTES :: 4 * 1024 * 1024
IPC_DEFAULT_TIMEOUT_MS :: 90_000

IPC_Handler_Proc :: proc(user: rawptr, line: string, allocator: mem.Allocator) -> string

IPC_Server :: struct {
	address:      string,
	dir_path:     string,
	token:        string,
	handler:      IPC_Handler_Proc,
	handler_user: rawptr,
	cancel_flag:  ^bool,
	running:      bool,
	stop_flag:    bool,
	platform:     IPC_Platform_Server,
	worker:       ^thread.Thread,
	allocator:    mem.Allocator,
	mu:           sync.Mutex,
}

ipc_generate_hex :: proc(num_bytes: int, allocator := context.allocator) -> (string, bool) {
	if num_bytes <= 0 || num_bytes > 128 {
		return "", false
	}
	raw := make([]u8, num_bytes, context.temp_allocator)
	defer crypto.zero_explicit(raw_data(raw), len(raw))
	crypto.rand_bytes(raw)
	encoded := hex.encode(raw, allocator)
	return string(encoded), true
}

ipc_generate_token :: proc(allocator := context.allocator) -> (string, bool) {
	return ipc_generate_hex(32, allocator)
}

ipc_verify_token :: proc(expected: string, actual: string) -> bool {
	if len(expected) == 0 || len(expected) != len(actual) {
		return false
	}
	return crypto.compare_constant_time(transmute([]u8)expected, transmute([]u8)actual) == 1
}

ipc_wipe_string :: proc(s: ^string, allocator := context.allocator) {
	if s == nil || len(s^) == 0 {
		return
	}
	bytes := transmute([]u8)s^
	crypto.zero_explicit(raw_data(bytes), len(bytes))
	delete(s^, allocator)
	s^ = ""
}

ipc_server_start :: proc(
	srv: ^IPC_Server,
	handler: IPC_Handler_Proc,
	handler_user: rawptr,
	cancel_flag: ^bool = nil,
	allocator := context.allocator,
) -> bool {
	if srv == nil || handler == nil {
		return false
	}
	if srv.running {
		return true
	}
	tok, tok_ok := ipc_generate_token(allocator)
	if !tok_ok {
		return false
	}
	srv^ = IPC_Server{
		token        = tok,
		handler      = handler,
		handler_user = handler_user,
		cancel_flag  = cancel_flag,
		allocator    = allocator,
	}
	if !ipc_platform_server_start(srv) {
		ipc_wipe_string(&srv.token, allocator)
		if len(srv.address) > 0 {
			delete(srv.address, allocator)
			srv.address = ""
		}
		if len(srv.dir_path) > 0 {
			delete(srv.dir_path, allocator)
			srv.dir_path = ""
		}
		srv^ = {}
		return false
	}
	srv.running = true
	return true
}

ipc_server_stop :: proc(srv: ^IPC_Server) {
	if srv == nil {
		return
	}
	alloc := srv.allocator
	if srv.running {
		ipc_platform_server_stop(srv)
		srv.running = false
	}
	ipc_wipe_string(&srv.token, alloc)
	if len(srv.address) > 0 {
		delete(srv.address, alloc)
		srv.address = ""
	}
	if len(srv.dir_path) > 0 {
		delete(srv.dir_path, alloc)
		srv.dir_path = ""
	}
	srv.handler = nil
	srv.handler_user = nil
	srv.cancel_flag = nil
}

ipc_client_call :: proc(
	address: string,
	request_line: string,
	timeout_ms: int = IPC_DEFAULT_TIMEOUT_MS,
	cancel_flag: ^bool = nil,
	allocator := context.allocator,
) -> (string, bool) {
	if len(strings.trim_space(address)) == 0 {
		return "", false
	}
	if len(request_line) == 0 || len(request_line) > IPC_MAX_LINE_BYTES {
		return "", false
	}
	eff_timeout := timeout_ms if timeout_ms > 0 else IPC_DEFAULT_TIMEOUT_MS
	return ipc_platform_client_call(address, request_line, eff_timeout, cancel_flag, allocator)
}

current_executable_path :: proc(allocator := context.allocator) -> (string, bool) {
	return ipc_platform_current_executable_path(allocator)
}
