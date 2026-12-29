package main

import "core:os"
import "core:strings"
import "core:time"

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
handle_line :: proc(line: string) {
	trimmed := strings.trim_space(line)
	if len(trimmed) == 0 {
		return
	}
	id_str := extract_id(trimmed)
	if strings.contains(trimmed, `"method":"initialize"`) {
		write_line(strings.concatenate({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{"protocolVersion":1,"agentCapabilities":{}}}` + "\n"}, context.temp_allocator))
		return
	}
	if strings.contains(trimmed, `"method":"session/new"`) {
		write_line(strings.concatenate({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{"sessionId":"mock-sess-1"}}` + "\n"}, context.temp_allocator))
		return
	}
	if strings.contains(trimmed, `"method":"session/cancel"`) {
		return
	}
	if strings.contains(trimmed, `"method":"session/prompt"`) {
		if strings.contains(trimmed, "SLOW_STREAM") {
			write_line(`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"mock-sess-1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"slow-part-1"}}}}` + "\n")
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
						write_line(strings.concatenate({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{"stopReason":"cancelled"}}` + "\n"}, context.temp_allocator))
						return
					}
				}
				time.sleep(10 * time.Millisecond)
			}
			write_line(`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"mock-sess-1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"slow-part-2"}}}}` + "\n")
			write_line(strings.concatenate({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{"stopReason":"end_turn"}}` + "\n"}, context.temp_allocator))
			return
		}
		if strings.contains(trimmed, "ACTION_BRIDGE") && !strings.contains(trimmed, "<working_avocado_action_result name=") {
			write_line(`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"mock-sess-1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Updating now. <working_avocado_"}}}}` + "\n")
			write_line(`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"mock-sess-1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"action>{\"name\":\"set_role_stage\",\"arguments\":{\"company\":\"Northstar Cloud\",\"stage\":\"Interviewing\"}}</working_avocado_action>"}}}}` + "\n")
			write_line(strings.concatenate({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{"stopReason":"end_turn"}}` + "\n"}, context.temp_allocator))
			return
		}
		if strings.contains(trimmed, "<working_avocado_action_result name=") {
			write_line(`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"mock-sess-1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Confirmed: Northstar Cloud is now in Interviewing."}}}}` + "\n")
			write_line(strings.concatenate({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{"stopReason":"end_turn"}}` + "\n"}, context.temp_allocator))
			return
		}
		if strings.contains(trimmed, "TOOL_CALL") {
			write_line(`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"mock-sess-1","update":{"sessionUpdate":"tool_call","toolCallId":"tc-mock-1","title":"lookup_role","rawInput":{"role":"director"}}}}` + "\n")
		}
		write_line(`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"mock-sess-1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hello "}}}}` + "\n")
		write_line(`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"mock-sess-1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"from "}}}}` + "\n")
		write_line(`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"mock-sess-1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"mock ACP."}}}}` + "\n")
		write_line(strings.concatenate({`{"jsonrpc":"2.0","id":`, id_str, `,"result":{"stopReason":"end_turn"}}` + "\n"}, context.temp_allocator))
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
	tmp: [4096]u8

	for {
		n, err := os.read(os.stdin, tmp[:])
		if n > 0 {
			for i in 0 ..< n {
				b := tmp[i]
				if b == '\n' {
					handle_line(string(line_buf[:]))
					clear(&line_buf)
					free_all(context.temp_allocator)
				} else {
					append(&line_buf, b)
				}
			}
		}
		if err != nil || n == 0 {
			if len(line_buf) > 0 {
				handle_line(string(line_buf[:]))
			}
			break
		}
	}
}
