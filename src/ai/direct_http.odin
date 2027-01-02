package ai

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import llm "jatelo:llm"
import anthropic "jatelo:llm/anthropic"
import gemini "jatelo:llm/gemini"
import openai "jatelo:llm/openai"
import jnet "jatelo:net"
import "../sec"

@(private="package")
ANTHROPIC_MESSAGES_URL :: "https://api.anthropic.com/v1/messages"

@(private="file")
default_model_for_provider :: proc(p: Provider_Kind) -> string {
	switch p {
	case .Direct_Anthropic: return anthropic.DEFAULT_MODEL
	case .Direct_OpenAI:    return openai.DEFAULT_MODEL
	case .Direct_Gemini:    return gemini.DEFAULT_MODEL
	case .ACP_Claude, .ACP_Antigravity, .ACP_Custom:
		return ""
	}
	return ""
}

@(private="file")
truncate_utf8 :: proc(s: string, max_bytes: int) -> string {
	if len(s) <= max_bytes {
		return s
	}
	end := max_bytes
	for end > 0 && (s[end] & 0xC0) == 0x80 {
		end -= 1
	}
	return s[:end]
}

@(private="file")
redact_direct_err :: proc(raw: string, api_key: string, max_bytes: int = 400, allocator := context.temp_allocator) -> string {
	bounded := truncate_utf8(raw, 4096)
	extras: [1]string
	slice: []string = nil
	if len(api_key) > 0 {
		extras[0] = api_key
		slice = extras[:]
	}
	redacted := sec.redact_text(bounded, slice, context.temp_allocator)
	clipped := truncate_utf8(redacted, max_bytes)
	return strings.clone(clipped, allocator)
}

@(private="file")
to_llm_role :: proc(r: Message_Role) -> llm.Role {
	switch r {
	case .System:    return .System
	case .User:      return .User
	case .Assistant: return .Assistant
	case .Tool:      return .Tool
	}
	return .User
}

@(private="file")
to_llm_messages :: proc(msgs: []Chat_Message, allocator := context.temp_allocator) -> []llm.Message {
	if len(msgs) == 0 {
		return nil
	}
	out := make([]llm.Message, len(msgs), allocator)
	for m, i in msgs {
		tcs: []llm.Tool_Call = nil
		if len(m.tool_calls) > 0 {
			tcs = make([]llm.Tool_Call, len(m.tool_calls), allocator)
			for tc, j in m.tool_calls {
				tcs[j] = llm.Tool_Call{
					id             = tc.id,
					name           = tc.name,
					arguments_json = tc.arguments_json,
				}
			}
		}
		out[i] = llm.Message{
			role          = to_llm_role(m.role),
			content       = m.content,
			tool_call_id  = m.tool_call_id,
			tool_name     = m.tool_name,
			tool_calls    = tcs,
			tool_is_error = m.tool_is_error,
		}
	}
	return out
}

@(private="file")
to_llm_tools :: proc(tools: []Tool_Def, allocator := context.temp_allocator) -> []llm.Tool_Def {
	if len(tools) == 0 {
		return nil
	}
	out := make([]llm.Tool_Def, len(tools), allocator)
	for td, i in tools {
		out[i] = llm.Tool_Def{
			name              = td.name,
			description       = td.description,
			input_schema_json = td.input_schema_json,
		}
	}
	return out
}

@(private="file")
build_llm_request :: proc(
	model: string,
	req: Prompt_Request,
	msgs: []llm.Message,
	disable_tool_choice: bool,
	thinking_level: string,
	allocator := context.temp_allocator,
) -> llm.Request {
	sys_blocks: []llm.System_Block = nil
	if len(req.static_system_prompt) > 0 || len(req.volatile_system_prompt) > 0 {
		blocks := make([dynamic]llm.System_Block, 0, 2, allocator)
		if len(req.static_system_prompt) > 0 {
			append(&blocks, llm.System_Block{
				text  = req.static_system_prompt,
				cache = req.cache_enabled,
			})
		}
		if len(req.volatile_system_prompt) > 0 {
			append(&blocks, llm.System_Block{
				text  = req.volatile_system_prompt,
				cache = false,
			})
		}
		sys_blocks = blocks[:]
	}

	return llm.Request{
		model               = model,
		system_prompt       = req.system_prompt,
		system_blocks       = sys_blocks,
		messages            = msgs,
		tools               = to_llm_tools(req.tools, allocator),
		max_tokens          = req.max_tokens,
		thinking            = llm.parse_thinking_level(thinking_level),
		disable_tool_choice = disable_tool_choice,
		stream              = false,
		cache = llm.Cache_Config{
			enabled       = req.cache_enabled,
			ttl           = .Default,
			cache_key     = req.cache_key,
			cache_tools   = req.cache_enabled && len(req.tools) > 0,
			cache_history = req.cache_enabled,
		},
	}
}

@(private="package")
build_anthropic_body :: proc(
	model: string,
	req: Prompt_Request,
	disable_tool_choice := false,
	allocator := context.temp_allocator,
	thinking_level := "",
) -> string {
	msgs := to_llm_messages(req.messages, context.temp_allocator)
	llm_req := build_llm_request(model, req, msgs, disable_tool_choice, thinking_level, context.temp_allocator)
	return anthropic.build_request_body(model, llm_req, allocator)
}

@(private="package")
build_openai_body :: proc(
	model: string,
	req: Prompt_Request,
	disable_tool_choice := false,
	allocator := context.temp_allocator,
	thinking_level := "",
) -> string {
	msgs := to_llm_messages(req.messages, context.temp_allocator)
	llm_req := build_llm_request(model, req, msgs, disable_tool_choice, thinking_level, context.temp_allocator)
	return openai.build_request_body(model, llm_req, {}, allocator)
}

@(private="package")
build_gemini_body :: proc(
	req: Prompt_Request,
	disable_tool_choice := false,
	allocator := context.temp_allocator,
	thinking_level := "",
) -> string {
	msgs := to_llm_messages(req.messages, context.temp_allocator)
	llm_req := build_llm_request("", req, msgs, disable_tool_choice, thinking_level, context.temp_allocator)
	return gemini.build_request_body(llm_req, allocator)
}

@(private="file")
LLM_Sink_Bridge :: struct {
	sink: Event_Sink_Proc,
	user: rawptr,
}

@(private="file")
llm_sink_bridge_proc :: proc(user: rawptr, ev: llm.Stream_Event) {
	b := cast(^LLM_Sink_Bridge)user
	if b == nil || b.sink == nil {
		return
	}
	switch ev.kind {
	case .Delta:
		if len(ev.text) > 0 {
			b.sink(b.user, Stream_Event{kind = .Delta, text = ev.text})
		}
	case .Thinking_Delta:
		if len(ev.text) > 0 {
			b.sink(b.user, Stream_Event{kind = .Progress, phase_text = "Thinking...", thought_delta = ev.text})
		}
	case .Tool_Use:
		b.sink(b.user, Stream_Event{
			kind = .Tool_Use,
			tool_call = Tool_Call{
				id             = ev.tool_call.id,
				name           = ev.tool_call.name,
				arguments_json = ev.tool_call.arguments_json,
			},
		})
	case .Usage:
		b.sink(b.user, Stream_Event{kind = .Usage, usage = ev.usage})
	case .Thinking_Block, .Done, .Error:
	}
}

parse_sse_stream :: proc(provider: Provider_Kind, body: string, sink: Event_Sink_Proc, sink_user: rawptr) -> bool {
	if sink == nil || len(strings.trim_space(body)) == 0 {
		return false
	}
	bridge := LLM_Sink_Bridge{sink = sink, user = sink_user}
	resp: llm.Response
	ok := false
	switch provider {
	case .Direct_Anthropic:
		resp, ok = anthropic.parse_sse_stream(body, llm_sink_bridge_proc, &bridge, context.temp_allocator)
	case .Direct_OpenAI:
		resp, ok = openai.parse_sse_stream(body, llm_sink_bridge_proc, &bridge, context.temp_allocator)
	case .Direct_Gemini:
		resp, ok = gemini.parse_sse_stream(body, llm_sink_bridge_proc, &bridge, context.temp_allocator)
	case .ACP_Claude, .ACP_Antigravity, .ACP_Custom:
		return false
	}
	llm.response_destroy(&resp)
	return ok
}

@(private="file")
append_tool_error :: proc(history: ^[dynamic]llm.Message, tc: llm.Tool_Call, reason: string, allocator: mem.Allocator) {
	append(history, llm.Message{
		role          = .Tool,
		content       = wrap_untrusted_web_data(reason, tc.name, allocator),
		tool_call_id  = strings.clone(tc.id, allocator),
		tool_name     = strings.clone(tc.name, allocator),
		tool_is_error = true,
	})
}

direct_run_prompt_with_tools :: proc(
	cfg: Inference_Config,
	req: Prompt_Request,
	transport: jnet.Transport,
	cancel_flag: ^bool,
	sink: Event_Sink_Proc,
	sink_user: rawptr,
	tool_executor: Tool_Executor = {},
	max_tool_rounds: int = DEFAULT_MAX_TOOL_ROUNDS,
	resolver: DNS_Resolver_Proc = nil,
	resolver_user: rawptr = nil,
) {
	if sink == nil {
		return
	}
	if cancel_flag != nil && sync.atomic_load(cancel_flag) {
		sink(sink_user, Stream_Event{kind = .Done})
		return
	}

	model := strings.trim_space(cfg.model)
	if len(model) == 0 {
		model = default_model_for_provider(cfg.provider)
	}
	if !validate_model_id(model) {
		sink(sink_user, Stream_Event{kind = .Error, err_msg = "Invalid model identifier"})
		return
	}

	openai_base := ""
	switch cfg.provider {
	case .Direct_Anthropic:
		if len(cfg.api_key) == 0 {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "Anthropic API key is required"})
			return
		}
	case .Direct_OpenAI:
		base := strings.trim_space(cfg.base_url)
		if len(base) > 0 {
			ge, gm := validate_endpoint_url(base, cfg.allow_local_loopback, resolver, resolver_user)
			if ge != .None {
				sink(sink_user, Stream_Event{kind = .Error, err_msg = gm})
				return
			}
			openai_base = base
		} else if len(cfg.api_key) == 0 {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "OpenAI API key is required for api.openai.com"})
			return
		}
	case .Direct_Gemini:
		if len(cfg.api_key) == 0 {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "Google Gemini API key is required"})
			return
		}
		if !gemini.validate_gemini_model_id(model) {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "Invalid Gemini model identifier"})
			return
		}
	case .ACP_Claude, .ACP_Antigravity, .ACP_Custom:
		sink(sink_user, Stream_Event{kind = .Error, err_msg = "ACP provider cannot use Direct HTTPS transport"})
		return
	}

	eff_rounds := 0
	if tool_executor.execute != nil {
		eff_rounds = max_tool_rounds if max_tool_rounds > 0 else DEFAULT_MAX_TOOL_ROUNDS
		if eff_rounds > 8 {
			eff_rounds = 8
		}
	}

	history := make([dynamic]llm.Message, 0, len(req.messages) + 8, context.allocator)
	defer {
		for &m in history {
			llm.message_destroy(&m, context.allocator)
		}
		delete(history)
	}
	init_msgs := to_llm_messages(req.messages, context.temp_allocator)
	for m in init_msgs {
		append(&history, llm.message_clone(m, context.allocator))
	}

	bridge := LLM_Sink_Bridge{sink = sink, user = sink_user}
	total_tool_calls := 0
	mutations_used := 0
	memory_writes_used := 0
	saw_untrusted_web := false

	for round := 0; round <= eff_rounds; round += 1 {
		if cancel_flag != nil && sync.atomic_load(cancel_flag) {
			sink(sink_user, Stream_Event{kind = .Done})
			return
		}

		is_final_synth := tool_executor.execute != nil && round >= eff_rounds
		llm_req := build_llm_request(model, req, history[:], is_final_synth, cfg.thinking_level, context.temp_allocator)
		sink(sink_user, Stream_Event{kind = .Progress, phase_text = "Thinking..."})

		resp: llm.Response
		switch cfg.provider {
		case .Direct_Anthropic:
			resp = anthropic.send(
				anthropic.Config{
					api_key    = cfg.api_key,
					base_url   = "",
					timeout_ms = cfg.timeout_ms,
					transport  = transport,
				},
				llm_req,
				cancel_flag,
				llm_sink_bridge_proc,
				&bridge,
				context.allocator,
			)
		case .Direct_OpenAI:
			resp = openai.send(
				openai.Config{
					api_key    = cfg.api_key,
					base_url   = openai_base,
					timeout_ms = cfg.timeout_ms,
					transport  = transport,
				},
				llm_req,
				cancel_flag,
				llm_sink_bridge_proc,
				&bridge,
				context.allocator,
			)
		case .Direct_Gemini:
			resp = gemini.send(
				gemini.Config{
					api_key    = cfg.api_key,
					base_url   = "",
					timeout_ms = cfg.timeout_ms,
					transport  = transport,
				},
				llm_req,
				cancel_flag,
				llm_sink_bridge_proc,
				&bridge,
				context.allocator,
			)
		case .ACP_Claude, .ACP_Antigravity, .ACP_Custom:
			return
		}

		if resp.err_kind == .Cancelled {
			llm.response_destroy(&resp)
			sink(sink_user, Stream_Event{kind = .Done})
			return
		}
		if resp.err_kind != .None {
			raw_err := resp.err_msg if len(resp.err_msg) > 0 else "Model request failed"
			red := redact_direct_err(raw_err, cfg.api_key, 400, context.temp_allocator)
			llm.response_destroy(&resp)
			sink(sink_user, Stream_Event{kind = .Error, err_msg = red})
			return
		}

		if tool_executor.execute == nil || len(resp.tool_calls) == 0 || round >= eff_rounds {
			llm.response_destroy(&resp)
			sink(sink_user, Stream_Event{kind = .Done})
			return
		}

		asst_msg := llm.message_clone(
			llm.Message{
				role            = .Assistant,
				content         = resp.text,
				tool_calls      = resp.tool_calls,
				thinking_blocks = resp.thinking_blocks,
			},
			context.allocator,
		)
		tcs_slice := asst_msg.tool_calls
		llm.response_destroy(&resp)
		append(&history, asst_msg)

		for tc, tc_idx in tcs_slice {
			if cancel_flag != nil && sync.atomic_load(cancel_flag) {
				sink(sink_user, Stream_Event{kind = .Done})
				return
			}
			if tc_idx >= MAX_TOOL_CALLS_PER_ROUND || total_tool_calls >= MAX_TOTAL_TOOL_CALLS {
				append_tool_error(&history, tc, "Tool call skipped: per-turn or session tool limit reached", context.allocator)
				continue
			}
			eff_tc := Tool_Call{
				id                  = tc.id,
				name                = tc.name,
				arguments_json      = tc.arguments_json,
				after_untrusted_web = saw_untrusted_web,
				origin              = .Direct,
			}
			if is_untrusted_web_tool(tc.name) {
				saw_untrusted_web = true
			}
			if tc.name == "record_discovery_memory" {
				if memory_writes_used >= MAX_DISCOVERY_MEMORY_WRITES_PER_TURN {
					append_tool_error(&history, tc, "Discovery memory write skipped: maximum 16 writes per turn reached", context.allocator)
					continue
				}
				memory_writes_used += 1
			} else if is_mutation_tool(tc.name) {
				if mutations_used >= MAX_MUTATIONS_PER_TURN {
					append_tool_error(&history, tc, "Mutation skipped: maximum 8 mutations per turn reached", context.allocator)
					continue
				}
				mutations_used += 1
			}
			total_tool_calls += 1
			sink(sink_user, Stream_Event{
				kind       = .Progress,
				phase_text = fmt.tprintf("Running %s...", tc.name),
			})
			tr := tool_executor.execute(tool_executor.user, eff_tc, cancel_flag, context.allocator)
			if len(tr.action_summary) > 0 {
				sink(sink_user, Stream_Event{
					kind           = .Tool_Use,
					tool_call      = eff_tc,
					action_summary = tr.action_summary,
				})
			}
			wrapped := wrap_untrusted_web_data(tr.content, tc.name, context.allocator)
			call_id := tr.tool_call_id if len(tr.tool_call_id) > 0 else tc.id
			append(&history, llm.Message{
				role          = .Tool,
				content       = wrapped,
				tool_call_id  = strings.clone(call_id, context.allocator),
				tool_name     = strings.clone(tc.name, context.allocator),
				tool_is_error = tr.is_error,
			})
			destroy_tool_result(&tr, context.allocator)
		}
	}

	sink(sink_user, Stream_Event{kind = .Done})
}

direct_run_prompt :: proc(
	cfg: Inference_Config,
	req: Prompt_Request,
	transport: jnet.Transport,
	cancel_flag: ^bool,
	sink: Event_Sink_Proc,
	sink_user: rawptr,
	resolver: DNS_Resolver_Proc = nil,
	resolver_user: rawptr = nil,
) {
	direct_run_prompt_with_tools(cfg, req, transport, cancel_flag, sink, sink_user, {}, 0, resolver, resolver_user)
}

direct_test_connection :: proc(
	cfg: Inference_Config,
	transport: jnet.Transport,
	cancel_flag: ^bool,
	resolver: DNS_Resolver_Proc = nil,
	resolver_user: rawptr = nil,
	allocator := context.allocator,
) -> (bool, string) {
	eff_timeout := cfg.timeout_ms if cfg.timeout_ms > 0 else llm.DEFAULT_CONTROL_TIMEOUT_MS
	res: llm.List_Models_Result
	switch cfg.provider {
	case .Direct_Anthropic:
		res = anthropic.list_models(
			anthropic.Config{
				api_key    = cfg.api_key,
				base_url   = "",
				timeout_ms = eff_timeout,
				transport  = transport,
			},
			cancel_flag,
			context.allocator,
		)
	case .Direct_OpenAI:
		base := strings.trim_space(cfg.base_url)
		if len(base) > 0 {
			ge, gm := validate_endpoint_url(base, cfg.allow_local_loopback, resolver, resolver_user)
			if ge != .None {
				return false, strings.clone(gm, allocator)
			}
		}
		res = openai.list_models(
			openai.Config{
				api_key    = cfg.api_key,
				base_url   = base,
				timeout_ms = eff_timeout,
				transport  = transport,
			},
			cancel_flag,
			context.allocator,
		)
	case .Direct_Gemini:
		res = gemini.list_models(
			gemini.Config{
				api_key    = cfg.api_key,
				base_url   = "",
				timeout_ms = eff_timeout,
				transport  = transport,
			},
			cancel_flag,
			context.allocator,
		)
	case .ACP_Claude, .ACP_Antigravity, .ACP_Custom:
		return false, strings.clone("Use ACP connection test for ACP providers", allocator)
	}
	defer llm.list_models_result_destroy(&res)

	if res.err_kind == .Cancelled {
		return false, strings.clone("Connection test cancelled", allocator)
	}
	if res.err_kind != .None {
		raw_err := res.err_msg if len(res.err_msg) > 0 else "Network connection failed"
		return false, redact_direct_err(raw_err, cfg.api_key, 200, allocator)
	}
	return true, strings.clone(fmt.tprintf("Connected to %s", provider_display_name(cfg.provider)), allocator)
}
