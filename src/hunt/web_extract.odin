package hunt

import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import jnet "jatelo:net"
import "../model"

MAX_JD_SECTION_BYTES            :: 8 * 1024
MAX_JD_PLAIN_BYTES              :: 32 * 1024
MAX_HTML_TAG_SCAN               :: 4096
MAX_DISCOVERED_SOURCES_PER_PAGE :: 16

Extracted_JD :: struct {
	title:            string,
	company:          string,
	location:         string,
	work_mode:        model.Work_Mode,
	comp_display:     string,
	pay_max_k:        int,
	mandate:          string,
	responsibilities: string,
	requirements:     string,
	benefits:         string,
	vibe_signals:     string,
	plain_text:       string,
}

destroy_extracted_jd :: proc(jd: ^Extracted_JD, alloc := context.allocator) {
	if jd == nil {
		return
	}
	if len(jd.title) > 0 { delete(jd.title, alloc); jd.title = "" }
	if len(jd.company) > 0 { delete(jd.company, alloc); jd.company = "" }
	if len(jd.location) > 0 { delete(jd.location, alloc); jd.location = "" }
	if len(jd.comp_display) > 0 { delete(jd.comp_display, alloc); jd.comp_display = "" }
	if len(jd.mandate) > 0 { delete(jd.mandate, alloc); jd.mandate = "" }
	if len(jd.responsibilities) > 0 { delete(jd.responsibilities, alloc); jd.responsibilities = "" }
	if len(jd.requirements) > 0 { delete(jd.requirements, alloc); jd.requirements = "" }
	if len(jd.benefits) > 0 { delete(jd.benefits, alloc); jd.benefits = "" }
	if len(jd.vibe_signals) > 0 { delete(jd.vibe_signals, alloc); jd.vibe_signals = "" }
	if len(jd.plain_text) > 0 { delete(jd.plain_text, alloc); jd.plain_text = "" }
}

@(private="package")
truncate_utf8 :: proc(s: string, max_bytes: int, allocator := context.allocator) -> string {
	trimmed := strings.trim_space(s)
	if len(trimmed) == 0 {
		return ""
	}
	if len(trimmed) <= max_bytes {
		return strings.clone(trimmed, allocator)
	}
	end := max_bytes
	for end > 0 && (trimmed[end] & 0xC0) == 0x80 {
		end -= 1
	}
	return strings.clone(strings.trim_space(trimmed[:end]), allocator)
}

@(private="file")
is_ascii_alpha :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
}

@(private="file")
is_tag_name_char :: proc(c: u8) -> bool {
	return is_ascii_alpha(c) || (c >= '0' && c <= '9') || c == '-' || c == ':'
}

@(private="file")
find_case_insensitive :: proc(haystack: string, needle_lower: string, start: int) -> int {
	if len(needle_lower) == 0 || start < 0 || start + len(needle_lower) > len(haystack) {
		return -1
	}
	n := len(needle_lower)
	limit := len(haystack) - n
	for i := start; i <= limit; i += 1 {
		matched := true
		for j in 0 ..< n {
			ch := haystack[i + j]
			if ch >= 'A' && ch <= 'Z' {
				ch += 32
			}
			if ch != needle_lower[j] {
				matched = false
				break
			}
		}
		if matched {
			return i
		}
	}
	return -1
}

@(private="package")
decode_html_entities :: proc(src: string, allocator := context.temp_allocator) -> string {
	if strings.index_byte(src, '&') < 0 {
		return strings.clone(src, allocator)
	}
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(src), allocator)
	i := 0
	for i < len(src) {
		if src[i] != '&' {
			strings.write_byte(&sb, src[i])
			i += 1
			continue
		}
		semi := -1
		max_end := min(len(src), i + 16)
		for k := i + 1; k < max_end; k += 1 {
			if src[k] == ';' {
				semi = k
				break
			}
			if src[k] == '&' || src[k] == '<' || src[k] == ' ' || src[k] == '\n' {
				break
			}
		}
		if semi < 0 {
			strings.write_byte(&sb, '&')
			i += 1
			continue
		}
		ent := src[i + 1:semi]
		decoded := false
		if len(ent) >= 2 && ent[0] == '#' {
			cp: u64 = 0
			ok := true
			if ent[1] == 'x' || ent[1] == 'X' {
				if len(ent) <= 2 || len(ent) > 10 {
					ok = false
				} else {
					for j in 2 ..< len(ent) {
						c := ent[j]
						d: u64
						if c >= '0' && c <= '9' {
							d = u64(c - '0')
						} else if c >= 'a' && c <= 'f' {
							d = u64(c - 'a' + 10)
						} else if c >= 'A' && c <= 'F' {
							d = u64(c - 'A' + 10)
						} else {
							ok = false
							break
						}
						cp = (cp << 4) | d
						if cp > 0x10FFFF {
							ok = false
							break
						}
					}
				}
			} else {
				if len(ent) > 9 {
					ok = false
				} else {
					for j in 1 ..< len(ent) {
						c := ent[j]
						if c < '0' || c > '9' {
							ok = false
							break
						}
						cp = cp * 10 + u64(c - '0')
						if cp > 0x10FFFF {
							ok = false
							break
						}
					}
				}
			}
			valid_cp := ok && cp > 0 && cp <= 0x10FFFF && !(cp >= 0xD800 && cp <= 0xDFFF) &&
				(cp >= 0x20 || cp == '\t' || cp == '\n' || cp == '\r')
			if valid_cp {
				buf, n := utf8.encode_rune(rune(cp))
				strings.write_bytes(&sb, buf[:n])
				decoded = true
			}
		} else {
			switch ent {
			case "amp":   strings.write_byte(&sb, '&'); decoded = true
			case "lt":    strings.write_byte(&sb, '<'); decoded = true
			case "gt":    strings.write_byte(&sb, '>'); decoded = true
			case "quot":  strings.write_byte(&sb, '"'); decoded = true
			case "apos":  strings.write_byte(&sb, '\''); decoded = true
			case "nbsp":  strings.write_byte(&sb, ' '); decoded = true
			case "ndash": strings.write_string(&sb, "-"); decoded = true
			case "mdash": strings.write_string(&sb, " - "); decoded = true
			case "rsquo", "lsquo": strings.write_byte(&sb, '\''); decoded = true
			case "rdquo", "ldquo": strings.write_byte(&sb, '"'); decoded = true
			case "bull":  strings.write_string(&sb, "- "); decoded = true
			}
		}
		if decoded {
			i = semi + 1
		} else {
			strings.write_byte(&sb, '&')
			i += 1
		}
	}
	return strings.to_string(sb)
}

@(private="file")
is_skipped_block_tag :: proc(tag_lower: string) -> bool {
	switch tag_lower {
	case "script", "style", "noscript", "svg", "nav", "footer", "header":
		return true
	}
	return false
}

@(private="file")
is_line_break_tag :: proc(tag_lower: string) -> bool {
	switch tag_lower {
	case "p", "div", "br", "li", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "section", "article", "item", "entry", "title", "description", "summary":
		return true
	}
	return false
}

@(private="package")
html_to_structured_text :: proc(
	raw: string,
	allocator := context.temp_allocator,
) -> (plain: string, html_title: string, first_h1: string) {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, min(len(raw), MAX_JD_PLAIN_BYTES) + 64, allocator)
	title_buf: strings.Builder
	strings.builder_init_len_cap(&title_buf, 0, 128, context.temp_allocator)
	h1_buf: strings.Builder
	strings.builder_init_len_cap(&h1_buf, 0, 128, context.temp_allocator)

	in_title := false
	in_h1 := false
	have_h1 := false
	no_gt_remaining := false
	i := 0
	n := len(raw)

	for i < n {
		if raw[i] != '<' {
			start := i
			for i < n && raw[i] != '<' {
				i += 1
			}
			chunk := decode_html_entities(raw[start:i], context.temp_allocator)
			if in_title {
				strings.write_string(&title_buf, chunk)
			} else if in_h1 {
				strings.write_string(&h1_buf, chunk)
				strings.write_string(&sb, chunk)
			} else {
				strings.write_string(&sb, chunk)
			}
			continue
		}

		if strings.has_prefix(raw[i:], "<!--") {
			close_idx := strings.index(raw[i + 4:], "-->")
			if close_idx < 0 {
				break
			}
			i = i + 4 + close_idx + 3
			continue
		}
		if strings.has_prefix(raw[i:], "<![CDATA[") {
			close_idx := strings.index(raw[i + 9:], "]]>")
			if close_idx < 0 {
				strings.write_string(&sb, raw[i + 9:])
				break
			}
			strings.write_string(&sb, raw[i + 9:i + 9 + close_idx])
			i = i + 9 + close_idx + 3
			continue
		}

		if i + 1 >= n {
			strings.write_byte(&sb, '<')
			break
		}
		next_ch := raw[i + 1]
		if !(is_ascii_alpha(next_ch) || next_ch == '/' || next_ch == '!' || next_ch == '?') {
			strings.write_byte(&sb, '<')
			i += 1
			continue
		}

		if no_gt_remaining {
			strings.write_byte(&sb, '<')
			i += 1
			continue
		}

		scan_limit := min(n, i + MAX_HTML_TAG_SCAN)
		gt := -1
		in_q: u8 = 0
		for k := i + 1; k < scan_limit; k += 1 {
			ch := raw[k]
			if in_q != 0 {
				if ch == in_q {
					in_q = 0
				}
				continue
			}
			if ch == '"' || ch == '\'' {
				in_q = ch
				continue
			}
			if ch == '<' {
				break
			}
			if ch == '>' {
				gt = k
				break
			}
		}
		if gt < 0 {
			if scan_limit == n && in_q == 0 && strings.index_byte(raw[i + 1:], '>') < 0 {
				no_gt_remaining = true
			}
			strings.write_byte(&sb, '<')
			i += 1
			continue
		}

		inner := strings.trim_space(raw[i + 1:gt])
		is_closing := len(inner) > 0 && inner[0] == '/'
		name_start := 1 if is_closing else 0
		name_end := name_start
		for name_end < len(inner) && is_tag_name_char(inner[name_end]) {
			name_end += 1
		}
		tag_lower := strings.to_lower(inner[name_start:name_end], context.temp_allocator)
		is_self_closing := len(inner) > 0 && inner[len(inner) - 1] == '/'

		i = gt + 1

		if !is_closing && !is_self_closing && is_skipped_block_tag(tag_lower) {
			close_pat := strings.concatenate([]string{"</", tag_lower}, context.temp_allocator)
			close_pos := find_case_insensitive(raw, close_pat, i)
			if close_pos < 0 {
				break
			}
			end_gt := strings.index_byte(raw[close_pos:], '>')
			if end_gt < 0 {
				break
			}
			i = close_pos + end_gt + 1
			continue
		}

		if tag_lower == "title" {
			in_title = !is_closing && !is_self_closing
			continue
		}
		if tag_lower == "h1" {
			if !is_closing && !is_self_closing && !have_h1 {
				in_h1 = true
			} else if is_closing && in_h1 {
				in_h1 = false
				have_h1 = true
				strings.write_byte(&sb, '\n')
			}
			continue
		}
		if tag_lower == "li" && !is_closing {
			strings.write_string(&sb, "\n- ")
			continue
		}
		if is_line_break_tag(tag_lower) {
			strings.write_byte(&sb, '\n')
		}
	}

	raw_plain := strings.to_string(sb)
	lines := strings.split_lines(raw_plain, context.temp_allocator)
	clean_sb: strings.Builder
	strings.builder_init_len_cap(&clean_sb, 0, min(len(raw_plain), MAX_JD_PLAIN_BYTES) + 32, allocator)
	for ln in lines {
		fields := strings.fields(ln, context.temp_allocator)
		if len(fields) == 0 {
			continue
		}
		joined := strings.join(fields, " ", context.temp_allocator)
		if strings.builder_len(clean_sb) > 0 {
			strings.write_byte(&clean_sb, '\n')
		}
		strings.write_string(&clean_sb, joined)
		if strings.builder_len(clean_sb) >= MAX_JD_PLAIN_BYTES {
			break
		}
	}
	return strings.to_string(clean_sb), strings.trim_space(strings.to_string(title_buf)), strings.trim_space(strings.to_string(h1_buf))
}

@(private="package")
infer_work_mode :: proc(text: string) -> model.Work_Mode {
	lower := strings.to_lower(text, context.temp_allocator)
	if strings.contains(lower, "remote") || strings.contains(lower, "distributed") || strings.contains(lower, "work from anywhere") {
		return .Remote
	}
	if strings.contains(lower, "hybrid") {
		return .Hybrid
	}
	if strings.contains(lower, "onsite") || strings.contains(lower, "on-site") || strings.contains(lower, "in-office") || strings.contains(lower, "in office") {
		return .Onsite
	}
	return .Remote
}

parse_comp_from_text :: proc(text: string, allocator := context.temp_allocator) -> (comp_display: string, pay_max_k: int) {
	vals := make([dynamic]int, 0, 4, context.temp_allocator)
	i := 0
	n := len(text)
	for i < n {
		if text[i] != '$' {
			i += 1
			continue
		}
		j := i + 1
		digits_buf: [16]u8
		dn := 0
		for j < n && dn < len(digits_buf) {
			ch := text[j]
			if ch >= '0' && ch <= '9' {
				digits_buf[dn] = ch
				dn += 1
				j += 1
			} else if ch == ',' {
				j += 1
			} else {
				break
			}
		}
		if dn == 0 {
			i += 1
			continue
		}
		has_k := j < n && (text[j] == 'k' || text[j] == 'K')
		num, ok := strconv.parse_int(string(digits_buf[:dn]), 10)
		if ok {
			k_val := 0
			if has_k && num >= 40 && num <= 1500 {
				k_val = num
			} else if !has_k && num >= 40_000 && num <= 1_500_000 {
				k_val = num / 1000
			}
			if k_val > 0 {
				append(&vals, k_val)
			}
		}
		i = j
	}
	if len(vals) == 0 {
		return "", 0
	}
	lo := vals[0]
	hi := vals[0]
	for v in vals {
		if v < lo { lo = v }
		if v > hi { hi = v }
	}
	if hi == lo {
		return fmt.aprintf("$%dk", hi, allocator = allocator), hi
	}
	return fmt.aprintf("$%dk - $%dk", lo, hi, allocator = allocator), hi
}

@(private="file")
classify_jd_heading :: proc(line: string) -> int {
	trimmed := strings.trim_right(strings.trim_space(line), ":")
	if len(trimmed) == 0 || len(trimmed) > 48 || strings.has_suffix(trimmed, ".") {
		return -1
	}
	if len(strings.fields(trimmed, context.temp_allocator)) > 6 {
		return -1
	}
	lower := strings.to_lower(trimmed, context.temp_allocator)
	if strings.contains(lower, "responsibilit") || strings.contains(lower, "what you'll do") || strings.contains(lower, "what you will do") || strings.contains(lower, "your impact") {
		return 1
	}
	if strings.contains(lower, "requirement") || strings.contains(lower, "qualification") || strings.contains(lower, "what we look for") || strings.contains(lower, "what they look for") || strings.contains(lower, "about you") || strings.contains(lower, "who you are") {
		return 2
	}
	if strings.contains(lower, "benefit") || strings.contains(lower, "compensation") || strings.contains(lower, "perks") || strings.contains(lower, "salary") || strings.contains(lower, "work mode") {
		return 3
	}
	if strings.contains(lower, "about the role") || strings.contains(lower, "overview") || strings.contains(lower, "mandate") || strings.contains(lower, "the opportunity") {
		return 0
	}
	return -1
}

extract_readable_jd :: proc(html_or_text: string, source_url: string = "", allocator := context.allocator) -> Extracted_JD {
	decoded_input := html_or_text
	if strings.index_byte(html_or_text, '<') < 0 && strings.contains(html_or_text, "&lt;") {
		decoded_input = decode_html_entities(html_or_text, context.temp_allocator)
	}
	plain, html_title, first_h1 := html_to_structured_text(decoded_input, context.temp_allocator)
	lines := strings.split_lines(plain, context.temp_allocator)

	mandate_sb: strings.Builder
	resp_sb: strings.Builder
	req_sb: strings.Builder
	ben_sb: strings.Builder
	strings.builder_init_len_cap(&mandate_sb, 0, 512, context.temp_allocator)
	strings.builder_init_len_cap(&resp_sb, 0, 512, context.temp_allocator)
	strings.builder_init_len_cap(&req_sb, 0, 512, context.temp_allocator)
	strings.builder_init_len_cap(&ben_sb, 0, 256, context.temp_allocator)

	cur_sec := 0
	for ln in lines {
		t := strings.trim_space(ln)
		if len(t) == 0 {
			continue
		}
		if heading_sec := classify_jd_heading(t); heading_sec >= 0 {
			cur_sec = heading_sec
			continue
		}
		target := &mandate_sb
		switch cur_sec {
		case 1: target = &resp_sb
		case 2: target = &req_sb
		case 3: target = &ben_sb
		}
		if strings.builder_len(target^) < MAX_JD_SECTION_BYTES {
			if strings.builder_len(target^) > 0 {
				strings.write_byte(target, '\n')
			}
			strings.write_string(target, t)
		}
	}

	title := first_h1
	company := ""
	if len(html_title) > 0 {
		for sep in ([3]string{" | ", " - ", " at "}) {
			if idx := strings.index(html_title, sep); idx > 0 {
				left := strings.trim_space(html_title[:idx])
				right := strings.trim_space(html_title[idx + len(sep):])
				if len(title) == 0 {
					title = left
				}
				if len(company) == 0 {
					company = right
				}
				break
			}
		}
		if len(title) == 0 {
			title = html_title
		}
	}
	if len(title) == 0 && len(lines) > 0 {
		title = strings.trim_space(lines[0])
	}
	if len(company) == 0 && len(source_url) > 0 {
		if sep := strings.index(source_url, "://"); sep > 0 {
			rest := source_url[sep + 3:]
			if slash := strings.index_byte(rest, '/'); slash > 0 {
				company = rest[:slash]
			}
		}
	}

	comp_disp, pay_k := parse_comp_from_text(plain, context.temp_allocator)
	wm := infer_work_mode(plain)

	mandate_str := strings.to_string(mandate_sb)
	if len(mandate_str) == 0 && len(plain) > 0 {
		mandate_str = plain
	}

	return Extracted_JD{
		title            = truncate_utf8(title, 180, allocator),
		company          = truncate_utf8(company, 120, allocator),
		location         = strings.clone("Remote" if wm == .Remote else model.work_mode_label(wm), allocator),
		work_mode        = wm,
		comp_display     = strings.clone(comp_disp, allocator) if len(comp_disp) > 0 else "",
		pay_max_k        = pay_k,
		mandate          = truncate_utf8(mandate_str, MAX_JD_SECTION_BYTES, allocator),
		responsibilities = truncate_utf8(strings.to_string(resp_sb), MAX_JD_SECTION_BYTES, allocator),
		requirements     = truncate_utf8(strings.to_string(req_sb), MAX_JD_SECTION_BYTES, allocator),
		benefits         = truncate_utf8(strings.to_string(ben_sb), MAX_JD_SECTION_BYTES, allocator),
		vibe_signals     = "",
		plain_text       = truncate_utf8(plain, MAX_JD_PLAIN_BYTES, allocator),
	}
}

@(private="file")
is_reserved_ats_slug :: proc(slug_lower: string) -> bool {
	switch slug_lower {
	case "embed", "assets", "static", "favicon.ico", "robots.txt", "api", "v0", "v1", "jobs", "postings":
		return true
	}
	return false
}

@(private="file")
trim_url_trailing_punct :: proc(raw: string) -> string {
	s := strings.trim_space(raw)
	for len(s) > 0 {
		ch := s[len(s) - 1]
		if ch == ')' || ch == '.' || ch == ',' || ch == '"' || ch == '\'' || ch == ';' || ch == '>' || ch == ']' {
			s = s[:len(s) - 1]
		} else {
			break
		}
	}
	return s
}

@(private="file")
append_unique_source :: proc(
	out: ^[dynamic]model.Job_Source,
	seen: ^map[string]bool,
	kind: model.Job_Source_Kind,
	slug_or_url: string,
	label: string,
	allocator: mem.Allocator,
) {
	if len(slug_or_url) == 0 || len(out^) >= MAX_DISCOVERED_SOURCES_PER_PAGE {
		return
	}
	key := fmt.tprintf("%s:%s", model.job_source_kind_label(kind), strings.to_lower(slug_or_url, context.temp_allocator))
	if seen^[key] {
		return
	}
	seen^[key] = true
	append(out, model.Job_Source{
		kind            = kind,
		slug_or_url     = strings.clone(slug_or_url, allocator),
		label           = strings.clone(label if len(label) > 0 else slug_or_url, allocator),
		enabled         = true,
		auto_discovered = true,
	})
}

@(private="file")
extract_first_path_segment :: proc(rest: string) -> string {
	end := 0
	for end < len(rest) {
		ch := rest[end]
		if ch == '/' || ch == '?' || ch == '#' || ch == '"' || ch == '\'' || ch == '<' || ch == '>' || ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == ')' || ch == ',' || ch == ';' {
			break
		}
		end += 1
	}
	return trim_url_trailing_punct(rest[:end])
}

discover_sources_from_html :: proc(
	html_or_text: string,
	base_url: string = "",
	allocator := context.allocator,
) -> []model.Job_Source {
	out := make([dynamic]model.Job_Source, 0, 8, allocator)
	seen := make(map[string]bool, 16, context.temp_allocator)
	lower := strings.to_lower(html_or_text, context.temp_allocator)

	Pattern :: struct {
		prefix: string,
		kind:   model.Job_Source_Kind,
		suffix: string,
	}
	patterns := [4]Pattern{
		{prefix = "jobs.ashbyhq.com/", kind = .Ashby, suffix = " (Ashby)"},
		{prefix = "boards.greenhouse.io/", kind = .Greenhouse, suffix = " (Greenhouse)"},
		{prefix = "job-boards.greenhouse.io/", kind = .Greenhouse, suffix = " (Greenhouse)"},
		{prefix = "jobs.lever.co/", kind = .Lever, suffix = " (Lever)"},
	}

	for pat in patterns {
		if len(out) >= MAX_DISCOVERED_SOURCES_PER_PAGE {
			break
		}
		idx := 0
		for idx < len(lower) && len(out) < MAX_DISCOVERED_SOURCES_PER_PAGE {
			rel := strings.index(lower[idx:], pat.prefix)
			if rel < 0 {
				break
			}
			pos := idx + rel + len(pat.prefix)
			seg := extract_first_path_segment(html_or_text[pos:])
			seg_lower := strings.to_lower(seg, context.temp_allocator)
			if validate_board_slug(seg_lower) && !is_reserved_ats_slug(seg_lower) {
				lbl := strings.concatenate([]string{seg_lower, pat.suffix}, context.temp_allocator)
				append_unique_source(&out, &seen, pat.kind, seg_lower, lbl, allocator)
			}
			idx = pos
		}
	}

	href_idx := 0
	for href_idx < len(lower) && len(out) < MAX_DISCOVERED_SOURCES_PER_PAGE {
		rel := strings.index(lower[href_idx:], "href=")
		if rel < 0 {
			break
		}
		p := href_idx + rel + 5
		if p >= len(html_or_text) {
			break
		}
		quote := html_or_text[p]
		val_start := p
		val_end := p
		if quote == '"' || quote == '\'' {
			val_start = p + 1
			val_end = val_start
			for val_end < len(html_or_text) && html_or_text[val_end] != quote {
				val_end += 1
			}
		} else {
			for val_end < len(html_or_text) && html_or_text[val_end] != ' ' && html_or_text[val_end] != '>' {
				val_end += 1
			}
		}
		href := trim_url_trailing_punct(html_or_text[val_start:val_end])
		href_lower := strings.to_lower(href, context.temp_allocator)
		if strings.contains(href_lower, "/careers") || strings.has_suffix(href_lower, "/jobs") {
			resolved := href
			if !strings.contains(href, "://") && len(base_url) > 0 {
				resolved = resolve_redirect_url(base_url, href, context.temp_allocator)
			}
			safe_u := sanitize_discovered_https_url(resolved, context.temp_allocator)
			if len(safe_u) > 0 {
				append_unique_source(&out, &seen, .Careers_URL, safe_u, "Careers Page", allocator)
			}
		}
		href_idx = val_end
	}

	return out[:]
}

fetch_and_parse_jd :: proc(
	raw_url: string,
	opts: Fetch_Options,
	allocator := context.allocator,
) -> (Extracted_JD, []model.Job_Source, string, bool) {
	res := safe_http_get(raw_url, opts, context.temp_allocator)
	defer destroy_fetch_result(&res, context.temp_allocator)
	if !res.ok {
		return {}, nil, strings.clone(res.err_msg if len(res.err_msg) > 0 else "Failed to fetch job page", allocator), false
	}
	jd := extract_readable_jd(res.body, res.final_url, allocator)
	srcs := discover_sources_from_html(res.body, res.final_url, allocator)
	return jd, srcs, "", true
}

fetch_rss_or_careers_source :: proc(
	raw_url: string,
	label: string,
	opts: Fetch_Options,
	allocator := context.allocator,
) -> ([]Discovered_Role, []model.Job_Source, string, bool) {
	res := safe_http_get(raw_url, opts, context.temp_allocator)
	defer destroy_fetch_result(&res, context.temp_allocator)
	if !res.ok {
		return nil, nil, strings.clone(res.err_msg if len(res.err_msg) > 0 else "Failed to fetch source", allocator), false
	}

	srcs := discover_sources_from_html(res.body, res.final_url, allocator)
	roles := make([dynamic]Discovered_Role, 0, 4, allocator)
	lower := strings.to_lower(res.body, context.temp_allocator)

	if strings.contains(lower, "<item") || strings.contains(lower, "<entry") {
		tag_open := "<item" if strings.contains(lower, "<item") else "<entry"
		tag_close := "</item>" if tag_open == "<item" else "</entry>"
		idx := 0
		for idx < len(lower) && len(roles) < 25 {
			rel := strings.index(lower[idx:], tag_open)
			if rel < 0 { break }
			start := idx + rel
			end_rel := strings.index(lower[start:], tag_close)
			if end_rel < 0 { break }
			block := res.body[start:start + end_rel + len(tag_close)]
			jd := extract_readable_jd(block, res.final_url, context.temp_allocator)
			if len(jd.title) > 0 {
				item_url := res.final_url
				if lpos := find_case_insensitive(block, "<link>", 0); lpos >= 0 {
					if lclose := find_case_insensitive(block, "</link>", lpos + 6); lclose > lpos + 6 {
						cand := strings.trim_space(block[lpos + 6:lclose])
						if strings.has_prefix(strings.to_lower(cand, context.temp_allocator), "https://") {
							item_url = cand
						}
					}
				}
				append(&roles, Discovered_Role{
					company                  = strings.clone(label if len(label) > 0 else jd.company, allocator),
					title                    = strings.clone(jd.title, allocator),
					location                 = strings.clone(jd.location, allocator),
					work_mode                = jd.work_mode,
					comp_display             = strings.clone(jd.comp_display, allocator),
					pay_max_k                = jd.pay_max_k,
					apply_url                = sanitize_discovered_https_url(item_url, allocator),
					source_label             = strings.clone("RSS / Blog", allocator),
					age_label                = strings.clone("Today", allocator),
					full_jd_mandate          = strings.clone(jd.mandate, allocator),
					full_jd_responsibilities = strings.clone(jd.responsibilities, allocator),
					full_jd_requirements     = strings.clone(jd.requirements, allocator),
					full_jd_benefits         = strings.clone(jd.benefits, allocator),
				})
			}
			idx = start + end_rel + len(tag_close)
		}
	} else {
		jd := extract_readable_jd(res.body, res.final_url, context.temp_allocator)
		if len(jd.title) > 0 && len(jd.plain_text) > 0 {
			append(&roles, Discovered_Role{
				company                  = strings.clone(label if len(label) > 0 else jd.company, allocator),
				title                    = strings.clone(jd.title, allocator),
				location                 = strings.clone(jd.location, allocator),
				work_mode                = jd.work_mode,
				comp_display             = strings.clone(jd.comp_display, allocator),
				pay_max_k                = jd.pay_max_k,
				apply_url                = sanitize_discovered_https_url(res.final_url, allocator),
				source_label             = strings.clone("Careers Page", allocator),
				age_label                = strings.clone("Today", allocator),
				full_jd_mandate          = strings.clone(jd.mandate, allocator),
				full_jd_responsibilities = strings.clone(jd.responsibilities, allocator),
				full_jd_requirements     = strings.clone(jd.requirements, allocator),
				full_jd_benefits         = strings.clone(jd.benefits, allocator),
			})
		}
	}

	return roles[:], srcs, "", true
}

ATS_Posting_Ref :: struct {
	kind:       model.Job_Source_Kind,
	slug:       string,
	posting_id: string,
	matched:    bool,
}

@(private="file")
is_valid_posting_id :: proc(id: string) -> bool {
	if len(id) == 0 || len(id) > 128 {
		return false
	}
	for i in 0 ..< len(id) {
		ch := id[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '-' || ch == '_'
		if !ok {
			return false
		}
	}
	return true
}

@(private="file")
humanize_company_slug :: proc(slug: string, allocator := context.temp_allocator) -> string {
	parts := strings.split_multi(slug, {"-", "_", "."}, context.temp_allocator)
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(slug) + 4, allocator)
	for p in parts {
		if len(p) == 0 { continue }
		if strings.builder_len(sb) > 0 { strings.write_byte(&sb, ' ') }
		ch := p[0]
		if ch >= 'a' && ch <= 'z' {
			strings.write_byte(&sb, ch - 32)
			strings.write_string(&sb, p[1:])
		} else {
			strings.write_string(&sb, p)
		}
	}
	return strings.to_string(sb)
}

parse_ats_posting_url :: proc(raw_url: string, allocator := context.temp_allocator) -> ATS_Posting_Ref {
	trimmed := strings.trim_space(raw_url)
	if !strings.has_prefix(strings.to_lower(trimmed, context.temp_allocator), "https://") {
		return {}
	}
	rest := trimmed[8:]
	if q := strings.index_byte(rest, '?'); q >= 0 {
		rest = rest[:q]
	}
	if frag := strings.index_byte(rest, '#'); frag >= 0 {
		rest = rest[:frag]
	}
	slash := strings.index_byte(rest, '/')
	if slash <= 0 {
		return {}
	}
	host := strings.to_lower(rest[:slash], context.temp_allocator)
	if strings.contains(rest[slash:], "..") {
		return {}
	}
	raw_segs := strings.split(rest[slash + 1:], "/", context.temp_allocator)
	segs := make([dynamic]string, 0, len(raw_segs), context.temp_allocator)
	for s in raw_segs {
		t := strings.trim_space(s)
		if len(t) > 0 {
			append(&segs, t)
		}
	}
	if len(segs) < 2 {
		return {}
	}
	slug := strings.to_lower(segs[0], context.temp_allocator)
	if !validate_board_slug(slug) || is_reserved_ats_slug(slug) {
		return {}
	}

	if host == "boards.greenhouse.io" || host == "job-boards.greenhouse.io" {
		if len(segs) >= 3 && strings.to_lower(segs[1], context.temp_allocator) == "jobs" && is_valid_posting_id(segs[2]) {
			return ATS_Posting_Ref{
				kind       = .Greenhouse,
				slug       = strings.clone(slug, allocator),
				posting_id = strings.clone(segs[2], allocator),
				matched    = true,
			}
		}
	} else if host == "jobs.lever.co" {
		if is_valid_posting_id(segs[1]) {
			return ATS_Posting_Ref{
				kind       = .Lever,
				slug       = strings.clone(slug, allocator),
				posting_id = strings.clone(segs[1], allocator),
				matched    = true,
			}
		}
	} else if host == "jobs.ashbyhq.com" {
		if is_valid_posting_id(segs[1]) {
			return ATS_Posting_Ref{
				kind       = .Ashby,
				slug       = strings.clone(slug, allocator),
				posting_id = strings.clone(segs[1], allocator),
				matched    = true,
			}
		}
	}
	return {}
}

@(private="file")
parse_single_greenhouse_job_json :: proc(body: string, company_label: string, fallback_url: string, allocator: mem.Allocator) -> (Discovered_Role, bool) {
	sc := jnet.json_scanner_init(body)
	if !jnet.json_expect_byte(&sc, '{') {
		return {}, false
	}
	title := ""
	location := ""
	job_url := ""
	content := ""
	first := true
	for fk, fok := jnet.json_object_next(&sc, &first, context.temp_allocator); fok; fk, fok = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		switch fk {
		case "title":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '"' { title, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
		case "absolute_url":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '"' { job_url, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
		case "content":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '"' { content, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
		case "location":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '{' {
				_ = jnet.json_expect_byte(&sc, '{')
				lf := true
				for lk, lok := jnet.json_object_next(&sc, &lf, context.temp_allocator); lok; lk, lok = jnet.json_object_next(&sc, &lf, context.temp_allocator) {
					if lk == "name" {
						if ch2, ok2 := jnet.json_peek_byte(&sc); ok2 && ch2 == '"' { location, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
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
	if len(strings.trim_space(title)) == 0 {
		return {}, false
	}
	eff_url := job_url if len(job_url) > 0 else fallback_url
	jd := extract_readable_jd(content, eff_url, context.temp_allocator)
	wm := infer_work_mode(location) if len(location) > 0 else jd.work_mode
	return Discovered_Role{
		company                  = strings.clone(company_label, allocator),
		title                    = strings.clone(strings.trim_space(title), allocator),
		location                 = strings.clone(location if len(location) > 0 else model.work_mode_label(wm), allocator),
		work_mode                = wm,
		comp_display             = strings.clone(jd.comp_display, allocator) if len(jd.comp_display) > 0 else "",
		pay_max_k                = jd.pay_max_k,
		apply_url                = sanitize_discovered_https_url(eff_url, allocator),
		source_label             = strings.clone("Greenhouse", allocator),
		age_label                = strings.clone("Today", allocator),
		full_jd_mandate          = strings.clone(jd.mandate, allocator),
		full_jd_responsibilities = strings.clone(jd.responsibilities, allocator),
		full_jd_requirements     = strings.clone(jd.requirements, allocator),
		full_jd_benefits         = strings.clone(jd.benefits, allocator),
	}, true
}

@(private="file")
parse_single_lever_job_json :: proc(body: string, company_label: string, fallback_url: string, allocator: mem.Allocator) -> (Discovered_Role, bool) {
	sc := jnet.json_scanner_init(body)
	if !jnet.json_expect_byte(&sc, '{') {
		return {}, false
	}
	title := ""
	location := ""
	workplace := ""
	job_url := ""
	desc_plain := ""
	desc_html := ""
	first := true
	for fk, fok := jnet.json_object_next(&sc, &first, context.temp_allocator); fok; fk, fok = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		switch fk {
		case "text":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '"' { title, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
		case "hostedUrl", "applyUrl":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '"' {
				v, vok := jnet.json_read_string(&sc, context.temp_allocator)
				if vok && len(job_url) == 0 { job_url = v }
			} else {
				_ = jnet.json_skip_value(&sc)
			}
		case "workplaceType":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '"' { workplace, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
		case "descriptionPlain":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '"' { desc_plain, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
		case "description":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '"' { desc_html, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
		case "categories":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '{' {
				_ = jnet.json_expect_byte(&sc, '{')
				cf := true
				for ck, cok := jnet.json_object_next(&sc, &cf, context.temp_allocator); cok; ck, cok = jnet.json_object_next(&sc, &cf, context.temp_allocator) {
					if ck == "location" {
						if ch2, ok2 := jnet.json_peek_byte(&sc); ok2 && ch2 == '"' { location, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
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
	if len(strings.trim_space(title)) == 0 {
		return {}, false
	}
	eff_url := job_url if len(job_url) > 0 else fallback_url
	raw_desc := desc_html if len(desc_html) > 0 else desc_plain
	jd := extract_readable_jd(raw_desc, eff_url, context.temp_allocator)
	wm := infer_work_mode(workplace) if len(workplace) > 0 else (infer_work_mode(location) if len(location) > 0 else jd.work_mode)
	return Discovered_Role{
		company                  = strings.clone(company_label, allocator),
		title                    = strings.clone(strings.trim_space(title), allocator),
		location                 = strings.clone(location if len(location) > 0 else model.work_mode_label(wm), allocator),
		work_mode                = wm,
		comp_display             = strings.clone(jd.comp_display, allocator) if len(jd.comp_display) > 0 else "",
		pay_max_k                = jd.pay_max_k,
		apply_url                = sanitize_discovered_https_url(eff_url, allocator),
		source_label             = strings.clone("Lever", allocator),
		age_label                = strings.clone("Today", allocator),
		full_jd_mandate          = strings.clone(jd.mandate, allocator),
		full_jd_responsibilities = strings.clone(jd.responsibilities, allocator),
		full_jd_requirements     = strings.clone(jd.requirements, allocator),
		full_jd_benefits         = strings.clone(jd.benefits, allocator),
	}, true
}

fetch_and_extract_role_from_url :: proc(
	raw_url: string,
	opts: Fetch_Options,
	allocator := context.allocator,
) -> (role: Discovered_Role, discovered_sources: []model.Job_Source, err_msg: string, ok: bool) {
	trimmed := strings.trim_space(raw_url)
	if len(trimmed) == 0 {
		return {}, nil, strings.clone("URL cannot be empty", allocator), false
	}

	ats := parse_ats_posting_url(trimmed, context.temp_allocator)
	if ats.matched {
		company_lbl := humanize_company_slug(ats.slug, context.temp_allocator)
		#partial switch ats.kind {
		case .Greenhouse:
			api_url := fmt.tprintf("https://boards-api.greenhouse.io/v1/boards/%s/jobs/%s?content=true", ats.slug, ats.posting_id)
			res := safe_http_get(api_url, opts, context.temp_allocator)
			defer destroy_fetch_result(&res, context.temp_allocator)
			if res.ok {
				if dr, pok := parse_single_greenhouse_job_json(res.body, company_lbl, trimmed, allocator); pok {
					return dr, nil, "", true
				}
			}
		case .Lever:
			api_url := fmt.tprintf("https://api.lever.co/v0/postings/%s/%s?mode=json", ats.slug, ats.posting_id)
			res := safe_http_get(api_url, opts, context.temp_allocator)
			defer destroy_fetch_result(&res, context.temp_allocator)
			if res.ok {
				if dr, pok := parse_single_lever_job_json(res.body, company_lbl, trimmed, allocator); pok {
					return dr, nil, "", true
				}
			}
		case .Ashby:
			api_url := fmt.tprintf("https://api.ashbyhq.com/posting-api/job-board/%s?includeCompensation=true", ats.slug)
			res := safe_http_get(api_url, opts, context.temp_allocator)
			defer destroy_fetch_result(&res, context.temp_allocator)
			if res.ok {
				all_roles, pok := parse_ashby_json(res.body, company_lbl, context.temp_allocator)
				if pok {
					needle := strings.to_lower(ats.posting_id, context.temp_allocator)
					for dr in all_roles {
						if strings.contains(strings.to_lower(dr.apply_url, context.temp_allocator), needle) {
							return Discovered_Role{
								company                  = strings.clone(dr.company, allocator),
								title                    = strings.clone(dr.title, allocator),
								location                 = strings.clone(dr.location, allocator),
								work_mode                = dr.work_mode,
								comp_display             = strings.clone(dr.comp_display, allocator) if len(dr.comp_display) > 0 else "",
								pay_max_k                = dr.pay_max_k,
								apply_url                = strings.clone(dr.apply_url, allocator) if len(dr.apply_url) > 0 else sanitize_discovered_https_url(trimmed, allocator),
								source_label             = strings.clone("Ashby", allocator),
								age_label                = strings.clone("Today", allocator),
								full_jd_mandate          = strings.clone(dr.full_jd_mandate, allocator),
								full_jd_responsibilities = strings.clone(dr.full_jd_responsibilities, allocator),
								full_jd_requirements     = strings.clone(dr.full_jd_requirements, allocator),
								full_jd_benefits         = strings.clone(dr.full_jd_benefits, allocator),
							}, nil, "", true
						}
					}
				}
			}
		}
	}

	jd, srcs, jerr, jok := fetch_and_parse_jd(trimmed, opts, context.temp_allocator)
	if !jok {
		return {}, nil, strings.clone(jerr if len(jerr) > 0 else "Failed to extract role from URL", allocator), false
	}
	out_srcs := make([]model.Job_Source, len(srcs), allocator)
	for s, i in srcs {
		out_srcs[i] = model.Job_Source{
			kind            = s.kind,
			slug_or_url     = strings.clone(s.slug_or_url, allocator),
			label           = strings.clone(s.label, allocator),
			enabled         = s.enabled,
			auto_discovered = s.auto_discovered,
		}
	}
	return Discovered_Role{
		company                  = strings.clone(jd.company, allocator) if len(jd.company) > 0 else "",
		title                    = strings.clone(jd.title, allocator) if len(jd.title) > 0 else "",
		location                 = strings.clone(jd.location, allocator) if len(jd.location) > 0 else "",
		work_mode                = jd.work_mode,
		comp_display             = strings.clone(jd.comp_display, allocator) if len(jd.comp_display) > 0 else "",
		pay_max_k                = jd.pay_max_k,
		apply_url                = sanitize_discovered_https_url(trimmed, allocator),
		source_label             = strings.clone("URL Import", allocator),
		age_label                = strings.clone("Today", allocator),
		full_jd_mandate          = strings.clone(jd.mandate, allocator) if len(jd.mandate) > 0 else "",
		full_jd_responsibilities = strings.clone(jd.responsibilities, allocator) if len(jd.responsibilities) > 0 else "",
		full_jd_requirements     = strings.clone(jd.requirements, allocator) if len(jd.requirements) > 0 else "",
		full_jd_benefits         = strings.clone(jd.benefits, allocator) if len(jd.benefits) > 0 else "",
	}, out_srcs, "", true
}
