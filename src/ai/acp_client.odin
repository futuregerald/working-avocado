package ai

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import jnet "jatelo:net"
import "../sec"

ACP_MAX_LINE_BYTES :: 4 * 1024 * 1024
ACP_MAX_STDERR_BYTES :: 16 * 1024
ACP_CANCEL_ACK_TIMEOUT_MS :: 1500
ACP_CLOSE_ACK_TIMEOUT_MS :: 500

ACP_Message_Kind :: enum u8 {
	Invalid,
	Result,
	Error,
	Update_Delta,
	Update_Thought,
	Update_Tool_Call,
	Update_Done,
	Server_Request,
	Notification_Other,
}

ACP_Permission_Option :: struct {
	option_id: string,
	kind:      string,
}

ACP_Permission_Request :: struct {
	tool_call_name:      string,
	tool_call_kind:      string,
	mcp_server_name:     string,
	mcp_tool_name:       string,
	has_tool_call:       bool,
	has_tool_call_name:  bool,
	has_tool_call_kind:  bool,
	has_mcp_server_name: bool,
	has_mcp_tool_name:   bool,
	mcp_args_conflict:   bool,
	options:             []ACP_Permission_Option,
}

ACP_Parsed_Message :: struct {
	kind:         ACP_Message_Kind,
	id:           i64,
	id_raw:       string,
	session_id:   string,
	method:       string,
	text:         string,
	thought_text: string,
	stop_reason:  string,
	tool_call:    Tool_Call,
	permission:   ACP_Permission_Request,
	options:      ACP_Session_Options,
	has_options:  bool,
	err_msg:      string,
}

@(private="file")
g_acp_proc_mu: sync.Mutex

@(private="file")
contains_forbidden_shell_syntax :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		ch := s[i]
		if ch < 0x20 || ch == 0x7f {
			return true
		}
		switch ch {
		case ';', '|', '&', '`', '>', '<':
			return true
		case '$':
			if i + 1 < len(s) && s[i + 1] == '(' {
				return true
			}
		}
	}
	return false
}

@(private="file")
parse_custom_argv :: proc(raw: string, allocator: mem.Allocator) -> ([]string, bool) {
	trimmed := strings.trim_space(raw)
	if len(trimmed) == 0 || len(trimmed) > 1024 || contains_forbidden_shell_syntax(trimmed) {
		return nil, false
	}

	args := make([dynamic]string, 0, 8, allocator)
	cur: strings.Builder
	strings.builder_init_len_cap(&cur, 0, 64, context.temp_allocator)

	in_single := false
	in_double := false
	has_token := false

	for i in 0 ..< len(trimmed) {
		ch := trimmed[i]
		if in_single {
			if ch == '\'' {
				in_single = false
			} else {
				strings.write_byte(&cur, ch)
			}
			continue
		}
		if in_double {
			if ch == '"' {
				in_double = false
			} else {
				strings.write_byte(&cur, ch)
			}
			continue
		}
		if ch == '\'' {
			in_single = true
			has_token = true
		} else if ch == '"' {
			in_double = true
			has_token = true
		} else if ch == ' ' || ch == '\t' {
			if has_token {
				append(&args, strings.clone(strings.to_string(cur), allocator))
				strings.builder_reset(&cur)
				has_token = false
			}
		} else {
			strings.write_byte(&cur, ch)
			has_token = true
		}
	}
	if in_single || in_double {
		for a in args { delete(a, allocator) }
		delete(args)
		return nil, false
	}
	if has_token {
		append(&args, strings.clone(strings.to_string(cur), allocator))
	}
	if len(args) == 0 || len(args[0]) == 0 {
		for a in args { delete(a, allocator) }
		delete(args)
		return nil, false
	}
	return args[:], true
}

acp_build_command :: proc(cfg: Inference_Config, allocator := context.temp_allocator) -> ([]string, bool) {
	switch cfg.provider {
	case .ACP_Claude:
		out := make([]string, 3, allocator)
		out[0] = strings.clone("npx", allocator)
		out[1] = strings.clone("-y", allocator)
		out[2] = strings.clone("@agentclientprotocol/claude-agent-acp", allocator)
		return out, true
	case .ACP_Antigravity:
		out := make([]string, 2, allocator)
		out[0] = strings.clone("agy", allocator)
		out[1] = strings.clone("acp", allocator)
		return out, true
	case .ACP_Custom:
		return parse_custom_argv(cfg.custom_acp_cmd, allocator)
	case .Direct_Anthropic, .Direct_OpenAI, .Direct_Gemini:
		return nil, false
	}
	return nil, false
}

acp_encode_request :: proc(id: i64, method: string, params_json: string, allocator := context.temp_allocator) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(method) + len(params_json) + 64, allocator)
	strings.write_string(&sb, `{"jsonrpc":"2.0","id":`)
	fmt.sbprintf(&sb, "%d", id)
	strings.write_string(&sb, `,"method":`)
	jnet.json_append_escaped(&sb, method)
	strings.write_string(&sb, `,"params":`)
	strings.write_string(&sb, params_json if len(params_json) > 0 else "{}")
	strings.write_string(&sb, "}\n")
	return strings.to_string(sb)
}

acp_encode_notification :: proc(method: string, params_json: string, allocator := context.temp_allocator) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(method) + len(params_json) + 64, allocator)
	strings.write_string(&sb, `{"jsonrpc":"2.0","method":`)
	jnet.json_append_escaped(&sb, method)
	strings.write_string(&sb, `,"params":`)
	strings.write_string(&sb, params_json if len(params_json) > 0 else "{}")
	strings.write_string(&sb, "}\n")
	return strings.to_string(sb)
}

@(private="file")
acp_encode_method_not_supported :: proc(id_raw: string, id_fallback: i64, allocator := context.temp_allocator) -> string {
	id_str := id_raw if len(id_raw) > 0 else fmt.tprintf("%d", id_fallback)
	return strings.concatenate({`{"jsonrpc":"2.0","id":`, id_str, `,"error":{"code":-32601,"message":"Method not supported"}}` + "\n"}, allocator)
}

@(private="file")
is_allowed_mcp_permission_kind :: proc(kind: string) -> bool {
	k := strings.to_lower(kind, context.temp_allocator)
	switch k {
	case "", "other", "execute", "read", "fetch", "edit", "delete", "move":
		return true
	}
	return false
}

acp_deny_permission_option :: proc(perm: ACP_Permission_Request) -> string {
	for opt in perm.options {
		if opt.kind == "reject_once" && len(opt.option_id) > 0 {
			return opt.option_id
		}
	}
	for opt in perm.options {
		if opt.kind == "reject" && len(opt.option_id) > 0 {
			return opt.option_id
		}
	}
	return ""
}

acp_should_approve_permission :: proc(perm: ACP_Permission_Request) -> (approved: bool, option_id: string) {
	tc_name := perm.tool_call_name
	srv := perm.mcp_server_name
	tool := perm.mcp_tool_name

	want_allow := false
	if !perm.mcp_args_conflict && is_allowed_mcp_permission_kind(perm.tool_call_kind) {
		if tc_name == "call_mcp_tool" {
			want_allow = srv == "working-avocado" && is_known_app_tool(tool)
		} else if strings.has_prefix(tc_name, "mcp__working-avocado__") {
			suffix := tc_name[len("mcp__working-avocado__"):]
			srv_ok := len(srv) == 0 || srv == "working-avocado"
			tool_ok := len(tool) == 0 || tool == suffix
			want_allow = srv_ok && tool_ok && is_known_app_tool(suffix)
		}
	}

	if want_allow {
		for opt in perm.options {
			if opt.kind == "allow_once" && len(opt.option_id) > 0 {
				return true, opt.option_id
			}
		}
		for opt in perm.options {
			if opt.kind == "allow" && len(opt.option_id) > 0 {
				return true, opt.option_id
			}
		}
		return false, ""
	}
	return false, acp_deny_permission_option(perm)
}

acp_encode_permission_reply :: proc(
	id_raw: string,
	id_fallback: i64,
	option_id: string,
	allocator := context.temp_allocator,
) -> string {
	id_str := id_raw if len(id_raw) > 0 else fmt.tprintf("%d", id_fallback)
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(id_str) + len(option_id) + 96, allocator)
	strings.write_string(&sb, `{"jsonrpc":"2.0","id":`)
	strings.write_string(&sb, id_str)
	if len(option_id) > 0 {
		strings.write_string(&sb, `,"result":{"outcome":{"outcome":"selected","optionId":`)
		jnet.json_append_escaped(&sb, option_id)
		strings.write_string(&sb, "}}}\n")
	} else {
		strings.write_string(&sb, `,"result":{"outcome":{"outcome":"cancelled"}}}` + "\n")
	}
	return strings.to_string(sb)
}

@(private="file")
json_read_nullable_string :: proc(sc: ^jnet.JSON_Scanner, allocator: mem.Allocator) -> (string, bool) {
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
json_capture_raw_value :: proc(sc: ^jnet.JSON_Scanner, allocator: mem.Allocator) -> (string, bool) {
	jnet.json_skip_ws(sc)
	start := sc.pos
	if !jnet.json_skip_value(sc) {
		return "", false
	}
	end := sc.pos
	if end <= start || end > len(sc.src) {
		return "", false
	}
	return strings.clone(sc.src[start:end], allocator), true
}

@(private="file")
parse_mcp_args_object :: proc(sc: ^jnet.JSON_Scanner, perm: ^ACP_Permission_Request, allocator: mem.Allocator) {
	b, ok := jnet.json_peek_byte(sc)
	if !ok || b != '{' {
		_ = jnet.json_skip_value(sc)
		return
	}
	if !jnet.json_expect_byte(sc, '{') {
		return
	}
	first := true
	for {
		k, kok := jnet.json_object_next(sc, &first, context.temp_allocator)
		if !kok { break }
		switch k {
		case "ServerName", "serverName", "server_name":
			if v, vok := json_read_nullable_string(sc, allocator); vok {
				if perm.has_mcp_server_name {
					if perm.mcp_server_name != v {
						perm.mcp_args_conflict = true
					}
					delete(v, allocator)
				} else {
					perm.mcp_server_name = v
					perm.has_mcp_server_name = true
				}
			} else {
				perm.mcp_args_conflict = true
			}
		case "ToolName", "toolName", "tool_name":
			if v, vok := json_read_nullable_string(sc, allocator); vok {
				if perm.has_mcp_tool_name {
					if perm.mcp_tool_name != v {
						perm.mcp_args_conflict = true
					}
					delete(v, allocator)
				} else {
					perm.mcp_tool_name = v
					perm.has_mcp_tool_name = true
				}
			} else {
				perm.mcp_args_conflict = true
			}
		case:
			_ = jnet.json_skip_value(sc)
		}
	}
}

@(private="file")
parse_permission_tool_call :: proc(sc: ^jnet.JSON_Scanner, perm: ^ACP_Permission_Request, allocator: mem.Allocator) {
	b, ok := jnet.json_peek_byte(sc)
	if !ok || b != '{' {
		_ = jnet.json_skip_value(sc)
		return
	}
	if !jnet.json_expect_byte(sc, '{') {
		return
	}
	first := true
	for {
		k, kok := jnet.json_object_next(sc, &first, context.temp_allocator)
		if !kok { break }
		switch k {
		case "name":
			if v, vok := json_read_nullable_string(sc, allocator); vok {
				if perm.has_tool_call_name {
					if perm.tool_call_name != v {
						perm.mcp_args_conflict = true
					}
					delete(v, allocator)
				} else {
					perm.tool_call_name = v
					perm.has_tool_call_name = true
				}
			} else {
				perm.mcp_args_conflict = true
			}
		case "kind":
			if v, vok := json_read_nullable_string(sc, allocator); vok {
				if perm.has_tool_call_kind {
					if perm.tool_call_kind != v {
						perm.mcp_args_conflict = true
					}
					delete(v, allocator)
				} else {
					perm.tool_call_kind = v
					perm.has_tool_call_kind = true
				}
			} else {
				perm.mcp_args_conflict = true
			}
		case "args", "rawInput", "input", "arguments":
			parse_mcp_args_object(sc, perm, allocator)
		case:
			_ = jnet.json_skip_value(sc)
		}
	}
}

@(private="file")
parse_permission_options :: proc(sc: ^jnet.JSON_Scanner, allocator: mem.Allocator) -> []ACP_Permission_Option {
	b, ok := jnet.json_peek_byte(sc)
	if !ok || b != '[' {
		_ = jnet.json_skip_value(sc)
		return nil
	}
	if !jnet.json_expect_byte(sc, '[') {
		return nil
	}
	out := make([dynamic]ACP_Permission_Option, 0, 4, allocator)
	afirst := true
	for jnet.json_array_next(sc, &afirst) {
		eb, eok := jnet.json_peek_byte(sc)
		if !eok || eb != '{' || !jnet.json_expect_byte(sc, '{') {
			_ = jnet.json_skip_value(sc)
			continue
		}
		opt: ACP_Permission_Option
		ofirst := true
		for {
			k, kok := jnet.json_object_next(sc, &ofirst, context.temp_allocator)
			if !kok { break }
			switch k {
			case "optionId":
				if v, vok := json_read_nullable_string(sc, allocator); vok {
					opt.option_id = v
				}
			case "kind":
				if v, vok := json_read_nullable_string(sc, allocator); vok {
					opt.kind = v
				}
			case:
				_ = jnet.json_skip_value(sc)
			}
		}
		if len(opt.option_id) > 0 {
			append(&out, opt)
		}
	}
	return out[:]
}

@(private="file")
parse_config_option_choices :: proc(sc: ^jnet.JSON_Scanner, allocator: mem.Allocator) -> []ACP_Select_Option {
	b, ok := jnet.json_peek_byte(sc)
	if !ok || b != '[' {
		_ = jnet.json_skip_value(sc)
		return nil
	}
	if !jnet.json_expect_byte(sc, '[') {
		return nil
	}
	out := make([dynamic]ACP_Select_Option, 0, 8, allocator)
	afirst := true
	for jnet.json_array_next(sc, &afirst) {
		eb, eok := jnet.json_peek_byte(sc)
		if !eok || eb != '{' || !jnet.json_expect_byte(sc, '{') {
			_ = jnet.json_skip_value(sc)
			continue
		}
		item: ACP_Select_Option
		ifirst := true
		for {
			k, kok := jnet.json_object_next(sc, &ifirst, context.temp_allocator)
			if !kok { break }
			switch k {
			case "value", "modelId", "id":
				if v, vok := json_read_nullable_string(sc, allocator); vok && len(item.id) == 0 {
					item.id = v
				}
			case "name":
				if v, vok := json_read_nullable_string(sc, allocator); vok {
					item.name = v
				}
			case "description":
				if v, vok := json_read_nullable_string(sc, allocator); vok {
					item.description = v
				}
			case:
				_ = jnet.json_skip_value(sc)
			}
		}
		if len(item.id) > 0 {
			if len(item.name) == 0 {
				item.name = strings.clone(item.id, allocator)
			}
			append(&out, item)
		}
	}
	return out[:]
}

@(private="file")
parse_acp_config_options :: proc(sc: ^jnet.JSON_Scanner, out: ^ACP_Parsed_Message, allocator: mem.Allocator) {
	b, ok := jnet.json_peek_byte(sc)
	if !ok || b != '[' {
		_ = jnet.json_skip_value(sc)
		return
	}
	if !jnet.json_expect_byte(sc, '[') {
		return
	}
	afirst := true
	for jnet.json_array_next(sc, &afirst) {
		eb, eok := jnet.json_peek_byte(sc)
		if !eok || eb != '{' || !jnet.json_expect_byte(sc, '{') {
			_ = jnet.json_skip_value(sc)
			continue
		}
		cfg_id := ""
		category := ""
		cur_val := ""
		choices: []ACP_Select_Option = nil
		ofirst := true
		for {
			k, kok := jnet.json_object_next(sc, &ofirst, context.temp_allocator)
			if !kok { break }
			switch k {
			case "id":
				if v, vok := json_read_nullable_string(sc, allocator); vok {
					cfg_id = v
				}
			case "category":
				if v, vok := json_read_nullable_string(sc, context.temp_allocator); vok {
					category = v
				}
			case "currentValue":
				if v, vok := json_read_nullable_string(sc, allocator); vok {
					cur_val = v
				}
			case "options":
				choices = parse_config_option_choices(sc, allocator)
			case:
				_ = jnet.json_skip_value(sc)
			}
		}
		if category == "model" || cfg_id == "model" {
			if len(choices) > 0 {
				out.options.models = choices
				out.options.current_model = cur_val
				out.options.model_config_id = cfg_id
				out.has_options = true
			}
		} else if category == "thought_level" || cfg_id == "thought_level" || cfg_id == "thinking_level" {
			if len(choices) > 0 {
				out.options.thinking_levels = choices
				out.options.current_thinking = cur_val
				out.options.thinking_config_id = cfg_id
				out.has_options = true
			}
		}
	}
}

@(private="file")
parse_acp_models_fallback :: proc(sc: ^jnet.JSON_Scanner, out: ^ACP_Parsed_Message, allocator: mem.Allocator) {
	b, ok := jnet.json_peek_byte(sc)
	if !ok || b != '{' {
		_ = jnet.json_skip_value(sc)
		return
	}
	if !jnet.json_expect_byte(sc, '{') {
		return
	}
	cur_model := ""
	avail: []ACP_Select_Option = nil
	first := true
	for {
		k, kok := jnet.json_object_next(sc, &first, context.temp_allocator)
		if !kok { break }
		switch k {
		case "currentModelId":
			if v, vok := json_read_nullable_string(sc, allocator); vok {
				cur_model = v
			}
		case "availableModels":
			avail = parse_config_option_choices(sc, allocator)
		case:
			_ = jnet.json_skip_value(sc)
		}
	}
	if len(out.options.models) == 0 && len(avail) > 0 {
		out.options.models = avail
		out.options.current_model = cur_model
		out.has_options = true
	}
}

@(private="file")
extract_friendly_mcp_tool_name :: proc(raw_input: string, fallback: string, allocator: mem.Allocator) -> string {
	if len(raw_input) > 0 {
		sc := jnet.json_scanner_init(raw_input)
		if jnet.json_expect_byte(&sc, '{') {
			first := true
			for k, ok := jnet.json_object_next(&sc, &first, context.temp_allocator); ok; k, ok = jnet.json_object_next(&sc, &first, context.temp_allocator) {
				if k == "ToolName" || k == "toolName" || k == "tool_name" {
					if v, vok := json_read_nullable_string(&sc, allocator); vok && len(v) > 0 {
						return v
					}
				} else {
					_ = jnet.json_skip_value(&sc)
				}
			}
		}
	}
	return fallback
}

@(private="file")
parse_acp_update_obj :: proc(sc: ^jnet.JSON_Scanner, out: ^ACP_Parsed_Message, allocator: mem.Allocator) {
	if !jnet.json_expect_byte(sc, '{') {
		_ = jnet.json_skip_value(sc)
		return
	}
	update_kind := ""
	text_val := ""
	tc_id := ""
	tc_name := ""
	tc_args := ""

	first := true
	for {
		key, ok := jnet.json_object_next(sc, &first, context.temp_allocator)
		if !ok {
			break
		}
		switch key {
		case "sessionUpdate":
			if v, ok2 := json_read_nullable_string(sc, context.temp_allocator); ok2 {
				update_kind = v
			}
		case "text", "delta":
			if v, ok2 := json_read_nullable_string(sc, allocator); ok2 {
				text_val = v
			}
		case "content":
			b, pb_ok := jnet.json_peek_byte(sc)
			if pb_ok && b == '{' {
				if jnet.json_expect_byte(sc, '{') {
					cfirst := true
					for {
						ck, cok := jnet.json_object_next(sc, &cfirst, context.temp_allocator)
						if !cok { break }
						if ck == "text" {
							if v, ok2 := json_read_nullable_string(sc, allocator); ok2 {
								text_val = v
							}
						} else {
							_ = jnet.json_skip_value(sc)
						}
					}
				}
			} else if pb_ok && b == '"' {
				if v, ok2 := jnet.json_read_string(sc, allocator); ok2 {
					text_val = v
				}
			} else {
				_ = jnet.json_skip_value(sc)
			}
		case "toolCallId", "id":
			if v, ok2 := json_read_nullable_string(sc, allocator); ok2 {
				tc_id = v
			}
		case "title", "name":
			if v, ok2 := json_read_nullable_string(sc, allocator); ok2 {
				tc_name = v
			}
		case "rawInput", "arguments", "input":
			if v, ok2 := json_capture_raw_value(sc, allocator); ok2 {
				tc_args = v
			}
		case:
			_ = jnet.json_skip_value(sc)
		}
	}

	if update_kind == "agent_message_chunk" {
		out.kind = .Update_Delta
		out.text = text_val
	} else if update_kind == "agent_thought_chunk" {
		out.kind = .Update_Thought
		out.thought_text = text_val
	} else if update_kind == "tool_call" || update_kind == "tool_call_update" {
		out.kind = .Update_Tool_Call
		eff_name := extract_friendly_mcp_tool_name(tc_args, tc_name, allocator)
		out.tool_call = Tool_Call{
			id             = tc_id,
			name           = eff_name,
			arguments_json = tc_args,
		}
	} else {
		out.kind = .Notification_Other
	}
}

acp_parse_line :: proc(line: string, allocator := context.temp_allocator) -> ACP_Parsed_Message {
	trimmed := strings.trim_space(line)
	if len(trimmed) == 0 {
		return ACP_Parsed_Message{kind = .Invalid}
	}
	sc := jnet.json_scanner_init(trimmed)
	if !jnet.json_expect_byte(&sc, '{') {
		return ACP_Parsed_Message{kind = .Invalid}
	}

	out: ACP_Parsed_Message
	has_id := false
	has_method := false
	has_result := false
	has_error := false

	first := true
	for {
		key, ok := jnet.json_object_next(&sc, &first, context.temp_allocator)
		if !ok {
			break
		}
		switch key {
		case "id":
			b, pb_ok := jnet.json_peek_byte(&sc)
			if pb_ok && (b == '-' || (b >= '0' && b <= '9')) {
				if v, ok2 := jnet.json_read_i64(&sc); ok2 {
					out.id = v
					out.id_raw = fmt.aprintf("%d", v, allocator = allocator)
					has_id = true
				}
			} else if pb_ok && b == '"' {
				if raw_id, rok := json_capture_raw_value(&sc, allocator); rok {
					out.id_raw = raw_id
					has_id = true
				}
			} else {
				_ = jnet.json_skip_value(&sc)
				has_id = true
			}
		case "method":
			if v, ok2 := json_read_nullable_string(&sc, allocator); ok2 {
				out.method = v
				has_method = true
			}
		case "error":
			has_error = true
			b, pb_ok := jnet.json_peek_byte(&sc)
			if pb_ok && b == '{' && jnet.json_expect_byte(&sc, '{') {
				efirst := true
				for {
					ek, eok := jnet.json_object_next(&sc, &efirst, context.temp_allocator)
					if !eok { break }
					if ek == "message" {
						if mv, mok := json_read_nullable_string(&sc, allocator); mok {
							out.err_msg = mv
						}
					} else {
						_ = jnet.json_skip_value(&sc)
					}
				}
			} else {
				_ = jnet.json_skip_value(&sc)
			}
		case "result":
			has_result = true
			b, pb_ok := jnet.json_peek_byte(&sc)
			if pb_ok && b == '{' && jnet.json_expect_byte(&sc, '{') {
				rfirst := true
				for {
					rk, rok := jnet.json_object_next(&sc, &rfirst, context.temp_allocator)
					if !rok { break }
					switch rk {
					case "sessionId":
						if sv, sok := json_read_nullable_string(&sc, allocator); sok {
							out.session_id = sv
						}
					case "stopReason":
						if sr, srok := json_read_nullable_string(&sc, allocator); srok {
							out.stop_reason = sr
							out.text = sr
						}
					case "configOptions":
						parse_acp_config_options(&sc, &out, allocator)
					case "models":
						parse_acp_models_fallback(&sc, &out, allocator)
					case:
						_ = jnet.json_skip_value(&sc)
					}
				}
			} else {
				_ = jnet.json_skip_value(&sc)
			}
		case "params":
			b, pb_ok := jnet.json_peek_byte(&sc)
			if pb_ok && b == '{' && jnet.json_expect_byte(&sc, '{') {
				pfirst := true
				for {
					pk, pok := jnet.json_object_next(&sc, &pfirst, context.temp_allocator)
					if !pok { break }
					switch pk {
					case "sessionId":
						if sv, sok := json_read_nullable_string(&sc, allocator); sok {
							out.session_id = sv
						}
					case "update":
						parse_acp_update_obj(&sc, &out, allocator)
					case "toolCall":
						if out.permission.has_tool_call {
							out.permission.mcp_args_conflict = true
							_ = jnet.json_skip_value(&sc)
						} else {
							out.permission.has_tool_call = true
							parse_permission_tool_call(&sc, &out.permission, allocator)
						}
					case "options":
						out.permission.options = parse_permission_options(&sc, allocator)
					case:
						_ = jnet.json_skip_value(&sc)
					}
				}
			} else {
				_ = jnet.json_skip_value(&sc)
			}
		case:
			_ = jnet.json_skip_value(&sc)
		}
	}

	if sc.err {
		return ACP_Parsed_Message{kind = .Invalid}
	}
	if has_id && has_method {
		out.kind = .Server_Request
		return out
	}
	if has_error {
		out.kind = .Error
		if len(out.err_msg) == 0 {
			out.err_msg = strings.clone("ACP agent returned an error", allocator)
		}
		return out
	}
	if has_result {
		out.kind = .Result
		return out
	}
	if out.kind == .Invalid && has_method {
		out.kind = .Notification_Other
	}
	return out
}

@(private="file")
write_all_pipe :: proc(f: ^os.File, s: string) -> bool {
	if f == nil {
		return false
	}
	raw := transmute([]u8)s
	written := 0
	for written < len(raw) {
		n, err := os.write(f, raw[written:])
		if err != nil || n <= 0 {
			return false
		}
		written += n
	}
	return true
}

@(private="file")
build_acp_prompt_text :: proc(req: Prompt_Request, allocator := context.temp_allocator) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(req.system_prompt) + 512, allocator)
	if len(req.system_prompt) > 0 {
		strings.write_string(&sb, req.system_prompt)
		strings.write_string(&sb, "\n\n")
	}
	for m in req.messages {
		switch m.role {
		case .System:
			strings.write_string(&sb, "System: ")
		case .User:
			strings.write_string(&sb, "User: ")
		case .Assistant:
			strings.write_string(&sb, "Assistant: ")
		case .Tool:
			strings.write_string(&sb, "Tool: ")
		}
		strings.write_string(&sb, m.content)
		strings.write_byte(&sb, '\n')
	}
	return strings.to_string(sb)
}

@(private="file")
extract_last_user_message :: proc(req: Prompt_Request) -> string {
	for i := len(req.messages) - 1; i >= 0; i -= 1 {
		if req.messages[i].role == .User {
			return req.messages[i].content
		}
	}
	if len(req.messages) > 0 {
		return req.messages[len(req.messages) - 1].content
	}
	return ""
}

@(private="package")
ACP_Session_Pipes :: struct {
	proc_handle: os.Process,
	in_w:        ^os.File,
	out_r:       ^os.File,
	err_r:       ^os.File,
	line_buf:    [dynamic]u8,
	stderr_buf:  [dynamic]u8,
	out_eof:     bool,
	err_eof:     bool,
	in_closed:   bool,
	reaped:      bool,
}

ACP_Persistent_Session :: struct {
	sp:               ACP_Session_Pipes,
	active:           bool,
	session_id:       string,
	next_req_id:      i64,
	turn_count:       int,
	provider:         Provider_Kind,
	custom_acp_cmd:   string,
	applied_model:    string,
	applied_thinking: string,
	options:          ACP_Session_Options,
	mcp_secrets:      [dynamic]string,
	allocator:        mem.Allocator,
}

acp_resolve_binary_in_dirs :: proc(
	bin_name: string,
	path_env: string,
	extra_dirs: []string,
	allocator := context.temp_allocator,
) -> (string, bool) {
	trimmed := strings.trim_space(bin_name)
	if len(trimmed) == 0 {
		return "", false
	}
	if strings.index_byte(trimmed, '/') >= 0 || strings.index_byte(trimmed, '\\') >= 0 {
		if acp_is_executable_file(trimmed) {
			return strings.clone(trimmed, allocator), true
		}
		return "", false
	}

	sep := acp_path_list_sep()
	suffixes := acp_exe_suffixes(context.temp_allocator)
	dirs := make([dynamic]string, 0, 24, context.temp_allocator)
	if len(path_env) > 0 {
		parts := strings.split(path_env, sep, context.temp_allocator)
		for part in parts {
			t := strings.trim_space(part)
			if len(t) > 0 {
				append(&dirs, t)
			}
		}
	}
	for ed in extra_dirs {
		t := strings.trim_space(ed)
		if len(t) > 0 {
			append(&dirs, t)
		}
	}

	seen := make(map[string]bool, len(dirs) + 4, context.temp_allocator)
	for dir in dirs {
		clean_dir := strings.trim_right(dir, "/\\")
		if len(clean_dir) == 0 || seen[clean_dir] {
			continue
		}
		seen[clean_dir] = true
		cand := strings.concatenate([]string{clean_dir, "/", trimmed}, context.temp_allocator)
		if acp_is_executable_file(cand) {
			return strings.clone(cand, allocator), true
		}
		low_name := strings.to_lower(trimmed, context.temp_allocator)
		for suf in suffixes {
			if strings.has_suffix(low_name, suf) {
				continue
			}
			cand_ext := strings.concatenate([]string{cand, suf}, context.temp_allocator)
			if acp_is_executable_file(cand_ext) {
				return strings.clone(cand_ext, allocator), true
			}
		}
	}
	return "", false
}

acp_build_enriched_env :: proc(
	base_env: []string,
	extra_dirs: []string,
	allocator := context.temp_allocator,
) -> []string {
	sep := acp_path_list_sep()
	out := make([dynamic]string, 0, len(base_env) + 2, allocator)
	path_key := "PATH"
	existing_path := ""

	for kv in base_env {
		eq := strings.index_byte(kv, '=')
		if eq > 0 && strings.equal_fold(kv[:eq], "PATH") {
			path_key = kv[:eq]
			if len(existing_path) == 0 {
				existing_path = kv[eq + 1:]
			} else if len(kv[eq + 1:]) > 0 {
				existing_path = strings.concatenate([]string{existing_path, sep, kv[eq + 1:]}, context.temp_allocator)
			}
			continue
		}
		append(&out, strings.clone(kv, allocator))
	}

	merged_dirs := make([dynamic]string, 0, 24, context.temp_allocator)
	seen := make(map[string]bool, 32, context.temp_allocator)
	if len(existing_path) > 0 {
		for part in strings.split(existing_path, sep, context.temp_allocator) {
			t := strings.trim_space(part)
			if len(t) == 0 || seen[t] {
				continue
			}
			seen[t] = true
			append(&merged_dirs, t)
		}
	}
	for ed in extra_dirs {
		t := strings.trim_space(ed)
		if len(t) == 0 || seen[t] {
			continue
		}
		seen[t] = true
		append(&merged_dirs, t)
	}
	joined_path := strings.join(merged_dirs[:], sep, context.temp_allocator)
	append(&out, strings.concatenate([]string{path_key, "=", joined_path}, allocator))
	return out[:]
}

acp_missing_binary_message :: proc(bin_name: string, allocator := context.temp_allocator) -> string {
	low := strings.to_lower(strings.trim_space(bin_name), context.temp_allocator)
	if low == "agy" {
		return strings.clone("Antigravity CLI ('agy') was not found on PATH or standard user bin directories. Install it with: curl -fsSL https://antigravity.google/cli/install.sh | bash", allocator)
	}
	if low == "npx" {
		return strings.clone("Node.js ('npx') was not found on PATH or standard user bin directories. Install Node.js or switch AI provider in Settings.", allocator)
	}
	return fmt.aprintf("ACP executable %q was not found on PATH or standard user bin directories.", bin_name, allocator = allocator)
}

acp_command_available :: proc(cfg: Inference_Config) -> bool {
	if !provider_is_acp(cfg.provider) {
		return false
	}
	argv, ok := acp_build_command(cfg, context.temp_allocator)
	if !ok || len(argv) == 0 {
		return false
	}
	path_env := os.get_env("PATH", context.temp_allocator)
	extra := acp_extra_bin_dirs(context.temp_allocator)
	_, found := acp_resolve_binary_in_dirs(argv[0], path_env, extra, context.temp_allocator)
	return found
}

acp_enrich_auth_error :: proc(
	provider: Provider_Kind,
	err_msg: string,
	stderr_bytes: []u8,
	allocator := context.temp_allocator,
) -> string {
	if provider != .ACP_Antigravity {
		return strings.clone(err_msg, allocator)
	}
	low_err := strings.to_lower(err_msg, context.temp_allocator)
	low_std := strings.to_lower(string(stderr_bytes), context.temp_allocator)
	if strings.contains(low_err, "authentication required") || strings.contains(low_std, "authentication required") {
		if !strings.contains(low_err, "agy acp --login") {
			return strings.concatenate([]string{err_msg, " Run 'agy acp --login' in a terminal to sign in."}, allocator)
		}
	}
	return strings.clone(err_msg, allocator)
}

@(private="file")
acp_spawn_pipes :: proc(argv: []string, resolve_bare := true, allocator := context.allocator) -> (ACP_Session_Pipes, bool, string) {
	if len(argv) == 0 || len(strings.trim_space(argv[0])) == 0 {
		return {}, false, "Empty ACP command"
	}

	eff_argv := make([]string, len(argv), context.temp_allocator)
	copy(eff_argv, argv)
	extra_dirs := acp_extra_bin_dirs(context.temp_allocator)
	if resolve_bare && strings.index_byte(argv[0], '/') < 0 && strings.index_byte(argv[0], '\\') < 0 {
		path_env := os.get_env("PATH", context.temp_allocator)
		resolved, found := acp_resolve_binary_in_dirs(argv[0], path_env, extra_dirs, context.temp_allocator)
		if !found {
			return {}, false, acp_missing_binary_message(argv[0], context.temp_allocator)
		}
		eff_argv[0] = resolved
	}

	base_env, _ := os.environ(context.temp_allocator)
	enriched_env := acp_build_enriched_env(base_env, extra_dirs, context.temp_allocator)

	sync.mutex_lock(&g_acp_proc_mu)
	in_r, in_w, perr1 := os.pipe()
	if perr1 != nil {
		sync.mutex_unlock(&g_acp_proc_mu)
		return {}, false, "Failed to create ACP stdin pipe"
	}
	out_r, out_w, perr2 := os.pipe()
	if perr2 != nil {
		_ = os.close(in_r)
		_ = os.close(in_w)
		sync.mutex_unlock(&g_acp_proc_mu)
		return {}, false, "Failed to create ACP stdout pipe"
	}
	err_r, err_w, perr3 := os.pipe()
	if perr3 != nil {
		_ = os.close(in_r)
		_ = os.close(in_w)
		_ = os.close(out_r)
		_ = os.close(out_w)
		sync.mutex_unlock(&g_acp_proc_mu)
		return {}, false, "Failed to create ACP stderr pipe"
	}

	clear_parent_pipe_inherit(in_w)
	clear_parent_pipe_inherit(out_r)
	clear_parent_pipe_inherit(err_r)

	p, serr := os.process_start(os.Process_Desc{
		command = eff_argv,
		env     = enriched_env,
		stdin   = in_r,
		stdout  = out_w,
		stderr  = err_w,
	})
	_ = os.close(in_r)
	_ = os.close(out_w)
	_ = os.close(err_w)
	sync.mutex_unlock(&g_acp_proc_mu)

	if serr != nil {
		_ = os.close(in_w)
		_ = os.close(out_r)
		_ = os.close(err_r)
		if serr == os.General_Error.Not_Exist {
			return {}, false, acp_missing_binary_message(argv[0], context.temp_allocator)
		}
		return {}, false, fmt.tprintf("Failed to start ACP executable %q", argv[0])
	}

	return ACP_Session_Pipes{
		proc_handle = p,
		in_w        = in_w,
		out_r       = out_r,
		err_r       = err_r,
		line_buf    = make([dynamic]u8, 0, 4096, allocator),
		stderr_buf  = make([dynamic]u8, 0, 1024, allocator),
	}, true, ""
}

@(private="file")
acp_close_and_reap :: proc(sp: ^ACP_Session_Pipes) {
	if !sp.in_closed && sp.in_w != nil {
		_ = os.close(sp.in_w)
		sp.in_closed = true
	}
	if !sp.reaped {
		if _, werr := os.process_wait(sp.proc_handle, 250 * time.Millisecond); werr != nil {
			stop_child_process(sp.proc_handle)
		}
		sp.reaped = true
	}
	if sp.out_r != nil {
		_ = os.close(sp.out_r)
		sp.out_r = nil
	}
	if sp.err_r != nil {
		_ = os.close(sp.err_r)
		sp.err_r = nil
	}
	delete(sp.line_buf)
	sp.line_buf = nil
	delete(sp.stderr_buf)
	sp.stderr_buf = nil
}

@(private="file")
acp_drain_stderr_nonblock :: proc(sp: ^ACP_Session_Pipes) -> bool {
	if sp.err_eof || sp.err_r == nil {
		return false
	}
	has, herr := os.pipe_has_data(sp.err_r)
	if herr != nil {
		sp.err_eof = true
		return false
	}
	if !has {
		return false
	}
	tmp: [2048]u8
	n, rerr := os.read(sp.err_r, tmp[:])
	if n > 0 && len(sp.stderr_buf) < ACP_MAX_STDERR_BYTES {
		room := ACP_MAX_STDERR_BYTES - len(sp.stderr_buf)
		take := min(n, room)
		append(&sp.stderr_buf, ..tmp[:take])
	}
	if rerr != nil || n == 0 {
		sp.err_eof = true
	}
	return n > 0
}

@(private="file")
acp_read_next_line :: proc(
	sp: ^ACP_Session_Pipes,
	cancel_flag: ^bool,
	deadline_tick: time.Tick,
	timeout_ms: i32,
	allocator := context.temp_allocator,
) -> (line: string, got_line: bool, cancelled: bool, timed_out: bool, eof: bool) {
	tmp: [4096]u8
	for {
		for idx in 0 ..< len(sp.line_buf) {
			if sp.line_buf[idx] == '\n' {
				out := strings.clone(string(sp.line_buf[:idx]), allocator)
				rem := len(sp.line_buf) - (idx + 1)
				if rem > 0 {
					copy(sp.line_buf[:rem], sp.line_buf[idx + 1:])
				}
				resize(&sp.line_buf, rem)
				return out, true, false, false, false
			}
		}

		if cancel_flag != nil && sync.atomic_load(cancel_flag) {
			return "", false, true, false, false
		}
		if int(time.duration_milliseconds(time.tick_since(deadline_tick))) >= int(timeout_ms) {
			return "", false, false, true, false
		}

		did_io := acp_drain_stderr_nonblock(sp)

		if !sp.out_eof {
			has, herr := os.pipe_has_data(sp.out_r)
			if herr != nil {
				sp.out_eof = true
			} else if has {
				n, rerr := os.read(sp.out_r, tmp[:])
				if n > 0 {
					did_io = true
					if len(sp.line_buf) + n > ACP_MAX_LINE_BYTES {
						return "", false, false, false, true
					}
					append(&sp.line_buf, ..tmp[:n])
				}
				if rerr != nil || n == 0 {
					sp.out_eof = true
				}
			}
		}

		if sp.out_eof {
			if len(sp.line_buf) > 0 {
				out := strings.clone(string(sp.line_buf[:]), allocator)
				clear(&sp.line_buf)
				return out, true, false, false, false
			}
			return "", false, false, false, true
		}

		if !did_io {
			if !sp.reaped {
				if _, werr := os.process_wait(sp.proc_handle, 0); werr == nil {
					sp.reaped = true
					for !sp.out_eof {
						has, herr := os.pipe_has_data(sp.out_r)
						if herr != nil || !has {
							sp.out_eof = true
							break
						}
						n, rerr := os.read(sp.out_r, tmp[:])
						if n > 0 && len(sp.line_buf) + n <= ACP_MAX_LINE_BYTES {
							append(&sp.line_buf, ..tmp[:n])
						}
						if rerr != nil || n == 0 {
							sp.out_eof = true
						}
					}
					for !sp.err_eof {
						if !acp_drain_stderr_nonblock(sp) {
							break
						}
					}
					continue
				}
			}
			time.sleep(2 * time.Millisecond)
		}
	}
}

@(private="file")
collect_acp_redaction_secrets :: proc(
	api_key: string,
	mcp_servers: []ACP_MCP_Server_Spec,
	stored_secrets: []string,
	allocator := context.temp_allocator,
) -> []string {
	out := make([dynamic]string, 0, len(stored_secrets) + 4, allocator)
	if len(api_key) >= 4 {
		append(&out, api_key)
	}
	for s in stored_secrets {
		if len(s) >= 4 {
			append(&out, s)
		}
	}
	for sp in mcp_servers {
		for ev in sp.env {
			if len(ev.value) >= 4 {
				append(&out, ev.value)
			}
		}
	}
	return out[:]
}

@(private="package")
acp_format_error_with_stderr :: proc(
	base_msg: string,
	stderr_bytes: []u8,
	extra_secret: string,
	allocator := context.temp_allocator,
	extra_secrets: []string = nil,
) -> string {
	err_txt := strings.trim_space(string(stderr_bytes))
	raw := base_msg
	if len(err_txt) > 0 {
		raw = fmt.tprintf("%s: %s", base_msg, err_txt)
	}
	all_sec := make([dynamic]string, 0, len(extra_secrets) + 1, context.temp_allocator)
	if len(extra_secret) >= 4 {
		append(&all_sec, extra_secret)
	}
	for s in extra_secrets {
		if len(s) >= 4 {
			append(&all_sec, s)
		}
	}
	return sec.redact_text(raw, all_sec[:], allocator)
}

@(private="file")
acp_encode_session_new_params :: proc(
	cwd_str: string,
	mcp_servers: []ACP_MCP_Server_Spec,
	allocator := context.temp_allocator,
) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(cwd_str) + len(mcp_servers) * 192 + 64, allocator)
	strings.write_string(&sb, `{"cwd":`)
	jnet.json_append_escaped(&sb, cwd_str)
	strings.write_string(&sb, `,"mcpServers":[`)
	for sp, i in mcp_servers {
		if i > 0 { strings.write_byte(&sb, ',') }
		strings.write_string(&sb, `{"name":`)
		jnet.json_append_escaped(&sb, sp.name)
		strings.write_string(&sb, `,"command":`)
		jnet.json_append_escaped(&sb, sp.command)
		strings.write_string(&sb, `,"args":[`)
		for a, j in sp.args {
			if j > 0 { strings.write_byte(&sb, ',') }
			jnet.json_append_escaped(&sb, a)
		}
		strings.write_string(&sb, `],"env":[`)
		for ev, k in sp.env {
			if k > 0 { strings.write_byte(&sb, ',') }
			strings.write_string(&sb, `{"name":`)
			jnet.json_append_escaped(&sb, ev.name)
			strings.write_string(&sb, `,"value":`)
			jnet.json_append_escaped(&sb, ev.value)
			strings.write_byte(&sb, '}')
		}
		strings.write_string(&sb, `]}`)
	}
	strings.write_string(&sb, `]}`)
	return strings.to_string(sb)
}

@(private="file")
acp_handle_server_request :: proc(sp: ^ACP_Session_Pipes, msg: ACP_Parsed_Message, allow_mcp_perm: bool) {
	if msg.method == "session/request_permission" {
		opt_id := ""
		if allow_mcp_perm {
			_, opt_id = acp_should_approve_permission(msg.permission)
		} else {
			opt_id = acp_deny_permission_option(msg.permission)
		}
		_ = write_all_pipe(sp.in_w, acp_encode_permission_reply(msg.id_raw, msg.id, opt_id, context.temp_allocator))
		return
	}
	_ = write_all_pipe(sp.in_w, acp_encode_method_not_supported(msg.id_raw, msg.id, context.temp_allocator))
}

acp_persistent_destroy :: proc(ps: ^ACP_Persistent_Session) {
	if ps == nil {
		return
	}
	alloc := ps.allocator
	if ps.active {
		if !ps.sp.in_closed && ps.sp.in_w != nil && len(ps.session_id) > 0 {
			close_id := ps.next_req_id
			ps.next_req_id += 1
			params_sb: strings.Builder
			strings.builder_init_len_cap(&params_sb, 0, len(ps.session_id) + 32, context.temp_allocator)
			strings.write_string(&params_sb, `{"sessionId":`)
			jnet.json_append_escaped(&params_sb, ps.session_id)
			strings.write_byte(&params_sb, '}')
			if write_all_pipe(ps.sp.in_w, acp_encode_request(close_id, "session/close", strings.to_string(params_sb), context.temp_allocator)) {
				close_start := time.tick_now()
				for {
					line, got, _, timed_out, eof := acp_read_next_line(&ps.sp, nil, close_start, ACP_CLOSE_ACK_TIMEOUT_MS, context.temp_allocator)
					if timed_out || eof || !got {
						break
					}
					msg := acp_parse_line(line, context.temp_allocator)
					if (msg.kind == .Result || msg.kind == .Error) && msg.id == close_id {
						break
					}
				}
			}
		}
		acp_close_and_reap(&ps.sp)
		ps.active = false
	}
	if alloc.procedure != nil {
		if len(ps.session_id) > 0 { delete(ps.session_id, alloc) }
		if len(ps.custom_acp_cmd) > 0 { delete(ps.custom_acp_cmd, alloc) }
		if len(ps.applied_model) > 0 { delete(ps.applied_model, alloc) }
		if len(ps.applied_thinking) > 0 { delete(ps.applied_thinking, alloc) }
		for i in 0 ..< len(ps.mcp_secrets) {
			sec.wipe_string(&ps.mcp_secrets[i], alloc)
		}
		delete(ps.mcp_secrets)
		destroy_acp_session_options(&ps.options, alloc)
	}
	ps^ = {}
}

@(private="file")
acp_send_and_wait_config_rpc :: proc(
	ps: ^ACP_Persistent_Session,
	method: string,
	params_json: string,
	cancel_flag: ^bool,
	start: time.Tick,
	timeout_ms: i32,
	allow_mcp_perm: bool,
) -> (ok: bool, eof_hit: bool, cancelled_hit: bool) {
	req_id := ps.next_req_id
	ps.next_req_id += 1
	if !write_all_pipe(ps.sp.in_w, acp_encode_request(req_id, method, params_json, context.temp_allocator)) {
		return false, true, false
	}
	for {
		line, got, cancelled, timed_out, eof := acp_read_next_line(&ps.sp, cancel_flag, start, timeout_ms, context.temp_allocator)
		if cancelled {
			return false, false, true
		}
		if timed_out {
			return false, false, false
		}
		if eof || !got {
			return false, true, false
		}
		msg := acp_parse_line(line, context.temp_allocator)
		if msg.kind == .Server_Request {
			acp_handle_server_request(&ps.sp, msg, allow_mcp_perm)
		} else if msg.kind == .Error && msg.id == req_id {
			return false, false, false
		} else if msg.kind == .Result && msg.id == req_id {
			return true, false, false
		}
	}
}

@(private="file")
acp_apply_session_model_and_thinking :: proc(
	ps: ^ACP_Persistent_Session,
	desired_model: string,
	desired_thinking: string,
	cancel_flag: ^bool,
	start: time.Tick,
	timeout_ms: i32,
	allow_mcp_perm: bool,
) -> (eof_hit: bool, cancelled_hit: bool) {
	dm := strings.trim_space(desired_model)
	if len(dm) == 0 || strings.equal_fold(dm, "default") {
		dm = strings.trim_space(ps.options.current_model)
	}
	if len(dm) > 0 && dm != ps.applied_model {
		applied := false
		if len(ps.options.model_config_id) > 0 {
			sb: strings.Builder
			strings.builder_init_len_cap(&sb, 0, len(ps.session_id) + len(dm) + 64, context.temp_allocator)
			strings.write_string(&sb, `{"sessionId":`)
			jnet.json_append_escaped(&sb, ps.session_id)
			strings.write_string(&sb, `,"configId":`)
			jnet.json_append_escaped(&sb, ps.options.model_config_id)
			strings.write_string(&sb, `,"value":`)
			jnet.json_append_escaped(&sb, dm)
			strings.write_byte(&sb, '}')
			ok, eof_f, canc_f := acp_send_and_wait_config_rpc(ps, "session/set_config_option", strings.to_string(sb), cancel_flag, start, timeout_ms, allow_mcp_perm)
			if eof_f || canc_f { return eof_f, canc_f }
			applied = ok
		}
		if !applied {
			sb: strings.Builder
			strings.builder_init_len_cap(&sb, 0, len(ps.session_id) + len(dm) + 48, context.temp_allocator)
			strings.write_string(&sb, `{"sessionId":`)
			jnet.json_append_escaped(&sb, ps.session_id)
			strings.write_string(&sb, `,"modelId":`)
			jnet.json_append_escaped(&sb, dm)
			strings.write_byte(&sb, '}')
			ok, eof_f, canc_f := acp_send_and_wait_config_rpc(ps, "session/set_model", strings.to_string(sb), cancel_flag, start, timeout_ms, allow_mcp_perm)
			if eof_f || canc_f { return eof_f, canc_f }
			applied = ok
		}
		if applied {
			if len(ps.applied_model) > 0 { delete(ps.applied_model, ps.allocator) }
			ps.applied_model = strings.clone(dm, ps.allocator)
		}
	}

	dt := strings.to_lower(strings.trim_space(desired_thinking), context.temp_allocator)
	if len(dt) == 0 || dt == "default" {
		dt = strings.to_lower(strings.trim_space(ps.options.current_thinking), context.temp_allocator)
	}
	if len(dt) > 0 && dt != "default" && dt != ps.applied_thinking && len(ps.options.thinking_config_id) > 0 {
		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, len(ps.session_id) + len(dt) + 64, context.temp_allocator)
		strings.write_string(&sb, `{"sessionId":`)
		jnet.json_append_escaped(&sb, ps.session_id)
		strings.write_string(&sb, `,"configId":`)
		jnet.json_append_escaped(&sb, ps.options.thinking_config_id)
		strings.write_string(&sb, `,"value":`)
		jnet.json_append_escaped(&sb, dt)
		strings.write_byte(&sb, '}')
		ok, eof_f, canc_f := acp_send_and_wait_config_rpc(ps, "session/set_config_option", strings.to_string(sb), cancel_flag, start, timeout_ms, allow_mcp_perm)
		if eof_f || canc_f { return eof_f, canc_f }
		if ok {
			if len(ps.applied_thinking) > 0 { delete(ps.applied_thinking, ps.allocator) }
			ps.applied_thinking = strings.clone(dt, ps.allocator)
		}
	}
	return false, false
}

@(private="file")
acp_spawn_and_handshake_persistent :: proc(
	ps: ^ACP_Persistent_Session,
	cfg: Inference_Config,
	argv: []string,
	resolve_bare: bool,
	mcp_servers: []ACP_MCP_Server_Spec,
	cancel_flag: ^bool,
	sink: Event_Sink_Proc,
	sink_user: rawptr,
	start: time.Tick,
	timeout_ms: i32,
	allocator: mem.Allocator,
) -> bool {
	sink(sink_user, Stream_Event{kind = .Progress, phase_text = "Starting ACP session..."})

	sp, spawned, spawn_err := acp_spawn_pipes(argv, resolve_bare, allocator)
	if !spawned {
		sink(sink_user, Stream_Event{kind = .Error, err_msg = spawn_err})
		return false
	}

	init_req := acp_encode_request(1, "initialize", `{"protocolVersion":1,"clientCapabilities":{}}`, context.temp_allocator)
	if !write_all_pipe(sp.in_w, init_req) {
		acp_close_and_reap(&sp)
		sink(sink_user, Stream_Event{kind = .Error, err_msg = "Failed to send ACP initialize request"})
		return false
	}

	all_secrets := collect_acp_redaction_secrets(cfg.api_key, mcp_servers, nil, context.temp_allocator)
	init_ok := false
	for !init_ok {
		line, got, cancelled, timed_out, eof := acp_read_next_line(&sp, cancel_flag, start, timeout_ms, context.temp_allocator)
		if cancelled {
			acp_close_and_reap(&sp)
			sink(sink_user, Stream_Event{kind = .Done})
			return false
		}
		if timed_out {
			acp_close_and_reap(&sp)
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "ACP initialize timed out"})
			return false
		}
		if eof || !got {
			msg := acp_format_error_with_stderr("ACP process closed before initialize", sp.stderr_buf[:], cfg.api_key, context.temp_allocator, all_secrets)
			acp_close_and_reap(&sp)
			sink(sink_user, Stream_Event{kind = .Error, err_msg = msg})
			return false
		}
		msg := acp_parse_line(line, context.temp_allocator)
		if msg.kind == .Server_Request {
			acp_handle_server_request(&sp, msg, len(mcp_servers) > 0)
		} else if msg.kind == .Error && msg.id == 1 {
			formatted := acp_format_error_with_stderr(msg.err_msg, sp.stderr_buf[:], cfg.api_key, context.temp_allocator, all_secrets)
			acp_close_and_reap(&sp)
			sink(sink_user, Stream_Event{kind = .Error, err_msg = formatted})
			return false
		} else if msg.kind == .Result && msg.id == 1 {
			init_ok = true
		}
	}

	cwd_str, cwd_err := os.get_working_directory(context.temp_allocator)
	if cwd_err != nil || len(cwd_str) == 0 {
		cwd_str = "."
	}
	new_params := acp_encode_session_new_params(cwd_str, mcp_servers, context.temp_allocator)
	if !write_all_pipe(sp.in_w, acp_encode_request(2, "session/new", new_params, context.temp_allocator)) {
		acp_close_and_reap(&sp)
		sink(sink_user, Stream_Event{kind = .Error, err_msg = "Failed to send ACP session/new request"})
		return false
	}

	session_id := ""
	disc_opts: ACP_Session_Options
	has_opts := false
	for len(session_id) == 0 {
		line, got, cancelled, timed_out, eof := acp_read_next_line(&sp, cancel_flag, start, timeout_ms, context.temp_allocator)
		if cancelled {
			acp_close_and_reap(&sp)
			sink(sink_user, Stream_Event{kind = .Done})
			return false
		}
		if timed_out {
			acp_close_and_reap(&sp)
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "ACP session/new timed out"})
			return false
		}
		if eof || !got {
			msg := acp_format_error_with_stderr("ACP process closed before session/new", sp.stderr_buf[:], cfg.api_key, context.temp_allocator, all_secrets)
			acp_close_and_reap(&sp)
			sink(sink_user, Stream_Event{kind = .Error, err_msg = msg})
			return false
		}
		msg := acp_parse_line(line, context.temp_allocator)
		if msg.kind == .Server_Request {
			acp_handle_server_request(&sp, msg, len(mcp_servers) > 0)
		} else if msg.kind == .Error && msg.id == 2 {
			formatted := acp_format_error_with_stderr(msg.err_msg, sp.stderr_buf[:], cfg.api_key, context.temp_allocator, all_secrets)
			enriched := acp_enrich_auth_error(cfg.provider, formatted, sp.stderr_buf[:])
			acp_close_and_reap(&sp)
			sink(sink_user, Stream_Event{kind = .Error, err_msg = enriched})
			return false
		} else if msg.kind == .Result && msg.id == 2 {
			session_id = msg.session_id if len(msg.session_id) > 0 else "default"
			if msg.has_options {
				disc_opts = clone_acp_session_options(msg.options, allocator)
				has_opts = true
			}
		}
	}

	stored_mcp_sec := make([dynamic]string, 0, 4, allocator)
	for msp in mcp_servers {
		for ev in msp.env {
			if len(ev.value) >= 4 {
				append(&stored_mcp_sec, strings.clone(ev.value, allocator))
			}
		}
	}

	ps^ = ACP_Persistent_Session{
		sp               = sp,
		active           = true,
		session_id       = strings.clone(session_id, allocator),
		next_req_id      = 3,
		turn_count       = 0,
		provider         = cfg.provider,
		custom_acp_cmd   = strings.clone(cfg.custom_acp_cmd, allocator) if len(cfg.custom_acp_cmd) > 0 else "",
		applied_model    = strings.clone(disc_opts.current_model, allocator) if len(disc_opts.current_model) > 0 else "",
		applied_thinking = strings.clone(disc_opts.current_thinking, allocator) if len(disc_opts.current_thinking) > 0 else "",
		options          = disc_opts,
		mcp_secrets      = stored_mcp_sec,
		allocator        = allocator,
	}

	if has_opts {
		sink(sink_user, Stream_Event{
			kind            = .Session_Options,
			session_options = ps.options,
		})
	}
	return true
}

acp_run_prompt_persistent :: proc(
	ps: ^ACP_Persistent_Session,
	cfg: Inference_Config,
	req: Prompt_Request,
	cancel_flag: ^bool,
	sink: Event_Sink_Proc,
	sink_user: rawptr,
	override_argv: []string = nil,
	mcp_servers: []ACP_MCP_Server_Spec = nil,
	selection_delta: string = "",
	allocator := context.allocator,
) {
	if sink == nil || ps == nil {
		return
	}
	argv := override_argv
	if len(argv) == 0 {
		built, ok := acp_build_command(cfg, context.temp_allocator)
		if !ok || len(built) == 0 {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "Invalid or empty ACP command configuration"})
			return
		}
		argv = built
	}

	if ps.active && (ps.provider != cfg.provider || ps.custom_acp_cmd != cfg.custom_acp_cmd || ps.sp.out_eof || ps.sp.reaped) {
		acp_persistent_destroy(ps)
	}

	timeout_ms := cfg.timeout_ms if cfg.timeout_ms > 0 else i32(90_000)
	allow_mcp_perm := len(mcp_servers) > 0

	for attempt in 0 ..< 2 {
		start := time.tick_now()
		reused := ps.active
		if !ps.active {
			if !acp_spawn_and_handshake_persistent(ps, cfg, argv, len(override_argv) == 0, mcp_servers, cancel_flag, sink, sink_user, start, timeout_ms, allocator) {
				return
			}
		}

		clear(&ps.sp.stderr_buf)

		cfg_eof, cfg_canc := acp_apply_session_model_and_thinking(ps, cfg.model, cfg.thinking_level, cancel_flag, start, timeout_ms, allow_mcp_perm)
		if cfg_canc {
			sink(sink_user, Stream_Event{kind = .Done})
			return
		}
		if cfg_eof {
			acp_persistent_destroy(ps)
			if reused && attempt == 0 {
				continue
			}
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "ACP session ended while applying model configuration"})
			return
		}

		user_turn := extract_last_user_message(req)
		prompt_text := build_acp_turn_prompt(req.system_prompt, user_turn, ps.turn_count == 0, selection_delta, context.temp_allocator)

		req_id := ps.next_req_id
		ps.next_req_id += 1

		prompt_params: strings.Builder
		strings.builder_init_len_cap(&prompt_params, 0, len(prompt_text) + 128, context.temp_allocator)
		strings.write_string(&prompt_params, `{"sessionId":`)
		jnet.json_append_escaped(&prompt_params, ps.session_id)
		strings.write_string(&prompt_params, `,"prompt":[{"type":"text","text":`)
		jnet.json_append_escaped(&prompt_params, prompt_text)
		strings.write_string(&prompt_params, `}]}`)

		if !write_all_pipe(ps.sp.in_w, acp_encode_request(req_id, "session/prompt", strings.to_string(prompt_params), context.temp_allocator)) {
			acp_persistent_destroy(ps)
			if reused && attempt == 0 {
				continue
			}
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "Failed to send ACP session/prompt request"})
			return
		}

		sink(sink_user, Stream_Event{kind = .Progress, phase_text = "Thinking..."})

		received_any_event := false
		for {
			line, got, cancelled, timed_out, eof := acp_read_next_line(&ps.sp, cancel_flag, start, timeout_ms, context.temp_allocator)
			if cancelled {
				cancel_params: strings.Builder
				strings.builder_init_len_cap(&cancel_params, 0, len(ps.session_id) + 32, context.temp_allocator)
				strings.write_string(&cancel_params, `{"sessionId":`)
				jnet.json_append_escaped(&cancel_params, ps.session_id)
				strings.write_byte(&cancel_params, '}')
				preserved := false
				if write_all_pipe(ps.sp.in_w, acp_encode_notification("session/cancel", strings.to_string(cancel_params), context.temp_allocator)) {
					ack_start := time.tick_now()
					for {
						aline, agot, _, atimed, aeof := acp_read_next_line(&ps.sp, nil, ack_start, ACP_CANCEL_ACK_TIMEOUT_MS, context.temp_allocator)
						if atimed || aeof || !agot {
							break
						}
						amsg := acp_parse_line(aline, context.temp_allocator)
						if amsg.kind == .Server_Request {
							acp_handle_server_request(&ps.sp, amsg, false)
						} else if amsg.kind == .Result && amsg.id == req_id {
							if amsg.stop_reason == "cancelled" || amsg.stop_reason == "end_turn" {
								preserved = true
							}
							break
						} else if amsg.kind == .Error && amsg.id == req_id {
							preserved = true
							break
						}
					}
				}
				if !preserved {
					acp_persistent_destroy(ps)
				}
				sink(sink_user, Stream_Event{kind = .Done})
				return
			}
			if timed_out {
				acp_persistent_destroy(ps)
				sink(sink_user, Stream_Event{kind = .Error, err_msg = "ACP response timed out"})
				return
			}
			if eof || !got {
				red_secs := collect_acp_redaction_secrets(cfg.api_key, mcp_servers, ps.mcp_secrets[:], context.temp_allocator)
				err_str := acp_format_error_with_stderr("ACP process ended unexpectedly", ps.sp.stderr_buf[:], cfg.api_key, context.temp_allocator, red_secs)
				acp_persistent_destroy(ps)
				if reused && !received_any_event && attempt == 0 {
					break
				}
				sink(sink_user, Stream_Event{kind = .Error, err_msg = err_str})
				return
			}

			received_any_event = true
			msg := acp_parse_line(line, context.temp_allocator)
			#partial switch msg.kind {
			case .Server_Request:
				acp_handle_server_request(&ps.sp, msg, allow_mcp_perm)
			case .Update_Delta:
				if len(msg.text) > 0 {
					sink(sink_user, Stream_Event{kind = .Delta, text = msg.text})
				}
			case .Update_Thought:
				if len(msg.thought_text) > 0 {
					sink(sink_user, Stream_Event{
						kind          = .Progress,
						phase_text    = "Thinking...",
						thought_delta = msg.thought_text,
					})
				}
			case .Update_Tool_Call:
				if len(msg.tool_call.name) > 0 {
					sink(sink_user, Stream_Event{
						kind       = .Progress,
						phase_text = fmt.tprintf("Running %s...", msg.tool_call.name),
					})
				}
				sink(sink_user, Stream_Event{kind = .Tool_Use, tool_call = msg.tool_call})
			case .Error:
				if msg.id == req_id || msg.id == 0 {
					red_secs := collect_acp_redaction_secrets(cfg.api_key, mcp_servers, ps.mcp_secrets[:], context.temp_allocator)
					formatted := acp_format_error_with_stderr(msg.err_msg, ps.sp.stderr_buf[:], cfg.api_key, context.temp_allocator, red_secs)
					sink(sink_user, Stream_Event{kind = .Error, err_msg = acp_enrich_auth_error(cfg.provider, formatted, ps.sp.stderr_buf[:])})
					return
				}
			case .Result:
				if msg.id == req_id {
					ps.turn_count += 1
					sink(sink_user, Stream_Event{kind = .Done})
					return
				}
			}
		}
	}
}

acp_run_prompt_oneshot :: proc(
	cfg: Inference_Config,
	req: Prompt_Request,
	cancel_flag: ^bool,
	sink: Event_Sink_Proc,
	sink_user: rawptr,
	override_argv: []string = nil,
) {
	if sink == nil {
		return
	}
	argv := override_argv
	if len(argv) == 0 {
		built, ok := acp_build_command(cfg, context.temp_allocator)
		if !ok || len(built) == 0 {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "Invalid or empty ACP command configuration"})
			return
		}
		argv = built
	}

	ps: ACP_Persistent_Session
	defer acp_persistent_destroy(&ps)

	timeout_ms := cfg.timeout_ms if cfg.timeout_ms > 0 else i32(90_000)
	start := time.tick_now()
	if !acp_spawn_and_handshake_persistent(&ps, cfg, argv, len(override_argv) == 0, nil, cancel_flag, sink, sink_user, start, timeout_ms, context.allocator) {
		return
	}

	cfg_eof, cfg_canc := acp_apply_session_model_and_thinking(&ps, cfg.model, cfg.thinking_level, cancel_flag, start, timeout_ms, false)
	if cfg_canc {
		sink(sink_user, Stream_Event{kind = .Done})
		return
	}
	if cfg_eof {
		sink(sink_user, Stream_Event{kind = .Error, err_msg = "ACP process closed before prompt"})
		return
	}

	cur_prompt_text := build_acp_prompt_text(req, context.temp_allocator)
	req_id := ps.next_req_id
	ps.next_req_id += 1

	prompt_params: strings.Builder
	strings.builder_init_len_cap(&prompt_params, 0, len(cur_prompt_text) + 128, context.temp_allocator)
	strings.write_string(&prompt_params, `{"sessionId":`)
	jnet.json_append_escaped(&prompt_params, ps.session_id)
	strings.write_string(&prompt_params, `,"prompt":[{"type":"text","text":`)
	jnet.json_append_escaped(&prompt_params, cur_prompt_text)
	strings.write_string(&prompt_params, `}]}`)

	if !write_all_pipe(ps.sp.in_w, acp_encode_request(req_id, "session/prompt", strings.to_string(prompt_params), context.temp_allocator)) {
		sink(sink_user, Stream_Event{kind = .Error, err_msg = "Failed to send ACP session/prompt request"})
		return
	}

	for {
		line, got, cancelled, timed_out, eof := acp_read_next_line(&ps.sp, cancel_flag, start, timeout_ms, context.temp_allocator)
		if cancelled {
			cancel_params: strings.Builder
			strings.builder_init_len_cap(&cancel_params, 0, len(ps.session_id) + 32, context.temp_allocator)
			strings.write_string(&cancel_params, `{"sessionId":`)
			jnet.json_append_escaped(&cancel_params, ps.session_id)
			strings.write_byte(&cancel_params, '}')
			_ = write_all_pipe(ps.sp.in_w, acp_encode_notification("session/cancel", strings.to_string(cancel_params), context.temp_allocator))
			if !ps.sp.in_closed && ps.sp.in_w != nil {
				_ = os.close(ps.sp.in_w)
				ps.sp.in_closed = true
			}
			sink(sink_user, Stream_Event{kind = .Done})
			return
		}
		if timed_out {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "ACP response timed out"})
			return
		}
		if eof || !got {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = acp_format_error_with_stderr("ACP process ended unexpectedly", ps.sp.stderr_buf[:], cfg.api_key)})
			return
		}

		msg := acp_parse_line(line, context.temp_allocator)
		#partial switch msg.kind {
		case .Server_Request:
			acp_handle_server_request(&ps.sp, msg, false)
		case .Update_Delta:
			if len(msg.text) > 0 {
				sink(sink_user, Stream_Event{kind = .Delta, text = msg.text})
			}
		case .Update_Thought:
			if len(msg.thought_text) > 0 {
				sink(sink_user, Stream_Event{
					kind          = .Progress,
					phase_text    = "Thinking...",
					thought_delta = msg.thought_text,
				})
			}
		case .Update_Tool_Call:
			sink(sink_user, Stream_Event{kind = .Tool_Use, tool_call = msg.tool_call})
		case .Error:
			if msg.id == req_id || msg.id == 0 {
				formatted := acp_format_error_with_stderr(msg.err_msg, ps.sp.stderr_buf[:], cfg.api_key)
				sink(sink_user, Stream_Event{kind = .Error, err_msg = acp_enrich_auth_error(cfg.provider, formatted, ps.sp.stderr_buf[:])})
				return
			}
		case .Result:
			if msg.id == req_id {
				sink(sink_user, Stream_Event{kind = .Done})
				return
			}
		}
	}
}

acp_run_prompt :: proc(
	cfg: Inference_Config,
	req: Prompt_Request,
	cancel_flag: ^bool,
	sink: Event_Sink_Proc,
	sink_user: rawptr,
	override_argv: []string = nil,
	tool_executor: Tool_Executor = {},
	max_tool_rounds: int = 0,
) {
	_ = tool_executor
	_ = max_tool_rounds
	acp_run_prompt_oneshot(cfg, req, cancel_flag, sink, sink_user, override_argv)
}

acp_test_connection :: proc(
	cfg: Inference_Config,
	cancel_flag: ^bool,
	override_argv: []string = nil,
	allocator := context.allocator,
) -> (bool, string) {
	argv := override_argv
	if len(argv) == 0 {
		built, ok := acp_build_command(cfg, context.temp_allocator)
		if !ok || len(built) == 0 {
			return false, strings.clone("Invalid ACP command configuration", allocator)
		}
		argv = built
	}

	sp, spawned, spawn_err := acp_spawn_pipes(argv, len(override_argv) == 0, context.allocator)
	if !spawned {
		return false, strings.clone(spawn_err, allocator)
	}
	defer acp_close_and_reap(&sp)

	timeout_ms := cfg.timeout_ms if cfg.timeout_ms > 0 else i32(10_000)
	start := time.tick_now()

	init_req := acp_encode_request(1, "initialize", `{"protocolVersion":1,"clientCapabilities":{}}`, context.temp_allocator)
	if !write_all_pipe(sp.in_w, init_req) {
		return false, strings.clone("Failed to write ACP initialize handshake", allocator)
	}

	for {
		line, got, cancelled, timed_out, eof := acp_read_next_line(&sp, cancel_flag, start, timeout_ms, context.temp_allocator)
		if cancelled {
			return false, strings.clone("Connection test cancelled", allocator)
		}
		if timed_out {
			return false, strings.clone("ACP initialize handshake timed out", allocator)
		}
		if eof || !got {
			return false, acp_format_error_with_stderr("ACP process exited before initialize completed", sp.stderr_buf[:], cfg.api_key, allocator)
		}
		msg := acp_parse_line(line, context.temp_allocator)
		if msg.kind == .Server_Request {
			acp_handle_server_request(&sp, msg, false)
		} else if msg.kind == .Error && msg.id == 1 {
			return false, acp_format_error_with_stderr(msg.err_msg, sp.stderr_buf[:], cfg.api_key, allocator)
		} else if msg.kind == .Result && msg.id == 1 {
			return true, strings.clone(fmt.tprintf("Connected to %s", provider_display_name(cfg.provider)), allocator)
		}
	}
}
