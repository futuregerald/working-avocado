package ai

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import jnet "jatelo:net"
import "../sec"

@(private="package")
ANTHROPIC_MESSAGES_URL :: "https://api.anthropic.com/v1/messages"

@(private="file")
ANTHROPIC_MODELS_URL :: "https://api.anthropic.com/v1/models"

@(private="file")
OPENAI_CHAT_URL :: "https://api.openai.com/v1/chat/completions"

@(private="file")
OPENAI_MODELS_URL :: "https://api.openai.com/v1/models"

@(private="file")
GEMINI_MODELS_URL :: "https://generativelanguage.googleapis.com/v1beta/models"

@(private="file")
default_model_for_provider :: proc(p: Provider_Kind) -> string {
	switch p {
	case .Direct_Anthropic: return "claude-sonnet-4-20250514"
	case .Direct_OpenAI:    return "gpt-4o-mini"
	case .Direct_Gemini:    return "gemini-2.5-flash"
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
read_nullable_json_str :: proc(sc: ^jnet.JSON_Scanner, allocator: mem.Allocator) -> (string, bool) {
	b, ok := jnet.json_peek_byte(sc)
	if !ok {
		return "", false
	}
	if b == '"' {
		return jnet.json_read_string(sc, allocator)
	}
	_ = jnet.json_skip_value(sc)
	return "", false
}

@(private="file")
safe_json_object_literal :: proc(raw: string) -> string {
	trimmed := strings.trim_space(raw)
	if len(trimmed) >= 2 && trimmed[0] == '{' && trimmed[len(trimmed) - 1] == '}' {
		sc := jnet.json_scanner_init(trimmed)
		if jnet.json_skip_value(&sc) && jnet.json_at_end(&sc) {
			return trimmed
		}
	}
	return "{}"
}

@(private="file")
anthropic_thinking_budget :: proc(thinking_level: string) -> (int, bool) {
	switch strings.to_lower(strings.trim_space(thinking_level), context.temp_allocator) {
	case "low":    return 2048, true
	case "medium": return 4096, true
	case "high":   return 8192, true
	case "xhigh":  return 16384, true
	}
	return 0, false
}

@(private="file")
openai_reasoning_effort :: proc(thinking_level: string) -> (string, bool) {
	switch strings.to_lower(strings.trim_space(thinking_level), context.temp_allocator) {
	case "low":    return "low", true
	case "medium": return "medium", true
	case "high":   return "high", true
	case "xhigh":  return "high", true
	}
	return "", false
}

@(private="file")
gemini_thinking_budget :: proc(thinking_level: string) -> (int, bool) {
	switch strings.to_lower(strings.trim_space(thinking_level), context.temp_allocator) {
	case "off":    return 0, true
	case "low":    return 1024, true
	case "medium": return 4096, true
	case "high":   return 8192, true
	case "xhigh":  return 16384, true
	}
	return 0, false
}

@(private="file")
messages_have_tool_round :: proc(msgs: []Chat_Message) -> bool {
	for m in msgs {
		if m.role == .Tool || (m.role == .Assistant && len(m.tool_calls) > 0) {
			return true
		}
	}
	return false
}

@(private="package")
build_anthropic_body :: proc(
	model: string,
	req: Prompt_Request,
	disable_tool_choice := false,
	allocator := context.temp_allocator,
	thinking_level := "",
) -> string {
	max_toks := req.max_tokens if req.max_tokens > 0 else 2048
	budget, has_thinking := anthropic_thinking_budget(thinking_level)
	if has_thinking && messages_have_tool_round(req.messages) {
		has_thinking = false
	}
	if has_thinking {
		if budget < 1024 {
			budget = 1024
		}
		if max_toks < budget + 1024 {
			max_toks = budget + 1024
		}
	}
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(req.system_prompt) + 512, allocator)
	strings.write_string(&sb, `{"model":`)
	jnet.json_append_escaped(&sb, model)
	fmt.sbprintf(&sb, `,"max_tokens":%d`, max_toks)
	if has_thinking {
		strings.write_string(&sb, `,"thinking":{"type":"enabled","budget_tokens":`)
		strings.write_int(&sb, budget)
		strings.write_byte(&sb, '}')
	}
	if len(req.system_prompt) > 0 {
		strings.write_string(&sb, `,"system":`)
		jnet.json_append_escaped(&sb, req.system_prompt)
	}
	strings.write_string(&sb, `,"messages":[`)
	wrote := 0
	i := 0
	for i < len(req.messages) {
		m := req.messages[i]
		if m.role == .System {
			i += 1
			continue
		}
		if wrote > 0 {
			strings.write_byte(&sb, ',')
		}
		if m.role == .Tool {
			strings.write_string(&sb, `{"role":"user","content":[`)
			t_wrote := 0
			for i < len(req.messages) && req.messages[i].role == .Tool {
				tm := req.messages[i]
				if t_wrote > 0 { strings.write_byte(&sb, ',') }
				strings.write_string(&sb, `{"type":"tool_result","tool_use_id":`)
				jnet.json_append_escaped(&sb, tm.tool_call_id)
				strings.write_string(&sb, `,"content":`)
				jnet.json_append_escaped(&sb, tm.content)
				if tm.tool_is_error {
					strings.write_string(&sb, `,"is_error":true`)
				}
				strings.write_byte(&sb, '}')
				t_wrote += 1
				i += 1
			}
			strings.write_string(&sb, `]}`)
			wrote += 1
			continue
		}
		if m.role == .Assistant && len(m.tool_calls) > 0 {
			strings.write_string(&sb, `{"role":"assistant","content":[`)
			b_wrote := 0
			if len(m.content) > 0 {
				strings.write_string(&sb, `{"type":"text","text":`)
				jnet.json_append_escaped(&sb, m.content)
				strings.write_byte(&sb, '}')
				b_wrote += 1
			}
			for tc in m.tool_calls {
				if b_wrote > 0 { strings.write_byte(&sb, ',') }
				strings.write_string(&sb, `{"type":"tool_use","id":`)
				jnet.json_append_escaped(&sb, tc.id)
				strings.write_string(&sb, `,"name":`)
				jnet.json_append_escaped(&sb, tc.name)
				strings.write_string(&sb, `,"input":`)
				strings.write_string(&sb, safe_json_object_literal(tc.arguments_json))
				strings.write_byte(&sb, '}')
				b_wrote += 1
			}
			strings.write_string(&sb, `]}`)
			wrote += 1
			i += 1
			continue
		}
		role_str := "assistant" if m.role == .Assistant else "user"
		strings.write_string(&sb, `{"role":`)
		jnet.json_append_escaped(&sb, role_str)
		strings.write_string(&sb, `,"content":`)
		jnet.json_append_escaped(&sb, m.content)
		strings.write_byte(&sb, '}')
		wrote += 1
		i += 1
	}
	strings.write_byte(&sb, ']')
	if len(req.tools) > 0 {
		strings.write_string(&sb, `,"tools":[`)
		for td, ti in req.tools {
			if ti > 0 { strings.write_byte(&sb, ',') }
			strings.write_string(&sb, `{"name":`)
			jnet.json_append_escaped(&sb, td.name)
			strings.write_string(&sb, `,"description":`)
			jnet.json_append_escaped(&sb, td.description)
			strings.write_string(&sb, `,"input_schema":`)
			strings.write_string(&sb, td.input_schema_json if len(td.input_schema_json) > 0 else `{"type":"object","properties":{}}`)
			strings.write_byte(&sb, '}')
		}
		strings.write_byte(&sb, ']')
		if disable_tool_choice {
			strings.write_string(&sb, `,"tool_choice":{"type":"none"}`)
		}
	}
	strings.write_byte(&sb, '}')
	return strings.to_string(sb)
}

@(private="package")
build_openai_body :: proc(
	model: string,
	req: Prompt_Request,
	disable_tool_choice := false,
	allocator := context.temp_allocator,
	thinking_level := "",
) -> string {
	effort, has_effort := openai_reasoning_effort(thinking_level)
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(req.system_prompt) + 512, allocator)
	strings.write_string(&sb, `{"model":`)
	jnet.json_append_escaped(&sb, model)
	if has_effort {
		strings.write_string(&sb, `,"reasoning_effort":`)
		jnet.json_append_escaped(&sb, effort)
		if req.max_tokens > 0 {
			fmt.sbprintf(&sb, `,"max_completion_tokens":%d`, req.max_tokens)
		}
	} else if req.max_tokens > 0 {
		fmt.sbprintf(&sb, `,"max_tokens":%d`, req.max_tokens)
	}
	strings.write_string(&sb, `,"messages":[`)
	wrote := 0
	if len(req.system_prompt) > 0 {
		strings.write_string(&sb, `{"role":"system","content":`)
		jnet.json_append_escaped(&sb, req.system_prompt)
		strings.write_byte(&sb, '}')
		wrote += 1
	}
	for m in req.messages {
		if wrote > 0 { strings.write_byte(&sb, ',') }
		role_str := "user"
		switch m.role {
		case .System:    role_str = "system"
		case .User:      role_str = "user"
		case .Assistant: role_str = "assistant"
		case .Tool:      role_str = "tool"
		}
		strings.write_string(&sb, `{"role":`)
		jnet.json_append_escaped(&sb, role_str)
		strings.write_string(&sb, `,"content":`)
		jnet.json_append_escaped(&sb, m.content)
		if m.role == .Assistant && len(m.tool_calls) > 0 {
			strings.write_string(&sb, `,"tool_calls":[`)
			for tc, ti in m.tool_calls {
				if ti > 0 { strings.write_byte(&sb, ',') }
				strings.write_string(&sb, `{"id":`)
				jnet.json_append_escaped(&sb, tc.id)
				strings.write_string(&sb, `,"type":"function","function":{"name":`)
				jnet.json_append_escaped(&sb, tc.name)
				strings.write_string(&sb, `,"arguments":`)
				jnet.json_append_escaped(&sb, tc.arguments_json if len(strings.trim_space(tc.arguments_json)) > 0 else "{}")
				strings.write_string(&sb, `}}`)
			}
			strings.write_byte(&sb, ']')
		}
		if m.role == .Tool && len(m.tool_call_id) > 0 {
			strings.write_string(&sb, `,"tool_call_id":`)
			jnet.json_append_escaped(&sb, m.tool_call_id)
		}
		strings.write_byte(&sb, '}')
		wrote += 1
	}
	strings.write_byte(&sb, ']')
	if len(req.tools) > 0 {
		strings.write_string(&sb, `,"tools":[`)
		for td, ti in req.tools {
			if ti > 0 { strings.write_byte(&sb, ',') }
			strings.write_string(&sb, `{"type":"function","function":{"name":`)
			jnet.json_append_escaped(&sb, td.name)
			strings.write_string(&sb, `,"description":`)
			jnet.json_append_escaped(&sb, td.description)
			strings.write_string(&sb, `,"parameters":`)
			strings.write_string(&sb, td.input_schema_json if len(td.input_schema_json) > 0 else `{"type":"object","properties":{}}`)
			strings.write_string(&sb, `}}`)
		}
		strings.write_byte(&sb, ']')
		if disable_tool_choice {
			strings.write_string(&sb, `,"tool_choice":"none"`)
		}
	}
	strings.write_byte(&sb, '}')
	return strings.to_string(sb)
}

@(private="package")
build_gemini_body :: proc(
	req: Prompt_Request,
	disable_tool_choice := false,
	allocator := context.temp_allocator,
	thinking_level := "",
) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(req.system_prompt) + 512, allocator)
	strings.write_byte(&sb, '{')
	has_prev := false
	if len(req.system_prompt) > 0 {
		strings.write_string(&sb, `"systemInstruction":{"parts":[{"text":`)
		jnet.json_append_escaped(&sb, req.system_prompt)
		strings.write_string(&sb, `}]}`)
		has_prev = true
	}
	if has_prev { strings.write_byte(&sb, ',') }
	strings.write_string(&sb, `"contents":[`)
	wrote := 0
	i := 0
	for i < len(req.messages) {
		m := req.messages[i]
		if m.role == .System {
			i += 1
			continue
		}
		if wrote > 0 { strings.write_byte(&sb, ',') }
		if m.role == .Tool {
			strings.write_string(&sb, `{"role":"user","parts":[`)
			t_wrote := 0
			for i < len(req.messages) && req.messages[i].role == .Tool {
				tm := req.messages[i]
				if t_wrote > 0 { strings.write_byte(&sb, ',') }
				fn_name := tm.tool_name if len(tm.tool_name) > 0 else tm.tool_call_id
				strings.write_string(&sb, `{"functionResponse":{"name":`)
				jnet.json_append_escaped(&sb, fn_name)
				strings.write_string(&sb, `,"response":{"result":`)
				jnet.json_append_escaped(&sb, tm.content)
				strings.write_string(&sb, `,"is_error":`)
				strings.write_string(&sb, "true" if tm.tool_is_error else "false")
				strings.write_string(&sb, `}}}`)
				t_wrote += 1
				i += 1
			}
			strings.write_string(&sb, `]}`)
			wrote += 1
			continue
		}
		if m.role == .Assistant && len(m.tool_calls) > 0 {
			strings.write_string(&sb, `{"role":"model","parts":[`)
			p_wrote := 0
			if len(m.content) > 0 {
				strings.write_string(&sb, `{"text":`)
				jnet.json_append_escaped(&sb, m.content)
				strings.write_byte(&sb, '}')
				p_wrote += 1
			}
			for tc in m.tool_calls {
				if p_wrote > 0 { strings.write_byte(&sb, ',') }
				strings.write_string(&sb, `{"functionCall":{"name":`)
				jnet.json_append_escaped(&sb, tc.name)
				strings.write_string(&sb, `,"args":`)
				strings.write_string(&sb, safe_json_object_literal(tc.arguments_json))
				strings.write_string(&sb, `}}`)
				p_wrote += 1
			}
			strings.write_string(&sb, `]}`)
			wrote += 1
			i += 1
			continue
		}
		role_str := "model" if m.role == .Assistant else "user"
		strings.write_string(&sb, `{"role":`)
		jnet.json_append_escaped(&sb, role_str)
		strings.write_string(&sb, `,"parts":[{"text":`)
		jnet.json_append_escaped(&sb, m.content)
		strings.write_string(&sb, `}]}`)
		wrote += 1
		i += 1
	}
	strings.write_byte(&sb, ']')
	if len(req.tools) > 0 {
		strings.write_string(&sb, `,"tools":[{"functionDeclarations":[`)
		for td, ti in req.tools {
			if ti > 0 { strings.write_byte(&sb, ',') }
			strings.write_string(&sb, `{"name":`)
			jnet.json_append_escaped(&sb, td.name)
			strings.write_string(&sb, `,"description":`)
			jnet.json_append_escaped(&sb, td.description)
			strings.write_string(&sb, `,"parameters":`)
			strings.write_string(&sb, td.input_schema_json if len(td.input_schema_json) > 0 else `{"type":"object","properties":{}}`)
			strings.write_byte(&sb, '}')
		}
		strings.write_string(&sb, `]}]`)
		if disable_tool_choice {
			strings.write_string(&sb, `,"toolConfig":{"functionCallingConfig":{"mode":"NONE"}}`)
		}
	}
	gem_budget, has_gem_budget := gemini_thinking_budget(thinking_level)
	if req.max_tokens > 0 || has_gem_budget {
		strings.write_string(&sb, `,"generationConfig":{`)
		wrote_gc := false
		if req.max_tokens > 0 {
			strings.write_string(&sb, `"maxOutputTokens":`)
			strings.write_int(&sb, req.max_tokens)
			wrote_gc = true
		}
		if has_gem_budget {
			if wrote_gc { strings.write_byte(&sb, ',') }
			strings.write_string(&sb, `"thinkingConfig":{"thinkingBudget":`)
			strings.write_int(&sb, gem_budget)
			strings.write_byte(&sb, '}')
		}
		strings.write_byte(&sb, '}')
	}
	strings.write_byte(&sb, '}')
	return strings.to_string(sb)
}

@(private="file")
capture_raw_json :: proc(sc: ^jnet.JSON_Scanner, allocator: mem.Allocator) -> (string, bool) {
	jnet.json_skip_ws(sc)
	start := sc.pos
	if !jnet.json_skip_value(sc) {
		return "", false
	}
	if sc.pos <= start || sc.pos > len(sc.src) {
		return "", false
	}
	return strings.clone(sc.src[start:sc.pos], allocator), true
}

@(private="file")
parse_anthropic_json_payload :: proc(payload: string, sink: Event_Sink_Proc, sink_user: rawptr) -> bool {
	sc := jnet.json_scanner_init(payload)
	if !jnet.json_expect_byte(&sc, '{') {
		return false
	}
	emitted := false
	first := true
	for {
		key, ok := jnet.json_object_next(&sc, &first, context.temp_allocator)
		if !ok { break }
		switch key {
		case "delta":
			b, pb_ok := jnet.json_peek_byte(&sc)
			if pb_ok && b == '{' && jnet.json_expect_byte(&sc, '{') {
				dfirst := true
				for {
					dk, dok := jnet.json_object_next(&sc, &dfirst, context.temp_allocator)
					if !dok { break }
					if dk == "text" {
						if txt, tok := jnet.json_read_string(&sc, context.temp_allocator); tok && len(txt) > 0 {
							sink(sink_user, Stream_Event{kind = .Delta, text = txt})
							emitted = true
						}
					} else if dk == "thinking" {
						if txt, tok := jnet.json_read_string(&sc, context.temp_allocator); tok && len(txt) > 0 {
							sink(sink_user, Stream_Event{kind = .Progress, phase_text = "Thinking...", thought_delta = txt})
							emitted = true
						}
					} else {
						_ = jnet.json_skip_value(&sc)
					}
				}
			} else {
				_ = jnet.json_skip_value(&sc)
			}
		case "content":
			b, pb_ok := jnet.json_peek_byte(&sc)
			if pb_ok && b == '[' && jnet.json_expect_byte(&sc, '[') {
				afirst := true
				for jnet.json_array_next(&sc, &afirst) {
					if !jnet.json_expect_byte(&sc, '{') {
						_ = jnet.json_skip_value(&sc)
						continue
					}
					blk_type := ""
					blk_text := ""
					blk_thinking := ""
					tc_id := ""
					tc_name := ""
					tc_input := ""
					bfirst := true
					for {
						bk, bok := jnet.json_object_next(&sc, &bfirst, context.temp_allocator)
						if !bok { break }
						switch bk {
						case "type":
							if v, vok := jnet.json_read_string(&sc, context.temp_allocator); vok { blk_type = v }
						case "text":
							if v, vok := jnet.json_read_string(&sc, context.temp_allocator); vok { blk_text = v }
						case "thinking":
							if v, vok := jnet.json_read_string(&sc, context.temp_allocator); vok { blk_thinking = v }
						case "id":
							if v, vok := jnet.json_read_string(&sc, context.temp_allocator); vok { tc_id = v }
						case "name":
							if v, vok := jnet.json_read_string(&sc, context.temp_allocator); vok { tc_name = v }
						case "input":
							if v, vok := capture_raw_json(&sc, context.temp_allocator); vok { tc_input = v }
						case:
							_ = jnet.json_skip_value(&sc)
						}
					}
					if blk_type == "text" && len(blk_text) > 0 {
						sink(sink_user, Stream_Event{kind = .Delta, text = blk_text})
						emitted = true
					} else if blk_type == "thinking" && len(blk_thinking) > 0 {
						sink(sink_user, Stream_Event{kind = .Progress, phase_text = "Thinking...", thought_delta = blk_thinking})
						emitted = true
					} else if blk_type == "tool_use" && len(tc_name) > 0 {
						sink(sink_user, Stream_Event{
							kind      = .Tool_Use,
							tool_call = Tool_Call{id = tc_id, name = tc_name, arguments_json = tc_input},
						})
						emitted = true
					}
				}
			} else {
				_ = jnet.json_skip_value(&sc)
			}
		case:
			_ = jnet.json_skip_value(&sc)
		}
	}
	return emitted || !sc.err
}

@(private="file")
parse_openai_tool_calls_array :: proc(sc: ^jnet.JSON_Scanner, sink: Event_Sink_Proc, sink_user: rawptr) -> bool {
	emitted := false
	b0, ok0 := jnet.json_peek_byte(sc)
	if !ok0 || b0 != '[' {
		_ = jnet.json_skip_value(sc)
		return false
	}
	if !jnet.json_expect_byte(sc, '[') {
		return false
	}
	afirst := true
	for jnet.json_array_next(sc, &afirst) {
		b_el, ok_el := jnet.json_peek_byte(sc)
		if !ok_el || b_el != '{' {
			_ = jnet.json_skip_value(sc)
			continue
		}
		if !jnet.json_expect_byte(sc, '{') {
			continue
		}
		tc_id := ""
		fn_name := ""
		fn_args := ""
		tfirst := true
		for {
			tk, tok := jnet.json_object_next(sc, &tfirst, context.temp_allocator)
			if !tok { break }
			switch tk {
			case "id":
				if v, vok := read_nullable_json_str(sc, context.temp_allocator); vok { tc_id = v }
			case "function":
				b, pb_ok := jnet.json_peek_byte(sc)
				if pb_ok && b == '{' && jnet.json_expect_byte(sc, '{') {
					ffirst := true
					for {
						fk, fok := jnet.json_object_next(sc, &ffirst, context.temp_allocator)
						if !fok { break }
						if fk == "name" {
							if v, vok := read_nullable_json_str(sc, context.temp_allocator); vok { fn_name = v }
						} else if fk == "arguments" {
							if v, vok := read_nullable_json_str(sc, context.temp_allocator); vok { fn_args = v }
						} else {
							_ = jnet.json_skip_value(sc)
						}
					}
				} else {
					_ = jnet.json_skip_value(sc)
				}
			case:
				_ = jnet.json_skip_value(sc)
			}
		}
		if len(fn_name) > 0 {
			sink(sink_user, Stream_Event{
				kind      = .Tool_Use,
				tool_call = Tool_Call{id = tc_id, name = fn_name, arguments_json = fn_args},
			})
			emitted = true
		}
	}
	return emitted
}

@(private="file")
parse_openai_msg_or_delta :: proc(sc: ^jnet.JSON_Scanner, sink: Event_Sink_Proc, sink_user: rawptr) -> bool {
	if !jnet.json_expect_byte(sc, '{') {
		_ = jnet.json_skip_value(sc)
		return false
	}
	emitted := false
	first := true
	for {
		key, ok := jnet.json_object_next(sc, &first, context.temp_allocator)
		if !ok { break }
		switch key {
		case "content":
			b, pb_ok := jnet.json_peek_byte(sc)
			if pb_ok && b == '"' {
				if txt, tok := jnet.json_read_string(sc, context.temp_allocator); tok && len(txt) > 0 {
					sink(sink_user, Stream_Event{kind = .Delta, text = txt})
					emitted = true
				}
			} else {
				_ = jnet.json_skip_value(sc)
			}
		case "tool_calls":
			if parse_openai_tool_calls_array(sc, sink, sink_user) {
				emitted = true
			}
		case:
			_ = jnet.json_skip_value(sc)
		}
	}
	return emitted
}

@(private="file")
parse_openai_json_payload :: proc(payload: string, sink: Event_Sink_Proc, sink_user: rawptr) -> bool {
	sc := jnet.json_scanner_init(payload)
	if !jnet.json_expect_byte(&sc, '{') {
		return false
	}
	emitted := false
	first := true
	for {
		key, ok := jnet.json_object_next(&sc, &first, context.temp_allocator)
		if !ok { break }
		if key == "choices" {
			b, pb_ok := jnet.json_peek_byte(&sc)
			if pb_ok && b == '[' && jnet.json_expect_byte(&sc, '[') {
				afirst := true
				for jnet.json_array_next(&sc, &afirst) {
					if !jnet.json_expect_byte(&sc, '{') {
						_ = jnet.json_skip_value(&sc)
						continue
					}
					cfirst := true
					for {
						ck, cok := jnet.json_object_next(&sc, &cfirst, context.temp_allocator)
						if !cok { break }
						if ck == "delta" || ck == "message" {
							if parse_openai_msg_or_delta(&sc, sink, sink_user) {
								emitted = true
							}
						} else {
							_ = jnet.json_skip_value(&sc)
						}
					}
				}
			} else {
				_ = jnet.json_skip_value(&sc)
			}
		} else {
			_ = jnet.json_skip_value(&sc)
		}
	}
	return emitted || !sc.err
}

@(private="file")
parse_gemini_json_payload :: proc(payload: string, sink: Event_Sink_Proc, sink_user: rawptr) -> bool {
	sc := jnet.json_scanner_init(payload)
	if !jnet.json_expect_byte(&sc, '{') {
		return false
	}
	emitted := false
	first := true
	for {
		key, ok := jnet.json_object_next(&sc, &first, context.temp_allocator)
		if !ok { break }
		if key == "candidates" {
			b, pb_ok := jnet.json_peek_byte(&sc)
			if pb_ok && b == '[' && jnet.json_expect_byte(&sc, '[') {
				afirst := true
				for jnet.json_array_next(&sc, &afirst) {
					if !jnet.json_expect_byte(&sc, '{') {
						_ = jnet.json_skip_value(&sc)
						continue
					}
					cfirst := true
					for {
						ck, cok := jnet.json_object_next(&sc, &cfirst, context.temp_allocator)
						if !cok { break }
						if ck == "content" {
							cb, cpb := jnet.json_peek_byte(&sc)
							if cpb && cb == '{' && jnet.json_expect_byte(&sc, '{') {
								ctfirst := true
								for {
									ctk, ctok := jnet.json_object_next(&sc, &ctfirst, context.temp_allocator)
									if !ctok { break }
									if ctk == "parts" {
										pb, ppb := jnet.json_peek_byte(&sc)
										if ppb && pb == '[' && jnet.json_expect_byte(&sc, '[') {
											pafirst := true
											for jnet.json_array_next(&sc, &pafirst) {
												if !jnet.json_expect_byte(&sc, '{') {
													_ = jnet.json_skip_value(&sc)
													continue
												}
												part_text := ""
												part_thought := false
												part_fn_name := ""
												part_fn_args := ""
												pfirst := true
												for {
													pk, pok := jnet.json_object_next(&sc, &pfirst, context.temp_allocator)
													if !pok { break }
													if pk == "text" {
														if txt, tok := jnet.json_read_string(&sc, context.temp_allocator); tok {
															part_text = txt
														}
													} else if pk == "thought" {
														if tb, tbok := jnet.json_read_bool(&sc); tbok {
															part_thought = tb
														} else {
															_ = jnet.json_skip_value(&sc)
														}
													} else if pk == "functionCall" {
														fb, fpb := jnet.json_peek_byte(&sc)
														if fpb && fb == '{' && jnet.json_expect_byte(&sc, '{') {
															ffirst := true
															for {
																fk, fok := jnet.json_object_next(&sc, &ffirst, context.temp_allocator)
																if !fok { break }
																if fk == "name" {
																	if v, vok := jnet.json_read_string(&sc, context.temp_allocator); vok { part_fn_name = v }
																} else if fk == "args" {
																	if v, vok := capture_raw_json(&sc, context.temp_allocator); vok { part_fn_args = v }
																} else {
																	_ = jnet.json_skip_value(&sc)
																}
															}
														} else {
															_ = jnet.json_skip_value(&sc)
														}
													} else {
														_ = jnet.json_skip_value(&sc)
													}
												}
												if len(part_text) > 0 {
													if part_thought {
														sink(sink_user, Stream_Event{
															kind          = .Progress,
															phase_text    = "Thinking...",
															thought_delta = part_text,
														})
													} else {
														sink(sink_user, Stream_Event{kind = .Delta, text = part_text})
													}
													emitted = true
												}
												if len(part_fn_name) > 0 {
													sink(sink_user, Stream_Event{
														kind      = .Tool_Use,
														tool_call = Tool_Call{id = part_fn_name, name = part_fn_name, arguments_json = part_fn_args},
													})
													emitted = true
												}
											}
										} else {
											_ = jnet.json_skip_value(&sc)
										}
									} else {
										_ = jnet.json_skip_value(&sc)
									}
								}
							} else {
								_ = jnet.json_skip_value(&sc)
							}
						} else {
							_ = jnet.json_skip_value(&sc)
						}
					}
				}
			} else {
				_ = jnet.json_skip_value(&sc)
			}
		} else {
			_ = jnet.json_skip_value(&sc)
		}
	}
	return emitted || !sc.err
}

@(private="file")
parse_provider_json_payload :: proc(provider: Provider_Kind, payload: string, sink: Event_Sink_Proc, sink_user: rawptr) -> bool {
	switch provider {
	case .Direct_Anthropic:
		return parse_anthropic_json_payload(payload, sink, sink_user)
	case .Direct_OpenAI:
		return parse_openai_json_payload(payload, sink, sink_user)
	case .Direct_Gemini:
		return parse_gemini_json_payload(payload, sink, sink_user)
	case .ACP_Claude, .ACP_Antigravity, .ACP_Custom:
		return false
	}
	return false
}

parse_sse_stream :: proc(provider: Provider_Kind, body: string, sink: Event_Sink_Proc, sink_user: rawptr) -> bool {
	if sink == nil || len(strings.trim_space(body)) == 0 {
		return false
	}
	saw_sse := false
	parsed_any := false
	lines := strings.split_lines(body, context.temp_allocator)
	for ln in lines {
		t := strings.trim_space(ln)
		if !strings.has_prefix(t, "data:") {
			continue
		}
		saw_sse = true
		data_part := strings.trim_space(t[5:])
		if len(data_part) == 0 || data_part == "[DONE]" {
			continue
		}
		if parse_provider_json_payload(provider, data_part, sink, sink_user) {
			parsed_any = true
		}
	}
	if saw_sse {
		return parsed_any
	}
	return parse_provider_json_payload(provider, strings.trim_space(body), sink, sink_user)
}

@(private="file")
resolve_openai_urls :: proc(
	cfg: Inference_Config,
	resolver: DNS_Resolver_Proc,
	resolver_user: rawptr,
	allocator := context.temp_allocator,
) -> (chat_url: string, models_url: string, gerr: Guard_Error, err_msg: string) {
	base := strings.trim_space(cfg.base_url)
	if len(base) == 0 {
		return OPENAI_CHAT_URL, OPENAI_MODELS_URL, .None, ""
	}
	ge, gm := validate_endpoint_url(base, cfg.allow_local_loopback, resolver, resolver_user)
	if ge != .None {
		return "", "", ge, gm
	}
	clean := strings.trim_right(base, "/")
	if strings.has_suffix(clean, "/chat/completions") {
		prefix := clean[:len(clean) - len("/chat/completions")]
		return strings.clone(clean, allocator), strings.concatenate({prefix, "/models"}, allocator), .None, ""
	}
	return strings.concatenate({clean, "/chat/completions"}, allocator), strings.concatenate({clean, "/models"}, allocator), .None, ""
}

direct_send :: proc(
	transport: jnet.Transport,
	method: jnet.Method,
	url: string,
	headers: []jnet.Header,
	body: []u8,
	timeout_ms: i32,
	cancel_flag: ^bool,
	allocator := context.allocator,
) -> jnet.Response {
	eff_t := transport
	if eff_t.send == nil {
		eff_t = jnet.default_transport()
	}
	eff_timeout := timeout_ms if timeout_ms > 0 else i32(90_000)
	req := jnet.Request{
		method             = method,
		url                = url,
		headers            = headers,
		body               = body,
		timeout_ms         = eff_timeout,
		max_response_bytes = 4 * 1024 * 1024,
		follow_redirects   = false,
	}
	return eff_t.send(eff_t.user, req, cancel_flag, allocator)
}

@(private="file")
Round_Capture :: struct {
	text_sb:    strings.Builder,
	tool_calls: [dynamic]Tool_Call,
	outer_sink: Event_Sink_Proc,
	outer_user: rawptr,
	alloc:      mem.Allocator,
}

@(private="file")
round_capture_sink :: proc(user: rawptr, ev: Stream_Event) {
	rc := cast(^Round_Capture)user
	if rc == nil {
		return
	}
	switch ev.kind {
	case .Delta:
		if len(ev.text) > 0 {
			strings.write_string(&rc.text_sb, ev.text)
			if rc.outer_sink != nil {
				rc.outer_sink(rc.outer_user, ev)
			}
		}
	case .Tool_Use:
		append(&rc.tool_calls, Tool_Call{
			id             = strings.clone(ev.tool_call.id, rc.alloc) if len(ev.tool_call.id) > 0 else "",
			name           = strings.clone(ev.tool_call.name, rc.alloc) if len(ev.tool_call.name) > 0 else "",
			arguments_json = strings.clone(ev.tool_call.arguments_json, rc.alloc) if len(ev.tool_call.arguments_json) > 0 else "",
		})
		if rc.outer_sink != nil {
			rc.outer_sink(rc.outer_user, ev)
		}
	case .Progress, .Session_Options:
		if rc.outer_sink != nil {
			rc.outer_sink(rc.outer_user, ev)
		}
	case .Done, .Error:
	}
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

	url := ""
	headers := make([dynamic]jnet.Header, 0, 4, context.temp_allocator)
	append(&headers, jnet.Header{name = "content-type", value = "application/json"})

	switch cfg.provider {
	case .Direct_Anthropic:
		if len(cfg.api_key) == 0 {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "Anthropic API key is required"})
			return
		}
		url = ANTHROPIC_MESSAGES_URL
		append(&headers, jnet.Header{name = "x-api-key", value = cfg.api_key})
		append(&headers, jnet.Header{name = "anthropic-version", value = "2023-06-01"})
	case .Direct_OpenAI:
		chat_u, _, ge, gm := resolve_openai_urls(cfg, resolver, resolver_user, context.temp_allocator)
		if ge != .None {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = gm})
			return
		}
		if len(cfg.api_key) == 0 && len(strings.trim_space(cfg.base_url)) == 0 {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "OpenAI API key is required for api.openai.com"})
			return
		}
		url = chat_u
		if len(cfg.api_key) > 0 {
			append(&headers, jnet.Header{
				name  = "Authorization",
				value = strings.concatenate({"Bearer ", cfg.api_key}, context.temp_allocator),
			})
		}
	case .Direct_Gemini:
		if len(cfg.api_key) == 0 {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "Google Gemini API key is required"})
			return
		}
		if strings.index_byte(model, '/') >= 0 {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "Invalid Gemini model identifier"})
			return
		}
		url = strings.concatenate({
			"https://generativelanguage.googleapis.com/v1beta/models/",
			model,
			":generateContent",
		}, context.temp_allocator)
		append(&headers, jnet.Header{name = "x-goog-api-key", value = cfg.api_key})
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

	history := make([dynamic]Chat_Message, 0, len(req.messages) + 8, context.allocator)
	defer {
		for &m in history {
			destroy_chat_message(&m, context.allocator)
		}
		delete(history)
	}
	for m in req.messages {
		cloned_tcs: []Tool_Call = nil
		if len(m.tool_calls) > 0 {
			cloned_tcs = make([]Tool_Call, len(m.tool_calls), context.allocator)
			for tc, j in m.tool_calls {
				cloned_tcs[j] = Tool_Call{
					id             = strings.clone(tc.id, context.allocator) if len(tc.id) > 0 else "",
					name           = strings.clone(tc.name, context.allocator) if len(tc.name) > 0 else "",
					arguments_json = strings.clone(tc.arguments_json, context.allocator) if len(tc.arguments_json) > 0 else "",
				}
			}
		}
		append(&history, Chat_Message{
			role          = m.role,
			content       = strings.clone(m.content, context.allocator) if len(m.content) > 0 else "",
			tool_call_id  = strings.clone(m.tool_call_id, context.allocator) if len(m.tool_call_id) > 0 else "",
			tool_name     = strings.clone(m.tool_name, context.allocator) if len(m.tool_name) > 0 else "",
			tool_calls    = cloned_tcs,
			tool_is_error = m.tool_is_error,
		})
	}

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
		cur_req := Prompt_Request{
			system_prompt = req.system_prompt,
			messages      = history[:],
			tools         = req.tools,
			max_tokens    = req.max_tokens,
		}

		body_str := ""
		switch cfg.provider {
		case .Direct_Anthropic:
			body_str = build_anthropic_body(model, cur_req, is_final_synth, context.temp_allocator, cfg.thinking_level)
		case .Direct_OpenAI:
			body_str = build_openai_body(model, cur_req, is_final_synth, context.temp_allocator, cfg.thinking_level)
		case .Direct_Gemini:
			body_str = build_gemini_body(cur_req, is_final_synth, context.temp_allocator, cfg.thinking_level)
		case .ACP_Claude, .ACP_Antigravity, .ACP_Custom:
			return
		}

		sink(sink_user, Stream_Event{kind = .Progress, phase_text = "Thinking..."})

		resp := direct_send(
			transport,
			.Post,
			url,
			headers[:],
			transmute([]u8)body_str,
			cfg.timeout_ms,
			cancel_flag,
			context.allocator,
		)

		if resp.error == .Cancelled {
			jnet.response_destroy(&resp)
			sink(sink_user, Stream_Event{kind = .Done})
			return
		}
		if resp.error != .None {
			raw_err := resp.error_msg if len(resp.error_msg) > 0 else "Network request failed"
			red := redact_direct_err(raw_err, cfg.api_key, 400, context.temp_allocator)
			jnet.response_destroy(&resp)
			sink(sink_user, Stream_Event{kind = .Error, err_msg = red})
			return
		}
		if resp.status_code < 200 || resp.status_code >= 300 {
			raw_err := fmt.tprintf("HTTP %d: %s", resp.status_code, string(resp.body))
			red := redact_direct_err(raw_err, cfg.api_key, 400, context.temp_allocator)
			jnet.response_destroy(&resp)
			sink(sink_user, Stream_Event{kind = .Error, err_msg = red})
			return
		}

		if tool_executor.execute == nil {
			ok_parse := parse_sse_stream(cfg.provider, string(resp.body), sink, sink_user)
			jnet.response_destroy(&resp)
			if !ok_parse {
				sink(sink_user, Stream_Event{kind = .Error, err_msg = "Unable to parse model response payload"})
				return
			}
			sink(sink_user, Stream_Event{kind = .Done})
			return
		}

		rc := Round_Capture{
			tool_calls = make([dynamic]Tool_Call, 0, 4, context.allocator),
			outer_sink = sink,
			outer_user = sink_user,
			alloc      = context.allocator,
		}
		strings.builder_init_len_cap(&rc.text_sb, 0, 256, context.allocator)

		ok_parse := parse_sse_stream(cfg.provider, string(resp.body), round_capture_sink, &rc)
		jnet.response_destroy(&resp)

		if !ok_parse {
			strings.builder_destroy(&rc.text_sb)
			for &tc in rc.tool_calls { destroy_tool_call(&tc, context.allocator) }
			delete(rc.tool_calls)
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "Unable to parse model response payload"})
			return
		}

		if len(rc.tool_calls) == 0 || round >= eff_rounds {
			strings.builder_destroy(&rc.text_sb)
			for &tc in rc.tool_calls { destroy_tool_call(&tc, context.allocator) }
			delete(rc.tool_calls)
			sink(sink_user, Stream_Event{kind = .Done})
			return
		}

		asst_text := strings.clone(strings.to_string(rc.text_sb), context.allocator) if strings.builder_len(rc.text_sb) > 0 else ""
		strings.builder_destroy(&rc.text_sb)

		tcs_slice := make([]Tool_Call, len(rc.tool_calls), context.allocator)
		for tc, j in rc.tool_calls {
			tcs_slice[j] = tc
		}
		delete(rc.tool_calls)

		append(&history, Chat_Message{
			role       = .Assistant,
			content    = asst_text,
			tool_calls = tcs_slice,
		})

		for tc, tc_idx in tcs_slice {
			if cancel_flag != nil && sync.atomic_load(cancel_flag) {
				sink(sink_user, Stream_Event{kind = .Done})
				return
			}
			if tc_idx >= MAX_TOOL_CALLS_PER_ROUND || total_tool_calls >= MAX_TOTAL_TOOL_CALLS {
				wrapped := wrap_untrusted_web_data("Tool call skipped: per-turn or session tool limit reached", tc.name, context.allocator)
				append(&history, Chat_Message{
					role          = .Tool,
					content       = wrapped,
					tool_call_id  = strings.clone(tc.id, context.allocator),
					tool_name     = strings.clone(tc.name, context.allocator),
					tool_is_error = true,
				})
				continue
			}
			eff_tc := tc
			eff_tc.after_untrusted_web = saw_untrusted_web
			eff_tc.origin = .Direct
			if is_untrusted_web_tool(tc.name) {
				saw_untrusted_web = true
			}
			if tc.name == "record_discovery_memory" {
				if memory_writes_used >= MAX_DISCOVERY_MEMORY_WRITES_PER_TURN {
					wrapped := wrap_untrusted_web_data("Discovery memory write skipped: maximum 16 writes per turn reached", tc.name, context.allocator)
					append(&history, Chat_Message{
						role          = .Tool,
						content       = wrapped,
						tool_call_id  = strings.clone(tc.id, context.allocator),
						tool_name     = strings.clone(tc.name, context.allocator),
						tool_is_error = true,
					})
					continue
				}
				memory_writes_used += 1
			} else if is_mutation_tool(tc.name) {
				if mutations_used >= MAX_MUTATIONS_PER_TURN {
					wrapped := wrap_untrusted_web_data("Mutation skipped: maximum 8 mutations per turn reached", tc.name, context.allocator)
					append(&history, Chat_Message{
						role          = .Tool,
						content       = wrapped,
						tool_call_id  = strings.clone(tc.id, context.allocator),
						tool_name     = strings.clone(tc.name, context.allocator),
						tool_is_error = true,
					})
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
			append(&history, Chat_Message{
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
	url := ""
	headers := make([dynamic]jnet.Header, 0, 3, context.temp_allocator)
	switch cfg.provider {
	case .Direct_Anthropic:
		if len(cfg.api_key) == 0 {
			return false, strings.clone("Anthropic API key is required", allocator)
		}
		url = ANTHROPIC_MODELS_URL
		append(&headers, jnet.Header{name = "x-api-key", value = cfg.api_key})
		append(&headers, jnet.Header{name = "anthropic-version", value = "2023-06-01"})
	case .Direct_OpenAI:
		_, models_u, ge, gm := resolve_openai_urls(cfg, resolver, resolver_user, context.temp_allocator)
		if ge != .None {
			return false, strings.clone(gm, allocator)
		}
		if len(cfg.api_key) == 0 && len(strings.trim_space(cfg.base_url)) == 0 {
			return false, strings.clone("OpenAI API key is required", allocator)
		}
		url = models_u
		if len(cfg.api_key) > 0 {
			append(&headers, jnet.Header{
				name  = "Authorization",
				value = strings.concatenate({"Bearer ", cfg.api_key}, context.temp_allocator),
			})
		}
	case .Direct_Gemini:
		if len(cfg.api_key) == 0 {
			return false, strings.clone("Google Gemini API key is required", allocator)
		}
		url = GEMINI_MODELS_URL
		append(&headers, jnet.Header{name = "x-goog-api-key", value = cfg.api_key})
	case .ACP_Claude, .ACP_Antigravity, .ACP_Custom:
		return false, strings.clone("Use ACP connection test for ACP providers", allocator)
	}

	timeout := cfg.timeout_ms if cfg.timeout_ms > 0 else i32(15_000)
	resp := direct_send(transport, .Get, url, headers[:], nil, timeout, cancel_flag, context.allocator)
	defer jnet.response_destroy(&resp)

	if resp.error == .Cancelled {
		return false, strings.clone("Connection test cancelled", allocator)
	}
	if resp.error != .None {
		raw_err := resp.error_msg if len(resp.error_msg) > 0 else "Network connection failed"
		return false, redact_direct_err(raw_err, cfg.api_key, 200, allocator)
	}
	if resp.status_code < 200 || resp.status_code >= 300 {
		raw_err := fmt.tprintf("HTTP %d: %s", resp.status_code, string(resp.body))
		return false, redact_direct_err(raw_err, cfg.api_key, 200, allocator)
	}
	return true, strings.clone(fmt.tprintf("Connected to %s", provider_display_name(cfg.provider)), allocator)
}
