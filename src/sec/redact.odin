package sec

import "core:mem"
import "core:strings"
import jnet "jatelo:net"

REDACTED_TOKEN :: "[REDACTED]"

redact_header_is_sensitive :: proc(name: string) -> bool {
	lower := strings.to_lower(strings.trim_space(name), context.temp_allocator)
	switch lower {
	case "authorization", "proxy-authorization", "cookie", "set-cookie", "x-api-key", "x-goog-api-key", "api-key":
		return true
	}
	return false
}

redact_headers :: proc(headers: []jnet.Header, allocator := context.temp_allocator) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(headers) * 32, allocator)
	for h, i in headers {
		if i > 0 {
			strings.write_string(&sb, ", ")
		}
		strings.write_string(&sb, h.name)
		strings.write_string(&sb, ": ")
		if redact_header_is_sensitive(h.name) {
			strings.write_string(&sb, REDACTED_TOKEN)
		} else {
			strings.write_string(&sb, h.value)
		}
	}
	return strings.to_string(sb)
}

@(private="file")
is_token_char :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') ||
		(c >= 'A' && c <= 'Z') ||
		(c >= '0' && c <= '9') ||
		c == '-' || c == '_' || c == '.'
}

@(private="file")
ascii_lower_byte :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

@(private="file")
matches_ci_at :: proc(s: string, pos: int, needle_lower: string) -> bool {
	if pos + len(needle_lower) > len(s) {
		return false
	}
	for j in 0 ..< len(needle_lower) {
		if ascii_lower_byte(s[pos + j]) != needle_lower[j] {
			return false
		}
	}
	return true
}

@(private="file")
is_bearer_token_char :: proc(c: u8) -> bool {
	return is_token_char(c) || c == '+' || c == '/' || c == '=' || c == ':'
}

@(private="file")
scrub_bearer_tokens :: proc(input: string, allocator: mem.Allocator) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(input) + 16, allocator)
	i := 0
	n := len(input)
	for i < n {
		if matches_ci_at(input, i, "bearer ") {
			prev_ok := i == 0 || !is_token_char(input[i - 1])
			if prev_ok {
				strings.write_string(&sb, input[i:i + 7])
				j := i + 7
				for j < n && (input[j] == ' ' || input[j] == '\t') {
					strings.write_byte(&sb, input[j])
					j += 1
				}
				tok_start := j
				for j < n && is_bearer_token_char(input[j]) {
					j += 1
				}
				if j > tok_start {
					strings.write_string(&sb, REDACTED_TOKEN)
					i = j
					continue
				}
			}
		}
		strings.write_byte(&sb, input[i])
		i += 1
	}
	return strings.to_string(sb)
}

@(private="file")
scrub_header_values :: proc(input: string, allocator: mem.Allocator) -> string {
	headers := [8]string{
		"proxy-authorization",
		"authorization",
		"x-goog-api-key",
		"x-api-key",
		"api-key",
		"set-cookie",
		"cookie",
		"wa_mcp_ipc_token",
	}
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(input) + 16, allocator)
	i := 0
	n := len(input)
	for i < n {
		matched := false
		for h in headers {
			if !matches_ci_at(input, i, h) {
				continue
			}
			prev_ok := i == 0 || !is_token_char(input[i - 1])
			if !prev_ok {
				continue
			}
			after := i + len(h)
			quoted := after < n && input[after] == '"'
			if quoted {
				after += 1
			}
			for after < n && (input[after] == ' ' || input[after] == '\t') {
				after += 1
			}
			if after >= n || (input[after] != ':' && input[after] != '=') {
				continue
			}
			after += 1
			for after < n && (input[after] == ' ' || input[after] == '\t') {
				after += 1
			}
			val_quoted := after < n && input[after] == '"'
			if val_quoted {
				after += 1
			}
			strings.write_string(&sb, input[i:after])
			strings.write_string(&sb, REDACTED_TOKEN)
			if val_quoted {
				for after < n && input[after] != '"' && input[after] != '\n' && input[after] != '\r' {
					after += 1
				}
				if after < n && input[after] == '"' {
					strings.write_byte(&sb, '"')
					after += 1
				}
			} else if h == "cookie" || h == "set-cookie" {
				for after < n && input[after] != '\n' && input[after] != '\r' {
					after += 1
				}
			} else {
				for after < n && input[after] != '\n' && input[after] != '\r' && input[after] != ',' && input[after] != ';' {
					after += 1
				}
			}
			i = after
			matched = true
			break
		}
		if !matched {
			strings.write_byte(&sb, input[i])
			i += 1
		}
	}
	return strings.to_string(sb)
}

@(private="file")
scrub_token_prefix :: proc(input: string, prefix: string, min_total_len: int, allocator: mem.Allocator) -> string {
	if len(prefix) == 0 || !strings.contains(input, prefix) {
		return strings.clone(input, allocator)
	}
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(input) + 16, allocator)
	i := 0
	n := len(input)
	for i < n {
		if i + len(prefix) <= n && input[i:i + len(prefix)] == prefix {
			j := i + len(prefix)
			for j < n && is_token_char(input[j]) {
				j += 1
			}
			if j - i >= min_total_len {
				strings.write_string(&sb, REDACTED_TOKEN)
				i = j
				continue
			}
		}
		strings.write_byte(&sb, input[i])
		i += 1
	}
	return strings.to_string(sb)
}

redact_text :: proc(input: string, extra_secrets: []string = nil, allocator := context.allocator) -> string {
	if len(input) == 0 {
		return ""
	}
	cur := input

	for sec_val in extra_secrets {
		if len(sec_val) < 4 {
			continue
		}
		if strings.contains(cur, sec_val) {
			replaced, _ := strings.replace_all(cur, sec_val, REDACTED_TOKEN, context.temp_allocator)
			cur = replaced
		}
	}

	cur = scrub_header_values(cur, context.temp_allocator)
	cur = scrub_bearer_tokens(cur, context.temp_allocator)

	Token_Rule :: struct {
		prefix:  string,
		min_len: int,
	}
	rules := [?]Token_Rule{
		{strings.concatenate({"sk-", "ant-"}, context.temp_allocator), 12},
		{strings.concatenate({"sk-", "proj-"}, context.temp_allocator), 12},
		{strings.concatenate({"sk-", "svcacct-"}, context.temp_allocator), 14},
		{strings.concatenate({"sk", "-"}, context.temp_allocator), 16},
		{strings.concatenate({"AI", "za"}, context.temp_allocator), 20},
		{strings.concatenate({"gh", "p_"}, context.temp_allocator), 12},
		{strings.concatenate({"gh", "o_"}, context.temp_allocator), 12},
		{strings.concatenate({"gh", "u_"}, context.temp_allocator), 12},
		{strings.concatenate({"gh", "s_"}, context.temp_allocator), 12},
		{strings.concatenate({"gh", "r_"}, context.temp_allocator), 12},
		{strings.concatenate({"github_", "pat_"}, context.temp_allocator), 16},
		{strings.concatenate({"xox", "b-"}, context.temp_allocator), 12},
		{strings.concatenate({"xox", "p-"}, context.temp_allocator), 12},
		{strings.concatenate({"xap", "p-"}, context.temp_allocator), 12},
		{strings.concatenate({"ops_", "eyJ"}, context.temp_allocator), 12},
	}
	for rule in rules {
		cur = scrub_token_prefix(cur, rule.prefix, rule.min_len, context.temp_allocator)
	}

	return strings.clone(cur, allocator)
}
