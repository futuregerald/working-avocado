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
MAX_JSONLD_BLOCK_BYTES          :: 256 * 1024
MAX_JSONLD_DEPTH                :: 8

Extracted_JD :: struct {
	title:             string,
	company:           string,
	location:          string,
	work_mode:         model.Work_Mode,
	comp_display:      string,
	pay_max_k:         int,
	mandate:           string,
	responsibilities:  string,
	requirements:      string,
	benefits:          string,
	vibe_signals:      string,
	plain_text:        string,
	extraction_method: string,
	detected_platform: string,
	hybrid_warnings:   string,
	needs_browser:     bool,
	captcha_detected:  bool,
	is_closed:         bool,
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
	if len(jd.extraction_method) > 0 { delete(jd.extraction_method, alloc); jd.extraction_method = "" }
	if len(jd.detected_platform) > 0 { delete(jd.detected_platform, alloc); jd.detected_platform = "" }
	if len(jd.hybrid_warnings) > 0 { delete(jd.hybrid_warnings, alloc); jd.hybrid_warnings = "" }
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

@(private="file")
is_non_usd_currency_window :: proc(text: string, dollar_pos: int, end_pos: int) -> bool {
	if dollar_pos > 0 {
		prev := text[dollar_pos - 1]
		if prev == 'C' || prev == 'c' || prev == 'A' || prev == 'a' || prev == 'S' || prev == 's' || prev == 'R' || prev == 'r' || prev == 'Z' || prev == 'z' || prev == 'K' || prev == 'k' || prev == 'X' || prev == 'x' || prev == 'T' || prev == 't' {
			if dollar_pos >= 2 {
				p2 := strings.to_upper(text[dollar_pos - 2:dollar_pos], context.temp_allocator)
				switch p2 {
				case "CA", "AU", "NZ", "SG", "HK", "MX", "NT":
					return true
				case "US":
					return false
				}
			}
			prev_up := prev - 32 if (prev >= 'a' && prev <= 'z') else prev
			if prev_up == 'C' || prev_up == 'A' || prev_up == 'S' || prev_up == 'R' {
				if dollar_pos == 1 || !is_ascii_alpha(text[dollar_pos - 2]) {
					return true
				}
			}
		}
	}
	w_start := max(0, dollar_pos - 12)
	w_end := min(len(text), end_pos + 12)
	win_up := strings.to_upper(text[w_start:w_end], context.temp_allocator)
	if strings.contains(win_up, "USD") || strings.contains(win_up, "US$") {
		return false
	}
	non_usd := [10]string{"CAD", "AUD", "NZD", "SGD", "HKD", "MXN", "GBP", "EUR", "£", "€"}
	for tok in non_usd {
		if strings.contains(win_up, tok) {
			return true
		}
	}
	return false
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
		end_pos := j + 1 if has_k else j
		if !is_non_usd_currency_window(text, i, end_pos) {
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
		}
		i = end_pos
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

detect_web_platform :: proc(url: string) -> string {
	low := strings.to_lower(strings.trim_space(url), context.temp_allocator)
	if len(low) == 0 {
		return "web"
	}
	if strings.contains(low, "myworkdayjobs.com") || strings.contains(low, "myworkdaysite.com") { return "workday" }
	if strings.contains(low, "ats.rippling.com") || strings.contains(low, "rippling.com/careers") { return "rippling" }
	if strings.contains(low, "jobs.gem.com") { return "gem" }
	if strings.contains(low, "app.dover.com") || strings.contains(low, "dover.io") { return "dover" }
	if strings.contains(low, "bamboohr.com") { return "bamboohr" }
	if strings.contains(low, "icims.com") { return "icims" }
	if strings.contains(low, "workatastartup.com") { return "yc_workatastartup" }
	if strings.contains(low, "wellfound.com") || strings.contains(low, "angel.co") { return "wellfound" }
	if strings.contains(low, "builtin.com") { return "builtin" }
	if strings.contains(low, "welcometothejungle.com") { return "wttj" }
	if strings.contains(low, "teamtailor.com") { return "teamtailor" }
	if strings.contains(low, "apply.workable.com") || strings.contains(low, "workable.com") { return "workable" }
	if strings.contains(low, "jobs.ashbyhq.com") { return "ashby" }
	if strings.contains(low, "greenhouse.io") { return "greenhouse" }
	if strings.contains(low, "jobs.lever.co") { return "lever" }
	if strings.contains(low, "jobs.smartrecruiters.com") { return "smartrecruiters" }
	if strings.contains(low, "recruitee.com") { return "recruitee" }
	if strings.contains(low, "pinpointhq.com") { return "pinpoint" }
	if strings.contains(low, "jobs.a16z.com") ||
		strings.contains(low, "jobs.sequoiacap.com") ||
		strings.contains(low, "jobs.greylock.com") ||
		strings.contains(low, "jobs.khoslaventures.com") ||
		strings.contains(low, "jobs.indexventures.com") ||
		strings.contains(low, "jobs.accel.com") ||
		strings.contains(low, "jobs.bvp.com") ||
		strings.contains(low, "jobs.lightspeedvp.com") ||
		strings.contains(low, "jobs.generalcatalyst.com") ||
		strings.contains(low, "jobs.benchmark.com") ||
		strings.contains(low, "jobs.foundersfund.com") ||
		strings.contains(low, "jobs.kleinerperkins.com") ||
		strings.contains(low, "getro.com") ||
		strings.contains(low, "consider.com") {
		return "vc_board"
	}
	return "web"
}

detect_hybrid_warnings :: proc(plain_text: string, allocator := context.allocator) -> string {
	if len(plain_text) == 0 {
		return ""
	}
	low := strings.to_lower(plain_text, context.temp_allocator)
	clauses := [?]string{
		"days in office",
		"days a week in office",
		"days per week in",
		"in-office requirement",
		"return to office",
		"hybrid work",
		"hybrid schedule",
		"hybrid role",
		"hybrid model",
		"on-site role",
		"onsite required",
		"must be located in",
		"must reside in",
		"relocation required",
		"commutable distance",
		"working from our",
		"in our office",
		"twice a week in",
		"three times a week in",
	}
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, 128, context.temp_allocator)
	count := 0
	for cl in clauses {
		if strings.contains(low, cl) {
			if count > 0 {
				strings.write_string(&sb, "; ")
			}
			strings.write_string(&sb, cl)
			count += 1
			if count >= 4 {
				break
			}
		}
	}
	if count == 0 {
		return ""
	}
	return sanitize_untrusted_text(strings.to_string(sb), 256, false, allocator)
}

detect_captcha_html :: proc(raw_html: string, visible_text: string, title: string, has_jsonld_jd: bool) -> bool {
	if has_jsonld_jd && len(visible_text) >= 400 {
		return false
	}
	t_low := strings.to_lower(title, context.temp_allocator)
	v_low := strings.to_lower(visible_text, context.temp_allocator)
	title_markers := [?]string{
		"just a moment",
		"attention required",
		"access denied",
		"security check",
	}
	for m in title_markers {
		if strings.contains(t_low, m) || (len(visible_text) < 1500 && strings.contains(v_low, m)) {
			return true
		}
	}
	body_markers := [?]string{
		"verify you are human",
		"checking your browser",
		"pardon our interruption",
		"please verify you are a human",
		"enable javascript and cookies to continue",
		"ddos protection by cloudflare",
		"bot detection",
	}
	for m in body_markers {
		if strings.contains(t_low, m) || strings.contains(v_low, m) {
			return true
		}
	}
	if len(visible_text) < 2500 {
		r_low := strings.to_lower(raw_html, context.temp_allocator)
		widget_markers := [?]string{
			"cf-challenge",
			"cf-turnstile",
			"cf_chl_opt",
			"challenges.cloudflare.com/turnstile",
			"g-recaptcha",
			"h-captcha",
			"hcaptcha.com",
			"datadome",
			"perimeterx",
			"px-captcha",
		}
		for m in widget_markers {
			if strings.contains(r_low, m) {
				return true
			}
		}
	}
	return false
}

detect_closed_job_html :: proc(visible_text: string, has_jsonld_jd: bool) -> bool {
	if has_jsonld_jd {
		return false
	}
	v_low := strings.to_lower(visible_text, context.temp_allocator)
	phrases := [?]string{
		"no longer accepting",
		"job not found",
		"position has been filled",
		"posting has closed",
		"this job is no longer available",
		"this position is closed",
		"role has been filled",
		"job has expired",
		"posting has expired",
		"job is closed",
		"position is no longer open",
		"this opening has closed",
		"we are no longer hiring for this",
	}
	for p in phrases {
		if strings.contains(v_low, p) {
			return true
		}
	}
	if len(v_low) < 1500 {
		short_phrases := [?]string{
			"page not found",
			"404 not found",
			"sorry, we couldn't find",
			"the job you are looking for",
		}
		for p in short_phrases {
			if strings.contains(v_low, p) {
				return true
			}
		}
	}
	return false
}

@(private="file")
has_js_required_copy :: proc(visible_text: string) -> bool {
	low := strings.to_lower(visible_text, context.temp_allocator)
	markers := [?]string{
		"enable javascript",
		"javascript is required",
		"requires javascript",
		"turn on javascript",
		"loading...",
		"please wait while",
	}
	for m in markers {
		if strings.contains(low, m) {
			return true
		}
	}
	return false
}

@(private="file")
HTML_Head_Metadata :: struct {
	og_title:      string,
	og_site_name:  string,
	jsonld_blocks: []string,
}

@(private="file")
extract_tag_attr :: proc(tag_inner: string, attr_name_lower: string, allocator := context.temp_allocator) -> string {
	low := strings.to_lower(tag_inner, context.temp_allocator)
	idx := 0
	for idx < len(low) {
		rel := strings.index(low[idx:], attr_name_lower)
		if rel < 0 {
			return ""
		}
		pos := idx + rel
		if pos > 0 && is_tag_name_char(tag_inner[pos - 1]) {
			idx = pos + len(attr_name_lower)
			continue
		}
		p := pos + len(attr_name_lower)
		for p < len(tag_inner) && (tag_inner[p] == ' ' || tag_inner[p] == '\t' || tag_inner[p] == '\n' || tag_inner[p] == '\r') {
			p += 1
		}
		if p >= len(tag_inner) || tag_inner[p] != '=' {
			idx = p
			continue
		}
		p += 1
		for p < len(tag_inner) && (tag_inner[p] == ' ' || tag_inner[p] == '\t' || tag_inner[p] == '\n' || tag_inner[p] == '\r') {
			p += 1
		}
		if p >= len(tag_inner) {
			return ""
		}
		q := tag_inner[p]
		start := p
		end := p
		if q == '"' || q == '\'' {
			start = p + 1
			end = start
			for end < len(tag_inner) && tag_inner[end] != q {
				end += 1
			}
		} else {
			for end < len(tag_inner) && tag_inner[end] != ' ' && tag_inner[end] != '\t' && tag_inner[end] != '>' && tag_inner[end] != '/' {
				end += 1
			}
		}
		return decode_html_entities(strings.trim_space(tag_inner[start:end]), allocator)
	}
	return ""
}

@(private="file")
scan_html_head_metadata :: proc(raw_html: string, allocator := context.temp_allocator) -> HTML_Head_Metadata {
	meta: HTML_Head_Metadata
	blocks := make([dynamic]string, 0, 4, allocator)

	i := 0
	n := len(raw_html)
	no_gt_remaining := false
	no_script_close := false
	for i < n && !no_gt_remaining {
		rel := strings.index_byte(raw_html[i:], '<')
		if rel < 0 {
			break
		}
		pos := i + rel
		scan_limit := min(n, pos + MAX_HTML_TAG_SCAN)
		gt := -1
		in_q: u8 = 0
		hit_nested_lt := false
		for k := pos + 1; k < scan_limit; k += 1 {
			ch := raw_html[k]
			if in_q != 0 {
				if ch == in_q { in_q = 0 }
				continue
			}
			if ch == '"' || ch == '\'' {
				in_q = ch
				continue
			}
			if ch == '<' {
				hit_nested_lt = true
				break
			}
			if ch == '>' {
				gt = k
				break
			}
		}
		if gt < 0 {
			if !hit_nested_lt && scan_limit == n {
				no_gt_remaining = true
				break
			}
			i = pos + 1
			continue
		}
		inner := strings.trim_space(raw_html[pos + 1:gt])
		i = gt + 1
		if len(inner) == 0 || inner[0] == '/' || inner[0] == '!' {
			continue
		}
		name_end := 0
		for name_end < len(inner) && is_tag_name_char(inner[name_end]) {
			name_end += 1
		}
		tag := strings.to_lower(inner[:name_end], context.temp_allocator)
		if tag == "meta" {
			prop := strings.to_lower(extract_tag_attr(inner[name_end:], "property", context.temp_allocator), context.temp_allocator)
			if len(prop) == 0 {
				prop = strings.to_lower(extract_tag_attr(inner[name_end:], "name", context.temp_allocator), context.temp_allocator)
			}
			if prop == "og:title" && len(meta.og_title) == 0 {
				meta.og_title = extract_tag_attr(inner[name_end:], "content", allocator)
			} else if prop == "og:site_name" && len(meta.og_site_name) == 0 {
				meta.og_site_name = extract_tag_attr(inner[name_end:], "content", allocator)
			}
		} else if tag == "script" && len(blocks) < 16 && !no_script_close {
			stype := strings.to_lower(extract_tag_attr(inner[name_end:], "type", context.temp_allocator), context.temp_allocator)
			if strings.contains(stype, "ld+json") {
				close_pos := find_case_insensitive(raw_html, "</script", i)
				if close_pos < 0 {
					no_script_close = true
				} else if close_pos > i {
					raw_blk := raw_html[i:close_pos]
					if len(raw_blk) <= MAX_JSONLD_BLOCK_BYTES {
						append(&blocks, raw_blk)
					}
					end_gt := strings.index_byte(raw_html[close_pos:], '>')
					if end_gt >= 0 {
						i = close_pos + end_gt + 1
					} else {
						break
					}
				}
			}
		}
	}
	if len(blocks) > 0 {
		meta.jsonld_blocks = blocks[:]
	}
	return meta
}

JSONLD_Job_Posting :: struct {
	found:        bool,
	title:        string,
	company:      string,
	location:     string,
	is_remote:    bool,
	description:  string,
	date_posted:  string,
	comp_display: string,
	pay_max_k:    int,
}

@(private="file")
clean_jsonld_payload :: proc(raw: string, allocator := context.temp_allocator) -> string {
	s := strings.trim_space(raw)
	if strings.has_prefix(s, "<!--") {
		s = strings.trim_space(s[4:])
		if strings.has_suffix(s, "-->") {
			s = strings.trim_space(s[:len(s) - 3])
		}
	}
	if strings.has_prefix(s, "<![CDATA[") {
		s = strings.trim_space(s[9:])
		if strings.has_suffix(s, "]]>") {
			s = strings.trim_space(s[:len(s) - 3])
		}
	}
	if len(s) == 0 || len(s) > MAX_JSONLD_BLOCK_BYTES {
		return ""
	}
	buf := make([]u8, len(s), allocator)
	for i in 0 ..< len(s) {
		ch := s[i]
		buf[i] = ' ' if ch < 0x20 else ch
	}
	return string(buf)
}

@(private="package")
json_read_number_f64 :: proc(sc: ^jnet.JSON_Scanner) -> (f64, bool) {
	ch, ok := jnet.json_peek_byte(sc)
	if !ok {
		return 0, false
	}
	if ch == '"' {
		s, sok := jnet.json_read_string(sc, context.temp_allocator)
		if !sok {
			return 0, false
		}
		trimmed := strings.trim_space(s)
		cleaned, _ := strings.replace_all(trimmed, ",", "", context.temp_allocator)
		v, vok := strconv.parse_f64(cleaned)
		return v, vok
	}
	if (ch >= '0' && ch <= '9') || ch == '-' {
		return jnet.json_read_f64(sc)
	}
	_ = jnet.json_skip_value(sc)
	return 0, false
}

@(private="package")
format_usd_comp_range :: proc(min_val: f64, max_val: f64, unit_text: string, allocator := context.temp_allocator) -> (comp_display: string, pay_max_k: int) {
	lo := min_val
	hi := max_val
	if lo <= 0 && hi > 0 { lo = hi }
	if hi <= 0 && lo > 0 { hi = lo }
	if lo <= 0 && hi <= 0 {
		return "", 0
	}
	u_low := strings.to_lower(strings.trim_space(unit_text), context.temp_allocator)
	scale: f64 = 1.0
	if strings.contains(u_low, "hour") {
		scale = 2080.0
	} else if strings.contains(u_low, "month") {
		scale = 12.0
	} else if strings.contains(u_low, "week") {
		scale = 52.0
	}
	lo_ann := lo * scale
	hi_ann := hi * scale
	if hi_ann < 20_000 || hi_ann > 5_000_000 {
		return "", 0
	}
	lo_k := int(lo_ann / 1000.0 + 0.5)
	hi_k := int(hi_ann / 1000.0 + 0.5)
	if lo_k > hi_k {
		lo_k, hi_k = hi_k, lo_k
	}
	if hi_k <= 0 {
		return "", 0
	}
	if lo_k == hi_k || lo_k <= 0 {
		return fmt.aprintf("$%dk", hi_k, allocator = allocator), hi_k
	}
	return fmt.aprintf("$%dk - $%dk", lo_k, hi_k, allocator = allocator), hi_k
}

@(private="file")
is_job_posting_type_str :: proc(s: string) -> bool {
	t := strings.trim_space(s)
	return strings.equal_fold(t, "JobPosting") || strings.has_suffix(strings.to_lower(t, context.temp_allocator), "/jobposting")
}

@(private="file")
parse_jsonld_salary :: proc(sc: ^jnet.JSON_Scanner, out: ^JSONLD_Job_Posting, allocator: mem.Allocator, depth: int = 0) {
	if depth > MAX_JSONLD_DEPTH {
		_ = jnet.json_skip_value(sc)
		return
	}
	ch, ok := jnet.json_peek_byte(sc)
	if !ok {
		return
	}
	if ch == '[' {
		_ = jnet.json_expect_byte(sc, '[')
		fa := true
		for jnet.json_array_next(sc, &fa) {
			if out.pay_max_k == 0 {
				parse_jsonld_salary(sc, out, allocator, depth + 1)
			} else {
				_ = jnet.json_skip_value(sc)
			}
		}
		return
	}
	if ch != '{' {
		_ = jnet.json_skip_value(sc)
		return
	}
	_ = jnet.json_expect_byte(sc, '{')
	currency := ""
	unit_text := ""
	min_v: f64 = 0
	max_v: f64 = 0
	val_v: f64 = 0
	first := true
	for k, has := jnet.json_object_next(sc, &first, context.temp_allocator); has; k, has = jnet.json_object_next(sc, &first, context.temp_allocator) {
		switch k {
		case "currency", "priceCurrency":
			if c2, ok2 := jnet.json_peek_byte(sc); ok2 && c2 == '"' {
				currency, _ = jnet.json_read_string(sc, context.temp_allocator)
			} else {
				_ = jnet.json_skip_value(sc)
			}
		case "unitText":
			if c2, ok2 := jnet.json_peek_byte(sc); ok2 && c2 == '"' {
				unit_text, _ = jnet.json_read_string(sc, context.temp_allocator)
			} else {
				_ = jnet.json_skip_value(sc)
			}
		case "minValue":
			v, vok := json_read_number_f64(sc)
			if vok { min_v = v }
		case "maxValue":
			v, vok := json_read_number_f64(sc)
			if vok { max_v = v }
		case "value":
			if c2, ok2 := jnet.json_peek_byte(sc); ok2 && c2 == '{' {
				_ = jnet.json_expect_byte(sc, '{')
				vf := true
				for vk, vh := jnet.json_object_next(sc, &vf, context.temp_allocator); vh; vk, vh = jnet.json_object_next(sc, &vf, context.temp_allocator) {
					switch vk {
					case "minValue":
						v, vok := json_read_number_f64(sc)
						if vok { min_v = v }
					case "maxValue":
						v, vok := json_read_number_f64(sc)
						if vok { max_v = v }
					case "value":
						v, vok := json_read_number_f64(sc)
						if vok { val_v = v }
					case "unitText":
						if c3, ok3 := jnet.json_peek_byte(sc); ok3 && c3 == '"' {
							unit_text, _ = jnet.json_read_string(sc, context.temp_allocator)
						} else {
							_ = jnet.json_skip_value(sc)
						}
					case "currency":
						if c3, ok3 := jnet.json_peek_byte(sc); ok3 && c3 == '"' {
							v, vok := jnet.json_read_string(sc, context.temp_allocator)
							if vok && len(currency) == 0 { currency = v }
						} else {
							_ = jnet.json_skip_value(sc)
						}
					case:
						_ = jnet.json_skip_value(sc)
					}
				}
			} else {
				v, vok := json_read_number_f64(sc)
				if vok { val_v = v }
			}
		case:
			_ = jnet.json_skip_value(sc)
		}
	}
	cur_up := strings.to_upper(strings.trim_space(currency), context.temp_allocator)
	if len(cur_up) > 0 && cur_up != "USD" && cur_up != "$" {
		return
	}
	if min_v <= 0 && max_v <= 0 && val_v > 0 {
		min_v = val_v
		max_v = val_v
	}
	disp, pk := format_usd_comp_range(min_v, max_v, unit_text, allocator)
	if pk > 0 {
		out.comp_display = disp
		out.pay_max_k = pk
	}
}

@(private="file")
parse_jsonld_location_into :: proc(sc: ^jnet.JSON_Scanner, loc_out: ^string, allocator: mem.Allocator, depth: int) {
	if depth > MAX_JSONLD_DEPTH {
		_ = jnet.json_skip_value(sc)
		return
	}
	ch, ok := jnet.json_peek_byte(sc)
	if !ok {
		return
	}
	if ch == '"' {
		s, sok := jnet.json_read_string(sc, context.temp_allocator)
		if sok && len(strings.trim_space(s)) > 0 && len(loc_out^) == 0 {
			loc_out^ = strings.clone(strings.trim_space(s), allocator)
		}
		return
	}
	if ch == '[' {
		_ = jnet.json_expect_byte(sc, '[')
		fa := true
		for jnet.json_array_next(sc, &fa) {
			if len(loc_out^) == 0 {
				parse_jsonld_location_into(sc, loc_out, allocator, depth + 1)
			} else {
				_ = jnet.json_skip_value(sc)
			}
		}
		return
	}
	if ch != '{' {
		_ = jnet.json_skip_value(sc)
		return
	}
	_ = jnet.json_expect_byte(sc, '{')
	name := ""
	locality := ""
	region := ""
	country := ""
	first := true
	for k, has := jnet.json_object_next(sc, &first, context.temp_allocator); has; k, has = jnet.json_object_next(sc, &first, context.temp_allocator) {
		switch k {
		case "name":
			if c2, ok2 := jnet.json_peek_byte(sc); ok2 && c2 == '"' {
				name, _ = jnet.json_read_string(sc, context.temp_allocator)
			} else {
				_ = jnet.json_skip_value(sc)
			}
		case "addressLocality":
			if c2, ok2 := jnet.json_peek_byte(sc); ok2 && c2 == '"' {
				locality, _ = jnet.json_read_string(sc, context.temp_allocator)
			} else {
				_ = jnet.json_skip_value(sc)
			}
		case "addressRegion":
			if c2, ok2 := jnet.json_peek_byte(sc); ok2 && c2 == '"' {
				region, _ = jnet.json_read_string(sc, context.temp_allocator)
			} else {
				_ = jnet.json_skip_value(sc)
			}
		case "addressCountry":
			if c2, ok2 := jnet.json_peek_byte(sc); ok2 && c2 == '"' {
				country, _ = jnet.json_read_string(sc, context.temp_allocator)
			} else if ok2 && c2 == '{' {
				sub_c := ""
				parse_jsonld_location_into(sc, &sub_c, context.temp_allocator, depth + 1)
				country = sub_c
			} else {
				_ = jnet.json_skip_value(sc)
			}
		case "address":
			sub_addr := ""
			parse_jsonld_location_into(sc, &sub_addr, context.temp_allocator, depth + 1)
			if len(sub_addr) > 0 && len(name) == 0 {
				name = sub_addr
			}
		case:
			_ = jnet.json_skip_value(sc)
		}
	}
	if len(loc_out^) > 0 {
		return
	}
	parts := make([dynamic]string, 0, 3, context.temp_allocator)
	if len(strings.trim_space(locality)) > 0 { append(&parts, strings.trim_space(locality)) }
	if len(strings.trim_space(region)) > 0 { append(&parts, strings.trim_space(region)) }
	if len(strings.trim_space(country)) > 0 { append(&parts, strings.trim_space(country)) }
	if len(parts) > 0 {
		loc_out^ = strings.join(parts[:], ", ", allocator)
	} else if len(strings.trim_space(name)) > 0 {
		loc_out^ = strings.clone(strings.trim_space(name), allocator)
	}
}

@(private="file")
scan_jsonld_value :: proc(sc: ^jnet.JSON_Scanner, out: ^JSONLD_Job_Posting, allocator: mem.Allocator, depth: int) {
	if out.found || depth > MAX_JSONLD_DEPTH {
		_ = jnet.json_skip_value(sc)
		return
	}
	ch, ok := jnet.json_peek_byte(sc)
	if !ok {
		return
	}
	if ch == '[' {
		_ = jnet.json_expect_byte(sc, '[')
		fa := true
		for jnet.json_array_next(sc, &fa) {
			if !out.found {
				scan_jsonld_value(sc, out, allocator, depth + 1)
			} else {
				_ = jnet.json_skip_value(sc)
			}
		}
		return
	}
	if ch != '{' {
		_ = jnet.json_skip_value(sc)
		return
	}
	_ = jnet.json_expect_byte(sc, '{')
	cand: JSONLD_Job_Posting
	is_jp := false
	first := true
	for k, has := jnet.json_object_next(sc, &first, context.temp_allocator); has; k, has = jnet.json_object_next(sc, &first, context.temp_allocator) {
		switch k {
		case "@type":
			c2, ok2 := jnet.json_peek_byte(sc)
			if ok2 && c2 == '"' {
				s, sok := jnet.json_read_string(sc, context.temp_allocator)
				if sok && is_job_posting_type_str(s) { is_jp = true }
			} else if ok2 && c2 == '[' {
				_ = jnet.json_expect_byte(sc, '[')
				tf := true
				for jnet.json_array_next(sc, &tf) {
					if c3, ok3 := jnet.json_peek_byte(sc); ok3 && c3 == '"' {
						s, sok := jnet.json_read_string(sc, context.temp_allocator)
						if sok && is_job_posting_type_str(s) { is_jp = true }
					} else {
						_ = jnet.json_skip_value(sc)
					}
				}
			} else {
				_ = jnet.json_skip_value(sc)
			}
		case "@graph":
			scan_jsonld_value(sc, out, allocator, depth + 1)
		case "title", "name":
			if c2, ok2 := jnet.json_peek_byte(sc); ok2 && c2 == '"' {
				s, sok := jnet.json_read_string(sc, context.temp_allocator)
				if sok && (k == "title" || len(cand.title) == 0) {
					cand.title = strings.trim_space(s)
				}
			} else {
				_ = jnet.json_skip_value(sc)
			}
		case "hiringOrganization":
			c2, ok2 := jnet.json_peek_byte(sc)
			if ok2 && c2 == '"' {
				s, sok := jnet.json_read_string(sc, context.temp_allocator)
				if sok { cand.company = strings.trim_space(s) }
			} else if ok2 && c2 == '{' {
				_ = jnet.json_expect_byte(sc, '{')
				hf := true
				for hk, hh := jnet.json_object_next(sc, &hf, context.temp_allocator); hh; hk, hh = jnet.json_object_next(sc, &hf, context.temp_allocator) {
					if hk == "name" {
						if c3, ok3 := jnet.json_peek_byte(sc); ok3 && c3 == '"' {
							s, sok := jnet.json_read_string(sc, context.temp_allocator)
							if sok { cand.company = strings.trim_space(s) }
						} else {
							_ = jnet.json_skip_value(sc)
						}
					} else {
						_ = jnet.json_skip_value(sc)
					}
				}
			} else {
				_ = jnet.json_skip_value(sc)
			}
		case "description":
			if c2, ok2 := jnet.json_peek_byte(sc); ok2 && c2 == '"' {
				s, sok := jnet.json_read_string(sc, context.temp_allocator)
				if sok && len(s) > 0 {
					cand.description = s
				}
			} else {
				_ = jnet.json_skip_value(sc)
			}
		case "datePosted":
			if c2, ok2 := jnet.json_peek_byte(sc); ok2 && c2 == '"' {
				s, sok := jnet.json_read_string(sc, context.temp_allocator)
				if sok { cand.date_posted = strings.trim_space(s) }
			} else {
				_ = jnet.json_skip_value(sc)
			}
		case "jobLocationType":
			if c2, ok2 := jnet.json_peek_byte(sc); ok2 && c2 == '"' {
				s, sok := jnet.json_read_string(sc, context.temp_allocator)
				if sok && strings.contains(strings.to_upper(s, context.temp_allocator), "TELECOMMUTE") {
					cand.is_remote = true
				}
			} else {
				_ = jnet.json_skip_value(sc)
			}
		case "jobLocation", "applicantLocationRequirements":
			parse_jsonld_location_into(sc, &cand.location, context.temp_allocator, depth + 1)
		case "baseSalary", "estimatedSalary":
			if cand.pay_max_k == 0 {
				parse_jsonld_salary(sc, &cand, context.temp_allocator, depth + 1)
			} else {
				_ = jnet.json_skip_value(sc)
			}
		case:
			_ = jnet.json_skip_value(sc)
		}
	}
	if !out.found && is_jp && (len(cand.title) > 0 || len(cand.description) > 0) {
		out^ = JSONLD_Job_Posting{
			found        = true,
			title        = strings.clone(cand.title, allocator) if len(cand.title) > 0 else "",
			company      = strings.clone(cand.company, allocator) if len(cand.company) > 0 else "",
			location     = strings.clone(cand.location, allocator) if len(cand.location) > 0 else "",
			is_remote    = cand.is_remote,
			description  = strings.clone(cand.description, allocator) if len(cand.description) > 0 else "",
			date_posted  = strings.clone(cand.date_posted, allocator) if len(cand.date_posted) > 0 else "",
			comp_display = strings.clone(cand.comp_display, allocator) if len(cand.comp_display) > 0 else "",
			pay_max_k    = cand.pay_max_k,
		}
	}
}

extract_jsonld_job_posting :: proc(raw_html: string, allocator := context.temp_allocator) -> JSONLD_Job_Posting {
	meta := scan_html_head_metadata(raw_html, context.temp_allocator)
	for blk in meta.jsonld_blocks {
		cleaned := clean_jsonld_payload(blk, context.temp_allocator)
		if len(cleaned) == 0 {
			continue
		}
		sc := jnet.json_scanner_init(cleaned)
		out: JSONLD_Job_Posting
		scan_jsonld_value(&sc, &out, allocator, 0)
		if out.found {
			return out
		}
	}
	return {}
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
	meta: HTML_Head_Metadata
	if strings.index_byte(decoded_input, '<') >= 0 && (find_case_insensitive(decoded_input, "ld+json", 0) >= 0 || find_case_insensitive(decoded_input, "og:", 0) >= 0) {
		meta = scan_html_head_metadata(decoded_input, context.temp_allocator)
	}
	jp: JSONLD_Job_Posting
	for blk in meta.jsonld_blocks {
		cleaned := clean_jsonld_payload(blk, context.temp_allocator)
		if len(cleaned) == 0 {
			continue
		}
		sc := jnet.json_scanner_init(cleaned)
		scan_jsonld_value(&sc, &jp, context.temp_allocator, 0)
		if jp.found {
			break
		}
	}

	plain, html_title, first_h1 := html_to_structured_text(decoded_input, context.temp_allocator)
	jp_plain := ""
	if jp.found && len(jp.description) > 0 {
		desc_in := jp.description
		if strings.index_byte(desc_in, '<') < 0 && strings.contains(desc_in, "&lt;") {
			desc_in = decode_html_entities(desc_in, context.temp_allocator)
		}
		jp_plain, _, _ = html_to_structured_text(desc_in, context.temp_allocator)
	}
	eff_plain := jp_plain if len(jp_plain) > 0 else plain
	lines := strings.split_lines(eff_plain, context.temp_allocator)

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

	title := jp.title if jp.found else ""
	company := jp.company if jp.found else ""
	if len(title) == 0 {
		title = first_h1
	}
	if len(title) == 0 && len(meta.og_title) > 0 {
		title = meta.og_title
	}
	if len(company) == 0 && len(meta.og_site_name) > 0 {
		company = meta.og_site_name
	}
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

	comp_disp := jp.comp_display if (jp.found && jp.pay_max_k > 0) else ""
	pay_k := jp.pay_max_k if (jp.found && jp.pay_max_k > 0) else 0
	if pay_k == 0 {
		comp_disp, pay_k = parse_comp_from_text(eff_plain, context.temp_allocator)
	}

	wm := model.Work_Mode.Remote
	if jp.found && jp.is_remote {
		wm = .Remote
	} else if jp.found && len(jp.location) > 0 {
		wm = infer_work_mode(jp.location)
	} else {
		wm = infer_work_mode(eff_plain)
	}
	loc_str := jp.location if (jp.found && len(jp.location) > 0) else ("Remote" if wm == .Remote else model.work_mode_label(wm))
	if jp.found && jp.is_remote && len(jp.location) > 0 && !strings.contains(strings.to_lower(jp.location, context.temp_allocator), "remote") {
		loc_str = fmt.tprintf("Remote (%s)", jp.location)
	}

	has_jsonld_jd := jp.found && (len(jp_plain) > 0 || len(jp.title) > 0)
	captcha := detect_captcha_html(decoded_input, plain, html_title, has_jsonld_jd)
	closed := !captcha && detect_closed_job_html(plain, has_jsonld_jd)
	thin_page := !has_jsonld_jd && (len(plain) < 250 || (len(plain) < 600 && has_js_required_copy(plain)))
	needs_br := !captcha && !closed && thin_page && (strings.index_byte(decoded_input, '<') >= 0)

	method := "html"
	if captcha {
		method = "blocked"
	} else if has_jsonld_jd {
		method = "jsonld"
	} else if needs_br {
		method = "html_thin"
	}

	platform := detect_web_platform(source_url)
	hybrid_warn := "" if captcha else detect_hybrid_warnings(eff_plain, allocator)

	mandate_str := strings.to_string(mandate_sb)
	if len(mandate_str) == 0 && len(eff_plain) > 0 {
		mandate_str = eff_plain
	}

	if captcha {
		return Extracted_JD{
			extraction_method = strings.clone(method, allocator),
			detected_platform = strings.clone(platform, allocator),
			captcha_detected  = true,
		}
	}

	return Extracted_JD{
		title             = sanitize_untrusted_text(title, 180, false, allocator),
		company           = sanitize_untrusted_text(company, 120, false, allocator),
		location          = sanitize_untrusted_text(loc_str, 120, false, allocator),
		work_mode         = wm,
		comp_display      = sanitize_untrusted_text(comp_disp, 64, false, allocator),
		pay_max_k         = pay_k,
		mandate           = sanitize_untrusted_text(mandate_str, MAX_JD_SECTION_BYTES, true, allocator),
		responsibilities  = sanitize_untrusted_text(strings.to_string(resp_sb), MAX_JD_SECTION_BYTES, true, allocator),
		requirements      = sanitize_untrusted_text(strings.to_string(req_sb), MAX_JD_SECTION_BYTES, true, allocator),
		benefits          = sanitize_untrusted_text(strings.to_string(ben_sb), MAX_JD_SECTION_BYTES, true, allocator),
		vibe_signals      = "",
		plain_text        = sanitize_untrusted_text(eff_plain, MAX_JD_PLAIN_BYTES, true, allocator),
		extraction_method = strings.clone(method, allocator),
		detected_platform = strings.clone(platform, allocator),
		hybrid_warnings   = hybrid_warn,
		needs_browser     = needs_br,
		captcha_detected  = false,
		is_closed         = closed,
	}
}

@(private="file")
is_reserved_ats_slug :: proc(slug_lower: string) -> bool {
	switch slug_lower {
	case "embed", "assets", "static", "favicon.ico", "robots.txt", "api", "v0", "v1", "jobs", "postings", "j":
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
	patterns := [8]Pattern{
		{prefix = "jobs.ashbyhq.com/", kind = .Ashby, suffix = " (Ashby)"},
		{prefix = "boards.greenhouse.io/", kind = .Greenhouse, suffix = " (Greenhouse)"},
		{prefix = "job-boards.greenhouse.io/", kind = .Greenhouse, suffix = " (Greenhouse)"},
		{prefix = "boards.eu.greenhouse.io/", kind = .Greenhouse, suffix = " (Greenhouse)"},
		{prefix = "job-boards.eu.greenhouse.io/", kind = .Greenhouse, suffix = " (Greenhouse)"},
		{prefix = "jobs.lever.co/", kind = .Lever, suffix = " (Lever)"},
		{prefix = "jobs.smartrecruiters.com/", kind = .SmartRecruiters, suffix = " (SmartRecruiters)"},
		{prefix = "apply.workable.com/", kind = .Workable, suffix = " (Workable)"},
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

	Subdomain_Pattern :: struct {
		marker: string,
		kind:   model.Job_Source_Kind,
		suffix: string,
	}
	sub_patterns := [2]Subdomain_Pattern{
		{marker = ".recruitee.com/o/", kind = .Recruitee, suffix = " (Recruitee)"},
		{marker = ".pinpointhq.com/postings/", kind = .Pinpoint, suffix = " (Pinpoint)"},
	}
	for sp in sub_patterns {
		if len(out) >= MAX_DISCOVERED_SOURCES_PER_PAGE {
			break
		}
		idx := 0
		for idx < len(lower) && len(out) < MAX_DISCOVERED_SOURCES_PER_PAGE {
			rel := strings.index(lower[idx:], sp.marker)
			if rel < 0 {
				break
			}
			marker_pos := idx + rel
			start := marker_pos
			for start > 0 {
				ch := lower[start - 1]
				if (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '-' {
					start -= 1
				} else {
					break
				}
			}
			if start < marker_pos && (start == 0 || lower[start - 1] != '.') {
				slug := lower[start:marker_pos]
				if validate_subdomain_slug(slug) && !is_reserved_ats_slug(slug) {
					lbl := strings.concatenate([]string{slug, sp.suffix}, context.temp_allocator)
					append_unique_source(&out, &seen, sp.kind, slug, lbl, allocator)
				}
			}
			idx = marker_pos + len(sp.marker)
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
		if strings.contains(href_lower, "/careers") || strings.has_suffix(href_lower, "/jobs") || strings.contains(href_lower, "/work-with-us") || strings.has_suffix(href_lower, "/hiring") {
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
	eff_url := res.final_url if len(res.final_url) > 0 else raw_url
	platform := detect_web_platform(eff_url)
	if !res.ok {
		if res.status_code == 404 || res.status_code == 410 {
			jd := Extracted_JD{
				extraction_method = strings.clone("blocked", allocator),
				detected_platform = strings.clone(platform, allocator),
				is_closed         = true,
			}
			return jd, nil, strings.clone(res.err_msg if len(res.err_msg) > 0 else "Posting not found", allocator), false
		}
		if res.status_code == 403 || res.status_code == 429 || res.status_code == 503 {
			plain, html_title, _ := html_to_structured_text(res.body, context.temp_allocator)
			is_cap := detect_captcha_html(res.body, plain, html_title, false)
			jd := Extracted_JD{
				extraction_method = strings.clone("blocked", allocator),
				detected_platform = strings.clone(platform, allocator),
				captcha_detected  = is_cap,
				needs_browser     = !is_cap && (res.status_code == 403 || res.status_code == 429),
			}
			err_s := "Verification gate or CAPTCHA detected" if is_cap else (res.err_msg if len(res.err_msg) > 0 else "Access blocked")
			return jd, nil, strings.clone(err_s, allocator), false
		}
		return {}, nil, strings.clone(res.err_msg if len(res.err_msg) > 0 else "Failed to fetch job page", allocator), false
	}
	jd := extract_readable_jd(res.body, eff_url, allocator)
	if jd.captcha_detected {
		return jd, nil, strings.clone("Verification gate or CAPTCHA detected", allocator), false
	}
	if jd.is_closed {
		return jd, nil, strings.clone("Posting appears closed", allocator), false
	}
	srcs := discover_sources_from_html(res.body, eff_url, allocator)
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

@(private="file")
extract_query_param :: proc(query: string, key_lower: string) -> string {
	if len(query) == 0 {
		return ""
	}
	pairs := strings.split(query, "&", context.temp_allocator)
	for pair in pairs {
		eq := strings.index_byte(pair, '=')
		if eq <= 0 {
			continue
		}
		if strings.equal_fold(strings.trim_space(pair[:eq]), key_lower) {
			return strings.trim_space(pair[eq + 1:])
		}
	}
	return ""
}

@(private="file")
extract_leading_digits :: proc(s: string) -> string {
	end := 0
	for end < len(s) && s[end] >= '0' && s[end] <= '9' {
		end += 1
	}
	if end == 0 {
		return ""
	}
	if end == len(s) || s[end] == '-' {
		return s[:end]
	}
	return ""
}

parse_ats_posting_url :: proc(raw_url: string, allocator := context.temp_allocator) -> ATS_Posting_Ref {
	trimmed := strings.trim_space(raw_url)
	if !strings.has_prefix(strings.to_lower(trimmed, context.temp_allocator), "https://") {
		return {}
	}
	rest := trimmed[8:]
	if frag := strings.index_byte(rest, '#'); frag >= 0 {
		rest = rest[:frag]
	}
	query := ""
	if q := strings.index_byte(rest, '?'); q >= 0 {
		query = rest[q + 1:]
		rest = rest[:q]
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

	if strings.has_suffix(host, ".recruitee.com") {
		sub := host[:len(host) - len(".recruitee.com")]
		if validate_subdomain_slug(sub) && !is_reserved_ats_slug(sub) && len(segs) >= 2 && strings.to_lower(segs[0], context.temp_allocator) == "o" && is_valid_posting_id(segs[1]) {
			return ATS_Posting_Ref{
				kind       = .Recruitee,
				slug       = strings.clone(sub, allocator),
				posting_id = strings.clone(segs[1], allocator),
				matched    = true,
			}
		}
		return {}
	}
	if strings.has_suffix(host, ".pinpointhq.com") {
		sub := host[:len(host) - len(".pinpointhq.com")]
		if validate_subdomain_slug(sub) && !is_reserved_ats_slug(sub) {
			if len(segs) >= 2 && strings.to_lower(segs[0], context.temp_allocator) == "postings" && is_valid_posting_id(segs[1]) {
				return ATS_Posting_Ref{
					kind       = .Pinpoint,
					slug       = strings.clone(sub, allocator),
					posting_id = strings.clone(segs[1], allocator),
					matched    = true,
				}
			}
			if len(segs) >= 3 && strings.to_lower(segs[1], context.temp_allocator) == "postings" && is_valid_posting_id(segs[2]) {
				return ATS_Posting_Ref{
					kind       = .Pinpoint,
					slug       = strings.clone(sub, allocator),
					posting_id = strings.clone(segs[2], allocator),
					matched    = true,
				}
			}
		}
		return {}
	}

	if len(segs) < 1 {
		return {}
	}
	slug := strings.to_lower(segs[0], context.temp_allocator)
	if !validate_board_slug(slug) || is_reserved_ats_slug(slug) {
		return {}
	}

	if host == "boards.greenhouse.io" || host == "job-boards.greenhouse.io" || host == "boards.eu.greenhouse.io" || host == "job-boards.eu.greenhouse.io" {
		if len(segs) >= 3 && strings.to_lower(segs[1], context.temp_allocator) == "jobs" && is_valid_posting_id(segs[2]) {
			return ATS_Posting_Ref{
				kind       = .Greenhouse,
				slug       = strings.clone(slug, allocator),
				posting_id = strings.clone(segs[2], allocator),
				matched    = true,
			}
		}
		gh_jid := extract_query_param(query, "gh_jid")
		if len(gh_jid) > 0 && is_valid_posting_id(gh_jid) {
			return ATS_Posting_Ref{
				kind       = .Greenhouse,
				slug       = strings.clone(slug, allocator),
				posting_id = strings.clone(gh_jid, allocator),
				matched    = true,
			}
		}
	} else if host == "jobs.lever.co" {
		if len(segs) >= 2 && is_valid_posting_id(segs[1]) {
			return ATS_Posting_Ref{
				kind       = .Lever,
				slug       = strings.clone(slug, allocator),
				posting_id = strings.clone(segs[1], allocator),
				matched    = true,
			}
		}
	} else if host == "jobs.ashbyhq.com" {
		if len(segs) >= 2 && is_valid_posting_id(segs[1]) {
			return ATS_Posting_Ref{
				kind       = .Ashby,
				slug       = strings.clone(slug, allocator),
				posting_id = strings.clone(segs[1], allocator),
				matched    = true,
			}
		}
	} else if host == "jobs.smartrecruiters.com" {
		if len(segs) >= 2 {
			num_id := extract_leading_digits(segs[1])
			if len(num_id) > 0 && is_valid_posting_id(num_id) {
				return ATS_Posting_Ref{
					kind       = .SmartRecruiters,
					slug       = strings.clone(slug, allocator),
					posting_id = strings.clone(num_id, allocator),
					matched    = true,
				}
			}
		}
	} else if host == "apply.workable.com" {
		if len(segs) >= 3 && slug != "j" && strings.to_lower(segs[1], context.temp_allocator) == "j" && is_valid_posting_id(segs[2]) {
			return ATS_Posting_Ref{
				kind       = .Workable,
				slug       = strings.clone(slug, allocator),
				posting_id = strings.clone(segs[2], allocator),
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
	pay_disp := ""
	pay_k := 0
	first := true
	for fk, fok := jnet.json_object_next(&sc, &first, context.temp_allocator); fok; fk, fok = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		switch fk {
		case "title":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '"' { title, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
		case "absolute_url":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '"' { job_url, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
		case "content":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '"' { content, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
		case "pay_input_ranges":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '[' {
				_ = jnet.json_expect_byte(&sc, '[')
				pf := true
				for jnet.json_array_next(&sc, &pf) {
					if c2, ok2 := jnet.json_peek_byte(&sc); ok2 && c2 == '{' {
						_ = jnet.json_expect_byte(&sc, '{')
						cur := ""
						min_c: f64 = 0
						max_c: f64 = 0
						rf := true
						for rk, rok := jnet.json_object_next(&sc, &rf, context.temp_allocator); rok; rk, rok = jnet.json_object_next(&sc, &rf, context.temp_allocator) {
							switch rk {
							case "currency_type":
								if c3, ok3 := jnet.json_peek_byte(&sc); ok3 && c3 == '"' { cur, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
							case "min_cents":
								v, vok := json_read_number_f64(&sc)
								if vok { min_c = v }
							case "max_cents":
								v, vok := json_read_number_f64(&sc)
								if vok { max_c = v }
							case:
								_ = jnet.json_skip_value(&sc)
							}
						}
						if pay_k == 0 && (len(cur) == 0 || strings.equal_fold(cur, "USD")) && (min_c > 0 || max_c > 0) {
							pay_disp, pay_k = format_usd_comp_range(min_c / 100.0, max_c / 100.0, "YEAR", context.temp_allocator)
						}
					} else {
						_ = jnet.json_skip_value(&sc)
					}
				}
			} else {
				_ = jnet.json_skip_value(&sc)
			}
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
	final_comp := pay_disp if pay_k > 0 else jd.comp_display
	final_k := pay_k if pay_k > 0 else jd.pay_max_k
	return Discovered_Role{
		company                  = sanitize_untrusted_text(company_label, 120, false, allocator),
		title                    = sanitize_untrusted_text(title, 180, false, allocator),
		location                 = sanitize_untrusted_text(location if len(location) > 0 else model.work_mode_label(wm), 120, false, allocator),
		work_mode                = wm,
		comp_display             = strings.clone(final_comp, allocator) if len(final_comp) > 0 else "",
		pay_max_k                = final_k,
		apply_url                = sanitize_discovered_https_url(eff_url, allocator),
		source_label             = strings.clone("Greenhouse", allocator),
		age_label                = strings.clone("Today", allocator),
		full_jd_mandate          = strings.clone(jd.mandate, allocator),
		full_jd_responsibilities = strings.clone(jd.responsibilities, allocator),
		full_jd_requirements     = strings.clone(jd.requirements, allocator),
		full_jd_benefits         = strings.clone(jd.benefits, allocator),
		hybrid_warnings          = strings.clone(jd.hybrid_warnings, allocator) if len(jd.hybrid_warnings) > 0 else "",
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
	add_plain := ""
	add_html := ""
	pay_disp := ""
	pay_k := 0
	lists_sb: strings.Builder
	strings.builder_init_len_cap(&lists_sb, 0, 512, context.temp_allocator)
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
		case "additionalPlain":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '"' { add_plain, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
		case "additional":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '"' { add_html, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
		case "salaryRange":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '{' {
				_ = jnet.json_expect_byte(&sc, '{')
				cur := ""
				interval := ""
				min_v: f64 = 0
				max_v: f64 = 0
				sf := true
				for sk, sok := jnet.json_object_next(&sc, &sf, context.temp_allocator); sok; sk, sok = jnet.json_object_next(&sc, &sf, context.temp_allocator) {
					switch sk {
					case "currency":
						if c2, ok2 := jnet.json_peek_byte(&sc); ok2 && c2 == '"' { cur, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
					case "interval":
						if c2, ok2 := jnet.json_peek_byte(&sc); ok2 && c2 == '"' { interval, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
					case "min":
						v, vok := json_read_number_f64(&sc)
						if vok { min_v = v }
					case "max":
						v, vok := json_read_number_f64(&sc)
						if vok { max_v = v }
					case:
						_ = jnet.json_skip_value(&sc)
					}
				}
				if len(cur) == 0 || strings.equal_fold(cur, "USD") {
					pay_disp, pay_k = format_usd_comp_range(min_v, max_v, interval, context.temp_allocator)
				}
			} else {
				_ = jnet.json_skip_value(&sc)
			}
		case "lists":
			if ch, ok := jnet.json_peek_byte(&sc); ok && ch == '[' {
				_ = jnet.json_expect_byte(&sc, '[')
				lf := true
				for jnet.json_array_next(&sc, &lf) {
					if c2, ok2 := jnet.json_peek_byte(&sc); ok2 && c2 == '{' {
						_ = jnet.json_expect_byte(&sc, '{')
						lt := ""
						lc := ""
						of := true
						for lk, lok := jnet.json_object_next(&sc, &of, context.temp_allocator); lok; lk, lok = jnet.json_object_next(&sc, &of, context.temp_allocator) {
							if lk == "text" {
								if c3, ok3 := jnet.json_peek_byte(&sc); ok3 && c3 == '"' { lt, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
							} else if lk == "content" {
								if c3, ok3 := jnet.json_peek_byte(&sc); ok3 && c3 == '"' { lc, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
							} else {
								_ = jnet.json_skip_value(&sc)
							}
						}
						if len(lt) > 0 {
							strings.write_string(&lists_sb, "<h3>")
							strings.write_string(&lists_sb, lt)
							strings.write_string(&lists_sb, "</h3>\n")
						}
						if len(lc) > 0 {
							strings.write_string(&lists_sb, lc)
							strings.write_byte(&lists_sb, '\n')
						}
					} else {
						_ = jnet.json_skip_value(&sc)
					}
				}
			} else {
				_ = jnet.json_skip_value(&sc)
			}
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
	extra := add_html if len(add_html) > 0 else add_plain
	combined := strings.concatenate([]string{raw_desc, "\n", strings.to_string(lists_sb), "\n", extra}, context.temp_allocator)
	jd := extract_readable_jd(combined, eff_url, context.temp_allocator)
	wm := infer_work_mode(workplace) if len(workplace) > 0 else (infer_work_mode(location) if len(location) > 0 else jd.work_mode)
	final_comp := pay_disp if pay_k > 0 else jd.comp_display
	final_k := pay_k if pay_k > 0 else jd.pay_max_k
	return Discovered_Role{
		company                  = sanitize_untrusted_text(company_label, 120, false, allocator),
		title                    = sanitize_untrusted_text(title, 180, false, allocator),
		location                 = sanitize_untrusted_text(location if len(location) > 0 else model.work_mode_label(wm), 120, false, allocator),
		work_mode                = wm,
		comp_display             = strings.clone(final_comp, allocator) if len(final_comp) > 0 else "",
		pay_max_k                = final_k,
		apply_url                = sanitize_discovered_https_url(eff_url, allocator),
		source_label             = strings.clone("Lever", allocator),
		age_label                = strings.clone("Today", allocator),
		full_jd_mandate          = strings.clone(jd.mandate, allocator),
		full_jd_responsibilities = strings.clone(jd.responsibilities, allocator),
		full_jd_requirements     = strings.clone(jd.requirements, allocator),
		full_jd_benefits         = strings.clone(jd.benefits, allocator),
		hybrid_warnings          = strings.clone(jd.hybrid_warnings, allocator) if len(jd.hybrid_warnings) > 0 else "",
	}, true
}

@(private="package")
parse_single_smartrecruiters_json :: proc(body: string, company_label: string, fallback_url: string, allocator: mem.Allocator) -> (role: Discovered_Role, is_inactive: bool, ok: bool) {
	sc := jnet.json_scanner_init(body)
	if !jnet.json_expect_byte(&sc, '{') {
		return {}, false, false
	}
	title := ""
	comp := company_label
	location := ""
	is_remote := false
	is_hybrid := false
	job_url := ""
	has_active := false
	active_val := true
	sec_sb: strings.Builder
	strings.builder_init_len_cap(&sec_sb, 0, 1024, context.temp_allocator)
	first := true
	for fk, fok := jnet.json_object_next(&sc, &first, context.temp_allocator); fok; fk, fok = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		switch fk {
		case "name":
			if ch, pok := jnet.json_peek_byte(&sc); pok && ch == '"' { title, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
		case "active":
			if ch, pok := jnet.json_peek_byte(&sc); pok && (ch == 't' || ch == 'f') {
				active_val, has_active = jnet.json_read_bool(&sc)
			} else {
				_ = jnet.json_skip_value(&sc)
			}
		case "postingUrl", "applyUrl":
			if ch, pok := jnet.json_peek_byte(&sc); pok && ch == '"' {
				v, vok := jnet.json_read_string(&sc, context.temp_allocator)
				if vok && len(job_url) == 0 { job_url = v }
			} else {
				_ = jnet.json_skip_value(&sc)
			}
		case "company":
			if ch, pok := jnet.json_peek_byte(&sc); pok && ch == '{' {
				_ = jnet.json_expect_byte(&sc, '{')
				cf := true
				for ck, cok := jnet.json_object_next(&sc, &cf, context.temp_allocator); cok; ck, cok = jnet.json_object_next(&sc, &cf, context.temp_allocator) {
					if ck == "name" {
						if c2, ok2 := jnet.json_peek_byte(&sc); ok2 && c2 == '"' {
							v, vok := jnet.json_read_string(&sc, context.temp_allocator)
							if vok && len(v) > 0 { comp = v }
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
		case "location":
			if ch, pok := jnet.json_peek_byte(&sc); pok && ch == '{' {
				_ = jnet.json_expect_byte(&sc, '{')
				city, region, country := "", "", ""
				lf := true
				for lk, lok := jnet.json_object_next(&sc, &lf, context.temp_allocator); lok; lk, lok = jnet.json_object_next(&sc, &lf, context.temp_allocator) {
					switch lk {
					case "city":
						if c2, ok2 := jnet.json_peek_byte(&sc); ok2 && c2 == '"' { city, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
					case "region":
						if c2, ok2 := jnet.json_peek_byte(&sc); ok2 && c2 == '"' { region, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
					case "country":
						if c2, ok2 := jnet.json_peek_byte(&sc); ok2 && c2 == '"' { country, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
					case "remote":
						if c2, ok2 := jnet.json_peek_byte(&sc); ok2 && (c2 == 't' || c2 == 'f') { is_remote, _ = jnet.json_read_bool(&sc) } else { _ = jnet.json_skip_value(&sc) }
					case "hybrid":
						if c2, ok2 := jnet.json_peek_byte(&sc); ok2 && (c2 == 't' || c2 == 'f') { is_hybrid, _ = jnet.json_read_bool(&sc) } else { _ = jnet.json_skip_value(&sc) }
					case:
						_ = jnet.json_skip_value(&sc)
					}
				}
				parts := make([dynamic]string, 0, 3, context.temp_allocator)
				if len(city) > 0 { append(&parts, city) }
				if len(region) > 0 { append(&parts, region) }
				if len(country) > 0 { append(&parts, country) }
				if len(parts) > 0 { location = strings.join(parts[:], ", ", context.temp_allocator) }
			} else {
				_ = jnet.json_skip_value(&sc)
			}
		case "jobAd":
			if ch, pok := jnet.json_peek_byte(&sc); pok && ch == '{' {
				_ = jnet.json_expect_byte(&sc, '{')
				jf := true
				for jk, jok := jnet.json_object_next(&sc, &jf, context.temp_allocator); jok; jk, jok = jnet.json_object_next(&sc, &jf, context.temp_allocator) {
					if jk == "sections" {
						if c2, ok2 := jnet.json_peek_byte(&sc); ok2 && c2 == '{' {
							_ = jnet.json_expect_byte(&sc, '{')
							sf := true
							for sk, sok := jnet.json_object_next(&sc, &sf, context.temp_allocator); sok; sk, sok = jnet.json_object_next(&sc, &sf, context.temp_allocator) {
								if c3, ok3 := jnet.json_peek_byte(&sc); ok3 && c3 == '{' {
									_ = jnet.json_expect_byte(&sc, '{')
									stitle, stext := "", ""
									if2 := true
									for ik, iok := jnet.json_object_next(&sc, &if2, context.temp_allocator); iok; ik, iok = jnet.json_object_next(&sc, &if2, context.temp_allocator) {
										if ik == "title" {
											if c4, ok4 := jnet.json_peek_byte(&sc); ok4 && c4 == '"' { stitle, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
										} else if ik == "text" {
											if c4, ok4 := jnet.json_peek_byte(&sc); ok4 && c4 == '"' { stext, _ = jnet.json_read_string(&sc, context.temp_allocator) } else { _ = jnet.json_skip_value(&sc) }
										} else {
											_ = jnet.json_skip_value(&sc)
										}
									}
									if len(stitle) > 0 {
										strings.write_string(&sec_sb, "<h3>")
										strings.write_string(&sec_sb, stitle)
										strings.write_string(&sec_sb, "</h3>\n")
									}
									if len(stext) > 0 {
										strings.write_string(&sec_sb, stext)
										strings.write_byte(&sec_sb, '\n')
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
			} else {
				_ = jnet.json_skip_value(&sc)
			}
		case:
			_ = jnet.json_skip_value(&sc)
		}
	}
	if has_active && !active_val {
		return Discovered_Role{is_closed = true}, true, false
	}
	if len(strings.trim_space(title)) == 0 {
		return {}, false, false
	}
	eff_url := job_url if len(job_url) > 0 else fallback_url
	jd := extract_readable_jd(strings.to_string(sec_sb), eff_url, context.temp_allocator)
	wm := model.Work_Mode.Remote
	if is_remote {
		wm = .Remote
	} else if is_hybrid {
		wm = .Hybrid
	} else if len(location) > 0 {
		wm = infer_work_mode(location)
	} else {
		wm = jd.work_mode
	}
	return Discovered_Role{
		company                  = sanitize_untrusted_text(comp, 120, false, allocator),
		title                    = sanitize_untrusted_text(title, 180, false, allocator),
		location                 = sanitize_untrusted_text(location if len(location) > 0 else model.work_mode_label(wm), 120, false, allocator),
		work_mode                = wm,
		comp_display             = strings.clone(jd.comp_display, allocator) if len(jd.comp_display) > 0 else "",
		pay_max_k                = jd.pay_max_k,
		apply_url                = sanitize_discovered_https_url(eff_url, allocator),
		source_label             = strings.clone("SmartRecruiters", allocator),
		age_label                = strings.clone("Today", allocator),
		full_jd_mandate          = strings.clone(jd.mandate, allocator),
		full_jd_responsibilities = strings.clone(jd.responsibilities, allocator),
		full_jd_requirements     = strings.clone(jd.requirements, allocator),
		full_jd_benefits         = strings.clone(jd.benefits, allocator),
		hybrid_warnings          = strings.clone(jd.hybrid_warnings, allocator) if len(jd.hybrid_warnings) > 0 else "",
	}, false, true
}

@(private="file")
parse_single_recruitee_offer_json :: proc(body: string, company_label: string, fallback_url: string, allocator: mem.Allocator) -> (Discovered_Role, bool) {
	sc := jnet.json_scanner_init(body)
	if jnet.json_expect_byte(&sc, '{') {
		first := true
		for k, has := jnet.json_object_next(&sc, &first, context.temp_allocator); has; k, has = jnet.json_object_next(&sc, &first, context.temp_allocator) {
			if k == "offer" {
				jnet.json_skip_ws(&sc)
				start := sc.pos
				if jnet.json_skip_value(&sc) && sc.pos > start {
					offer_wrapped := strings.concatenate([]string{`{"offers":[`, body[start:sc.pos], `]}`}, context.temp_allocator)
					roles, pok := parse_recruitee_json(offer_wrapped, company_label, allocator)
					if pok && len(roles) > 0 {
						out := roles[0]
						for i in 1 ..< len(roles) { destroy_discovered_role(&roles[i], allocator) }
						delete(roles, allocator)
						if len(out.apply_url) == 0 {
							out.apply_url = sanitize_discovered_https_url(fallback_url, allocator)
						}
						return out, true
					}
					destroy_discovered_roles(roles, allocator)
				}
				return {}, false
			}
			_ = jnet.json_skip_value(&sc)
		}
	}
	wrapped := strings.concatenate([]string{`{"offers":[`, body, `]}`}, context.temp_allocator)
	roles, pok := parse_recruitee_json(wrapped, company_label, allocator)
	if pok && len(roles) > 0 {
		out := roles[0]
		for i in 1 ..< len(roles) { destroy_discovered_role(&roles[i], allocator) }
		delete(roles, allocator)
		if len(out.apply_url) == 0 {
			out.apply_url = sanitize_discovered_https_url(fallback_url, allocator)
		}
		return out, true
	}
	destroy_discovered_roles(roles, allocator)
	return {}, false
}

@(private="file")
clone_discovered_role_for_url :: proc(dr: Discovered_Role, fallback_url: string, source_lbl: string, allocator: mem.Allocator) -> Discovered_Role {
	return Discovered_Role{
		company                  = strings.clone(dr.company, allocator) if len(dr.company) > 0 else "",
		title                    = strings.clone(dr.title, allocator) if len(dr.title) > 0 else "",
		location                 = strings.clone(dr.location, allocator) if len(dr.location) > 0 else "",
		work_mode                = dr.work_mode,
		comp_display             = strings.clone(dr.comp_display, allocator) if len(dr.comp_display) > 0 else "",
		pay_max_k                = dr.pay_max_k,
		apply_url                = strings.clone(dr.apply_url, allocator) if len(dr.apply_url) > 0 else sanitize_discovered_https_url(fallback_url, allocator),
		source_label             = strings.clone(source_lbl, allocator),
		age_label                = strings.clone("Today", allocator),
		full_jd_mandate          = strings.clone(dr.full_jd_mandate, allocator) if len(dr.full_jd_mandate) > 0 else "",
		full_jd_responsibilities = strings.clone(dr.full_jd_responsibilities, allocator) if len(dr.full_jd_responsibilities) > 0 else "",
		full_jd_requirements     = strings.clone(dr.full_jd_requirements, allocator) if len(dr.full_jd_requirements) > 0 else "",
		full_jd_benefits         = strings.clone(dr.full_jd_benefits, allocator) if len(dr.full_jd_benefits) > 0 else "",
		hybrid_warnings          = strings.clone(dr.hybrid_warnings, allocator) if len(dr.hybrid_warnings) > 0 else "",
		needs_browser            = dr.needs_browser,
		captcha_detected         = dr.captcha_detected,
		is_closed                = dr.is_closed,
	}
}

@(private="package")
ats_role_matches_posting :: proc(dr_url: string, target: ATS_Posting_Ref) -> bool {
	if !target.matched || len(dr_url) == 0 {
		return false
	}
	parsed := parse_ats_posting_url(dr_url, context.temp_allocator)
	return parsed.matched &&
		parsed.kind == target.kind &&
		strings.equal_fold(parsed.posting_id, target.posting_id)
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
			api_url := fmt.tprintf("https://boards-api.greenhouse.io/v1/boards/%s/jobs/%s?content=true&pay_transparency=true", ats.slug, ats.posting_id)
			res := safe_http_get(api_url, opts, context.temp_allocator)
			defer destroy_fetch_result(&res, context.temp_allocator)
			if res.status_code == 404 || res.status_code == 410 {
				return Discovered_Role{is_closed = true}, nil, strings.clone("Greenhouse posting is closed", allocator), false
			}
			if res.ok {
				if dr, pok := parse_single_greenhouse_job_json(res.body, company_lbl, trimmed, allocator); pok {
					return dr, nil, "", true
				}
			}
		case .Lever:
			api_url := fmt.tprintf("https://api.lever.co/v0/postings/%s/%s?mode=json", ats.slug, ats.posting_id)
			res := safe_http_get(api_url, opts, context.temp_allocator)
			defer destroy_fetch_result(&res, context.temp_allocator)
			if res.status_code == 404 || res.status_code == 410 {
				return Discovered_Role{is_closed = true}, nil, strings.clone("Lever posting is closed", allocator), false
			}
			if res.ok {
				if dr, pok := parse_single_lever_job_json(res.body, company_lbl, trimmed, allocator); pok {
					return dr, nil, "", true
				}
			}
		case .Ashby:
			api_url := fmt.tprintf("https://api.ashbyhq.com/posting-api/job-board/%s?includeCompensation=true", ats.slug)
			res := safe_http_get(api_url, opts, context.temp_allocator)
			defer destroy_fetch_result(&res, context.temp_allocator)
			if res.status_code == 404 || res.status_code == 410 {
				return Discovered_Role{is_closed = true}, nil, strings.clone("Ashby board not found", allocator), false
			}
			if res.ok {
				all_roles, pok := parse_ashby_json(res.body, company_lbl, context.temp_allocator)
				if pok {
					for dr in all_roles {
						if ats_role_matches_posting(dr.apply_url, ats) {
							return clone_discovered_role_for_url(dr, trimmed, "Ashby", allocator), nil, "", true
						}
					}
					return Discovered_Role{is_closed = true}, nil, strings.clone("Ashby posting is no longer listed", allocator), false
				}
			}
		case .SmartRecruiters:
			api_url := fmt.tprintf("https://api.smartrecruiters.com/v1/companies/%s/postings/%s", ats.slug, ats.posting_id)
			res := safe_http_get(api_url, opts, context.temp_allocator)
			defer destroy_fetch_result(&res, context.temp_allocator)
			if res.status_code == 404 || res.status_code == 410 {
				return Discovered_Role{is_closed = true}, nil, strings.clone("SmartRecruiters posting is closed", allocator), false
			}
			if res.ok {
				dr, inactive, pok := parse_single_smartrecruiters_json(res.body, company_lbl, trimmed, allocator)
				if inactive {
					return Discovered_Role{is_closed = true}, nil, strings.clone("SmartRecruiters posting is inactive", allocator), false
				}
				if pok {
					return dr, nil, "", true
				}
			}
		case .Recruitee:
			if validate_subdomain_slug(ats.slug) {
				api_url := fmt.tprintf("https://%s.recruitee.com/api/offers/%s", ats.slug, ats.posting_id)
				res := safe_http_get(api_url, opts, context.temp_allocator)
				defer destroy_fetch_result(&res, context.temp_allocator)
				if res.status_code == 404 || res.status_code == 410 {
					return Discovered_Role{is_closed = true}, nil, strings.clone("Recruitee offer is closed", allocator), false
				}
				if res.ok {
					if dr, pok := parse_single_recruitee_offer_json(res.body, company_lbl, trimmed, allocator); pok {
						return dr, nil, "", true
					}
				}
			}
		case .Workable:
			api_url := fmt.tprintf("https://apply.workable.com/api/v1/widget/accounts/%s?details=true", ats.slug)
			res := safe_http_get(api_url, opts, context.temp_allocator)
			defer destroy_fetch_result(&res, context.temp_allocator)
			if res.ok {
				all_roles, pok := parse_workable_json(res.body, company_lbl, ats.slug, context.temp_allocator)
				if pok {
					for dr in all_roles {
						if ats_role_matches_posting(dr.apply_url, ats) {
							return clone_discovered_role_for_url(dr, trimmed, "Workable", allocator), nil, "", true
						}
					}
				}
			}
		case .Pinpoint:
			if validate_subdomain_slug(ats.slug) {
				api_url := fmt.tprintf("https://%s.pinpointhq.com/postings.json", ats.slug)
				res := safe_http_get(api_url, opts, context.temp_allocator)
				defer destroy_fetch_result(&res, context.temp_allocator)
				if res.status_code == 404 || res.status_code == 410 {
					return Discovered_Role{is_closed = true}, nil, strings.clone("Pinpoint board not found", allocator), false
				}
				if res.ok {
					all_roles, pok := parse_pinpoint_json(res.body, company_lbl, ats.slug, context.temp_allocator)
					if pok {
						for dr in all_roles {
							if ats_role_matches_posting(dr.apply_url, ats) {
								return clone_discovered_role_for_url(dr, trimmed, "Pinpoint", allocator), nil, "", true
							}
						}
						return Discovered_Role{is_closed = true}, nil, strings.clone("Pinpoint posting is no longer listed", allocator), false
					}
				}
			}
		}
	}

	jd, srcs, jerr, jok := fetch_and_parse_jd(trimmed, opts, context.temp_allocator)
	if !jok {
		fail_role := Discovered_Role{
			apply_url        = sanitize_discovered_https_url(trimmed, allocator) if jd.needs_browser else "",
			needs_browser    = jd.needs_browser,
			captcha_detected = jd.captcha_detected,
			is_closed        = jd.is_closed,
		}
		return fail_role, nil, strings.clone(jerr if len(jerr) > 0 else "Failed to extract role from URL", allocator), false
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
		hybrid_warnings          = strings.clone(jd.hybrid_warnings, allocator) if len(jd.hybrid_warnings) > 0 else "",
		needs_browser            = jd.needs_browser,
		captcha_detected         = jd.captcha_detected,
		is_closed                = jd.is_closed,
	}, out_srcs, "", true
}
