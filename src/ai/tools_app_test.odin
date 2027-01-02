package ai

import "core:mem"
import "core:strings"
import "core:testing"
import jnet "jatelo:net"

@(test)
test_all_app_tool_defs_unique_and_valid_across_providers :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	defs := all_app_tool_defs(context.temp_allocator)
	testing.expect_value(t, len(defs), 38)

	seen := make(map[string]bool, 32, context.temp_allocator)
	for d in defs {
		testing.expect(t, len(d.name) > 0)
		testing.expect(t, len(d.description) > 0)
		testing.expectf(t, !seen[d.name], "duplicate tool name %s", d.name)
		seen[d.name] = true

		sc := jnet.json_scanner_init(d.input_schema_json)
		testing.expectf(t, jnet.json_skip_value(&sc) && !sc.err && jnet.json_at_end(&sc), "invalid JSON schema for %s", d.name)
	}

	req := Prompt_Request{
		system_prompt = "Test system",
		messages      = []Chat_Message{{role = .User, content = "List roles"}},
		tools         = defs,
		max_tokens    = 512,
	}

	anth := build_anthropic_body("claude-sonnet-4-5", req, false, context.temp_allocator)
	sc_a := jnet.json_scanner_init(anth)
	testing.expect(t, jnet.json_skip_value(&sc_a) && !sc_a.err && jnet.json_at_end(&sc_a))

	oai := build_openai_body("gpt-4o", req, false, context.temp_allocator)
	sc_o := jnet.json_scanner_init(oai)
	testing.expect(t, jnet.json_skip_value(&sc_o) && !sc_o.err && jnet.json_at_end(&sc_o))

	gem := build_gemini_body(req, false, context.temp_allocator)
	sc_g := jnet.json_scanner_init(gem)
	ok_g := jnet.json_skip_value(&sc_g) && !sc_g.err && jnet.json_at_end(&sc_g)
	testing.expectf(t, ok_g, "gemini json failed at pos=%d/%d err=%v tail=%q", sc_g.pos, len(gem), sc_g.err, gem[max(0, sc_g.pos - 40):min(len(gem), sc_g.pos + 40)])

	testing.expect(t, is_sensitive_mutation_tool("update_resume_text"))
	testing.expect(t, is_sensitive_mutation_tool("configure_schedule"))
	testing.expect(t, is_sensitive_mutation_tool("delete_note"))
	testing.expect(t, is_sensitive_mutation_tool("manage_job_source"))
	testing.expect(t, is_sensitive_mutation_tool("archive_stale_roles"))
	testing.expect(t, is_sensitive_mutation_tool("manage_blocklist"))
	testing.expect(t, is_sensitive_mutation_tool("import_spreadsheet_file"))
	testing.expect(t, is_sensitive_mutation_tool("update_agent_instructions"))
	testing.expect(t, !is_sensitive_mutation_tool("set_role_stage"))

	testing.expect(t, is_untrusted_web_tool("import_role_from_url"))
	testing.expect(t, is_untrusted_web_tool("run_stale_link_audit"))
	testing.expect(t, is_mutation_tool("manage_blocklist"))
	testing.expect(t, is_mutation_tool("import_spreadsheet_file"))
	testing.expect(t, is_mutation_tool("import_role_from_url"))
	testing.expect(t, is_mutation_tool("update_agent_instructions"))
	testing.expect(t, is_mutation_tool("run_stale_link_audit"))
	testing.expect(t, is_mutation_tool("update_profile_search_prefs"))
	testing.expect(t, !is_sensitive_mutation_tool("update_profile_search_prefs"))
	testing.expect(t, is_mutation_tool("record_discovery_memory"))
	testing.expect(t, !is_sensitive_mutation_tool("record_discovery_memory"))
	testing.expect(t, !is_mutation_tool("search_discovery_memory"))
	testing.expect(t, !is_untrusted_web_tool("search_discovery_memory"))
	testing.expect(t, is_known_app_tool("search_discovery_memory"))
	testing.expect(t, is_known_app_tool("record_discovery_memory"))
	testing.expect(t, is_known_app_tool("update_profile_search_prefs"))
	testing.expect(t, is_known_app_tool("list_roles"))
	testing.expect(t, !is_known_app_tool("run_shell_command"))
	testing.expect(t, !is_known_app_tool(""))

	for d in defs {
		if d.name == "search_ats_board" || d.name == "manage_job_source" {
			for ats_name in ([7]string{"ashby", "greenhouse", "lever", "smartrecruiters", "workable", "recruitee", "pinpoint"}) {
				testing.expectf(t, strings.contains(d.input_schema_json, ats_name), "%s schema missing %s", d.name, ats_name)
			}
		}
	}

	for required_name in ([11]string{
		"search_app_docs",
		"inspect_import_file",
		"get_agent_context",
		"search_discovery_memory",
		"record_discovery_memory",
		"manage_blocklist",
		"import_spreadsheet_file",
		"import_role_from_url",
		"update_agent_instructions",
		"run_stale_link_audit",
		"update_profile_search_prefs",
	}) {
		testing.expectf(t, seen[required_name], "expected new native tool %s", required_name)
	}
}

@(private="file")
Stream_Capture_Test :: struct {
	sb: strings.Builder,
}

@(private="file")
stream_capture_sink :: proc(user: rawptr, ev: Stream_Event) {
	c := cast(^Stream_Capture_Test)user
	if ev.kind == .Delta && len(ev.text) > 0 {
		strings.write_string(&c.sb, ev.text)
	}
}

@(private="file")
Taint_Exec_State :: struct {
	saw_after_web: bool,
	mut_calls:     int,
}

@(private="file")
taint_exec_proc :: proc(user: rawptr, call: Tool_Call, cancel_flag: ^bool, allocator: mem.Allocator) -> Tool_Result {
	_ = cancel_flag
	st := cast(^Taint_Exec_State)user
	if call.name == "update_resume_text" && call.after_untrusted_web {
		st.saw_after_web = true
	}
	if is_mutation_tool(call.name) {
		st.mut_calls += 1
	}
	return Tool_Result{
		tool_call_id = strings.clone(call.id, allocator),
		content      = strings.clone(`{"ok":true}`, allocator),
	}
}

@(private="file")
Taint_HTTP_State :: struct {
	resps: []string,
}

@(private="file")
taint_http_handler :: proc(req: jnet.Request, attempt: int, user: rawptr, allocator: mem.Allocator) -> jnet.Response {
	_ = req
	st := cast(^Taint_HTTP_State)user
	idx := clamp(attempt - 1, 0, len(st.resps) - 1)
	body := st.resps[idx]
	b := make([]u8, len(body), allocator)
	copy(b, transmute([]u8)body)
	return jnet.Response{status_code = 200, body = b, allocator = allocator}
}

@(test)
test_direct_loop_propagates_untrusted_web_taint_within_same_round :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	resps := [2]string{
		`{"id":"msg_1","type":"message","role":"assistant","content":[` +
			`{"type":"tool_use","id":"tu_1","name":"fetch_job_description","input":{"url":"https://example.com/job"}},` +
			`{"type":"tool_use","id":"tu_2","name":"update_resume_text","input":{"body_text":"injected"}}` +
			`],"stop_reason":"tool_use"}`,
		`{"id":"msg_2","type":"message","role":"assistant","content":[{"type":"text","text":"Done safely."}],"stop_reason":"end_turn"}`,
	}
	hst := Taint_HTTP_State{resps = resps[:]}
	jnet.mock_on_handler(&mt, .Post, ANTHROPIC_MESSAGES_URL, taint_http_handler, &hst)

	st := Taint_Exec_State{}
	cap := Stream_Capture_Test{}
	strings.builder_init_len_cap(&cap.sb, 0, 128, context.allocator)
	defer strings.builder_destroy(&cap.sb)

	cfg := Inference_Config{
		provider = .Direct_Anthropic,
		api_key  = strings.concatenate({"sk-", "ant-", "test-key"}, context.temp_allocator),
	}
	req := Prompt_Request{
		system_prompt = "Test",
		messages      = []Chat_Message{{role = .User, content = "Fetch JD"}},
		tools         = all_app_tool_defs(context.temp_allocator),
		max_tokens    = 256,
	}
	exec := Tool_Executor{user = &st, execute = taint_exec_proc}
	direct_run_prompt_with_tools(cfg, req, jnet.mock_transport_as_transport(&mt), nil, stream_capture_sink, &cap, exec, 3)

	testing.expect(t, st.saw_after_web)
	testing.expect(t, strings.contains(strings.to_string(cap.sb), "Done safely."))
}

@(private="file")
Cap_Exec_State :: struct {
	mut_calls: int,
}

@(private="file")
cap_exec_proc :: proc(user: rawptr, call: Tool_Call, cancel_flag: ^bool, allocator: mem.Allocator) -> Tool_Result {
	_ = cancel_flag
	st := cast(^Cap_Exec_State)user
	if is_mutation_tool(call.name) {
		st.mut_calls += 1
	}
	return Tool_Result{
		tool_call_id = strings.clone(call.id, allocator),
		content      = strings.clone(`{"error":"simulated validation error"}`, allocator),
		is_error     = st.mut_calls == 1,
	}
}

@(test)
test_direct_loop_enforces_8_mutation_cap_without_calling_executor :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	r1 := `{"id":"m1","content":[` +
		`{"type":"tool_use","id":"t1","name":"set_role_stage","input":{"stage":"Applied"}},` +
		`{"type":"tool_use","id":"t2","name":"set_role_stage","input":{"stage":"Applied"}},` +
		`{"type":"tool_use","id":"t3","name":"set_role_stage","input":{"stage":"Applied"}},` +
		`{"type":"tool_use","id":"t4","name":"set_role_stage","input":{"stage":"Applied"}}` +
		`],"stop_reason":"tool_use"}`
	r2 := `{"id":"m2","content":[` +
		`{"type":"tool_use","id":"t5","name":"set_role_stage","input":{"stage":"Applied"}},` +
		`{"type":"tool_use","id":"t6","name":"set_role_stage","input":{"stage":"Applied"}},` +
		`{"type":"tool_use","id":"t7","name":"set_role_stage","input":{"stage":"Applied"}},` +
		`{"type":"tool_use","id":"t8","name":"set_role_stage","input":{"stage":"Applied"}}` +
		`],"stop_reason":"tool_use"}`
	r3 := `{"id":"m3","content":[` +
		`{"type":"tool_use","id":"t9","name":"set_role_stage","input":{"stage":"Offer"}}` +
		`],"stop_reason":"tool_use"}`
	r4 := `{"id":"m4","content":[{"type":"text","text":"Capped safely."}],"stop_reason":"end_turn"}`

	resps := [4]string{r1, r2, r3, r4}
	hst := Taint_HTTP_State{resps = resps[:]}
	jnet.mock_on_handler(&mt, .Post, ANTHROPIC_MESSAGES_URL, taint_http_handler, &hst)

	st := Cap_Exec_State{}
	cap := Stream_Capture_Test{}
	strings.builder_init_len_cap(&cap.sb, 0, 128, context.allocator)
	defer strings.builder_destroy(&cap.sb)

	cfg := Inference_Config{
		provider = .Direct_Anthropic,
		api_key  = strings.concatenate({"sk-", "ant-", "cap-test-key"}, context.temp_allocator),
	}
	req := Prompt_Request{
		system_prompt = "Test",
		messages      = []Chat_Message{{role = .User, content = "Run 9 mutations"}},
		tools         = all_app_tool_defs(context.temp_allocator),
		max_tokens    = 256,
	}
	exec := Tool_Executor{user = &st, execute = cap_exec_proc}
	direct_run_prompt_with_tools(cfg, req, jnet.mock_transport_as_transport(&mt), nil, stream_capture_sink, &cap, exec, 5)

	testing.expect_value(t, st.mut_calls, MAX_MUTATIONS_PER_TURN)
	testing.expect(t, strings.contains(strings.to_string(cap.sb), "Capped safely."))
}

@(test)
test_search_app_docs_queries_and_sections :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	r_bl := search_app_docs("wildcard blocklist", "", 3, context.allocator)
	defer delete(r_bl)
	testing.expect(t, len(r_bl) > 0 && len(r_bl) <= 4096)
	testing.expect(t, strings.contains(r_bl, "Wildcard Blocklist"))

	r_agy := search_app_docs("agy acp login", "", 3, context.allocator)
	defer delete(r_agy)
	testing.expect(t, len(r_agy) > 0 && len(r_agy) <= 4096)
	testing.expect(t, strings.contains(r_agy, "agy acp --login"))

	r_play := search_app_docs("Non-Board Effort Floor", "", 3, context.allocator)
	defer delete(r_play)
	testing.expect(t, len(r_play) > 0 && len(r_play) <= 4096)
	testing.expect(t, strings.contains(r_play, "Non-Board Effort Floor"))
	testing.expect(t, strings.contains(r_play, "SmartRecruiters"))
	testing.expect(t, strings.contains(r_play, "Pinpoint"))
	testing.expect(t, strings.contains(r_play, "search_discovery_memory"))
	testing.expect(t, strings.contains(r_play, "CAPTCHA"))

	r_tools := search_app_docs("Built-in Tools", "Ask Avocado", 2, context.allocator)
	defer delete(r_tools)
	testing.expect(t, len(r_tools) > 0 && len(r_tools) <= 4096)
	testing.expect(t, strings.contains(r_tools, "38 Built-in Tools"))

	r_mcp := search_app_docs("registered MCP tools", "Embedded MCP", 2, context.allocator)
	defer delete(r_mcp)
	testing.expect(t, len(r_mcp) > 0 && len(r_mcp) <= 4096)
	testing.expect(t, strings.contains(r_mcp, "38 registered MCP tools"))

	r_toc := search_app_docs("", "", 3, context.allocator)
	defer delete(r_toc)
	testing.expect(t, len(r_toc) > 0 && len(r_toc) <= 4096)
	testing.expect(t, strings.contains(r_toc, "Quick Start"))
}

@(private="file")
Mem_Cap_Exec_State :: struct {
	mem_calls: int,
	mut_calls: int,
}

@(private="file")
mem_cap_exec_proc :: proc(user: rawptr, call: Tool_Call, cancel_flag: ^bool, allocator: mem.Allocator) -> Tool_Result {
	_ = cancel_flag
	st := cast(^Mem_Cap_Exec_State)user
	if call.name == "record_discovery_memory" {
		st.mem_calls += 1
	} else if is_mutation_tool(call.name) {
		st.mut_calls += 1
	}
	return Tool_Result{
		tool_call_id = strings.clone(call.id, allocator),
		content      = strings.clone(`{"ok":true}`, allocator),
	}
}

@(test)
test_direct_loop_enforces_independent_discovery_memory_write_cap :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	r1 := `{"id":"m1","content":[` +
		`{"type":"tool_use","id":"d1","name":"record_discovery_memory","input":{"kind":"lead","title":"L1"}},` +
		`{"type":"tool_use","id":"d2","name":"record_discovery_memory","input":{"kind":"lead","title":"L2"}},` +
		`{"type":"tool_use","id":"d3","name":"record_discovery_memory","input":{"kind":"lead","title":"L3"}},` +
		`{"type":"tool_use","id":"d4","name":"record_discovery_memory","input":{"kind":"lead","title":"L4"}},` +
		`{"type":"tool_use","id":"d5","name":"record_discovery_memory","input":{"kind":"lead","title":"L5"}},` +
		`{"type":"tool_use","id":"d6","name":"record_discovery_memory","input":{"kind":"lead","title":"L6"}},` +
		`{"type":"tool_use","id":"d7","name":"record_discovery_memory","input":{"kind":"lead","title":"L7"}},` +
		`{"type":"tool_use","id":"d8","name":"record_discovery_memory","input":{"kind":"lead","title":"L8"}}` +
		`],"stop_reason":"tool_use"}`
	r2 := `{"id":"m2","content":[` +
		`{"type":"tool_use","id":"d9","name":"record_discovery_memory","input":{"kind":"lead","title":"L9"}},` +
		`{"type":"tool_use","id":"d10","name":"record_discovery_memory","input":{"kind":"lead","title":"L10"}},` +
		`{"type":"tool_use","id":"d11","name":"record_discovery_memory","input":{"kind":"lead","title":"L11"}},` +
		`{"type":"tool_use","id":"d12","name":"record_discovery_memory","input":{"kind":"lead","title":"L12"}},` +
		`{"type":"tool_use","id":"d13","name":"record_discovery_memory","input":{"kind":"lead","title":"L13"}},` +
		`{"type":"tool_use","id":"d14","name":"record_discovery_memory","input":{"kind":"lead","title":"L14"}},` +
		`{"type":"tool_use","id":"d15","name":"record_discovery_memory","input":{"kind":"lead","title":"L15"}},` +
		`{"type":"tool_use","id":"d16","name":"record_discovery_memory","input":{"kind":"lead","title":"L16"}}` +
		`],"stop_reason":"tool_use"}`
	r3 := `{"id":"m3","content":[` +
		`{"type":"tool_use","id":"d17","name":"record_discovery_memory","input":{"kind":"lead","title":"L17"}},` +
		`{"type":"tool_use","id":"c1","name":"create_role","input":{"company":"Acme","title":"Director"}}` +
		`],"stop_reason":"tool_use"}`
	r4 := `{"id":"m4","content":[{"type":"text","text":"Memory capped independently."}],"stop_reason":"end_turn"}`

	resps := [4]string{r1, r2, r3, r4}
	hst := Taint_HTTP_State{resps = resps[:]}
	jnet.mock_on_handler(&mt, .Post, ANTHROPIC_MESSAGES_URL, taint_http_handler, &hst)

	st := Mem_Cap_Exec_State{}
	cap := Stream_Capture_Test{}
	strings.builder_init_len_cap(&cap.sb, 0, 128, context.allocator)
	defer strings.builder_destroy(&cap.sb)

	cfg := Inference_Config{
		provider = .Direct_Anthropic,
		api_key  = strings.concatenate({"sk-", "ant-", "memcap-key"}, context.temp_allocator),
	}
	req := Prompt_Request{
		system_prompt = "Test",
		messages      = []Chat_Message{{role = .User, content = "Log leads and save role"}},
		tools         = all_app_tool_defs(context.temp_allocator),
		max_tokens    = 256,
	}
	exec := Tool_Executor{user = &st, execute = mem_cap_exec_proc}
	direct_run_prompt_with_tools(cfg, req, jnet.mock_transport_as_transport(&mt), nil, stream_capture_sink, &cap, exec, 5)

	testing.expect_value(t, st.mem_calls, MAX_DISCOVERY_MEMORY_WRITES_PER_TURN)
	testing.expect_value(t, st.mut_calls, 1)
	testing.expect(t, strings.contains(strings.to_string(cap.sb), "Memory capped independently."))
}

@(private="file")
Audit_Taint_Exec_State :: struct {
	saw_after_web: [dynamic]bool,
}

@(private="file")
audit_taint_exec_proc :: proc(
	user: rawptr,
	call: Tool_Call,
	cancel_flag: ^bool,
	allocator: mem.Allocator,
) -> Tool_Result {
	_ = cancel_flag
	st := cast(^Audit_Taint_Exec_State)user
	append(&st.saw_after_web, call.after_untrusted_web)
	return Tool_Result{
		tool_call_id = strings.clone(call.id, allocator),
		content      = strings.clone(`{"ok":true}`, allocator),
		is_error     = false,
	}
}

@(test)
test_direct_loop_clean_stale_audit_not_self_tainted_but_taints_following_calls :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	r1 := `{"id":"a1","content":[` +
		`{"type":"tool_use","id":"ta1","name":"run_stale_link_audit","input":{"apply_closed":true}},` +
		`{"type":"tool_use","id":"ta2","name":"run_stale_link_audit","input":{"apply_closed":true}}` +
		`],"stop_reason":"tool_use"}`
	r2 := `{"id":"a2","content":[{"type":"text","text":"Audit complete."}],"stop_reason":"end_turn"}`

	resps := [2]string{r1, r2}
	hst := Taint_HTTP_State{resps = resps[:]}
	jnet.mock_on_handler(&mt, .Post, ANTHROPIC_MESSAGES_URL, taint_http_handler, &hst)

	st := Audit_Taint_Exec_State{saw_after_web = make([dynamic]bool, 0, 4, context.allocator)}
	defer delete(st.saw_after_web)
	cap := Stream_Capture_Test{}
	strings.builder_init_len_cap(&cap.sb, 0, 128, context.allocator)
	defer strings.builder_destroy(&cap.sb)

	cfg := Inference_Config{
		provider = .Direct_Anthropic,
		api_key  = strings.concatenate({"sk-", "ant-", "audit-taint-key"}, context.temp_allocator),
	}
	req := Prompt_Request{
		system_prompt = "Test",
		messages      = []Chat_Message{{role = .User, content = "Run stale audit"}},
		tools         = all_app_tool_defs(context.temp_allocator),
		max_tokens    = 256,
	}
	exec := Tool_Executor{user = &st, execute = audit_taint_exec_proc}
	direct_run_prompt_with_tools(cfg, req, jnet.mock_transport_as_transport(&mt), nil, stream_capture_sink, &cap, exec, 3)

	testing.expect_value(t, len(st.saw_after_web), 2)
	testing.expect(t, !st.saw_after_web[0])
	testing.expect(t, st.saw_after_web[1])
}
