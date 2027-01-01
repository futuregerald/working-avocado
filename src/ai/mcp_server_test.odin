package ai

import "core:mem"
import "core:strings"
import "core:testing"
import jnet "jatelo:net"
import "../model"

@(private="file")
MCP_Test_Handler_State :: struct {
	calls:      int,
	last_tool:  string,
	last_args:  string,
}

@(private="file")
mcp_test_tool_handler :: proc(
	user: rawptr,
	tool_name: string,
	args_json: string,
	allocator: mem.Allocator,
) -> (string, bool) {
	st := cast(^MCP_Test_Handler_State)user
	st.calls += 1
	st.last_tool = strings.clone(tool_name, context.temp_allocator)
	st.last_args = strings.clone(args_json, context.temp_allocator)
	return strings.concatenate([]string{`{"ok":true,"tool":"`, tool_name, `"}`}, allocator), false
}

@(test)
test_mcp_server_jsonrpc_handshake_tools_and_errors :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	st := MCP_Test_Handler_State{}

	r_disc, has_disc := mcp_handle_jsonrpc_line(`{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{}}`, mcp_test_tool_handler, &st, context.allocator)
	defer if len(r_disc) > 0 { delete(r_disc) }
	testing.expect(t, has_disc)
	testing.expect(t, strings.contains(r_disc, `"id":1`))
	testing.expect(t, strings.contains(r_disc, `-32601`))

	r_init, has_init := mcp_handle_jsonrpc_line(`{"jsonrpc":"2.0","id":"init-1","method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{}}}`, mcp_test_tool_handler, &st, context.allocator)
	defer if len(r_init) > 0 { delete(r_init) }
	testing.expect(t, has_init)
	testing.expect(t, strings.contains(r_init, `"id":"init-1"`))
	testing.expect(t, strings.contains(r_init, `"protocolVersion":"2025-11-25"`))
	testing.expect(t, strings.contains(r_init, `"name":"working-avocado"`))
	testing.expect(t, strings.contains(r_init, model.APP_VERSION))

	r_notif, has_notif := mcp_handle_jsonrpc_line(`{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}`, mcp_test_tool_handler, &st, context.allocator)
	defer if len(r_notif) > 0 { delete(r_notif) }
	testing.expect(t, !has_notif)

	r_ping, has_ping := mcp_handle_jsonrpc_line(`{"jsonrpc":"2.0","id":2,"method":"ping"}`, mcp_test_tool_handler, &st, context.allocator)
	defer if len(r_ping) > 0 { delete(r_ping) }
	testing.expect(t, has_ping)
	testing.expect(t, strings.contains(r_ping, `"result":{}`))

	r_list, has_list := mcp_handle_jsonrpc_line(`{"jsonrpc":"2.0","id":3,"method":"tools/list","params":{}}`, mcp_test_tool_handler, &st, context.allocator)
	defer if len(r_list) > 0 { delete(r_list) }
	testing.expect(t, has_list)
	sc := jnet.json_scanner_init(r_list)
	testing.expect(t, jnet.json_skip_value(&sc) && !sc.err && jnet.json_at_end(&sc))
	testing.expect(t, strings.contains(r_list, `"update_profile_search_prefs"`))
	testing.expect(t, strings.contains(r_list, `"search_discovery_memory"`))
	testing.expect(t, strings.contains(r_list, `"record_discovery_memory"`))
	testing.expect(t, strings.contains(r_list, `"list_roles"`))
	testing.expect_value(t, strings.count(r_list, `"inputSchema":`), 38)

	r_call, has_call := mcp_handle_jsonrpc_line(`{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"list_roles","arguments":{"stage":"Offer"}}}`, mcp_test_tool_handler, &st, context.allocator)
	defer if len(r_call) > 0 { delete(r_call) }
	testing.expect(t, has_call)
	testing.expect_value(t, st.calls, 1)
	testing.expect_value(t, st.last_tool, "list_roles")
	testing.expect(t, strings.contains(st.last_args, `"Offer"`))
	testing.expect(t, strings.contains(r_call, `"isError":false`))

	r_unk, has_unk := mcp_handle_jsonrpc_line(`{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"exec_shell","arguments":{}}}`, mcp_test_tool_handler, &st, context.allocator)
	defer if len(r_unk) > 0 { delete(r_unk) }
	testing.expect(t, has_unk)
	testing.expect_value(t, st.calls, 1)
	testing.expect(t, strings.contains(r_unk, `-32602`))

	r_bad, has_bad := mcp_handle_jsonrpc_line(`{not json at all`, mcp_test_tool_handler, &st, context.allocator)
	defer if len(r_bad) > 0 { delete(r_bad) }
	testing.expect(t, has_bad)
	testing.expect(t, strings.contains(r_bad, `-32700`))
}

@(test)
test_mcp_ipc_envelope_codecs_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	enc_req := mcp_encode_ipc_request("tok-abc-123", "create_role", `{"company":"Northstar","title":"Director"}`, context.allocator)
	defer delete(enc_req)

	dec_req, rok := mcp_decode_ipc_request(enc_req, context.allocator)
	defer destroy_mcp_ipc_request(&dec_req)
	testing.expect(t, rok)
	testing.expect_value(t, dec_req.token, "tok-abc-123")
	testing.expect_value(t, dec_req.tool_name, "create_role")
	testing.expect(t, strings.contains(dec_req.args_json, "Northstar"))

	enc_resp := mcp_encode_ipc_response(MCP_IPC_Response{
		ok       = true,
		content  = `{"id":42,"saved":true}`,
		is_error = false,
	}, context.allocator)
	defer delete(enc_resp)

	dec_resp, rpok := mcp_decode_ipc_response(enc_resp, context.allocator)
	defer destroy_mcp_ipc_response(&dec_resp)
	testing.expect(t, rpok)
	testing.expect(t, dec_resp.ok)
	testing.expect(t, !dec_resp.is_error)
	testing.expect_value(t, dec_resp.content, `{"id":42,"saved":true}`)
}
