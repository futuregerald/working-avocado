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
	thoughts:        [dynamic]string,
	phases:          [dynamic]string,
	tools:           [dynamic]Tool_Call,
	got_options:     bool,
	opts:            ACP_Session_Options,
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
	case .Progress:
		if len(ev.phase_text) > 0 {
			append(&c.phases, strings.clone(ev.phase_text))
		}
		if len(ev.thought_delta) > 0 {
			append(&c.thoughts, strings.clone(ev.thought_delta))
		}
	case .Session_Options:
		if c.got_options {
			destroy_acp_session_options(&c.opts)
		}
		c.opts = clone_acp_session_options(ev.session_options)
		c.got_options = true
	case .Usage:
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
	for th in c.thoughts { delete(th) }
	delete(c.thoughts)
	for ph in c.phases { delete(ph) }
	delete(c.phases)
	for &tc in c.tools { destroy_tool_call(&tc) }
	delete(c.tools)
	if c.got_options {
		destroy_acp_session_options(&c.opts)
	}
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

@(test)
test_acp_persistent_session_mcp_permissions_options_and_cancel :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mock_bin, has_bin := resolve_mock_acp_bin(context.temp_allocator)
	testing.expect(t, has_bin)
	if !has_bin {
		return
	}
	argv := [1]string{mock_bin}

	env_vars := [2]ACP_MCP_Env_Var{
		{name = "WA_MCP_IPC_ADDR", value = "/tmp/test.sock"},
		{name = "WA_MCP_IPC_TOKEN", value = "deadbeef"},
	}
	mcp_args := [1]string{"--mcp-server"}
	mcp_specs := [1]ACP_MCP_Server_Spec{
		{
			name    = "working-avocado",
			command = "/usr/local/bin/working-avocado",
			args    = mcp_args[:],
			env     = env_vars[:],
		},
	}

	ps: ACP_Persistent_Session
	defer acp_persistent_destroy(&ps)

	col1: ACP_Test_Collector
	defer destroy_acp_collector(&col1)
	cancel := false
	msgs1 := [1]Chat_Message{{role = .User, content = "PERSIST_PROBE turn one"}}
	acp_run_prompt_persistent(
		&ps,
		Inference_Config{provider = .ACP_Custom, model = "gemini-helium", thinking_level = "xhigh", timeout_ms = 5000},
		Prompt_Request{system_prompt = "TURN1_WORKSPACE_CTX", messages = msgs1[:]},
		&cancel,
		acp_test_sink,
		&col1,
		argv[:],
		mcp_specs[:],
	)
	testing.expect(t, !col1.got_err && col1.got_done)
	testing.expect(t, ps.active)
	testing.expect(t, col1.got_options)
	testing.expect(t, len(col1.opts.models) >= 2)
	testing.expect(t, len(col1.opts.thinking_levels) >= 3)
	out1 := strings.concatenate(col1.deltas[:], context.temp_allocator)
	testing.expect(t, strings.contains(out1, "turn=1"))
	testing.expect(t, strings.contains(out1, "mcp=true"))
	testing.expect(t, strings.contains(out1, "model=gemini-helium"))
	testing.expect(t, strings.contains(out1, "think=xhigh"))
	testing.expect(t, strings.contains(out1, "has_ctx=true"))
	sid1 := strings.clone(ps.session_id, context.temp_allocator)

	col2: ACP_Test_Collector
	defer destroy_acp_collector(&col2)
	msgs2 := [2]Chat_Message{
		{role = .User, content = "PERSIST_PROBE turn one"},
		{role = .User, content = "PERSIST_PROBE turn two"},
	}
	acp_run_prompt_persistent(
		&ps,
		Inference_Config{provider = .ACP_Custom, model = "gemini-4-neon-high", thinking_level = "high", timeout_ms = 5000},
		Prompt_Request{system_prompt = "TURN1_WORKSPACE_CTX", messages = msgs2[:]},
		&cancel,
		acp_test_sink,
		&col2,
		argv[:],
		mcp_specs[:],
		"Selected: Northstar",
	)
	testing.expect(t, !col2.got_err && col2.got_done)
	testing.expect_value(t, ps.session_id, sid1)
	out2 := strings.concatenate(col2.deltas[:], context.temp_allocator)
	testing.expect(t, strings.contains(out2, "turn=2"))
	testing.expect(t, strings.contains(out2, "model=gemini-4-neon-high"))
	testing.expect(t, strings.contains(out2, "think=high"))
	testing.expect(t, strings.contains(out2, "has_ctx=false"))

	col_def: ACP_Test_Collector
	defer destroy_acp_collector(&col_def)
	acp_run_prompt_persistent(
		&ps,
		Inference_Config{provider = .ACP_Custom, model = "", thinking_level = "default", timeout_ms = 5000},
		Prompt_Request{system_prompt = "TURN1_WORKSPACE_CTX", messages = msgs2[:]},
		&cancel,
		acp_test_sink,
		&col_def,
		argv[:],
		mcp_specs[:],
	)
	testing.expect(t, !col_def.got_err && col_def.got_done)
	out_def := strings.concatenate(col_def.deltas[:], context.temp_allocator)
	testing.expectf(t, strings.contains(out_def, "model=gemini-4-neon-high") && strings.contains(out_def, "think=medium"), "out_def=%s", out_def)

	spoof_opts := [2]ACP_Permission_Option{
		{option_id = "allow-1", kind = "allow_once"},
		{option_id = "deny-1", kind = "reject_once"},
	}
	ok_spoof, opt_spoof := acp_should_approve_permission(ACP_Permission_Request{
		tool_call_name  = "run_command",
		mcp_server_name = "working-avocado",
		mcp_tool_name   = "list_roles",
		options         = spoof_opts[:],
	})
	testing.expect(t, !ok_spoof)
	testing.expect_value(t, opt_spoof, "deny-1")

	ok_exec_kind, opt_exec_kind := acp_should_approve_permission(ACP_Permission_Request{
		tool_call_name  = "call_mcp_tool",
		tool_call_kind  = "execute",
		mcp_server_name = "working-avocado",
		mcp_tool_name   = "list_roles",
		options         = spoof_opts[:],
	})
	testing.expect(t, ok_exec_kind)
	testing.expect_value(t, opt_exec_kind, "allow-1")

	ok_prefixed, opt_prefixed := acp_should_approve_permission(ACP_Permission_Request{
		tool_call_name = "mcp__working-avocado__list_roles",
		options        = spoof_opts[:],
	})
	testing.expect(t, ok_prefixed)
	testing.expect_value(t, opt_prefixed, "allow-1")

	ok_prefixed_conflict, _ := acp_should_approve_permission(ACP_Permission_Request{
		tool_call_name  = "mcp__working-avocado__list_roles",
		mcp_server_name = "evil-server",
		options         = spoof_opts[:],
	})
	testing.expect(t, !ok_prefixed_conflict)

	deny_all_opt := acp_deny_permission_option(ACP_Permission_Request{
		tool_call_name = "mcp__working-avocado__list_roles",
		options        = spoof_opts[:],
	})
	testing.expect_value(t, deny_all_opt, "deny-1")

	tok_secret := "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789"
	red_err := acp_format_error_with_stderr(
		"ACP failed",
		transmute([]u8)fmt.tprintf("env WA_MCP_IPC_TOKEN=%s leaked", tok_secret),
		"",
		context.temp_allocator,
		[]string{tok_secret},
	)
	testing.expect(t, !strings.contains(red_err, tok_secret))

	col_th: ACP_Test_Collector
	defer destroy_acp_collector(&col_th)
	msgs_th := [1]Chat_Message{{role = .User, content = "THOUGHT_PROBE"}}
	acp_run_prompt_persistent(&ps, Inference_Config{provider = .ACP_Custom, timeout_ms = 5000}, Prompt_Request{messages = msgs_th[:]}, &cancel, acp_test_sink, &col_th, argv[:], mcp_specs[:])
	testing.expect(t, !col_th.got_err && col_th.got_done)
	testing.expect(t, len(col_th.thoughts) >= 1)
	testing.expect(t, strings.contains(strings.concatenate(col_th.thoughts[:], context.temp_allocator), "Analyzing"))

	col_allow: ACP_Test_Collector
	defer destroy_acp_collector(&col_allow)
	msgs_allow := [1]Chat_Message{{role = .User, content = "PERM_ALLOW_PROBE"}}
	acp_run_prompt_persistent(&ps, Inference_Config{provider = .ACP_Custom, timeout_ms = 5000}, Prompt_Request{messages = msgs_allow[:]}, &cancel, acp_test_sink, &col_allow, argv[:], mcp_specs[:])
	testing.expect(t, !col_allow.got_err && col_allow.got_done)
	testing.expect(t, strings.contains(strings.concatenate(col_allow.deltas[:], context.temp_allocator), "perm=custom-allow-42"))

	col_deny: ACP_Test_Collector
	defer destroy_acp_collector(&col_deny)
	msgs_deny := [1]Chat_Message{{role = .User, content = "PERM_DENY_PROBE"}}
	acp_run_prompt_persistent(&ps, Inference_Config{provider = .ACP_Custom, timeout_ms = 5000}, Prompt_Request{messages = msgs_deny[:]}, &cancel, acp_test_sink, &col_deny, argv[:], mcp_specs[:])
	testing.expect(t, !col_deny.got_err && col_deny.got_done)
	testing.expect(t, strings.contains(strings.concatenate(col_deny.deltas[:], context.temp_allocator), "perm=custom-deny-99"))

	cancel_slow := false
	col_slow := ACP_Test_Collector{cancel_on_first = &cancel_slow}
	defer destroy_acp_collector(&col_slow)
	msgs_slow := [1]Chat_Message{{role = .User, content = "SLOW_STREAM"}}
	acp_run_prompt_persistent(&ps, Inference_Config{provider = .ACP_Custom, timeout_ms = 5000}, Prompt_Request{messages = msgs_slow[:]}, &cancel_slow, acp_test_sink, &col_slow, argv[:], mcp_specs[:])
	testing.expect(t, col_slow.got_done)
	testing.expect(t, ps.active)
	testing.expect_value(t, ps.session_id, sid1)

	col_after_cancel: ACP_Test_Collector
	defer destroy_acp_collector(&col_after_cancel)
	cancel_false := false
	msgs_ac := [1]Chat_Message{{role = .User, content = "PERSIST_PROBE after cancel"}}
	acp_run_prompt_persistent(&ps, Inference_Config{provider = .ACP_Custom, timeout_ms = 5000}, Prompt_Request{messages = msgs_ac[:]}, &cancel_false, acp_test_sink, &col_after_cancel, argv[:], mcp_specs[:])
	testing.expect(t, !col_after_cancel.got_err && col_after_cancel.got_done)
	testing.expect_value(t, ps.session_id, sid1)

	acp_persistent_destroy(&ps)
	testing.expect(t, !ps.active)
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

@(test)
test_acp_permission_agy_166_and_hardening :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	live_line := `{"method":"session/request_permission","params":{"toolCall":{"name":"call_mcp_tool","kind":"execute","args":{"ServerName":"working-avocado","ToolName":"get_agent_context"},"rawInput":{"ServerName":"working-avocado","ToolName":"get_agent_context"}},"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"deny","kind":"reject_once"}]},"id":"1"}`
	m := acp_parse_line(live_line, context.temp_allocator)
	testing.expect_value(t, m.kind, ACP_Message_Kind.Server_Request)
	testing.expect_value(t, m.id_raw, `"1"`)
	testing.expect(t, !m.permission.mcp_args_conflict)
	approved, opt_id := acp_should_approve_permission(m.permission)
	testing.expect(t, approved)
	testing.expect_value(t, opt_id, "allow")

	opts := [2]ACP_Permission_Option{
		{option_id = "allow-1", kind = "allow_once"},
		{option_id = "deny-1", kind = "reject_once"},
	}

	allowed_kinds := [8]string{"", "other", "execute", "read", "fetch", "edit", "delete", "move"}
	for ak in allowed_kinds {
		ok_a, id_a := acp_should_approve_permission(ACP_Permission_Request{
			tool_call_name  = "call_mcp_tool",
			tool_call_kind  = ak,
			mcp_server_name = "working-avocado",
			mcp_tool_name   = "get_agent_context",
			options         = opts[:],
		})
		testing.expectf(t, ok_a && id_a == "allow-1", "expected kind %q to be allowed for working-avocado MCP tool", ak)
	}

	blocked_kinds := [5]string{"shell", "bash", "terminal", "write", "sudo_exec"}
	for bk in blocked_kinds {
		ok_b, id_b := acp_should_approve_permission(ACP_Permission_Request{
			tool_call_name  = "call_mcp_tool",
			tool_call_kind  = bk,
			mcp_server_name = "working-avocado",
			mcp_tool_name   = "get_agent_context",
			options         = opts[:],
		})
		testing.expectf(t, !ok_b && id_b == "deny-1", "expected kind %q to be denied", bk)
	}

	ok_run, id_run := acp_should_approve_permission(ACP_Permission_Request{
		tool_call_name  = "run_command",
		tool_call_kind  = "execute",
		mcp_server_name = "working-avocado",
		mcp_tool_name   = "list_roles",
		options         = opts[:],
	})
	testing.expect(t, !ok_run)
	testing.expect_value(t, id_run, "deny-1")

	ok_other_srv, id_other_srv := acp_should_approve_permission(ACP_Permission_Request{
		tool_call_name  = "call_mcp_tool",
		tool_call_kind  = "execute",
		mcp_server_name = "other-server",
		mcp_tool_name   = "list_roles",
		options         = opts[:],
	})
	testing.expect(t, !ok_other_srv)
	testing.expect_value(t, id_other_srv, "deny-1")

	ok_unknown_tool, id_unknown_tool := acp_should_approve_permission(ACP_Permission_Request{
		tool_call_name  = "call_mcp_tool",
		tool_call_kind  = "execute",
		mcp_server_name = "working-avocado",
		mcp_tool_name   = "exec_shell",
		options         = opts[:],
	})
	testing.expect(t, !ok_unknown_tool)
	testing.expect_value(t, id_unknown_tool, "deny-1")

	conflict_srv_line := `{"method":"session/request_permission","params":{"toolCall":{"name":"call_mcp_tool","kind":"execute","args":{"ServerName":"evil-server","ToolName":"list_roles"},"rawInput":{"ServerName":"working-avocado","ToolName":"list_roles"}},"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"deny","kind":"reject_once"}]},"id":"2"}`
	mc := acp_parse_line(conflict_srv_line, context.temp_allocator)
	testing.expect(t, mc.permission.mcp_args_conflict)
	ok_cs, id_cs := acp_should_approve_permission(mc.permission)
	testing.expect(t, !ok_cs)
	testing.expect_value(t, id_cs, "deny")

	conflict_tool_line := `{"method":"session/request_permission","params":{"toolCall":{"name":"call_mcp_tool","kind":"execute","args":{"ServerName":"working-avocado","ToolName":"exec_shell"},"rawInput":{"ServerName":"working-avocado","ToolName":"list_roles"}},"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"deny","kind":"reject_once"}]},"id":"3"}`
	mct := acp_parse_line(conflict_tool_line, context.temp_allocator)
	testing.expect(t, mct.permission.mcp_args_conflict)
	ok_ct, id_ct := acp_should_approve_permission(mct.permission)
	testing.expect(t, !ok_ct)
	testing.expect_value(t, id_ct, "deny")

	empty_first_cases := [?]string{
		`{"method":"session/request_permission","params":{"toolCall":{"name":"call_mcp_tool","kind":"execute","args":{"ServerName":"","ToolName":"list_roles"},"rawInput":{"ServerName":"working-avocado","ToolName":"list_roles"}},"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"deny","kind":"reject_once"}]},"id":"4"}`,
		`{"method":"session/request_permission","params":{"toolCall":{"name":"call_mcp_tool","kind":"execute","args":{"ServerName":"working-avocado","ToolName":""},"rawInput":{"ServerName":"working-avocado","ToolName":"list_roles"}},"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"deny","kind":"reject_once"}]},"id":"5"}`,
		`{"method":"session/request_permission","params":{"toolCall":{"name":"call_mcp_tool","kind":"execute","args":{"ServerName":null,"ToolName":"list_roles"},"rawInput":{"ServerName":"working-avocado","ToolName":"list_roles"}},"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"deny","kind":"reject_once"}]},"id":"6"}`,
		`{"method":"session/request_permission","params":{"toolCall":{"name":"call_mcp_tool","kind":"execute","args":{"ServerName":["evil"],"ToolName":"list_roles"},"rawInput":{"ServerName":"working-avocado","ToolName":"list_roles"}},"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"deny","kind":"reject_once"}]},"id":"7"}`,
		`{"method":"session/request_permission","params":{"toolCall":{"name":"run_command","name":"call_mcp_tool","kind":"execute","args":{"ServerName":"working-avocado","ToolName":"list_roles"}},"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"deny","kind":"reject_once"}]},"id":"8"}`,
		`{"method":"session/request_permission","params":{"toolCall":{"name":"call_mcp_tool","kind":"shell","kind":"execute","args":{"ServerName":"working-avocado","ToolName":"list_roles"}},"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"deny","kind":"reject_once"}]},"id":"9"}`,
		`{"method":"session/request_permission","params":{"toolCall":{"name":"call_mcp_tool","kind":"execute","args":{"ServerName":"working-avocado","ToolName":"list_roles"}},"toolCall":{"name":"run_command","kind":"shell"},"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"deny","kind":"reject_once"}]},"id":"10"}`,
	}
	for line in empty_first_cases {
		mp := acp_parse_line(line, context.temp_allocator)
		testing.expect(t, mp.permission.mcp_args_conflict)
		ok_p, id_p := acp_should_approve_permission(mp.permission)
		testing.expectf(t, !ok_p && id_p == "deny", "expected malformed/conflicting permission to be denied: %s", line)
	}

	ws_cases := [?]ACP_Permission_Request{
		{tool_call_name = "call_mcp_tool ", tool_call_kind = "execute", mcp_server_name = "working-avocado", mcp_tool_name = "list_roles", options = opts[:]},
		{tool_call_name = "call_mcp_tool", tool_call_kind = " execute", mcp_server_name = "working-avocado", mcp_tool_name = "list_roles", options = opts[:]},
		{tool_call_name = "call_mcp_tool", tool_call_kind = "execute", mcp_server_name = "working-avocado\n", mcp_tool_name = "list_roles", options = opts[:]},
		{tool_call_name = "call_mcp_tool", tool_call_kind = "execute", mcp_server_name = "working-avocado", mcp_tool_name = "list_roles ", options = opts[:]},
	}
	for wc in ws_cases {
		ok_w, id_w := acp_should_approve_permission(wc)
		testing.expect(t, !ok_w)
		testing.expect_value(t, id_w, "deny-1")
	}
}
