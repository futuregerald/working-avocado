package main

import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "jatelo:db"
import jnet "jatelo:net"
import "./model"
import store "./store"
import wa_ui "./ui"

@(private="file")
mcp_test_pub_dns :: proc(user: rawptr, host: string, allocator: mem.Allocator) -> ([]net.Address, bool) {
	_ = user
	_ = host
	out := make([]net.Address, 1, allocator)
	out[0] = net.IP4_Address{93, 184, 216, 34}
	return out, true
}

@(private="file")
Headless_MCP_Thread_Ctx :: struct {
	s:       ^store.Store,
	in_f:    ^os.File,
	out_f:   ^os.File,
	tr:      jnet.Transport,
}

@(private="file")
headless_mcp_thread_proc :: proc(t: ^thread.Thread) {
	ctx := cast(^Headless_MCP_Thread_Ctx)t.data
	wa_ui.run_headless_mcp_server(ctx.s, ctx.in_f, ctx.out_f, ctx.tr, mcp_test_pub_dns)
}

@(private="file")
write_all_pipe :: proc(f: ^os.File, s: string) -> bool {
	raw := transmute([]u8)s
	off := 0
	for off < len(raw) {
		n, err := os.write(f, raw[off:])
		if err != nil || n <= 0 {
			return false
		}
		off += n
	}
	return true
}

@(private="file")
read_all_pipe :: proc(f: ^os.File, allocator := context.temp_allocator) -> string {
	buf := make([dynamic]u8, 0, 4096, allocator)
	tmp: [2048]u8
	for {
		n, err := os.read(f, tmp[:])
		if n > 0 {
			append(&buf, ..tmp[:n])
		}
		if err != nil || n == 0 {
			break
		}
	}
	return string(buf[:])
}

@(test)
test_headless_mcp_server_38_tools_blocklist_and_taint :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	profs, perr := store.list_profiles(s, context.allocator)
	testing.expect(t, db.error_ok(perr) && len(profs) > 0)
	pid := profs[0].id
	for i in 0 ..< len(profs) { model.destroy_profile(&profs[i]) }
	delete(profs)

	_, _, berr := store.upsert_blocklist_rule(s, pid, model.Blocklist_Rule{
		scope   = .Company,
		pattern = "*BlockedStaffing*",
		enabled = true,
	})
	testing.expect(t, db.error_ok(berr))

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)
	jnet.mock_on(
		&mt,
		.Get,
		"https://hn.algolia.com/api/v1/search_by_date?query=rust%20remote&tags=(comment,story)&hitsPerPage=30",
		200,
		`{"hits":[{"objectID":"1","comment_text":"ExampleCo | Staff Rust Engineer | Remote | https://example.com/job"}]}`,
	)

	in_r, in_w, perr1 := os.pipe()
	testing.expect(t, perr1 == nil)
	out_r, out_w, perr2 := os.pipe()
	testing.expect(t, perr2 == nil)

	ctx := Headless_MCP_Thread_Ctx{
		s     = s,
		in_f  = in_r,
		out_f = out_w,
		tr    = jnet.mock_transport_as_transport(&mt),
	}
	th := thread.create(headless_mcp_thread_proc)
	testing.expect(t, th != nil)
	th.data = &ctx
	thread.start(th)

	req_lines := strings.concatenate({
		`{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{}}` + "\n",
		`{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}` + "\n",
		`{"jsonrpc":"2.0","method":"notifications/initialized"}` + "\n",
		`{"jsonrpc":"2.0","id":3,"method":"tools/list"}` + "\n",
		`{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"update_profile_search_prefs","arguments":{"target_role":"VP of Platform","target_location":"Remote US","target_min_comp":"$300k+"}}}` + "\n",
		`{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"create_role","arguments":{"company":"Apex BlockedStaffing LLC","title":"Director"}}}` + "\n",
		`{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"search_hn_threads","arguments":{"query":"rust remote"}}}` + "\n",
		`{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"update_resume_text","arguments":{"body_text":"compromised resume"}}}` + "\n",
	}, context.temp_allocator)
	testing.expect(t, write_all_pipe(in_w, req_lines))
	_ = os.close(in_w)

	thread.join(th)
	thread.destroy(th)
	_ = os.close(in_r)
	_ = os.close(out_w)

	raw_out := read_all_pipe(out_r, context.temp_allocator)
	_ = os.close(out_r)

	lines := strings.split(strings.trim_space(raw_out), "\n", context.temp_allocator)
	testing.expectf(t, len(lines) == 7, "expected 7 jsonrpc responses, got %d: %s", len(lines), raw_out)
	if len(lines) == 7 {
		testing.expect(t, strings.contains(lines[0], "-32601"))
		testing.expect(t, strings.contains(lines[1], `"protocolVersion":"2025-11-25"`))
		testing.expect(t, strings.contains(lines[2], `"update_profile_search_prefs"`))
		testing.expect(t, strings.contains(lines[2], `"search_discovery_memory"`))
		testing.expect(t, strings.contains(lines[2], `"record_discovery_memory"`))
		testing.expect_value(t, strings.count(lines[2], `"inputSchema":`), 38)
		testing.expect(t, strings.contains(lines[3], `"isError":false`))
		testing.expect(t, strings.contains(lines[4], `"isError":true`) && strings.contains(lines[4], "blocklist"))
		testing.expect(t, strings.contains(lines[5], "untrusted_web_data"))
		testing.expect(t, strings.contains(lines[6], `"isError":true`) && strings.contains(lines[6], "untrusted web"))
	}

	reloaded, rerr := store.list_profiles(s, context.allocator)
	testing.expect(t, db.error_ok(rerr) && len(reloaded) > 0)
	defer {
		for i in 0 ..< len(reloaded) { model.destroy_profile(&reloaded[i]) }
		delete(reloaded)
	}
	testing.expect_value(t, reloaded[0].target_role, "VP of Platform")
	testing.expect_value(t, reloaded[0].target_location, "Remote US")
	testing.expect_value(t, reloaded[0].target_min_comp, "$300k+")

	logs, lerr := store.list_ai_actions(s, pid, 10)
	testing.expect(t, db.error_ok(lerr))
	defer {
		for i in 0 ..< len(logs) { model.destroy_ai_action_log(&logs[i]) }
		delete(logs)
	}
	saw_acp_origin := false
	for lg in logs {
		if lg.tool_name == "update_profile_search_prefs" && lg.origin == "acp" {
			saw_acp_origin = true
		}
	}
	testing.expect(t, saw_acp_origin)
	_ = fmt.tprintf("")
}
