package ai

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import jnet "jatelo:net"
import "../sec"

@(private="file")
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
build_anthropic_body :: proc(model: string, req: Prompt_Request, allocator := context.temp_allocator) -> string {
	max_toks := req.max_tokens if req.max_tokens > 0 else 2048
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(req.system_prompt) + 512, allocator)
	strings.write_string(&sb, `{"model":`)
	jnet.json_append_escaped(&sb, model)
	fmt.sbprintf(&sb, `,"max_tokens":%d`, max_toks)
	if len(req.system_prompt) > 0 {
		strings.write_string(&sb, `,"system":`)
		jnet.json_append_escaped(&sb, req.system_prompt)
	}
	strings.write_string(&sb, `,"messages":[`)
	wrote := 0
	for m in req.messages {
		if m.role == .System {
			continue
		}
		if wrote > 0 {
			strings.write_byte(&sb, ',')
		}
		role_str := "assistant" if m.role == .Assistant else "user"
		strings.write_string(&sb, `{"role":`)
		jnet.json_append_escaped(&sb, role_str)
		strings.write_string(&sb, `,"content":`)
		jnet.json_append_escaped(&sb, m.content)
		strings.write_byte(&sb, '}')
		wrote += 1
	}
	strings.write_byte(&sb, ']')
	if len(req.tools) > 0 {
		strings.write_string(&sb, `,"tools":[`)
		for td, i in req.tools {
			if i > 0 { strings.write_byte(&sb, ',') }
			strings.write_string(&sb, `{"name":`)
			jnet.json_append_escaped(&sb, td.name)
			strings.write_string(&sb, `,"description":`)
			jnet.json_append_escaped(&sb, td.description)
			strings.write_string(&sb, `,"input_schema":`)
			strings.write_string(&sb, td.input_schema_json if len(td.input_schema_json) > 0 else `{"type":"object","properties":{}}`)
			strings.write_byte(&sb, '}')
		}
		strings.write_byte(&sb, ']')
	}
	strings.write_byte(&sb, '}')
	return strings.to_string(sb)
}

@(private="file")
build_openai_body :: proc(model: string, req: Prompt_Request, allocator := context.temp_allocator) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(req.system_prompt) + 512, allocator)
	strings.write_string(&sb, `{"model":`)
	jnet.json_append_escaped(&sb, model)
	if req.max_tokens > 0 {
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
		for td, i in req.tools {
			if i > 0 { strings.write_byte(&sb, ',') }
			strings.write_string(&sb, `{"type":"function","function":{"name":`)
			jnet.json_append_escaped(&sb, td.name)
			strings.write_string(&sb, `,"description":`)
			jnet.json_append_escaped(&sb, td.description)
			strings.write_string(&sb, `,"parameters":`)
			strings.write_string(&sb, td.input_schema_json if len(td.input_schema_json) > 0 else `{"type":"object","properties":{}}`)
			strings.write_string(&sb, `}}`)
		}
		strings.write_byte(&sb, ']')
	}
	strings.write_byte(&sb, '}')
	return strings.to_string(sb)
}

@(private="file")
build_gemini_body :: proc(req: Prompt_Request, allocator := context.temp_allocator) -> string {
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
	for m in req.messages {
		if m.role == .System { continue }
		if wrote > 0 { strings.write_byte(&sb, ',') }
		role_str := "model" if m.role == .Assistant else "user"
		strings.write_string(&sb, `{"role":`)
		jnet.json_append_escaped(&sb, role_str)
		strings.write_string(&sb, `,"parts":[{"text":`)
		jnet.json_append_escaped(&sb, m.content)
		strings.write_string(&sb, `}]}`)
		wrote += 1
	}
	strings.write_byte(&sb, ']')
	if req.max_tokens > 0 {
		fmt.sbprintf(&sb, `,"generationConfig":{"maxOutputTokens":%d}`, req.max_tokens)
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
												pfirst := true
												for {
													pk, pok := jnet.json_object_next(&sc, &pfirst, context.temp_allocator)
													if !pok { break }
													if pk == "text" {
														if txt, tok := jnet.json_read_string(&sc, context.temp_allocator); tok && len(txt) > 0 {
															sink(sink_user, Stream_Event{kind = .Delta, text = txt})
															emitted = true
														}
													} else if pk == "functionCall" {
														fb, fpb := jnet.json_peek_byte(&sc)
														if fpb && fb == '{' && jnet.json_expect_byte(&sc, '{') {
															fn_name := ""
															fn_args := ""
															ffirst := true
															for {
																fk, fok := jnet.json_object_next(&sc, &ffirst, context.temp_allocator)
																if !fok { break }
																if fk == "name" {
																	if v, vok := jnet.json_read_string(&sc, context.temp_allocator); vok { fn_name = v }
																} else if fk == "args" {
																	if v, vok := capture_raw_json(&sc, context.temp_allocator); vok { fn_args = v }
																} else {
																	_ = jnet.json_skip_value(&sc)
																}
															}
															if len(fn_name) > 0 {
																sink(sink_user, Stream_Event{
																	kind      = .Tool_Use,
																	tool_call = Tool_Call{id = fn_name, name = fn_name, arguments_json = fn_args},
																})
																emitted = true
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
	body_str := ""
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
		body_str = build_anthropic_body(model, req, context.temp_allocator)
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
		body_str = build_openai_body(model, req, context.temp_allocator)
	case .Direct_Gemini:
		if len(cfg.api_key) == 0 {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "Google Gemini API key is required"})
			return
		}
		url = strings.concatenate({
			"https://generativelanguage.googleapis.com/v1beta/models/",
			model,
			":generateContent",
		}, context.temp_allocator)
		append(&headers, jnet.Header{name = "x-goog-api-key", value = cfg.api_key})
		body_str = build_gemini_body(req, context.temp_allocator)
	case .ACP_Claude, .ACP_Antigravity, .ACP_Custom:
		sink(sink_user, Stream_Event{kind = .Error, err_msg = "ACP provider cannot use Direct HTTPS transport"})
		return
	}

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
	defer jnet.response_destroy(&resp)

	if resp.error == .Cancelled {
		sink(sink_user, Stream_Event{kind = .Done})
		return
	}
	if resp.error != .None {
		raw_err := resp.error_msg if len(resp.error_msg) > 0 else "Network request failed"
		sink(sink_user, Stream_Event{
			kind    = .Error,
			err_msg = redact_direct_err(raw_err, cfg.api_key, 400, context.temp_allocator),
		})
		return
	}
	if resp.status_code < 200 || resp.status_code >= 300 {
		raw_err := fmt.tprintf("HTTP %d: %s", resp.status_code, string(resp.body))
		sink(sink_user, Stream_Event{
			kind    = .Error,
			err_msg = redact_direct_err(raw_err, cfg.api_key, 400, context.temp_allocator),
		})
		return
	}

	ok_parse := parse_sse_stream(cfg.provider, string(resp.body), sink, sink_user)
	if !ok_parse {
		sink(sink_user, Stream_Event{kind = .Error, err_msg = "Unable to parse model response payload"})
		return
	}
	sink(sink_user, Stream_Event{kind = .Done})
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
