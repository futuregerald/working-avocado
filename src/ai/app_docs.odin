package ai

import "core:fmt"
import "core:slice"
import "core:strings"

APP_USER_GUIDE_MD      :: #load("../../docs/USER_GUIDE.md", string)
JOB_SEARCH_PLAYBOOK_MD :: #load("../../docs/JOB_SEARCH_PLAYBOOK.md", string)
MAX_DOC_SEARCH_BYTES   :: 4096

@(private="file")
Doc_Section :: struct {
	source:  string,
	heading: string,
	body:    string,
	score:   int,
	order:   int,
}

@(private="file")
append_doc_sections :: proc(
	src_name: string,
	markdown: string,
	out: ^[dynamic]Doc_Section,
	allocator := context.temp_allocator,
) {
	lines := strings.split_lines(markdown, allocator)
	cur_heading := ""
	body_sb: strings.Builder
	strings.builder_init_len_cap(&body_sb, 0, 512, allocator)

	for ln in lines {
		if strings.has_prefix(ln, "## ") {
			if len(cur_heading) > 0 {
				append(out, Doc_Section{
					source  = src_name,
					heading = cur_heading,
					body    = strings.clone(strings.trim_space(strings.to_string(body_sb)), allocator),
					order   = len(out^),
				})
				strings.builder_reset(&body_sb)
			}
			cur_heading = strings.trim_space(ln[3:])
		} else if len(cur_heading) > 0 {
			strings.write_string(&body_sb, ln)
			strings.write_byte(&body_sb, '\n')
		}
	}
	if len(cur_heading) > 0 {
		append(out, Doc_Section{
			source  = src_name,
			heading = cur_heading,
			body    = strings.clone(strings.trim_space(strings.to_string(body_sb)), allocator),
			order   = len(out^),
		})
	}
}

@(private="file")
tokenize_doc_query :: proc(raw: string, allocator := context.temp_allocator) -> []string {
	low := strings.to_lower(strings.trim_space(raw), allocator)
	if len(low) == 0 {
		return nil
	}
	out := make([dynamic]string, 0, 8, allocator)
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, 32, allocator)
	for i in 0 ..< len(low) {
		ch := low[i]
		if (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '-' || ch == '_' {
			strings.write_byte(&sb, ch)
		} else if strings.builder_len(sb) > 0 {
			tok := strings.to_string(sb)
			if len(tok) >= 2 {
				append(&out, strings.clone(tok, allocator))
			}
			strings.builder_reset(&sb)
		}
	}
	if strings.builder_len(sb) > 0 {
		tok := strings.to_string(sb)
		if len(tok) >= 2 {
			append(&out, strings.clone(tok, allocator))
		}
	}
	return out[:]
}

@(private="file")
append_truncated_utf8 :: proc(sb: ^strings.Builder, text: string, max_total: int) {
	room := max_total - strings.builder_len(sb^)
	if room <= 0 || len(text) == 0 {
		return
	}
	if len(text) <= room {
		strings.write_string(sb, text)
		return
	}
	end := room
	for end > 0 && (text[end] & 0xC0) == 0x80 {
		end -= 1
	}
	strings.write_string(sb, text[:end])
}

search_app_docs :: proc(
	query: string,
	section: string = "",
	max_sections: int = 3,
	allocator := context.allocator,
) -> string {
	secs := make([dynamic]Doc_Section, 0, 32, context.temp_allocator)
	append_doc_sections("User Guide", APP_USER_GUIDE_MD, &secs, context.temp_allocator)
	append_doc_sections("Job-Search Playbook", JOB_SEARCH_PLAYBOOK_MD, &secs, context.temp_allocator)

	eff_max := clamp(max_sections if max_sections > 0 else 3, 1, 5)
	q_trim := strings.trim_space(query)
	s_trim := strings.trim_space(section)
	q_low := strings.to_lower(q_trim, context.temp_allocator)
	s_low := strings.to_lower(s_trim, context.temp_allocator)

	if len(q_low) == 0 && len(s_low) == 0 {
		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, 1024, allocator)
		append_truncated_utf8(&sb, "Working Avocado Embedded Documentation Overview:\n", MAX_DOC_SEARCH_BYTES)
		for sec in secs {
			line := fmt.tprintf("- [%s] %s\n", sec.source, sec.heading)
			append_truncated_utf8(&sb, line, MAX_DOC_SEARCH_BYTES)
		}
		return strings.to_string(sb)
	}

	tokens := tokenize_doc_query(q_trim, context.temp_allocator)
	sec_tokens := tokenize_doc_query(s_trim, context.temp_allocator)

	for &sec in secs {
		h_low := strings.to_lower(sec.heading, context.temp_allocator)
		b_low := strings.to_lower(sec.body, context.temp_allocator)
		sc := 0
		if len(s_low) > 0 {
			if strings.contains(h_low, s_low) {
				sc += 10
			}
			for st in sec_tokens {
				if strings.contains(h_low, st) {
					sc += 5
				}
			}
		}
		if len(q_low) >= 3 {
			if strings.contains(h_low, q_low) {
				sc += 9
			}
			if strings.contains(b_low, q_low) {
				sc += 4
			}
		}
		for tok in tokens {
			if strings.contains(h_low, tok) {
				sc += 5
			}
			if strings.contains(b_low, tok) {
				sc += 1
			}
		}
		sec.score = sc
	}

	slice.sort_by(secs[:], proc(a, b: Doc_Section) -> bool {
		if a.score != b.score {
			return a.score > b.score
		}
		return a.order < b.order
	})

	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, 2048, allocator)
	matched := 0
	for sec in secs {
		if sec.score <= 0 || matched >= eff_max {
			break
		}
		if matched > 0 {
			append_truncated_utf8(&sb, "\n\n", MAX_DOC_SEARCH_BYTES)
		}
		hdr := fmt.tprintf("## [%s] %s\n", sec.source, sec.heading)
		append_truncated_utf8(&sb, hdr, MAX_DOC_SEARCH_BYTES)
		append_truncated_utf8(&sb, sec.body, MAX_DOC_SEARCH_BYTES)
		matched += 1
	}

	if matched == 0 {
		append_truncated_utf8(&sb, "No exact section matched. Available documentation sections:\n", MAX_DOC_SEARCH_BYTES)
		for sec in secs {
			line := fmt.tprintf("- [%s] %s\n", sec.source, sec.heading)
			append_truncated_utf8(&sb, line, MAX_DOC_SEARCH_BYTES)
		}
	}

	return strings.to_string(sb)
}
