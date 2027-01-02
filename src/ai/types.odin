package ai

import "core:mem"
import "core:strings"
import llm "jatelo:llm"
import "../sec"

Provider_Kind :: enum u8 {
	ACP_Claude,
	ACP_Antigravity,
	ACP_Custom,
	Direct_Anthropic,
	Direct_OpenAI,
	Direct_Gemini,
}

Message_Role :: enum u8 {
	System,
	User,
	Assistant,
	Tool,
}

Prompt_Mode :: enum u8 {
	Ask_Avocado,
	Job_Search,
	Cover_Letter,
	Interview_Prep,
}

AI_Activity_Kind :: enum u8 {
	Chat,
	Job_Search,
	Cover_Letter,
}

DEFAULT_MAX_TOOL_ROUNDS              :: 5
MAX_MUTATIONS_PER_TURN               :: 8
MAX_DISCOVERY_MEMORY_WRITES_PER_TURN :: 16
MAX_TOOL_CALLS_PER_ROUND             :: 8
MAX_TOTAL_TOOL_CALLS                 :: 24

Tool_Origin :: enum u8 {
	Direct,
	ACP,
}

Chat_Message :: struct {
	role:          Message_Role,
	content:       string,
	tool_call_id:  string,
	tool_name:     string,
	tool_calls:    []Tool_Call,
	tool_is_error: bool,
}

Tool_Executor_Proc :: #type proc(
	user: rawptr,
	call: Tool_Call,
	cancel_flag: ^bool,
	allocator: mem.Allocator,
) -> Tool_Result

Tool_Executor_Destroy_Proc :: #type proc(user: rawptr, allocator: mem.Allocator)

Tool_Executor :: struct {
	user:         rawptr,
	execute:      Tool_Executor_Proc,
	destroy_user: Tool_Executor_Destroy_Proc,
}

Tool_Def :: struct {
	name:              string,
	description:       string,
	input_schema_json: string,
}

Tool_Call :: struct {
	id:                  string,
	name:                string,
	arguments_json:      string,
	after_untrusted_web: bool,
	origin:              Tool_Origin,
}

Tool_Result :: struct {
	tool_call_id:   string,
	content:        string,
	action_summary: string,
	is_error:       bool,
}

ACP_MCP_Env_Var :: struct {
	name:  string,
	value: string,
}

ACP_MCP_Server_Spec :: struct {
	name:    string,
	command: string,
	args:    []string,
	env:     []ACP_MCP_Env_Var,
}

ACP_Select_Option :: struct {
	id:          string,
	name:        string,
	description: string,
}

ACP_Session_Options :: struct {
	models:             []ACP_Select_Option,
	current_model:      string,
	model_config_id:    string,
	thinking_levels:    []ACP_Select_Option,
	current_thinking:   string,
	thinking_config_id: string,
}

Stream_Event_Kind :: enum u8 {
	Delta,
	Tool_Use,
	Progress,
	Session_Options,
	Usage,
	Done,
	Error,
}

Stream_Event :: struct {
	kind:            Stream_Event_Kind,
	text:            string,
	phase_text:      string,
	thought_delta:   string,
	tool_call:       Tool_Call,
	action_summary:  string,
	session_options: ACP_Session_Options,
	usage:           llm.Usage,
	err_msg:         string,
}

Inference_Config :: struct {
	provider:             Provider_Kind,
	model:                string,
	thinking_level:       string,
	api_key:              string,
	base_url:             string,
	allow_local_loopback: bool,
	custom_acp_cmd:       string,
	timeout_ms:           i32,
}

Prompt_Request :: struct {
	system_prompt:          string,
	static_system_prompt:   string,
	volatile_system_prompt: string,
	cache_key:              string,
	cache_enabled:          bool,
	messages:               []Chat_Message,
	tools:                  []Tool_Def,
	max_tokens:             int,
}

Event_Sink_Proc :: #type proc(user: rawptr, ev: Stream_Event)

provider_is_acp :: proc(p: Provider_Kind) -> bool {
	return p == .ACP_Claude || p == .ACP_Antigravity || p == .ACP_Custom
}

provider_display_name :: proc(p: Provider_Kind) -> string {
	switch p {
	case .ACP_Claude:       return "Claude Code (ACP)"
	case .ACP_Antigravity:  return "Antigravity (ACP)"
	case .ACP_Custom:       return "Custom ACP"
	case .Direct_Anthropic: return "Anthropic"
	case .Direct_OpenAI:    return "OpenAI / Local"
	case .Direct_Gemini:    return "Google Gemini"
	}
	return "Claude Code (ACP)"
}

provider_keychain_account :: proc(p: Provider_Kind) -> string {
	switch p {
	case .Direct_Anthropic: return "api-key-anthropic"
	case .Direct_OpenAI:    return "api-key-openai"
	case .Direct_Gemini:    return "api-key-gemini"
	case .ACP_Claude, .ACP_Antigravity, .ACP_Custom:
		return ""
	}
	return ""
}

@(private="file")
free_str :: proc(s: ^string, alloc: mem.Allocator) {
	if len(s^) > 0 {
		delete(s^, alloc)
		s^ = ""
	}
}

destroy_tool_call :: proc(tc: ^Tool_Call, alloc := context.allocator) {
	if tc == nil { return }
	free_str(&tc.id, alloc)
	free_str(&tc.name, alloc)
	free_str(&tc.arguments_json, alloc)
}

destroy_tool_def :: proc(td: ^Tool_Def, alloc := context.allocator) {
	if td == nil { return }
	free_str(&td.name, alloc)
	free_str(&td.description, alloc)
	free_str(&td.input_schema_json, alloc)
}

destroy_tool_result :: proc(tr: ^Tool_Result, alloc := context.allocator) {
	if tr == nil { return }
	free_str(&tr.tool_call_id, alloc)
	free_str(&tr.content, alloc)
	free_str(&tr.action_summary, alloc)
}

destroy_chat_message :: proc(m: ^Chat_Message, alloc := context.allocator) {
	if m == nil { return }
	free_str(&m.content, alloc)
	free_str(&m.tool_call_id, alloc)
	free_str(&m.tool_name, alloc)
	if len(m.tool_calls) > 0 {
		for i in 0 ..< len(m.tool_calls) {
			destroy_tool_call(&m.tool_calls[i], alloc)
		}
		delete(m.tool_calls, alloc)
		m.tool_calls = nil
	}
}

clone_acp_select_options :: proc(opts: []ACP_Select_Option, alloc := context.allocator) -> []ACP_Select_Option {
	if len(opts) == 0 {
		return nil
	}
	out := make([]ACP_Select_Option, len(opts), alloc)
	for o, i in opts {
		out[i] = ACP_Select_Option{
			id          = strings.clone(o.id, alloc) if len(o.id) > 0 else "",
			name        = strings.clone(o.name, alloc) if len(o.name) > 0 else "",
			description = strings.clone(o.description, alloc) if len(o.description) > 0 else "",
		}
	}
	return out
}

destroy_acp_select_options :: proc(opts: ^[]ACP_Select_Option, alloc := context.allocator) {
	if opts == nil || len(opts^) == 0 {
		return
	}
	for i in 0 ..< len(opts^) {
		free_str(&(opts^)[i].id, alloc)
		free_str(&(opts^)[i].name, alloc)
		free_str(&(opts^)[i].description, alloc)
	}
	delete(opts^, alloc)
	opts^ = nil
}

clone_acp_session_options :: proc(o: ACP_Session_Options, alloc := context.allocator) -> ACP_Session_Options {
	return ACP_Session_Options{
		models             = clone_acp_select_options(o.models, alloc),
		current_model      = strings.clone(o.current_model, alloc) if len(o.current_model) > 0 else "",
		model_config_id    = strings.clone(o.model_config_id, alloc) if len(o.model_config_id) > 0 else "",
		thinking_levels    = clone_acp_select_options(o.thinking_levels, alloc),
		current_thinking   = strings.clone(o.current_thinking, alloc) if len(o.current_thinking) > 0 else "",
		thinking_config_id = strings.clone(o.thinking_config_id, alloc) if len(o.thinking_config_id) > 0 else "",
	}
}

destroy_acp_session_options :: proc(o: ^ACP_Session_Options, alloc := context.allocator) {
	if o == nil { return }
	destroy_acp_select_options(&o.models, alloc)
	free_str(&o.current_model, alloc)
	free_str(&o.model_config_id, alloc)
	destroy_acp_select_options(&o.thinking_levels, alloc)
	free_str(&o.current_thinking, alloc)
	free_str(&o.thinking_config_id, alloc)
}

clone_mcp_server_specs :: proc(specs: []ACP_MCP_Server_Spec, alloc := context.allocator) -> []ACP_MCP_Server_Spec {
	if len(specs) == 0 {
		return nil
	}
	out := make([]ACP_MCP_Server_Spec, len(specs), alloc)
	for sp, i in specs {
		cloned_args: []string = nil
		if len(sp.args) > 0 {
			cloned_args = make([]string, len(sp.args), alloc)
			for a, j in sp.args {
				cloned_args[j] = strings.clone(a, alloc) if len(a) > 0 else ""
			}
		}
		cloned_env: []ACP_MCP_Env_Var = nil
		if len(sp.env) > 0 {
			cloned_env = make([]ACP_MCP_Env_Var, len(sp.env), alloc)
			for ev, j in sp.env {
				cloned_env[j] = ACP_MCP_Env_Var{
					name  = strings.clone(ev.name, alloc) if len(ev.name) > 0 else "",
					value = strings.clone(ev.value, alloc) if len(ev.value) > 0 else "",
				}
			}
		}
		out[i] = ACP_MCP_Server_Spec{
			name    = strings.clone(sp.name, alloc) if len(sp.name) > 0 else "",
			command = strings.clone(sp.command, alloc) if len(sp.command) > 0 else "",
			args    = cloned_args,
			env     = cloned_env,
		}
	}
	return out
}

destroy_mcp_server_specs :: proc(specs: ^[]ACP_MCP_Server_Spec, alloc := context.allocator) {
	if specs == nil || len(specs^) == 0 {
		return
	}
	for i in 0 ..< len(specs^) {
		sp := &(specs^)[i]
		free_str(&sp.name, alloc)
		free_str(&sp.command, alloc)
		if len(sp.args) > 0 {
			for a in sp.args {
				if len(a) > 0 { delete(a, alloc) }
			}
			delete(sp.args, alloc)
			sp.args = nil
		}
		if len(sp.env) > 0 {
			for j in 0 ..< len(sp.env) {
				free_str(&sp.env[j].name, alloc)
				sec.wipe_string(&sp.env[j].value, alloc)
			}
			delete(sp.env, alloc)
			sp.env = nil
		}
	}
	delete(specs^, alloc)
	specs^ = nil
}

destroy_stream_event :: proc(ev: ^Stream_Event, alloc := context.allocator) {
	if ev == nil { return }
	free_str(&ev.text, alloc)
	free_str(&ev.phase_text, alloc)
	free_str(&ev.thought_delta, alloc)
	destroy_tool_call(&ev.tool_call, alloc)
	free_str(&ev.action_summary, alloc)
	destroy_acp_session_options(&ev.session_options, alloc)
	free_str(&ev.err_msg, alloc)
}

clone_stream_event :: proc(ev: Stream_Event, alloc := context.allocator) -> Stream_Event {
	return Stream_Event{
		kind          = ev.kind,
		text          = strings.clone(ev.text, alloc) if len(ev.text) > 0 else "",
		phase_text    = strings.clone(ev.phase_text, alloc) if len(ev.phase_text) > 0 else "",
		thought_delta = strings.clone(ev.thought_delta, alloc) if len(ev.thought_delta) > 0 else "",
		tool_call = Tool_Call{
			id                  = strings.clone(ev.tool_call.id, alloc) if len(ev.tool_call.id) > 0 else "",
			name                = strings.clone(ev.tool_call.name, alloc) if len(ev.tool_call.name) > 0 else "",
			arguments_json      = strings.clone(ev.tool_call.arguments_json, alloc) if len(ev.tool_call.arguments_json) > 0 else "",
			after_untrusted_web = ev.tool_call.after_untrusted_web,
			origin              = ev.tool_call.origin,
		},
		action_summary  = strings.clone(ev.action_summary, alloc) if len(ev.action_summary) > 0 else "",
		session_options = clone_acp_session_options(ev.session_options, alloc),
		usage           = ev.usage,
		err_msg         = strings.clone(ev.err_msg, alloc) if len(ev.err_msg) > 0 else "",
	}
}

clone_inference_config :: proc(cfg: Inference_Config, alloc := context.allocator) -> Inference_Config {
	return Inference_Config{
		provider             = cfg.provider,
		model                = strings.clone(cfg.model, alloc) if len(cfg.model) > 0 else "",
		thinking_level       = strings.clone(cfg.thinking_level, alloc) if len(cfg.thinking_level) > 0 else "",
		api_key              = strings.clone(cfg.api_key, alloc) if len(cfg.api_key) > 0 else "",
		base_url             = strings.clone(cfg.base_url, alloc) if len(cfg.base_url) > 0 else "",
		allow_local_loopback = cfg.allow_local_loopback,
		custom_acp_cmd       = strings.clone(cfg.custom_acp_cmd, alloc) if len(cfg.custom_acp_cmd) > 0 else "",
		timeout_ms           = cfg.timeout_ms,
	}
}

destroy_inference_config :: proc(cfg: ^Inference_Config, alloc := context.allocator) {
	if cfg == nil { return }
	free_str(&cfg.model, alloc)
	free_str(&cfg.thinking_level, alloc)
	sec.wipe_string(&cfg.api_key, alloc)
	free_str(&cfg.base_url, alloc)
	free_str(&cfg.custom_acp_cmd, alloc)
	cfg^ = {}
}

clone_prompt_request :: proc(req: Prompt_Request, alloc := context.allocator) -> Prompt_Request {
	out := Prompt_Request{
		system_prompt          = strings.clone(req.system_prompt, alloc) if len(req.system_prompt) > 0 else "",
		static_system_prompt   = strings.clone(req.static_system_prompt, alloc) if len(req.static_system_prompt) > 0 else "",
		volatile_system_prompt = strings.clone(req.volatile_system_prompt, alloc) if len(req.volatile_system_prompt) > 0 else "",
		cache_key              = strings.clone(req.cache_key, alloc) if len(req.cache_key) > 0 else "",
		cache_enabled          = req.cache_enabled,
		max_tokens             = req.max_tokens,
	}
	if len(req.messages) > 0 {
		msgs := make([]Chat_Message, len(req.messages), alloc)
		for m, i in req.messages {
			cloned_tcs: []Tool_Call = nil
			if len(m.tool_calls) > 0 {
				cloned_tcs = make([]Tool_Call, len(m.tool_calls), alloc)
				for tc, j in m.tool_calls {
					cloned_tcs[j] = Tool_Call{
						id             = strings.clone(tc.id, alloc) if len(tc.id) > 0 else "",
						name           = strings.clone(tc.name, alloc) if len(tc.name) > 0 else "",
						arguments_json = strings.clone(tc.arguments_json, alloc) if len(tc.arguments_json) > 0 else "",
					}
				}
			}
			msgs[i] = Chat_Message{
				role          = m.role,
				content       = strings.clone(m.content, alloc) if len(m.content) > 0 else "",
				tool_call_id  = strings.clone(m.tool_call_id, alloc) if len(m.tool_call_id) > 0 else "",
				tool_name     = strings.clone(m.tool_name, alloc) if len(m.tool_name) > 0 else "",
				tool_calls    = cloned_tcs,
				tool_is_error = m.tool_is_error,
			}
		}
		out.messages = msgs
	}
	if len(req.tools) > 0 {
		tools := make([]Tool_Def, len(req.tools), alloc)
		for td, i in req.tools {
			tools[i] = Tool_Def{
				name              = strings.clone(td.name, alloc) if len(td.name) > 0 else "",
				description       = strings.clone(td.description, alloc) if len(td.description) > 0 else "",
				input_schema_json = strings.clone(td.input_schema_json, alloc) if len(td.input_schema_json) > 0 else "",
			}
		}
		out.tools = tools
	}
	return out
}

destroy_prompt_request :: proc(req: ^Prompt_Request, alloc := context.allocator) {
	if req == nil { return }
	free_str(&req.system_prompt, alloc)
	free_str(&req.static_system_prompt, alloc)
	free_str(&req.volatile_system_prompt, alloc)
	free_str(&req.cache_key, alloc)
	req.cache_enabled = false
	if len(req.messages) > 0 {
		for i in 0 ..< len(req.messages) {
			destroy_chat_message(&req.messages[i], alloc)
		}
		delete(req.messages, alloc)
		req.messages = nil
	}
	if len(req.tools) > 0 {
		for i in 0 ..< len(req.tools) {
			destroy_tool_def(&req.tools[i], alloc)
		}
		delete(req.tools, alloc)
		req.tools = nil
	}
}
