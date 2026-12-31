package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

@(private="file")
g_session_id: string

@(private="file")
g_turn_count: int

@(private="file")
g_has_mcp: bool

@(private="file")
g_model: string = "gemini-4-neon-high"

@(private="file")
g_thinking: string = "medium"

@(private="file")
g_should_exit: bool

@(private="file")
write_line :: proc(line: string) {
	raw := transmute([]u8)line
	written := 0
	for written < len(raw) {
		n, err := os.write(os.stdout, raw[written:])
		if err != nil || n <= 0 {
			return
		}
		written += n
	}
}

@(private="file")
write_parts :: proc(parts: []string) {
	write_line(strings.concatenate(parts, context.temp_allocator))
}

@(private="file")
extract_id :: proc(line: string) -> string {
	idx := strings.index(line, `"id":`)
	if idx < 0 {
		return "0"
	}
	pos := idx + 5
	for pos < len(line) && (line[pos] == ' ' || line[pos] == '\t') {
		pos += 1
	}
	start := pos
	for pos < len(line) && line[pos] >= '0' && line[pos] <= '9' {
		pos += 1
	}
	if pos > start {
		return line[start:pos]
	}
	return "0"
}

@(private="file")
extract_json_string_field :: proc(line: string, key: string) -> string {
	needle := strings.concatenate({`"`, key, `":"`}, context.temp_allocator)
	idx := strings.index(line, needle)
	if idx < 0 {
		return ""
	}
	start := idx + len(needle)
	end := start
	for end < len(line) && line[end] != '"' {
		if line[end] == '\\' && end + 1 < len(line) {
			end += 2
			continue
		}
		end += 1
	}
	return line[start:end]
}

@(private="file")
read_one_stdin_line :: proc(line_buf: ^[dynamic]u8) -> (string, bool) {
	tmp: [2048]u8
	for {
		for idx in 0 ..< len(line_buf^) {
			if (line_buf^)[idx] == '\n' {
				out := strings.clone(string((line_buf^)[:idx]), context.temp_allocator)
				rem := len(line_buf^) - (idx + 1)
				if rem > 0 {
					copy((line_buf^)[:rem], (line_buf^)[idx + 1:])
				}
				resize(line_buf, rem)
				return out, true
			}
		}
		n, err := os.read(os.stdin, tmp[:])
		if n > 0 {
			append(line_buf, ..tmp[:n])
			continue
		}
		if err != nil || n == 0 {
			if len(line_buf^) > 0 {
				out := strings.clone(string((line_buf^)[:]), context.temp_allocator)
				clear(line_buf)
				return out, true
			}
			return "", false
		}
	}
}

@(private="file")
handle_line :: proc(line: string, line_buf: ^[dynamic]u8) {
	trimmed := strings.trim_space(line)
	if len(trimmed) == 0 {
		return
	}
	id_str := extract_id(trimmed)
	if strings.contains(trimmed, `"method":"initialize"`) {
		write_parts({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"close":{}}}}}` + "\n"})
		return
	}
	if strings.contains(trimmed, `"method":"session/new"`) {
		g_has_mcp = strings.contains(trimmed, `"working-avocado"`)
		if len(g_session_id) == 0 {
			g_session_id = fmt.aprintf("mock-sess-%d", os.get_pid())
		}
		write_parts({
			`{"jsonrpc":"2.0","id":`, id_str,
			`,"result":{"sessionId":"`, g_session_id,
			`","configOptions":[{"id":"model","category":"model","currentValue":"`, g_model,
			`","options":[{"value":"gemini-4-neon-high","name":"Gemini 4 Neon High"},{"value":"gemini-helium","name":"Gemini Helium"}]},{"id":"thought_level","category":"thought_level","currentValue":"`, g_thinking,
			`","options":[{"value":"low","name":"Low"},{"value":"medium","name":"Medium"},{"value":"high","name":"High"},{"value":"xhigh","name":"XHigh"}]}],"models":{"currentModelId":"`, g_model,
			`","availableModels":[{"modelId":"gemini-4-neon-high","name":"Gemini 4 Neon High"},{"modelId":"gemini-helium","name":"Gemini Helium"}]}}}` + "\n",
		})
		return
	}
	if strings.contains(trimmed, `"method":"session/set_config_option"`) {
		cid := extract_json_string_field(trimmed, "configId")
		val := extract_json_string_field(trimmed, "value")
		if cid == "model" && len(val) > 0 {
			g_model = strings.clone(val)
		} else if cid == "thought_level" && len(val) > 0 {
			g_thinking = strings.clone(val)
		}
		write_parts({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{"configOptions":[]}}` + "\n"})
		return
	}
	if strings.contains(trimmed, `"method":"session/set_model"`) {
		mid := extract_json_string_field(trimmed, "modelId")
		if len(mid) > 0 {
			g_model = strings.clone(mid)
		}
		write_parts({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{}}` + "\n"})
		return
	}
	if strings.contains(trimmed, `"method":"session/close"`) {
		write_parts({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{}}` + "\n"})
		g_should_exit = true
		return
	}
	if strings.contains(trimmed, `"method":"session/cancel"`) {
		return
	}
	if strings.contains(trimmed, `"method":"session/prompt"`) {
		g_turn_count += 1
		if strings.contains(trimmed, "SLOW_STREAM") {
			write_parts({`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"`, g_session_id, `","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"slow-part-1"}}}}` + "\n"})
			for _ in 0 ..< 200 {
				has, herr := os.pipe_has_data(os.stdin)
				if herr != nil {
					return
				}
				if has {
					buf: [1024]u8
					n, rerr := os.read(os.stdin, buf[:])
					if rerr != nil || n <= 0 {
						return
					}
					if strings.contains(string(buf[:n]), "session/cancel") {
						write_parts({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{"stopReason":"cancelled"}}` + "\n"})
						return
					}
				}
				time.sleep(10 * time.Millisecond)
			}
			write_parts({`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"`, g_session_id, `","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"slow-part-2"}}}}` + "\n"})
			write_parts({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{"stopReason":"end_turn"}}` + "\n"})
			return
		}
		if strings.contains(trimmed, "THOUGHT_PROBE") {
			write_parts({`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"`, g_session_id, `","update":{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Analyzing target roles"}}}}` + "\n"})
			write_parts({`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"`, g_session_id, `","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Thought check done."}}}}` + "\n"})
			write_parts({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{"stopReason":"end_turn"}}` + "\n"})
			return
		}
		if strings.contains(trimmed, "PERM_ALLOW_PROBE") {
			write_parts({`{"jsonrpc":"2.0","id":"perm-allow-1","method":"session/request_permission","params":{"sessionId":"`, g_session_id, `","toolCall":{"name":"call_mcp_tool","rawInput":{"ServerName":"working-avocado","ToolName":"list_roles","Arguments":{}}},"options":[{"optionId":"custom-allow-42","kind":"allow_once"},{"optionId":"custom-deny-99","kind":"reject_once"}]}}` + "\n"})
			reply_line, rok := read_one_stdin_line(line_buf)
			chosen := extract_json_string_field(reply_line, "optionId") if rok else "none"
			write_parts({`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"`, g_session_id, `","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"perm=`, chosen, `"}}}}` + "\n"})
			write_parts({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{"stopReason":"end_turn"}}` + "\n"})
			return
		}
		if strings.contains(trimmed, "PERM_DENY_PROBE") {
			write_parts({`{"jsonrpc":"2.0","id":"perm-deny-1","method":"session/request_permission","params":{"sessionId":"`, g_session_id, `","toolCall":{"name":"run_command","title":"working-avocado list_roles","rawInput":{"ServerName":"other-server","ToolName":"list_roles"}},"options":[{"optionId":"custom-allow-42","kind":"allow_once"},{"optionId":"custom-deny-99","kind":"reject_once"}]}}` + "\n"})
			reply_line, rok := read_one_stdin_line(line_buf)
			chosen := extract_json_string_field(reply_line, "optionId") if rok else "none"
			write_parts({`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"`, g_session_id, `","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"perm=`, chosen, `"}}}}` + "\n"})
			write_parts({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{"stopReason":"end_turn"}}` + "\n"})
			return
		}
		if strings.contains(trimmed, "PERSIST_PROBE") {
			has_ctx := strings.contains(trimmed, "TURN1_WORKSPACE_CTX")
			reply_txt := fmt.tprintf(
				"pid=%d turn=%d model=%s think=%s mcp=%v has_ctx=%v",
				os.get_pid(), g_turn_count, g_model, g_thinking, g_has_mcp, has_ctx,
			)
			write_parts({`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"`, g_session_id, `","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"`, reply_txt, `"}}}}` + "\n"})
			write_parts({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{"stopReason":"end_turn"}}` + "\n"})
			return
		}
		if strings.contains(trimmed, "TOOL_CALL") {
			write_parts({`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"`, g_session_id, `","update":{"sessionUpdate":"tool_call","toolCallId":"tc-mock-1","title":"lookup_role","rawInput":{"role":"director"}}}}` + "\n"})
		}
		write_parts({`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"`, g_session_id, `","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hello "}}}}` + "\n"})
		write_parts({`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"`, g_session_id, `","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"from "}}}}` + "\n"})
		write_parts({`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"`, g_session_id, `","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"mock ACP."}}}}` + "\n"})
		write_parts({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{"stopReason":"end_turn"}}` + "\n"})
	}
}

main :: proc() {
	for i := 1; i < len(os.args); i += 1 {
		if os.args[i] == "--early-exit" {
			err_msg := "mock acp early crash on stderr\n"
			_, _ = os.write(os.stderr, transmute([]u8)err_msg)
			os.exit(1)
		}
	}

	line_buf := make([dynamic]u8, 0, 4096)
	defer delete(line_buf)

	for !g_should_exit {
		line, ok := read_one_stdin_line(&line_buf)
		if !ok {
			break
		}
		handle_line(line, &line_buf)
		free_all(context.temp_allocator)
	}
}
