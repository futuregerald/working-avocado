package ai

import "core:mem"
import "core:strings"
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

DEFAULT_MAX_TOOL_ROUNDS :: 5
MAX_MUTATIONS_PER_TURN  :: 8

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

Stream_Event_Kind :: enum u8 {
	Delta,
	Tool_Use,
	Done,
	Error,
}

Stream_Event :: struct {
	kind:           Stream_Event_Kind,
	text:           string,
	tool_call:      Tool_Call,
	action_summary: string,
	err_msg:        string,
}

Inference_Config :: struct {
	provider:             Provider_Kind,
	model:                string,
	api_key:              string,
	base_url:             string,
	allow_local_loopback: bool,
	custom_acp_cmd:       string,
	timeout_ms:           i32,
}

Prompt_Request :: struct {
	system_prompt: string,
	messages:      []Chat_Message,
	tools:         []Tool_Def,
	max_tokens:    int,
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

destroy_stream_event :: proc(ev: ^Stream_Event, alloc := context.allocator) {
	if ev == nil { return }
	free_str(&ev.text, alloc)
	destroy_tool_call(&ev.tool_call, alloc)
	free_str(&ev.action_summary, alloc)
	free_str(&ev.err_msg, alloc)
}

clone_stream_event :: proc(ev: Stream_Event, alloc := context.allocator) -> Stream_Event {
	return Stream_Event{
		kind = ev.kind,
		text = strings.clone(ev.text, alloc) if len(ev.text) > 0 else "",
		tool_call = Tool_Call{
			id                  = strings.clone(ev.tool_call.id, alloc) if len(ev.tool_call.id) > 0 else "",
			name                = strings.clone(ev.tool_call.name, alloc) if len(ev.tool_call.name) > 0 else "",
			arguments_json      = strings.clone(ev.tool_call.arguments_json, alloc) if len(ev.tool_call.arguments_json) > 0 else "",
			after_untrusted_web = ev.tool_call.after_untrusted_web,
			origin              = ev.tool_call.origin,
		},
		action_summary = strings.clone(ev.action_summary, alloc) if len(ev.action_summary) > 0 else "",
		err_msg        = strings.clone(ev.err_msg, alloc) if len(ev.err_msg) > 0 else "",
	}
}

clone_inference_config :: proc(cfg: Inference_Config, alloc := context.allocator) -> Inference_Config {
	return Inference_Config{
		provider             = cfg.provider,
		model                = strings.clone(cfg.model, alloc) if len(cfg.model) > 0 else "",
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
	sec.wipe_string(&cfg.api_key, alloc)
	free_str(&cfg.base_url, alloc)
	free_str(&cfg.custom_acp_cmd, alloc)
	cfg^ = {}
}

clone_prompt_request :: proc(req: Prompt_Request, alloc := context.allocator) -> Prompt_Request {
	out := Prompt_Request{
		system_prompt = strings.clone(req.system_prompt, alloc) if len(req.system_prompt) > 0 else "",
		max_tokens    = req.max_tokens,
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
