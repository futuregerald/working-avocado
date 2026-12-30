package ai

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

@(test)
test_acp_build_command_presets_and_validation :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	cmd_c, ok_c := acp_build_command(Inference_Config{provider = .ACP_Claude}, context.temp_allocator)
	testing.expect(t, ok_c)
	testing.expect_value(t, len(cmd_c), 3)
	testing.expect_value(t, cmd_c[0], "npx")

	cmd_a, ok_a := acp_build_command(Inference_Config{provider = .ACP_Antigravity}, context.temp_allocator)
	testing.expect(t, ok_a)
	testing.expect_value(t, len(cmd_a), 2)
	testing.expect_value(t, cmd_a[0], "agy")
	testing.expect_value(t, cmd_a[1], "acp")

	cmd_u, ok_u := acp_build_command(Inference_Config{provider = .ACP_Custom, custom_acp_cmd = `my-agent --mode "stdio fast" --flag`}, context.temp_allocator)
	testing.expect(t, ok_u)
	testing.expect_value(t, len(cmd_u), 4)
	testing.expect_value(t, cmd_u[0], "my-agent")
	testing.expect_value(t, cmd_u[2], "stdio fast")

	bad_cmds := [?]string{
		"",
		"   ",
		"agent; rm -rf /",
		"agent | cat /etc/passwd",
		"agent && whoami",
		"agent $(id)",
		"agent `id`",
		"agent > /tmp/out",
		"agent < /etc/passwd",
		`agent "unclosed quote`,
	}
	for bc in bad_cmds {
		_, ok_b := acp_build_command(Inference_Config{provider = .ACP_Custom, custom_acp_cmd = bc}, context.temp_allocator)
		testing.expectf(t, !ok_b, "expected custom ACP cmd %q to be rejected", bc)
	}
}

@(test)
test_acp_framing_and_parsing :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	req := acp_encode_request(1, "initialize", `{"protocolVersion":1}`, context.temp_allocator)
	testing.expect(t, strings.has_suffix(req, "\n"))
	testing.expect(t, strings.contains(req, `"method":"initialize"`))

	m1 := acp_parse_line(`{"jsonrpc":"2.0","id":2,"result":{"sessionId":"sess-99"}}`, context.temp_allocator)
	testing.expect_value(t, m1.kind, ACP_Message_Kind.Result)
	testing.expect_value(t, m1.id, i64(2))
	testing.expect_value(t, m1.session_id, "sess-99")

	m2 := acp_parse_line(`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"sess-99","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hello world"}}}}`, context.temp_allocator)
	testing.expect_value(t, m2.kind, ACP_Message_Kind.Update_Delta)
	testing.expect_value(t, m2.text, "Hello world")

	m3 := acp_parse_line(`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"sess-99","update":{"sessionUpdate":"tool_call","toolCallId":"tc-1","title":"search_roles","rawInput":{"q":"director"}}}}`, context.temp_allocator)
	testing.expect_value(t, m3.kind, ACP_Message_Kind.Update_Tool_Call)
	testing.expect_value(t, m3.tool_call.id, "tc-1")
	testing.expect_value(t, m3.tool_call.name, "search_roles")

	m4 := acp_parse_line(`{"jsonrpc":"2.0","id":3,"error":{"code":-32000,"message":"agent failed"}}`, context.temp_allocator)
	testing.expect_value(t, m4.kind, ACP_Message_Kind.Error)
	testing.expect_value(t, m4.err_msg, "agent failed")

	m5 := acp_parse_line(`{"jsonrpc":"2.0","id":9,"method":"fs/read_text_file","params":{}}`, context.temp_allocator)
	testing.expect_value(t, m5.kind, ACP_Message_Kind.Server_Request)
	testing.expect_value(t, m5.id, i64(9))
	testing.expect_value(t, m5.id_raw, "9")

	m5s := acp_parse_line(`{"jsonrpc":"2.0","id":"perm-1","method":"session/request_permission","params":{}}`, context.temp_allocator)
	testing.expect_value(t, m5s.kind, ACP_Message_Kind.Server_Request)
	testing.expect_value(t, m5s.id_raw, `"perm-1"`)

	m6 := acp_parse_line(`{not valid json`, context.temp_allocator)
	testing.expect_value(t, m6.kind, ACP_Message_Kind.Invalid)
}

@(private="file")
ACP_Test_Collector :: struct {
	mu:              sync.Mutex,
	deltas:          [dynamic]string,
	tools:           [dynamic]Tool_Call,
	got_done:        bool,
	got_err:         bool,
	err_msg:         string,
	cancel_on_first: ^bool,
}

@(private="file")
acp_test_sink :: proc(user: rawptr, ev: Stream_Event) {
	c := cast(^ACP_Test_Collector)user
	sync.mutex_lock(&c.mu)
	defer sync.mutex_unlock(&c.mu)
	switch ev.kind {
	case .Delta:
		append(&c.deltas, strings.clone(ev.text))
		if c.cancel_on_first != nil {
			sync.atomic_store(c.cancel_on_first, true)
		}
	case .Tool_Use:
		append(&c.tools, Tool_Call{
			id             = strings.clone(ev.tool_call.id),
			name           = strings.clone(ev.tool_call.name),
			arguments_json = strings.clone(ev.tool_call.arguments_json),
		})
	case .Done:
		c.got_done = true
	case .Error:
		c.got_err = true
		if len(c.err_msg) > 0 { delete(c.err_msg) }
		c.err_msg = strings.clone(ev.err_msg)
	}
}

@(private="file")
destroy_acp_collector :: proc(c: ^ACP_Test_Collector) {
	for d in c.deltas { delete(d) }
	delete(c.deltas)
	for &tc in c.tools { destroy_tool_call(&tc) }
	delete(c.tools)
	if len(c.err_msg) > 0 { delete(c.err_msg) }
}

@(private="file")
resolve_mock_acp_bin :: proc(allocator := context.temp_allocator) -> (string, bool) {
	env_bin := strings.trim_space(os.get_env("WA_MOCK_ACP_BIN", allocator))
	if len(env_bin) > 0 && os.exists(env_bin) {
		return env_bin, true
	}
	candidates := [2]string{"./build/mock-acp", "./build/mock-acp.exe"}
	for cand in candidates {
		if os.exists(cand) {
			return cand, true
		}
	}
	return "", false
}

@(test)
test_acp_live_mock_child_streaming_cancel_and_missing_bin :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mock_bin, has_bin := resolve_mock_acp_bin(context.temp_allocator)
	testing.expect(t, has_bin)
	if !has_bin {
		return
	}
	argv := [1]string{mock_bin}

	cancel := false
	ok_hc, summary := acp_test_connection(Inference_Config{provider = .ACP_Custom, timeout_ms = 5000}, &cancel, argv[:], context.allocator)
	defer delete(summary)
	testing.expect(t, ok_hc)
	testing.expect(t, len(summary) > 0)

	col: ACP_Test_Collector
	defer destroy_acp_collector(&col)
	msgs := [1]Chat_Message{{role = .User, content = "Hello ACP"}}
	acp_run_prompt(
		Inference_Config{provider = .ACP_Custom, timeout_ms = 5000},
		Prompt_Request{system_prompt = "Sys", messages = msgs[:]},
		&cancel,
		acp_test_sink,
		&col,
		argv[:],
	)
	testing.expect(t, col.got_done)
	testing.expect(t, !col.got_err)
	combined := strings.concatenate(col.deltas[:], context.temp_allocator)
	testing.expect_value(t, combined, "Hello from mock ACP.")

	cancel_slow := false
	col_slow := ACP_Test_Collector{cancel_on_first = &cancel_slow}
	defer destroy_acp_collector(&col_slow)
	slow_msgs := [1]Chat_Message{{role = .User, content = "SLOW_STREAM"}}
	start := time.tick_now()
	acp_run_prompt(
		Inference_Config{provider = .ACP_Custom, timeout_ms = 5000},
		Prompt_Request{messages = slow_msgs[:]},
		&cancel_slow,
		acp_test_sink,
		&col_slow,
		argv[:],
	)
	elapsed_ms := time.duration_milliseconds(time.tick_since(start))
	testing.expect(t, len(col_slow.deltas) >= 1)
	testing.expectf(t, elapsed_ms < 800.0, "expected fast cancel, took %.1f ms", elapsed_ms)

	missing_argv := [1]string{"/nonexistent/wa-missing-acp-binary"}
	col_miss: ACP_Test_Collector
	defer destroy_acp_collector(&col_miss)
	cancel_miss := false
	acp_run_prompt(
		Inference_Config{provider = .ACP_Custom, timeout_ms = 3000},
		Prompt_Request{messages = msgs[:]},
		&cancel_miss,
		acp_test_sink,
		&col_miss,
		missing_argv[:],
	)
	testing.expect(t, col_miss.got_err)
	testing.expect(t, len(col_miss.err_msg) > 0)

	early_argv := [2]string{mock_bin, "--early-exit"}
	col_early: ACP_Test_Collector
	defer destroy_acp_collector(&col_early)
	cancel_early := false
	early_start := time.tick_now()
	acp_run_prompt(
		Inference_Config{provider = .ACP_Custom, timeout_ms = 5000},
		Prompt_Request{messages = msgs[:]},
		&cancel_early,
		acp_test_sink,
		&col_early,
		early_argv[:],
	)
	early_ms := time.duration_milliseconds(time.tick_since(early_start))
	testing.expect(t, col_early.got_err)
	testing.expect(t, strings.contains(col_early.err_msg, "mock acp early crash"))
	testing.expectf(t, early_ms < 1000.0, "expected fast early-exit detection, took %.1f ms", early_ms)
	_ = thread.yield
}

@(private="file")
ACP_Bridge_Exec_State :: struct {
	calls:     int,
	last_name: string,
	last_orig: Tool_Origin,
}

@(private="file")
acp_bridge_exec_proc :: proc(user: rawptr, call: Tool_Call, cancel_flag: ^bool, allocator: mem.Allocator) -> Tool_Result {
	_ = cancel_flag
	st := cast(^ACP_Bridge_Exec_State)user
	st.calls += 1
	st.last_name = strings.clone(call.name, context.temp_allocator)
	st.last_orig = call.origin
	return Tool_Result{
		tool_call_id   = strings.clone(call.id, allocator),
		content        = strings.clone(`{"ok":true,"company":"Northstar Cloud","stage":"Interviewing"}`, allocator),
		action_summary = strings.clone("Moved Northstar Cloud to Interviewing", allocator),
	}
}

@(test)
test_acp_action_bridge_multi_round_and_no_xml_leak :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mock_bin := os.get_env("WA_MOCK_ACP_BIN", context.temp_allocator)
	if len(mock_bin) == 0 {
		return
	}

	c: ACP_Test_Collector
	defer destroy_acp_collector(&c)

	exec_st := ACP_Bridge_Exec_State{}
	exec := Tool_Executor{user = &exec_st, execute = acp_bridge_exec_proc}
	cfg := Inference_Config{provider = .ACP_Claude, timeout_ms = 5000}
	req := Prompt_Request{
		system_prompt = "Test",
		messages      = []Chat_Message{{role = .User, content = "ACTION_BRIDGE move Northstar Cloud"}},
	}
	argv := [1]string{mock_bin}
	acp_run_prompt(cfg, req, nil, acp_test_sink, &c, argv[:], exec, 3)

	testing.expect(t, !c.got_err)
	testing.expect(t, c.got_done)
	testing.expect_value(t, exec_st.calls, 1)
	testing.expect_value(t, exec_st.last_name, "set_role_stage")
	testing.expect_value(t, exec_st.last_orig, Tool_Origin.ACP)

	joined := strings.concatenate(c.deltas[:], context.temp_allocator)
	testing.expect(t, strings.contains(joined, "Updating now."))
	testing.expect(t, strings.contains(joined, "Confirmed: Northstar Cloud is now in Interviewing."))
	testing.expect(t, !strings.contains(joined, "<working_avocado_action"))
}

@(test)
test_acp_path_resolution_env_preservation_and_actionable_errors :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	tmp_dir := fmt.tprintf("/tmp/wa-acp-path-%d", time.now()._nsec)
	_ = os.make_directory(tmp_dir)
	stub_name := "agy-stub-bin"
	when ODIN_OS == .Windows {
		stub_name = "agy-stub-bin.exe"
	}
	stub_path := strings.concatenate([]string{tmp_dir, "/", stub_name}, context.temp_allocator)
	defer {
		_ = os.remove(stub_path)
		_ = os.remove(tmp_dir)
	}
	testing.expect(t, os.write_entire_file(stub_path, transmute([]u8)string("#!/bin/sh\necho ok\n")) == nil)
	when ODIN_OS != .Windows {
		_ = os.chmod(stub_path, {.Read_User, .Write_User, .Execute_User})
	}

	extra := [1]string{tmp_dir}
	resolved, rok := acp_resolve_binary_in_dirs("agy-stub-bin", "/usr/bin:/bin", extra[:], context.temp_allocator)
	testing.expect(t, rok)
	testing.expect(t, strings.contains(resolved, "agy-stub-bin"))

	base_env := [2]string{"HOME=/tmp/home", "PATH=/usr/bin:/bin"}
	enriched := acp_build_enriched_env(base_env[:], extra[:], context.temp_allocator)
	found_home := false
	path_count := 0
	found_extra := false
	for kv in enriched {
		if kv == "HOME=/tmp/home" { found_home = true }
		if strings.has_prefix(kv, "PATH=") {
			path_count += 1
			if strings.contains(kv, tmp_dir) { found_extra = true }
		}
	}
	testing.expect(t, found_home)
	testing.expect_value(t, path_count, 1)
	testing.expect(t, found_extra)

	agy_msg := acp_missing_binary_message("agy", context.temp_allocator)
	testing.expect(t, strings.contains(agy_msg, "curl -fsSL https://antigravity.google/cli/install.sh | bash"))
	npx_msg := acp_missing_binary_message("npx", context.temp_allocator)
	testing.expect(t, strings.contains(npx_msg, "Node.js"))

	auth_msg := acp_enrich_auth_error(.ACP_Antigravity, "Authentication required", nil, context.temp_allocator)
	testing.expect(t, strings.contains(auth_msg, "agy acp --login"))
}
