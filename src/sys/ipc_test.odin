package sys

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"

@(private="file")
ipc_test_echo_handler :: proc(user: rawptr, line: string, allocator: mem.Allocator) -> string {
	_ = user
	return strings.concatenate([]string{"echo:", line}, allocator)
}

@(test)
test_ipc_token_and_constant_time_verify :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	tok1, ok1 := ipc_generate_token(context.allocator)
	defer delete(tok1)
	tok2, ok2 := ipc_generate_token(context.allocator)
	defer delete(tok2)

	testing.expect(t, ok1 && ok2)
	testing.expect_value(t, len(tok1), 64)
	testing.expect_value(t, len(tok2), 64)
	testing.expect(t, tok1 != tok2)

	testing.expect(t, ipc_verify_token(tok1, tok1))
	testing.expect(t, !ipc_verify_token(tok1, tok2))
	testing.expect(t, !ipc_verify_token(tok1, ""))
	testing.expect(t, !ipc_verify_token("", ""))
	testing.expect(t, !ipc_verify_token(tok1, tok1[:len(tok1) - 1]))
}

@(test)
test_ipc_roundtrip_perms_oversize_and_cleanup :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	srv: IPC_Server
	started := ipc_server_start(&srv, ipc_test_echo_handler, nil, nil, context.allocator)
	testing.expect(t, started)
	testing.expect(t, len(srv.address) > 0)
	testing.expect_value(t, len(srv.token), 64)

	addr_copy := strings.clone(srv.address, context.temp_allocator)
	dir_copy := strings.clone(srv.dir_path, context.temp_allocator)

	when ODIN_OS != .Windows {
		testing.expect(t, ipc_platform_verify_private_perms(dir_copy, addr_copy))
	}

	reply1, ok1 := ipc_client_call(addr_copy, `{"ping":1}`, 5000, nil, context.allocator)
	defer if len(reply1) > 0 { delete(reply1) }
	testing.expect(t, ok1)
	testing.expect_value(t, reply1, `echo:{"ping":1}`)

	reply2, ok2 := ipc_client_call(addr_copy, `{"ping":2}`, 5000, nil, context.allocator)
	defer if len(reply2) > 0 { delete(reply2) }
	testing.expect(t, ok2)
	testing.expect_value(t, reply2, `echo:{"ping":2}`)

	oversize := make([]u8, IPC_MAX_LINE_BYTES + 64, context.allocator)
	defer delete(oversize)
	for i in 0 ..< len(oversize) {
		oversize[i] = 'a'
	}
	bad_reply, bad_ok := ipc_client_call(addr_copy, string(oversize), 5000, nil, context.allocator)
	defer if len(bad_reply) > 0 { delete(bad_reply) }
	testing.expect(t, !bad_ok)

	ipc_server_stop(&srv)

	when ODIN_OS != .Windows {
		testing.expect(t, !os.exists(addr_copy))
		testing.expect(t, !os.exists(dir_copy))
	}

	exe, exe_ok := current_executable_path(context.allocator)
	defer if len(exe) > 0 { delete(exe) }
	testing.expect(t, exe_ok && len(exe) > 0)
}
