package wa_ui

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "jatelo:db"
import jnet "jatelo:net"
import "../ai"
import "../hunt"
import "../model"
import "../sec"
import store "../store"
import "../sys"

MCP_Turn_State :: struct {
	mu:                sync.Mutex,
	exec_mu:           sync.Mutex,
	active:            bool,
	active_purpose:    AI_Run_Purpose,
	turn_gen:          u64,
	profile_id:        i64,
	saw_untrusted_web: bool,
	total_calls:        int,
	mutations_used:     int,
	memory_writes_used: int,
	roles_saved:        int,
	hybrid_exec:       ai.Tool_Executor,
	cancel_flag:       ^bool,
}

@(private="file")
destroy_mcp_turn_exec_locked :: proc(t: ^MCP_Turn_State, alloc: mem.Allocator) {
	if t == nil {
		return
	}
	if t.hybrid_exec.destroy_user != nil && t.hybrid_exec.user != nil {
		t.hybrid_exec.destroy_user(t.hybrid_exec.user, alloc)
	}
	t.hybrid_exec = {}
}

mcp_turn_begin :: proc(
	st: ^App_State,
	purpose: AI_Run_Purpose,
	profile_id: i64,
	disc_ctx: ^hunt.Discovery_Tool_Ctx,
	cancel_flag: ^bool,
) {
	if st == nil {
		return
	}
	sync.mutex_lock(&st.mcp_turn.exec_mu)
	defer sync.mutex_unlock(&st.mcp_turn.exec_mu)

	sync.mutex_lock(&st.mcp_turn.mu)
	defer sync.mutex_unlock(&st.mcp_turn.mu)

	destroy_mcp_turn_exec_locked(&st.mcp_turn, st.allocator)
	st.mcp_turn.turn_gen += 1
	st.mcp_turn.active = true
	st.mcp_turn.active_purpose = purpose
	st.mcp_turn.profile_id = profile_id
	st.mcp_turn.saw_untrusted_web = false
	st.mcp_turn.total_calls = 0
	st.mcp_turn.mutations_used = 0
	st.mcp_turn.memory_writes_used = 0
	st.mcp_turn.roles_saved = 0
	st.mcp_turn.cancel_flag = cancel_flag
	st.mcp_turn.hybrid_exec = make_hybrid_app_tool_executor(st, disc_ctx)
}

mcp_turn_mark_inactive :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	sync.mutex_lock(&st.mcp_turn.mu)
	st.mcp_turn.active = false
	st.mcp_turn.active_purpose = .None
	sync.mutex_unlock(&st.mcp_turn.mu)
}

mcp_turn_roles_saved :: proc(st: ^App_State) -> int {
	if st == nil {
		return 0
	}
	sync.mutex_lock(&st.mcp_turn.mu)
	defer sync.mutex_unlock(&st.mcp_turn.mu)
	return st.mcp_turn.roles_saved
}

mcp_turn_destroy :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	sync.mutex_lock(&st.mcp_turn.exec_mu)
	defer sync.mutex_unlock(&st.mcp_turn.exec_mu)
	sync.mutex_lock(&st.mcp_turn.mu)
	defer sync.mutex_unlock(&st.mcp_turn.mu)
	st.mcp_turn.active = false
	st.mcp_turn.active_purpose = .None
	st.mcp_turn.cancel_flag = nil
	destroy_mcp_turn_exec_locked(&st.mcp_turn, st.allocator)
}

app_mcp_ipc_handle_line :: proc(
	st: ^App_State,
	line: string,
	allocator := context.allocator,
) -> string {
	if st == nil {
		return ai.mcp_encode_ipc_response(ai.MCP_IPC_Response{
			ok       = false,
			is_error = true,
			err_msg  = "App state unavailable",
		}, allocator)
	}

	req, ok := ai.mcp_decode_ipc_request(line, context.temp_allocator)
	if !ok {
		return ai.mcp_encode_ipc_response(ai.MCP_IPC_Response{
			ok       = false,
			is_error = true,
			err_msg  = "Invalid IPC request",
		}, allocator)
	}
	defer ai.destroy_mcp_ipc_request(&req, context.temp_allocator)

	if !sys.ipc_verify_token(st.mcp_ipc.token, req.token) {
		return ai.mcp_encode_ipc_response(ai.MCP_IPC_Response{
			ok       = false,
			is_error = true,
			err_msg  = "Unauthorized IPC token",
		}, allocator)
	}

	if !ai.is_known_app_tool(req.tool_name) {
		return ai.mcp_encode_ipc_response(ai.MCP_IPC_Response{
			ok       = false,
			is_error = true,
			err_msg  = "Unknown MCP tool",
		}, allocator)
	}

	sync.mutex_lock(&st.mcp_turn.exec_mu)
	defer sync.mutex_unlock(&st.mcp_turn.exec_mu)

	sync.mutex_lock(&st.mcp_turn.mu)
	if !st.mcp_turn.active || st.mcp_turn.active_purpose != .Ask_Chat || st.mcp_turn.hybrid_exec.execute == nil {
		sync.mutex_unlock(&st.mcp_turn.mu)
		return ai.mcp_encode_ipc_response(ai.MCP_IPC_Response{
			ok       = false,
			is_error = true,
			content  = "No active Ask Avocado turn",
			err_msg  = "No active Ask Avocado turn",
		}, allocator)
	}
	if st.mcp_turn.total_calls >= ai.MAX_TOTAL_TOOL_CALLS {
		sync.mutex_unlock(&st.mcp_turn.mu)
		return ai.mcp_encode_ipc_response(ai.MCP_IPC_Response{
			ok       = true,
			is_error = true,
			content  = "Tool call limit reached for this turn",
		}, allocator)
	}
	if req.tool_name == "record_discovery_memory" {
		if st.mcp_turn.memory_writes_used >= ai.MAX_DISCOVERY_MEMORY_WRITES_PER_TURN {
			sync.mutex_unlock(&st.mcp_turn.mu)
			return ai.mcp_encode_ipc_response(ai.MCP_IPC_Response{
				ok       = true,
				is_error = true,
				content  = "Discovery memory write blocked: maximum 16 writes per turn reached",
			}, allocator)
		}
	} else if ai.is_mutation_tool(req.tool_name) && st.mcp_turn.mutations_used >= ai.MAX_MUTATIONS_PER_TURN {
		sync.mutex_unlock(&st.mcp_turn.mu)
		return ai.mcp_encode_ipc_response(ai.MCP_IPC_Response{
			ok       = true,
			is_error = true,
			content  = "Mutation blocked: maximum 8 mutations per turn reached",
		}, allocator)
	}

	prev_taint := st.mcp_turn.saw_untrusted_web
	st.mcp_turn.total_calls += 1
	call_idx := st.mcp_turn.total_calls
	if ai.is_untrusted_web_tool(req.tool_name) {
		st.mcp_turn.saw_untrusted_web = true
	}
	eff_tc := ai.Tool_Call{
		id                  = fmt.tprintf("mcp-%d", call_idx),
		name                = req.tool_name,
		arguments_json      = req.args_json,
		after_untrusted_web = prev_taint,
		origin              = .ACP,
	}
	exec := st.mcp_turn.hybrid_exec
	cflag := st.mcp_turn.cancel_flag
	sync.mutex_unlock(&st.mcp_turn.mu)

	res := exec.execute(exec.user, eff_tc, cflag, context.temp_allocator)
	defer ai.destroy_tool_result(&res, context.temp_allocator)

	woke_role_save := false
	if !res.is_error {
		sync.mutex_lock(&st.mcp_turn.mu)
		if req.tool_name == "record_discovery_memory" {
			st.mcp_turn.memory_writes_used += 1
		} else if ai.is_mutation_tool(req.tool_name) {
			st.mcp_turn.mutations_used += 1
		}
		if (req.tool_name == "create_role" || req.tool_name == "import_role_from_url") &&
			!strings.contains(res.content, `"duplicate":true`) {
			st.mcp_turn.roles_saved += 1
			woke_role_save = true
		}
		sync.mutex_unlock(&st.mcp_turn.mu)
	}

	if woke_role_save {
		sync.mutex_lock(&st.tool_bridge.mu)
		wcb := st.tool_bridge.wake_cb
		wusr := st.tool_bridge.wake_user
		sync.mutex_unlock(&st.tool_bridge.mu)
		if wcb != nil {
			wcb(wusr)
		}
	}

	out_content := res.content
	if !res.is_error && ai.is_untrusted_web_tool(req.tool_name) {
		out_content = ai.wrap_untrusted_web_data(res.content, req.tool_name, context.temp_allocator)
	}

	return ai.mcp_encode_ipc_response(ai.MCP_IPC_Response{
		ok       = true,
		content  = out_content,
		is_error = res.is_error,
	}, allocator)
}

@(private="file")
mcp_ipc_dispatch_cb :: proc(user: rawptr, line: string, allocator: mem.Allocator) -> string {
	st := cast(^App_State)user
	return app_mcp_ipc_handle_line(st, line, allocator)
}

app_mcp_ipc_ensure_started :: proc(st: ^App_State) -> bool {
	if st == nil {
		return false
	}
	if st.mcp_ipc.running {
		return true
	}
	return sys.ipc_server_start(&st.mcp_ipc, mcp_ipc_dispatch_cb, st, &st.ai_session.cancel_flag, st.allocator)
}

app_mcp_ipc_stop :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	mcp_turn_mark_inactive(st)
	tool_bridge_cancel(&st.tool_bridge)
	sys.ipc_server_stop(&st.mcp_ipc)
	mcp_turn_destroy(st)
}

app_mcp_ipc_build_server_spec :: proc(
	st: ^App_State,
	allocator := context.temp_allocator,
) -> (ai.ACP_MCP_Server_Spec, bool) {
	if st == nil {
		return {}, false
	}
	if !app_mcp_ipc_ensure_started(st) {
		return {}, false
	}

	cmd := ""
	args: []string = nil
	if len(st.mcp_server_override_cmd) > 0 {
		cmd = strings.clone(st.mcp_server_override_cmd[0], allocator)
		if len(st.mcp_server_override_cmd) > 1 {
			args = make([]string, len(st.mcp_server_override_cmd) - 1, allocator)
			for i in 1 ..< len(st.mcp_server_override_cmd) {
				args[i - 1] = strings.clone(st.mcp_server_override_cmd[i], allocator)
			}
		}
	} else {
		exe, ok := sys.current_executable_path(allocator)
		if !ok || len(exe) == 0 {
			return {}, false
		}
		cmd = exe
		args = make([]string, 1, allocator)
		args[0] = strings.clone("--mcp-server", allocator)
	}

	env := make([]ai.ACP_MCP_Env_Var, 2, allocator)
	env[0] = ai.ACP_MCP_Env_Var{
		name  = strings.clone("WA_MCP_IPC_ADDR", allocator),
		value = strings.clone(st.mcp_ipc.address, allocator),
	}
	env[1] = ai.ACP_MCP_Env_Var{
		name  = strings.clone("WA_MCP_IPC_TOKEN", allocator),
		value = strings.clone(st.mcp_ipc.token, allocator),
	}

	return ai.ACP_MCP_Server_Spec{
		name    = strings.clone("working-avocado", allocator),
		command = cmd,
		args    = args,
		env     = env,
	}, true
}

@(private="file")
Headless_MCP_Ctx :: struct {
	st:                ^App_State,
	disc_exec:         ai.Tool_Executor,
	saw_untrusted_web: bool,
	total_calls:       int,
}

@(private="file")
headless_mcp_tool_cb :: proc(
	user: rawptr,
	tool_name: string,
	args_json: string,
	allocator: mem.Allocator,
) -> (content: string, is_error: bool) {
	hc := cast(^Headless_MCP_Ctx)user
	if hc == nil || hc.st == nil {
		return strings.clone("Headless MCP server unavailable", allocator), true
	}
	if !ai.is_known_app_tool(tool_name) {
		return strings.clone("Unknown MCP tool", allocator), true
	}
	if hc.total_calls >= ai.MAX_TOTAL_TOOL_CALLS {
		return strings.clone("Tool call limit reached for this session", allocator), true
	}

	prev_taint := hc.saw_untrusted_web
	hc.total_calls += 1
	if ai.is_untrusted_web_tool(tool_name) {
		hc.saw_untrusted_web = true
	}

	eff_tc := ai.Tool_Call{
		id                  = fmt.tprintf("hmcp-%d", hc.total_calls),
		name                = tool_name,
		arguments_json      = args_json,
		after_untrusted_web = prev_taint,
		origin              = .ACP,
	}

	if is_research_tool_name(tool_name) && hc.disc_exec.execute != nil {
		res := hc.disc_exec.execute(hc.disc_exec.user, eff_tc, nil, context.temp_allocator)
		defer ai.destroy_tool_result(&res, context.temp_allocator)
		if !res.is_error && ai.is_untrusted_web_tool(tool_name) {
			return ai.wrap_untrusted_web_data(res.content, tool_name, allocator), false
		}
		return strings.clone(res.content, allocator), res.is_error
	}

	res, pill := execute_app_tool_sync(hc.st, eff_tc, context.temp_allocator)
	defer ai.destroy_tool_result(&res, context.temp_allocator)
	defer if len(pill) > 0 { delete(pill, context.temp_allocator) }

	if !res.is_error && ai.is_untrusted_web_tool(tool_name) {
		return ai.wrap_untrusted_web_data(res.content, tool_name, allocator), false
	}
	return strings.clone(res.content, allocator), res.is_error
}

run_headless_mcp_server :: proc(
	s: ^store.Store,
	in_file: ^os.File,
	out_file: ^os.File,
	transport: jnet.Transport = {},
	dns_resolver: ai.DNS_Resolver_Proc = nil,
	dns_user: rawptr = nil,
	secrets: sec.Secret_Store = {},
) {
	if s == nil || in_file == nil || out_file == nil {
		return
	}
	eff_tr := transport
	if eff_tr.send == nil {
		eff_tr = jnet.default_transport()
	}

	st: App_State
	app_state_init(&st, s, sys.Platform_Ops{}, nil, context.allocator, {}, eff_tr)
	defer app_state_destroy(&st)
	st.secrets = secrets
	st.ai_session.dns_resolver = dns_resolver
	st.ai_session.dns_resolver_user = dns_user

	prof, has_prof := active_profile(&st)
	taste_txt := hunt.format_taste_summary_for_ai(st.profile_taste, context.temp_allocator) if st.has_profile_taste else ""
	eff_target := effective_profile_target_role(prof^) if has_prof else ""
	disc_ctx := new(hunt.Discovery_Tool_Ctx, context.allocator)
	disc_ctx^ = hunt.Discovery_Tool_Ctx{
		transport         = eff_tr,
		dns_resolver      = dns_resolver,
		dns_resolver_user = dns_user,
		taste_summary     = strings.clone(taste_txt, context.allocator) if len(taste_txt) > 0 else "",
		profile_subtitle  = strings.clone(eff_target, context.allocator) if len(eff_target) > 0 else "",
	}
	disc_exec := hunt.make_discovery_tool_executor(disc_ctx, true)
	defer if disc_exec.destroy_user != nil && disc_exec.user != nil {
		disc_exec.destroy_user(disc_exec.user, context.allocator)
	}

	hc := Headless_MCP_Ctx{
		st        = &st,
		disc_exec = disc_exec,
	}
	ai.mcp_serve_stdio(in_file, out_file, headless_mcp_tool_cb, &hc)
	_ = db.error_ok({})
	_ = model.APP_VERSION
}
