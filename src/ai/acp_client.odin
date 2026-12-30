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

ACP_Message_Kind :: enum u8 {
	Invalid,
	Result,
	Error,
	Update_Delta,
	Update_Tool_Call,
	Update_Done,
	Server_Request,
	Notification_Other,
}

ACP_Parsed_Message :: struct {
	kind:       ACP_Message_Kind,
	id:         i64,
	id_raw:     string,
	session_id: string,
	method:     string,
	text:       string,
	tool_call:  Tool_Call,
	err_msg:    string,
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
	} else if update_kind == "tool_call" {
		out.kind = .Update_Tool_Call
		out.tool_call = Tool_Call{
			id             = tc_id,
			name           = tc_name,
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
					if rk == "sessionId" {
						if sv, sok := json_read_nullable_string(&sc, allocator); sok {
							out.session_id = sv
						}
					} else if rk == "stopReason" {
						if sr, srok := json_read_nullable_string(&sc, allocator); srok {
							out.text = sr
						}
					} else {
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
					if pk == "sessionId" {
						if sv, sok := json_read_nullable_string(&sc, allocator); sok {
							out.session_id = sv
						}
					} else if pk == "update" {
						parse_acp_update_obj(&sc, &out, allocator)
					} else {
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
acp_spawn_pipes :: proc(argv: []string, resolve_bare := true) -> (ACP_Session_Pipes, bool, string) {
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
		line_buf    = make([dynamic]u8, 0, 4096),
		stderr_buf  = make([dynamic]u8, 0, 1024),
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
	delete(sp.stderr_buf)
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
acp_format_error_with_stderr :: proc(base_msg: string, stderr_bytes: []u8, extra_secret: string, allocator := context.temp_allocator) -> string {
	err_txt := strings.trim_space(string(stderr_bytes))
	raw := base_msg
	if len(err_txt) > 0 {
		raw = fmt.tprintf("%s: %s", base_msg, err_txt)
	}
	extras: [1]string
	extras_slice: []string = nil
	if len(extra_secret) > 0 {
		extras[0] = extra_secret
		extras_slice = extras[:]
	}
	return sec.redact_text(raw, extras_slice, allocator)
}

@(private="file")
sanitize_xml_attr_name :: proc(raw: string, allocator := context.temp_allocator) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(raw) + 4, allocator)
	for i in 0 ..< len(raw) {
		ch := raw[i]
		if ch == '"' || ch == '\'' || ch == '<' || ch == '>' || ch == '&' || ch < 0x20 || ch == 0x7f {
			continue
		}
		strings.write_byte(&sb, ch)
	}
	res := strings.trim_space(strings.to_string(sb))
	return res if len(res) > 0 else "tool"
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

	sp, spawned, spawn_err := acp_spawn_pipes(argv, len(override_argv) == 0)
	if !spawned {
		sink(sink_user, Stream_Event{kind = .Error, err_msg = spawn_err})
		return
	}
	defer acp_close_and_reap(&sp)

	timeout_ms := cfg.timeout_ms if cfg.timeout_ms > 0 else i32(90_000)
	start := time.tick_now()

	init_req := acp_encode_request(1, "initialize", `{"protocolVersion":1,"clientCapabilities":{}}`, context.temp_allocator)
	if !write_all_pipe(sp.in_w, init_req) {
		sink(sink_user, Stream_Event{kind = .Error, err_msg = "Failed to send ACP initialize request"})
		return
	}

	init_ok := false
	for !init_ok {
		line, got, cancelled, timed_out, eof := acp_read_next_line(&sp, cancel_flag, start, timeout_ms, context.temp_allocator)
		if cancelled {
			sink(sink_user, Stream_Event{kind = .Done})
			return
		}
		if timed_out {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "ACP initialize timed out"})
			return
		}
		if eof || !got {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = acp_format_error_with_stderr("ACP process closed before initialize", sp.stderr_buf[:], cfg.api_key)})
			return
		}
		msg := acp_parse_line(line, context.temp_allocator)
		if msg.kind == .Server_Request {
			_ = write_all_pipe(sp.in_w, acp_encode_method_not_supported(msg.id_raw, msg.id, context.temp_allocator))
		} else if msg.kind == .Error && msg.id == 1 {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = acp_format_error_with_stderr(msg.err_msg, sp.stderr_buf[:], cfg.api_key)})
			return
		} else if msg.kind == .Result && msg.id == 1 {
			init_ok = true
		}
	}

	cwd_str, cwd_err := os.get_working_directory(context.temp_allocator)
	if cwd_err != nil || len(cwd_str) == 0 {
		cwd_str = "."
	}
	new_params: strings.Builder
	strings.builder_init_len_cap(&new_params, 0, len(cwd_str) + 32, context.temp_allocator)
	strings.write_string(&new_params, `{"cwd":`)
	jnet.json_append_escaped(&new_params, cwd_str)
	strings.write_string(&new_params, `,"mcpServers":[]}`)

	if !write_all_pipe(sp.in_w, acp_encode_request(2, "session/new", strings.to_string(new_params), context.temp_allocator)) {
		sink(sink_user, Stream_Event{kind = .Error, err_msg = "Failed to send ACP session/new request"})
		return
	}

	session_id := ""
	for len(session_id) == 0 {
		line, got, cancelled, timed_out, eof := acp_read_next_line(&sp, cancel_flag, start, timeout_ms, context.temp_allocator)
		if cancelled {
			sink(sink_user, Stream_Event{kind = .Done})
			return
		}
		if timed_out {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "ACP session/new timed out"})
			return
		}
		if eof || !got {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = acp_format_error_with_stderr("ACP process closed before session/new", sp.stderr_buf[:], cfg.api_key)})
			return
		}
		msg := acp_parse_line(line, context.temp_allocator)
		if msg.kind == .Server_Request {
			_ = write_all_pipe(sp.in_w, acp_encode_method_not_supported(msg.id_raw, msg.id, context.temp_allocator))
		} else if msg.kind == .Error && msg.id == 2 {
			formatted := acp_format_error_with_stderr(msg.err_msg, sp.stderr_buf[:], cfg.api_key)
			sink(sink_user, Stream_Event{kind = .Error, err_msg = acp_enrich_auth_error(cfg.provider, formatted, sp.stderr_buf[:])})
			return
		} else if msg.kind == .Result && msg.id == 2 {
			session_id = msg.session_id if len(msg.session_id) > 0 else "default"
		}
	}

	eff_rounds := 0
	if tool_executor.execute != nil {
		eff_rounds = max_tool_rounds if max_tool_rounds > 0 else DEFAULT_MAX_TOOL_ROUNDS
		if eff_rounds > 8 {
			eff_rounds = 8
		}
	}

	cur_prompt_text := build_acp_prompt_text(req, context.allocator)
	defer if len(cur_prompt_text) > 0 { delete(cur_prompt_text) }

	req_id: i64 = 3
	total_tool_calls := 0
	mutations_used := 0
	saw_untrusted_web := false

	for round := 0; round <= eff_rounds; round += 1 {
		prompt_params: strings.Builder
		strings.builder_init_len_cap(&prompt_params, 0, len(cur_prompt_text) + 128, context.temp_allocator)
		strings.write_string(&prompt_params, `{"sessionId":`)
		jnet.json_append_escaped(&prompt_params, session_id)
		strings.write_string(&prompt_params, `,"prompt":[{"type":"text","text":`)
		jnet.json_append_escaped(&prompt_params, cur_prompt_text)
		strings.write_string(&prompt_params, `}]}`)

		if !write_all_pipe(sp.in_w, acp_encode_request(req_id, "session/prompt", strings.to_string(prompt_params), context.temp_allocator)) {
			sink(sink_user, Stream_Event{kind = .Error, err_msg = "Failed to send ACP session/prompt request"})
			return
		}

		round_raw: strings.Builder
		strings.builder_init_len_cap(&round_raw, 0, 512, context.allocator)
		defer strings.builder_destroy(&round_raw)

		stream_filter: ACP_Action_Stream_Filter
		acp_stream_filter_init(&stream_filter, context.allocator)
		defer acp_stream_filter_destroy(&stream_filter)

		round_done := false
		for !round_done {
			line, got, cancelled, timed_out, eof := acp_read_next_line(&sp, cancel_flag, start, timeout_ms, context.temp_allocator)
			if cancelled {
				cancel_params: strings.Builder
				strings.builder_init_len_cap(&cancel_params, 0, len(session_id) + 32, context.temp_allocator)
				strings.write_string(&cancel_params, `{"sessionId":`)
				jnet.json_append_escaped(&cancel_params, session_id)
				strings.write_byte(&cancel_params, '}')
				_ = write_all_pipe(sp.in_w, acp_encode_notification("session/cancel", strings.to_string(cancel_params), context.temp_allocator))
				if !sp.in_closed && sp.in_w != nil {
					_ = os.close(sp.in_w)
					sp.in_closed = true
				}
				sink(sink_user, Stream_Event{kind = .Done})
				return
			}
			if timed_out {
				sink(sink_user, Stream_Event{kind = .Error, err_msg = "ACP response timed out"})
				return
			}
			if eof || !got {
				sink(sink_user, Stream_Event{kind = .Error, err_msg = acp_format_error_with_stderr("ACP process ended unexpectedly", sp.stderr_buf[:], cfg.api_key)})
				return
			}

			msg := acp_parse_line(line, context.temp_allocator)
			#partial switch msg.kind {
			case .Server_Request:
				_ = write_all_pipe(sp.in_w, acp_encode_method_not_supported(msg.id_raw, msg.id, context.temp_allocator))
			case .Update_Delta:
				if len(msg.text) > 0 {
					strings.write_string(&round_raw, msg.text)
					if tool_executor.execute != nil {
						acp_stream_filter_push(&stream_filter, msg.text, sink, sink_user)
					} else {
						sink(sink_user, Stream_Event{kind = .Delta, text = msg.text})
					}
				}
			case .Update_Tool_Call:
				sink(sink_user, Stream_Event{kind = .Tool_Use, tool_call = msg.tool_call})
			case .Error:
				formatted := acp_format_error_with_stderr(msg.err_msg, sp.stderr_buf[:], cfg.api_key)
				sink(sink_user, Stream_Event{kind = .Error, err_msg = acp_enrich_auth_error(cfg.provider, formatted, sp.stderr_buf[:])})
				return
			case .Result:
				if msg.id == req_id {
					if tool_executor.execute != nil {
						acp_stream_filter_flush(&stream_filter, sink, sink_user)
					}
					round_done = true
				}
			}
		}

		if tool_executor.execute == nil || round >= eff_rounds {
			sink(sink_user, Stream_Event{kind = .Done})
			return
		}

		action_calls, clean_round := extract_acp_action_blocks(strings.to_string(round_raw), context.allocator)
		if len(clean_round) > 0 {
			delete(clean_round)
		}
		if len(action_calls) == 0 {
			sink(sink_user, Stream_Event{kind = .Done})
			return
		}
		defer {
			for i in 0 ..< len(action_calls) {
				destroy_tool_call(&action_calls[i])
			}
			delete(action_calls)
		}

		res_sb: strings.Builder
		strings.builder_init_len_cap(&res_sb, 0, 1024, context.allocator)
		for tc, tc_idx in action_calls {
			if cancel_flag != nil && sync.atomic_load(cancel_flag) {
				strings.builder_destroy(&res_sb)
				sink(sink_user, Stream_Event{kind = .Done})
				return
			}
			safe_attr := sanitize_xml_attr_name(tc.name, context.temp_allocator)
			if tc_idx >= MAX_TOOL_CALLS_PER_ROUND || total_tool_calls >= MAX_TOTAL_TOOL_CALLS {
				fmt.sbprintf(&res_sb, "<working_avocado_action_result name=\"%s\" error=\"true\">Tool limit reached for this turn.</working_avocado_action_result>\n", safe_attr)
				continue
			}
			if is_untrusted_web_tool(tc.name) {
				saw_untrusted_web = true
			}
			eff_tc := tc
			eff_tc.after_untrusted_web = saw_untrusted_web
			eff_tc.origin = .ACP
			if is_mutation_tool(tc.name) {
				if mutations_used >= MAX_MUTATIONS_PER_TURN {
					fmt.sbprintf(&res_sb, "<working_avocado_action_result name=\"%s\" error=\"true\">Mutation limit reached (max 8 per turn).</working_avocado_action_result>\n", safe_attr)
					continue
				}
				mutations_used += 1
			}
			total_tool_calls += 1
			tr := tool_executor.execute(tool_executor.user, eff_tc, cancel_flag, context.allocator)
			if len(tr.action_summary) > 0 {
				sink(sink_user, Stream_Event{
					kind           = .Tool_Use,
					tool_call      = eff_tc,
					action_summary = tr.action_summary,
				})
			}
			safe_body := wrap_untrusted_web_data(tr.content, safe_attr, context.temp_allocator)
			err_attr := "true" if tr.is_error else "false"
			fmt.sbprintf(&res_sb, "<working_avocado_action_result name=\"%s\" error=\"%s\">\n%s\n</working_avocado_action_result>\n", safe_attr, err_attr, safe_body)
			destroy_tool_result(&tr, context.allocator)
		}
		strings.write_string(&res_sb, "Continue responding to the user based on the action results above. Emit another <working_avocado_action> only if needed.")

		if len(cur_prompt_text) > 0 {
			delete(cur_prompt_text)
		}
		cur_prompt_text = strings.to_string(res_sb)
		req_id += 1
	}

	sink(sink_user, Stream_Event{kind = .Done})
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

	sp, spawned, spawn_err := acp_spawn_pipes(argv, len(override_argv) == 0)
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
			_ = write_all_pipe(sp.in_w, acp_encode_method_not_supported(msg.id_raw, msg.id, context.temp_allocator))
		} else if msg.kind == .Error && msg.id == 1 {
			return false, acp_format_error_with_stderr(msg.err_msg, sp.stderr_buf[:], cfg.api_key, allocator)
		} else if msg.kind == .Result && msg.id == 1 {
			return true, strings.clone(fmt.tprintf("Connected via %s", provider_display_name(cfg.provider)), allocator)
		}
	}
}
