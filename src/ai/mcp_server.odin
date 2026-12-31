package ai

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import jnet "jatelo:net"
import "../model"
import "../sec"

MCP_Tool_Handler_Proc :: #type proc(
	user: rawptr,
	tool_name: string,
	args_json: string,
	allocator: mem.Allocator,
) -> (content: string, is_error: bool)

MCP_IPC_Request :: struct {
	token:     string,
	tool_name: string,
	args_json: string,
}

MCP_IPC_Response :: struct {
	ok:       bool,
	content:  string,
	is_error: bool,
	err_msg:  string,
}

destroy_mcp_ipc_request :: proc(r: ^MCP_IPC_Request, alloc := context.allocator) {
	if r == nil { return }
	sec.wipe_string(&r.token, alloc)
	if len(r.tool_name) > 0 { delete(r.tool_name, alloc); r.tool_name = "" }
	if len(r.args_json) > 0 { delete(r.args_json, alloc); r.args_json = "" }
}

destroy_mcp_ipc_response :: proc(r: ^MCP_IPC_Response, alloc := context.allocator) {
	if r == nil { return }
	if len(r.content) > 0 { delete(r.content, alloc); r.content = "" }
	if len(r.err_msg) > 0 { delete(r.err_msg, alloc); r.err_msg = "" }
	r.ok = false
	r.is_error = false
}

mcp_encode_ipc_request :: proc(
	token: string,
	tool_name: string,
	args_json: string,
	allocator := context.allocator,
) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(token) + len(tool_name) + len(args_json) + 64, allocator)
	strings.write_byte(&sb, '{')
	jnet.json_write_string_field(&sb, "token", token, false)
	jnet.json_write_string_field(&sb, "tool_name", tool_name, true)
	jnet.json_write_string_field(&sb, "args_json", args_json if len(args_json) > 0 else "{}", true)
	strings.write_byte(&sb, '}')
	return strings.to_string(sb)
}

mcp_decode_ipc_request :: proc(
	line: string,
	allocator := context.allocator,
) -> (MCP_IPC_Request, bool) {
	trimmed := strings.trim_space(line)
	if len(trimmed) == 0 {
		return {}, false
	}
	sc := jnet.json_scanner_init(trimmed)
	if !jnet.json_expect_byte(&sc, '{') {
		return {}, false
	}
	out: MCP_IPC_Request
	first := true
	for key, has := jnet.json_object_next(&sc, &first, context.temp_allocator); has; key, has = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		switch key {
		case "token":
			if v, ok := jnet.json_read_string(&sc, context.temp_allocator); ok {
				if len(out.token) > 0 { sec.wipe_string(&out.token, allocator) }
				if len(v) > 0 { out.token = strings.clone(v, allocator) }
			} else {
				destroy_mcp_ipc_request(&out, allocator)
				return {}, false
			}
		case "tool_name":
			if v, ok := jnet.json_read_string(&sc, context.temp_allocator); ok {
				if len(out.tool_name) > 0 { delete(out.tool_name, allocator); out.tool_name = "" }
				if len(v) > 0 { out.tool_name = strings.clone(v, allocator) }
			} else {
				destroy_mcp_ipc_request(&out, allocator)
				return {}, false
			}
		case "args_json":
			if v, ok := jnet.json_read_string(&sc, context.temp_allocator); ok {
				if len(out.args_json) > 0 { delete(out.args_json, allocator); out.args_json = "" }
				if len(v) > 0 { out.args_json = strings.clone(v, allocator) }
			} else {
				destroy_mcp_ipc_request(&out, allocator)
				return {}, false
			}
		case:
			if !jnet.json_skip_value(&sc) {
				destroy_mcp_ipc_request(&out, allocator)
				return {}, false
			}
		}
	}
	if sc.err || !jnet.json_at_end(&sc) || len(out.tool_name) == 0 {
		destroy_mcp_ipc_request(&out, allocator)
		return {}, false
	}
	if len(out.args_json) == 0 {
		out.args_json = strings.clone("{}", allocator)
	}
	return out, true
}

mcp_encode_ipc_response :: proc(resp: MCP_IPC_Response, allocator := context.allocator) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(resp.content) + len(resp.err_msg) + 64, allocator)
	strings.write_byte(&sb, '{')
	jnet.json_write_bool_field(&sb, "ok", resp.ok, false)
	jnet.json_write_string_field(&sb, "content", resp.content, true)
	jnet.json_write_bool_field(&sb, "is_error", resp.is_error, true)
	jnet.json_write_string_field(&sb, "err_msg", resp.err_msg, true)
	strings.write_byte(&sb, '}')
	return strings.to_string(sb)
}

mcp_decode_ipc_response :: proc(
	line: string,
	allocator := context.allocator,
) -> (MCP_IPC_Response, bool) {
	trimmed := strings.trim_space(line)
	if len(trimmed) == 0 {
		return {}, false
	}
	sc := jnet.json_scanner_init(trimmed)
	if !jnet.json_expect_byte(&sc, '{') {
		return {}, false
	}
	out: MCP_IPC_Response
	first := true
	for key, has := jnet.json_object_next(&sc, &first, context.temp_allocator); has; key, has = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		switch key {
		case "ok":
			if v, ok := jnet.json_read_bool(&sc); ok {
				out.ok = v
			} else {
				destroy_mcp_ipc_response(&out, allocator)
				return {}, false
			}
		case "content":
			if v, ok := jnet.json_read_string(&sc, context.temp_allocator); ok {
				if len(out.content) > 0 { delete(out.content, allocator); out.content = "" }
				if len(v) > 0 { out.content = strings.clone(v, allocator) }
			} else {
				destroy_mcp_ipc_response(&out, allocator)
				return {}, false
			}
		case "is_error":
			if v, ok := jnet.json_read_bool(&sc); ok {
				out.is_error = v
			} else {
				destroy_mcp_ipc_response(&out, allocator)
				return {}, false
			}
		case "err_msg":
			if v, ok := jnet.json_read_string(&sc, context.temp_allocator); ok {
				if len(out.err_msg) > 0 { delete(out.err_msg, allocator); out.err_msg = "" }
				if len(v) > 0 { out.err_msg = strings.clone(v, allocator) }
			} else {
				destroy_mcp_ipc_response(&out, allocator)
				return {}, false
			}
		case:
			if !jnet.json_skip_value(&sc) {
				destroy_mcp_ipc_response(&out, allocator)
				return {}, false
			}
		}
	}
	if sc.err || !jnet.json_at_end(&sc) {
		destroy_mcp_ipc_response(&out, allocator)
		return {}, false
	}
	return out, true
}

@(private="file")
mcp_encode_error :: proc(id_raw: string, code: int, message: string, allocator: mem.Allocator) -> string {
	eff_id := id_raw if len(id_raw) > 0 else "null"
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(eff_id) + len(message) + 64, allocator)
	strings.write_string(&sb, `{"jsonrpc":"2.0","id":`)
	strings.write_string(&sb, eff_id)
	strings.write_string(&sb, `,"error":{"code":`)
	strings.write_int(&sb, code)
	strings.write_string(&sb, `,"message":`)
	jnet.json_append_escaped(&sb, message)
	strings.write_string(&sb, `}}`)
	return strings.to_string(sb)
}

@(private="file")
mcp_encode_result :: proc(id_raw: string, result_json: string, allocator: mem.Allocator) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(id_raw) + len(result_json) + 48, allocator)
	strings.write_string(&sb, `{"jsonrpc":"2.0","id":`)
	strings.write_string(&sb, id_raw)
	strings.write_string(&sb, `,"result":`)
	strings.write_string(&sb, result_json)
	strings.write_byte(&sb, '}')
	return strings.to_string(sb)
}

@(private="file")
mcp_capture_raw :: proc(sc: ^jnet.JSON_Scanner, allocator: mem.Allocator) -> (string, bool) {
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

mcp_handle_jsonrpc_line :: proc(
	line: string,
	handler: MCP_Tool_Handler_Proc,
	handler_user: rawptr,
	allocator := context.allocator,
) -> (reply: string, has_reply: bool) {
	trimmed := strings.trim_space(line)
	if len(trimmed) == 0 {
		return "", false
	}

	sc := jnet.json_scanner_init(trimmed)
	if !jnet.json_expect_byte(&sc, '{') {
		return mcp_encode_error("null", -32700, "Parse error", allocator), true
	}

	has_id := false
	id_raw := ""
	method := ""
	params_raw := ""

	first := true
	for key, ok := jnet.json_object_next(&sc, &first, context.temp_allocator); ok; key, ok = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		switch key {
		case "id":
			if r, rok := mcp_capture_raw(&sc, context.temp_allocator); rok {
				id_raw = r
				has_id = true
			} else {
				return mcp_encode_error("null", -32700, "Parse error", allocator), true
			}
		case "method":
			if m, mok := jnet.json_read_string(&sc, context.temp_allocator); mok {
				method = m
			} else {
				return mcp_encode_error(id_raw, -32600, "Invalid Request", allocator), true
			}
		case "params":
			if p, pok := mcp_capture_raw(&sc, context.temp_allocator); pok {
				params_raw = p
			} else {
				return mcp_encode_error("null", -32700, "Parse error", allocator), true
			}
		case:
			if !jnet.json_skip_value(&sc) {
				return mcp_encode_error("null", -32700, "Parse error", allocator), true
			}
		}
	}

	if sc.err || !jnet.json_at_end(&sc) {
		return mcp_encode_error("null", -32700, "Parse error", allocator), true
	}

	if !has_id {
		return "", false
	}

	if len(method) == 0 {
		return mcp_encode_error(id_raw, -32600, "Invalid Request", allocator), true
	}

	switch method {
	case "initialize":
		proto_ver := "2024-11-05"
		if len(params_raw) > 0 {
			psc := jnet.json_scanner_init(params_raw)
			if jnet.json_expect_byte(&psc, '{') {
				pf := true
				for pk, pok := jnet.json_object_next(&psc, &pf, context.temp_allocator); pok; pk, pok = jnet.json_object_next(&psc, &pf, context.temp_allocator) {
					if pk == "protocolVersion" {
						if pv, pvok := jnet.json_read_string(&psc, context.temp_allocator); pvok && len(strings.trim_space(pv)) > 0 {
							proto_ver = strings.trim_space(pv)
						}
					} else {
						_ = jnet.json_skip_value(&psc)
					}
				}
			}
		}
		rsb: strings.Builder
		strings.builder_init_len_cap(&rsb, 0, 256, context.temp_allocator)
		strings.write_string(&rsb, `{"protocolVersion":`)
		jnet.json_append_escaped(&rsb, proto_ver)
		strings.write_string(&rsb, `,"capabilities":{"tools":{}},"serverInfo":{"name":"working-avocado","version":`)
		jnet.json_append_escaped(&rsb, model.APP_VERSION)
		strings.write_string(&rsb, `}}`)
		return mcp_encode_result(id_raw, strings.to_string(rsb), allocator), true

	case "ping":
		return mcp_encode_result(id_raw, `{}`, allocator), true

	case "tools/list":
		defs := all_app_tool_defs(context.temp_allocator)
		rsb: strings.Builder
		strings.builder_init_len_cap(&rsb, 0, len(defs) * 320 + 64, context.temp_allocator)
		strings.write_string(&rsb, `{"tools":[`)
		for d, i in defs {
			if i > 0 { strings.write_byte(&rsb, ',') }
			strings.write_string(&rsb, `{"name":`)
			jnet.json_append_escaped(&rsb, d.name)
			strings.write_string(&rsb, `,"description":`)
			jnet.json_append_escaped(&rsb, d.description)
			strings.write_string(&rsb, `,"inputSchema":`)
			strings.write_string(&rsb, d.input_schema_json if len(d.input_schema_json) > 0 else `{"type":"object","properties":{}}`)
			strings.write_byte(&rsb, '}')
		}
		strings.write_string(&rsb, `]}`)
		return mcp_encode_result(id_raw, strings.to_string(rsb), allocator), true

	case "tools/call":
		tool_name := ""
		args_json := "{}"
		if len(params_raw) > 0 {
			psc := jnet.json_scanner_init(params_raw)
			if !jnet.json_expect_byte(&psc, '{') {
				return mcp_encode_error(id_raw, -32602, "Invalid params", allocator), true
			}
			pf := true
			for pk, pok := jnet.json_object_next(&psc, &pf, context.temp_allocator); pok; pk, pok = jnet.json_object_next(&psc, &pf, context.temp_allocator) {
				if pk == "name" {
					if v, vok := jnet.json_read_string(&psc, context.temp_allocator); vok {
						tool_name = strings.trim_space(v)
					} else {
						return mcp_encode_error(id_raw, -32602, "Invalid tool name", allocator), true
					}
				} else if pk == "arguments" {
					if v, vok := mcp_capture_raw(&psc, context.temp_allocator); vok {
						args_json = v
					} else {
						return mcp_encode_error(id_raw, -32602, "Invalid tool arguments", allocator), true
					}
				} else {
					_ = jnet.json_skip_value(&psc)
				}
			}
		}
		if !is_known_app_tool(tool_name) {
			return mcp_encode_error(id_raw, -32602, fmt.tprintf("Unknown tool: %s", tool_name), allocator), true
		}
		if handler == nil {
			return mcp_encode_error(id_raw, -32603, "MCP tool handler is not configured", allocator), true
		}
		content, is_err := handler(handler_user, tool_name, args_json, context.temp_allocator)
		rsb: strings.Builder
		strings.builder_init_len_cap(&rsb, 0, len(content) + 64, context.temp_allocator)
		strings.write_string(&rsb, `{"content":[{"type":"text","text":`)
		jnet.json_append_escaped(&rsb, content)
		strings.write_string(&rsb, `}],"isError":`)
		strings.write_string(&rsb, "true" if is_err else "false")
		strings.write_byte(&rsb, '}')
		return mcp_encode_result(id_raw, strings.to_string(rsb), allocator), true

	case:
		return mcp_encode_error(id_raw, -32601, "Method not found", allocator), true
	}
}

@(private="file")
mcp_write_all :: proc(f: ^os.File, s: string) -> bool {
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

mcp_serve_stdio :: proc(
	in_file: ^os.File,
	out_file: ^os.File,
	handler: MCP_Tool_Handler_Proc,
	handler_user: rawptr,
) {
	if in_file == nil || out_file == nil {
		return
	}
	line_buf := make([dynamic]u8, 0, 4096)
	defer delete(line_buf)
	tmp: [4096]u8
	oversize := false

	for {
		n, err := os.read(in_file, tmp[:])
		if n > 0 {
			for i in 0 ..< n {
				b := tmp[i]
				if b == '\n' {
					if oversize {
						err_line := `{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"Request exceeds maximum line size"}}` + "\n"
						_ = mcp_write_all(out_file, err_line)
						oversize = false
					} else if len(line_buf) > 0 {
						reply, has_reply := mcp_handle_jsonrpc_line(string(line_buf[:]), handler, handler_user, context.temp_allocator)
						if has_reply && len(reply) > 0 {
							out := strings.concatenate([]string{reply, "\n"}, context.temp_allocator)
							if !mcp_write_all(out_file, out) {
								return
							}
						}
					}
					clear(&line_buf)
					free_all(context.temp_allocator)
				} else if b == '\r' {
					continue
				} else {
					if len(line_buf) >= ACP_MAX_LINE_BYTES {
						oversize = true
					} else if !oversize {
						append(&line_buf, b)
					}
				}
			}
		}
		if err != nil || n == 0 {
			if !oversize && len(line_buf) > 0 {
				reply, has_reply := mcp_handle_jsonrpc_line(string(line_buf[:]), handler, handler_user, context.temp_allocator)
				if has_reply && len(reply) > 0 {
					out := strings.concatenate([]string{reply, "\n"}, context.temp_allocator)
					_ = mcp_write_all(out_file, out)
				}
			}
			break
		}
	}
}
