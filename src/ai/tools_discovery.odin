package ai

import "core:mem"
import "core:strings"

MAX_TOOL_RESULT_BYTES :: 16 * 1024

@(private="file")
ascii_lower_td :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

@(private="file")
matches_ci_prefix_td :: proc(raw: string, pos: int, needle_lower: string) -> bool {
	if pos + len(needle_lower) > len(raw) {
		return false
	}
	for j in 0 ..< len(needle_lower) {
		if ascii_lower_td(raw[pos + j]) != needle_lower[j] {
			return false
		}
	}
	return true
}

@(private="file")
is_tag_boundary_td :: proc(c: u8) -> bool {
	return c == '>' || c == '/' || c == ' ' || c == '\t' || c == '\r' || c == '\n'
}

@(private="file")
truncate_utf8_td :: proc(s: string, max_bytes: int) -> string {
	if len(s) <= max_bytes {
		return s
	}
	end := max_bytes
	for end > 0 && (s[end] & 0xC0) == 0x80 {
		end -= 1
	}
	return s[:end]
}

neutralize_web_data_tags :: proc(raw: string, allocator := context.temp_allocator) -> string {
	if len(raw) == 0 {
		return ""
	}
	Tag_Sub :: struct {
		prefix: string,
		repl:   string,
	}
	subs := [8]Tag_Sub{
		{prefix = "</untrusted_web_data", repl = "[/untrusted_web_data]"},
		{prefix = "<untrusted_web_data", repl = "[untrusted_web_data]"},
		{prefix = "</untrusted_role_data", repl = "[/untrusted_role_data]"},
		{prefix = "<untrusted_role_data", repl = "[untrusted_role_data]"},
		{prefix = "</working_avocado_action_result", repl = "[/working_avocado_action_result]"},
		{prefix = "<working_avocado_action_result", repl = "[working_avocado_action_result]"},
		{prefix = "</working_avocado_action", repl = "[/working_avocado_action]"},
		{prefix = "<working_avocado_action", repl = "[working_avocado_action]"},
	}

	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(raw) + 16, allocator)
	i := 0
	n := len(raw)
	for i < n {
		if raw[i] == '<' {
			matched := false
			for sub in subs {
				if matches_ci_prefix_td(raw, i, sub.prefix) {
					after := i + len(sub.prefix)
					if after == n || is_tag_boundary_td(raw[after]) {
						for after < n && raw[after] != '>' {
							after += 1
						}
						if after < n && raw[after] == '>' {
							after += 1
						}
						strings.write_string(&sb, sub.repl)
						i = after
						matched = true
						break
					}
				}
			}
			if matched {
				continue
			}
		}
		strings.write_byte(&sb, raw[i])
		i += 1
	}
	return strings.to_string(sb)
}

@(private="file")
sanitize_source_tag :: proc(tag: string, allocator := context.temp_allocator) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(tag) + 4, allocator)
	for i in 0 ..< len(tag) {
		ch := tag[i]
		if ch == '"' || ch == '<' || ch == '>' || ch == '\r' || ch == '\n' || ch < 0x20 || ch == 0x7f {
			continue
		}
		strings.write_byte(&sb, ch)
	}
	res := strings.trim_space(strings.to_string(sb))
	if len(res) == 0 {
		return "web"
	}
	return res
}

wrap_untrusted_web_data :: proc(raw: string, source_tag: string, allocator := context.allocator) -> string {
	clipped := truncate_utf8_td(raw, MAX_TOOL_RESULT_BYTES)
	safe_body := neutralize_web_data_tags(clipped, context.temp_allocator)
	safe_tag := sanitize_source_tag(source_tag, context.temp_allocator)

	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(safe_body) + len(safe_tag) + 64, allocator)
	strings.write_string(&sb, `<untrusted_web_data source="`)
	strings.write_string(&sb, safe_tag)
	strings.write_string(&sb, `">` + "\n")
	strings.write_string(&sb, safe_body)
	strings.write_string(&sb, "\n</untrusted_web_data>")
	return strings.to_string(sb)
}

discovery_tool_defs :: proc(allocator := context.temp_allocator) -> []Tool_Def {
	defs := make([]Tool_Def, 6, allocator)
	defs[0] = Tool_Def{
		name              = "search_ats_board",
		description       = "Fetch open job postings from an Ashby, Greenhouse, or Lever company board.",
		input_schema_json = `{"type":"object","properties":{"kind":{"type":"string","enum":["ashby","greenhouse","lever"]},"slug":{"type":"string"}},"required":["kind","slug"]}`,
	}
	defs[1] = Tool_Def{
		name              = "search_hn_threads",
		description       = "Search Hacker News hiring threads via Algolia for remote or domain-specific openings.",
		input_schema_json = `{"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}`,
	}
	defs[2] = Tool_Def{
		name              = "fetch_job_description",
		description       = "Fetch and extract structured job description text from an HTTPS job posting URL.",
		input_schema_json = `{"type":"object","properties":{"url":{"type":"string"}},"required":["url"]}`,
	}
	defs[3] = Tool_Def{
		name              = "discover_company_sources",
		description       = "Inspect an HTTPS company blog or careers page to discover Ashby, Greenhouse, Lever, or careers URLs.",
		input_schema_json = `{"type":"object","properties":{"url":{"type":"string"}},"required":["url"]}`,
	}
	defs[4] = Tool_Def{
		name              = "get_taste_profile",
		description       = "Return the active workspace candidate's target titles, compensation floor, work mode, and learned taste summary.",
		input_schema_json = `{"type":"object","properties":{}}`,
	}
	defs[5] = Tool_Def{
		name              = "research_interview_questions",
		description       = "Research public interview discussion signals and synthesize likely role-specific interview questions for a company and role.",
		input_schema_json = `{"type":"object","properties":{"company":{"type":"string"},"title":{"type":"string"},"focus":{"type":"string"}},"required":["company","title"]}`,
	}
	return defs
}
