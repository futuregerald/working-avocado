package hunt

import "core:fmt"
import "core:mem"
import "core:strings"
import jnet "jatelo:net"
import "../model"

Discovered_Role :: struct {
	company:                  string,
	title:                    string,
	location:                 string,
	work_mode:                model.Work_Mode,
	comp_display:             string,
	pay_max_k:                int,
	apply_url:                string,
	source_label:             string,
	org_note:                 string,
	age_label:                string,
	age_days:                 int,
	vibe_source:              string,
	vibe_text:                string,
	full_jd_mandate:          string,
	full_jd_responsibilities: string,
	full_jd_requirements:     string,
	full_jd_benefits:         string,
}

@(private="file")
free_opt_str :: proc(s: ^string, alloc: mem.Allocator) {
	if len(s^) > 0 {
		delete(s^, alloc)
		s^ = ""
	}
}

destroy_discovered_role :: proc(r: ^Discovered_Role, alloc := context.allocator) {
	if r == nil {
		return
	}
	free_opt_str(&r.company, alloc)
	free_opt_str(&r.title, alloc)
	free_opt_str(&r.location, alloc)
	free_opt_str(&r.comp_display, alloc)
	free_opt_str(&r.apply_url, alloc)
	free_opt_str(&r.source_label, alloc)
	free_opt_str(&r.org_note, alloc)
	free_opt_str(&r.age_label, alloc)
	free_opt_str(&r.vibe_source, alloc)
	free_opt_str(&r.vibe_text, alloc)
	free_opt_str(&r.full_jd_mandate, alloc)
	free_opt_str(&r.full_jd_responsibilities, alloc)
	free_opt_str(&r.full_jd_requirements, alloc)
	free_opt_str(&r.full_jd_benefits, alloc)
}

destroy_discovered_roles :: proc(roles: []Discovered_Role, alloc := context.allocator) {
	for i in 0 ..< len(roles) {
		destroy_discovered_role(&roles[i], alloc)
	}
	delete(roles, alloc)
}

@(private="file")
json_read_str_or_skip :: proc(sc: ^jnet.JSON_Scanner, allocator := context.temp_allocator) -> (string, bool) {
	ch, ok := jnet.json_peek_byte(sc)
	if !ok {
		return "", false
	}
	if ch == '"' {
		return jnet.json_read_string(sc, allocator)
	}
	_ = jnet.json_skip_value(sc)
	return "", false
}

@(private="file")
json_read_bool_or_skip :: proc(sc: ^jnet.JSON_Scanner) -> (bool, bool) {
	ch, ok := jnet.json_peek_byte(sc)
	if !ok {
		return false, false
	}
	if ch == 't' || ch == 'f' {
		return jnet.json_read_bool(sc)
	}
	_ = jnet.json_skip_value(sc)
	return false, false
}

@(private="file")
humanize_slug :: proc(slug: string, allocator := context.temp_allocator) -> string {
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

parse_ashby_json :: proc(
	body: string,
	company_label: string,
	allocator := context.allocator,
) -> ([]Discovered_Role, bool) {
	sc := jnet.json_scanner_init(body)
	if !jnet.json_expect_byte(&sc, '{') {
		return nil, false
	}
	out := make([dynamic]Discovered_Role, 0, 16, allocator)
	first := true
	for k, ok := jnet.json_object_next(&sc, &first, context.temp_allocator); ok; k, ok = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		if k != "jobs" {
			_ = jnet.json_skip_value(&sc)
			continue
		}
		if !jnet.json_expect_byte(&sc, '[') {
			break
		}
		j_first := true
		for jnet.json_array_next(&sc, &j_first) {
			if !jnet.json_expect_byte(&sc, '{') {
				break
			}
			title := ""
			location := ""
			job_url := ""
			desc_html := ""
			desc_plain := ""
			comp_summary := ""
			is_remote := false
			workplace := ""
			f_first := true
			for fk, fok := jnet.json_object_next(&sc, &f_first, context.temp_allocator); fok; fk, fok = jnet.json_object_next(&sc, &f_first, context.temp_allocator) {
				switch fk {
				case "title":
					title, _ = json_read_str_or_skip(&sc)
				case "location":
					location, _ = json_read_str_or_skip(&sc)
				case "jobUrl", "applyUrl":
					v, vok := json_read_str_or_skip(&sc)
					if vok && len(job_url) == 0 { job_url = v }
				case "descriptionHtml":
					desc_html, _ = json_read_str_or_skip(&sc)
				case "descriptionPlain":
					desc_plain, _ = json_read_str_or_skip(&sc)
				case "isRemote":
					is_remote, _ = json_read_bool_or_skip(&sc)
				case "workplaceType":
					workplace, _ = json_read_str_or_skip(&sc)
				case "compensation":
					if ch, pok := jnet.json_peek_byte(&sc); pok && ch == '{' {
						_ = jnet.json_expect_byte(&sc, '{')
						c_first := true
						for ck, cok := jnet.json_object_next(&sc, &c_first, context.temp_allocator); cok; ck, cok = jnet.json_object_next(&sc, &c_first, context.temp_allocator) {
							if ck == "compensationTierSummary" || ck == "scrapeableCompensationSalarySummary" {
								v, vok := json_read_str_or_skip(&sc)
								if vok && len(comp_summary) == 0 { comp_summary = v }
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
				continue
			}
			raw_desc := desc_html if len(desc_html) > 0 else desc_plain
			jd := extract_readable_jd(raw_desc, job_url, context.temp_allocator)
			wm := model.Work_Mode.Remote
			if is_remote {
				wm = .Remote
			} else if len(workplace) > 0 {
				wm = infer_work_mode(workplace)
			} else if len(location) > 0 {
				wm = infer_work_mode(location)
			} else {
				wm = jd.work_mode
			}
			comp_disp, pay_k := parse_comp_from_text(comp_summary, context.temp_allocator)
			if pay_k == 0 {
				comp_disp = jd.comp_display
				pay_k = jd.pay_max_k
			} else if len(comp_summary) > 0 && len(comp_summary) <= 64 {
				comp_disp = comp_summary
			}
			append(&out, Discovered_Role{
				company                  = strings.clone(company_label, allocator),
				title                    = strings.clone(strings.trim_space(title), allocator),
				location                 = strings.clone(location if len(location) > 0 else model.work_mode_label(wm), allocator),
				work_mode                = wm,
				comp_display             = strings.clone(comp_disp, allocator) if len(comp_disp) > 0 else "",
				pay_max_k                = pay_k,
				apply_url                = sanitize_discovered_https_url(job_url, allocator),
				source_label             = strings.clone("Ashby", allocator),
				age_label                = strings.clone("Today", allocator),
				full_jd_mandate          = strings.clone(jd.mandate, allocator),
				full_jd_responsibilities = strings.clone(jd.responsibilities, allocator),
				full_jd_requirements     = strings.clone(jd.requirements, allocator),
				full_jd_benefits         = strings.clone(jd.benefits, allocator),
			})
		}
	}
	return out[:], !sc.err
}

parse_greenhouse_json :: proc(
	body: string,
	company_label: string,
	allocator := context.allocator,
) -> ([]Discovered_Role, bool) {
	sc := jnet.json_scanner_init(body)
	if !jnet.json_expect_byte(&sc, '{') {
		return nil, false
	}
	out := make([dynamic]Discovered_Role, 0, 16, allocator)
	first := true
	for k, ok := jnet.json_object_next(&sc, &first, context.temp_allocator); ok; k, ok = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		if k != "jobs" {
			_ = jnet.json_skip_value(&sc)
			continue
		}
		if !jnet.json_expect_byte(&sc, '[') {
			break
		}
		j_first := true
		for jnet.json_array_next(&sc, &j_first) {
			if !jnet.json_expect_byte(&sc, '{') {
				break
			}
			title := ""
			location := ""
			job_url := ""
			content := ""
			f_first := true
			for fk, fok := jnet.json_object_next(&sc, &f_first, context.temp_allocator); fok; fk, fok = jnet.json_object_next(&sc, &f_first, context.temp_allocator) {
				switch fk {
				case "title":
					title, _ = json_read_str_or_skip(&sc)
				case "absolute_url":
					job_url, _ = json_read_str_or_skip(&sc)
				case "content":
					content, _ = json_read_str_or_skip(&sc)
				case "location":
					if ch, pok := jnet.json_peek_byte(&sc); pok && ch == '{' {
						_ = jnet.json_expect_byte(&sc, '{')
						l_first := true
						for lk, lok := jnet.json_object_next(&sc, &l_first, context.temp_allocator); lok; lk, lok = jnet.json_object_next(&sc, &l_first, context.temp_allocator) {
							if lk == "name" {
								location, _ = json_read_str_or_skip(&sc)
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
				continue
			}
			jd := extract_readable_jd(content, job_url, context.temp_allocator)
			wm := infer_work_mode(location) if len(location) > 0 else jd.work_mode
			append(&out, Discovered_Role{
				company                  = strings.clone(company_label, allocator),
				title                    = strings.clone(strings.trim_space(title), allocator),
				location                 = strings.clone(location if len(location) > 0 else model.work_mode_label(wm), allocator),
				work_mode                = wm,
				comp_display             = strings.clone(jd.comp_display, allocator),
				pay_max_k                = jd.pay_max_k,
				apply_url                = sanitize_discovered_https_url(job_url, allocator),
				source_label             = strings.clone("Greenhouse", allocator),
				age_label                = strings.clone("Today", allocator),
				full_jd_mandate          = strings.clone(jd.mandate, allocator),
				full_jd_responsibilities = strings.clone(jd.responsibilities, allocator),
				full_jd_requirements     = strings.clone(jd.requirements, allocator),
				full_jd_benefits         = strings.clone(jd.benefits, allocator),
			})
		}
	}
	return out[:], !sc.err
}

parse_lever_json :: proc(
	body: string,
	company_label: string,
	allocator := context.allocator,
) -> ([]Discovered_Role, bool) {
	sc := jnet.json_scanner_init(body)
	if !jnet.json_expect_byte(&sc, '[') {
		return nil, false
	}
	out := make([dynamic]Discovered_Role, 0, 16, allocator)
	j_first := true
	for jnet.json_array_next(&sc, &j_first) {
		if !jnet.json_expect_byte(&sc, '{') {
			break
		}
		title := ""
		location := ""
		job_url := ""
		desc_plain := ""
		desc_html := ""
		workplace := ""
		f_first := true
		for fk, fok := jnet.json_object_next(&sc, &f_first, context.temp_allocator); fok; fk, fok = jnet.json_object_next(&sc, &f_first, context.temp_allocator) {
			switch fk {
			case "text":
				title, _ = json_read_str_or_skip(&sc)
			case "hostedUrl", "applyUrl":
				v, vok := json_read_str_or_skip(&sc)
				if vok && len(job_url) == 0 { job_url = v }
			case "descriptionPlain":
				desc_plain, _ = json_read_str_or_skip(&sc)
			case "description":
				desc_html, _ = json_read_str_or_skip(&sc)
			case "workplaceType":
				workplace, _ = json_read_str_or_skip(&sc)
			case "categories":
				if ch, pok := jnet.json_peek_byte(&sc); pok && ch == '{' {
					_ = jnet.json_expect_byte(&sc, '{')
					c_first := true
					for ck, cok := jnet.json_object_next(&sc, &c_first, context.temp_allocator); cok; ck, cok = jnet.json_object_next(&sc, &c_first, context.temp_allocator) {
						if ck == "location" {
							location, _ = json_read_str_or_skip(&sc)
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
			continue
		}
		raw_desc := desc_plain if len(desc_plain) > 0 else desc_html
		jd := extract_readable_jd(raw_desc, job_url, context.temp_allocator)
		wm := jd.work_mode
		if len(workplace) > 0 {
			wm = infer_work_mode(workplace)
		} else if len(location) > 0 {
			wm = infer_work_mode(location)
		}
		append(&out, Discovered_Role{
			company                  = strings.clone(company_label, allocator),
			title                    = strings.clone(strings.trim_space(title), allocator),
			location                 = strings.clone(location if len(location) > 0 else model.work_mode_label(wm), allocator),
			work_mode                = wm,
			comp_display             = strings.clone(jd.comp_display, allocator),
			pay_max_k                = jd.pay_max_k,
			apply_url                = sanitize_discovered_https_url(job_url, allocator),
			source_label             = strings.clone("Lever", allocator),
			age_label                = strings.clone("Today", allocator),
			full_jd_mandate          = strings.clone(jd.mandate, allocator),
			full_jd_responsibilities = strings.clone(jd.responsibilities, allocator),
			full_jd_requirements     = strings.clone(jd.requirements, allocator),
			full_jd_benefits         = strings.clone(jd.benefits, allocator),
		})
	}
	return out[:], !sc.err
}

@(private="file")
extract_first_https_url :: proc(text: string) -> string {
	idx := strings.index(text, "https://")
	if idx < 0 {
		return ""
	}
	end := idx + 8
	for end < len(text) {
		ch := text[end]
		if ch <= 0x20 || ch == '"' || ch == '\'' || ch == '<' || ch == '>' || ch == ')' || ch == ',' || ch == ';' {
			break
		}
		end += 1
	}
	s := text[idx:end]
	for len(s) > 0 && (s[len(s) - 1] == '.' || s[len(s) - 1] == ')') {
		s = s[:len(s) - 1]
	}
	return s
}

parse_hn_algolia_json :: proc(
	body: string,
	allocator := context.allocator,
) -> ([]Discovered_Role, []model.Job_Source, bool) {
	sc := jnet.json_scanner_init(body)
	if !jnet.json_expect_byte(&sc, '{') {
		return nil, nil, false
	}
	roles := make([dynamic]Discovered_Role, 0, 16, allocator)
	sources := make([dynamic]model.Job_Source, 0, 8, allocator)
	seen_src := make(map[string]bool, 16, context.temp_allocator)

	first := true
	for k, ok := jnet.json_object_next(&sc, &first, context.temp_allocator); ok; k, ok = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		if k != "hits" {
			_ = jnet.json_skip_value(&sc)
			continue
		}
		if !jnet.json_expect_byte(&sc, '[') {
			break
		}
		h_first := true
		for jnet.json_array_next(&sc, &h_first) {
			if !jnet.json_expect_byte(&sc, '{') {
				break
			}
			obj_id := ""
			comment_text := ""
			story_title := ""
			story_url := ""
			f_first := true
			for fk, fok := jnet.json_object_next(&sc, &f_first, context.temp_allocator); fok; fk, fok = jnet.json_object_next(&sc, &f_first, context.temp_allocator) {
				switch fk {
				case "objectID":
					obj_id, _ = json_read_str_or_skip(&sc)
				case "comment_text":
					comment_text, _ = json_read_str_or_skip(&sc)
				case "title", "story_title":
					v, vok := json_read_str_or_skip(&sc)
					if vok && len(story_title) == 0 { story_title = v }
				case "url", "story_url":
					v, vok := json_read_str_or_skip(&sc)
					if vok && len(story_url) == 0 { story_url = v }
				case:
					_ = jnet.json_skip_value(&sc)
				}
			}
			raw := comment_text if len(comment_text) > 0 else story_title
			if len(strings.trim_space(raw)) == 0 {
				continue
			}

			decoded_raw := decode_html_entities(raw, context.temp_allocator)
			hit_srcs := discover_sources_from_html(decoded_raw, "", context.temp_allocator)
			for hs in hit_srcs {
				key := fmt.tprintf("%s:%s", model.job_source_kind_label(hs.kind), hs.slug_or_url)
				if !seen_src[key] {
					seen_src[key] = true
					append(&sources, model.Job_Source{
						kind            = hs.kind,
						slug_or_url     = strings.clone(hs.slug_or_url, allocator),
						label           = strings.clone(hs.label, allocator),
						enabled         = true,
						auto_discovered = true,
					})
				}
			}

			jd := extract_readable_jd(raw, "", context.temp_allocator)
			lines := strings.split_lines(jd.plain_text, context.temp_allocator)
			header_line := lines[0] if len(lines) > 0 else story_title
			company := "HN Lead"
			title := header_line
			location := model.work_mode_label(jd.work_mode)
			if strings.index_byte(header_line, '|') >= 0 {
				segs := strings.split(header_line, "|", context.temp_allocator)
				if len(segs) >= 2 {
					company = strings.trim_space(segs[0])
					title = strings.trim_space(segs[1])
				}
				if len(segs) >= 3 {
					location = strings.trim_space(segs[2])
				}
			}
			apply_url := extract_first_https_url(jd.plain_text)
			if len(apply_url) == 0 {
				apply_url = story_url
			}
			if len(apply_url) == 0 && len(obj_id) > 0 {
				apply_url = fmt.tprintf("https://news.ycombinator.com/item?id=%s", obj_id)
			}
			if len(strings.trim_space(title)) == 0 {
				continue
			}
			append(&roles, Discovered_Role{
				company                  = truncate_utf8(company, 120, allocator),
				title                    = truncate_utf8(title, 180, allocator),
				location                 = truncate_utf8(location, 120, allocator),
				work_mode                = infer_work_mode(header_line),
				comp_display             = strings.clone(jd.comp_display, allocator),
				pay_max_k                = jd.pay_max_k,
				apply_url                = sanitize_discovered_https_url(apply_url, allocator),
				source_label             = strings.clone("HN Who is Hiring", allocator),
				age_label                = strings.clone("Today", allocator),
				vibe_source              = strings.clone("HN hiring thread", allocator),
				vibe_text                = strings.clone("Direct founder or hiring manager post on HN", allocator),
				full_jd_mandate          = strings.clone(jd.mandate, allocator),
				full_jd_responsibilities = strings.clone(jd.responsibilities, allocator),
				full_jd_requirements     = strings.clone(jd.requirements, allocator),
				full_jd_benefits         = strings.clone(jd.benefits, allocator),
			})
		}
	}
	return roles[:], sources[:], !sc.err
}

fetch_ashby_board :: proc(
	slug: string,
	label: string,
	opts: Fetch_Options,
	allocator := context.allocator,
) -> ([]Discovered_Role, string, bool) {
	clean := strings.trim_space(slug)
	if !validate_board_slug(clean) {
		return nil, strings.clone("Invalid Ashby board slug", allocator), false
	}
	url := fmt.tprintf("https://api.ashbyhq.com/posting-api/job-board/%s?includeCompensation=true", clean)
	res := safe_http_get(url, opts, context.temp_allocator)
	defer destroy_fetch_result(&res, context.temp_allocator)
	if !res.ok {
		return nil, strings.clone(res.err_msg, allocator), false
	}
	comp := label if len(strings.trim_space(label)) > 0 else humanize_slug(clean, context.temp_allocator)
	roles, ok := parse_ashby_json(res.body, comp, allocator)
	if !ok {
		destroy_discovered_roles(roles, allocator)
		return nil, strings.clone("Invalid Ashby JSON response", allocator), false
	}
	return roles, "", true
}

fetch_greenhouse_board :: proc(
	slug: string,
	label: string,
	opts: Fetch_Options,
	allocator := context.allocator,
) -> ([]Discovered_Role, string, bool) {
	clean := strings.trim_space(slug)
	if !validate_board_slug(clean) {
		return nil, strings.clone("Invalid Greenhouse board slug", allocator), false
	}
	url := fmt.tprintf("https://boards-api.greenhouse.io/v1/boards/%s/jobs?content=true", clean)
	res := safe_http_get(url, opts, context.temp_allocator)
	defer destroy_fetch_result(&res, context.temp_allocator)
	if !res.ok {
		return nil, strings.clone(res.err_msg, allocator), false
	}
	comp := label if len(strings.trim_space(label)) > 0 else humanize_slug(clean, context.temp_allocator)
	roles, ok := parse_greenhouse_json(res.body, comp, allocator)
	if !ok {
		destroy_discovered_roles(roles, allocator)
		return nil, strings.clone("Invalid Greenhouse JSON response", allocator), false
	}
	return roles, "", true
}

fetch_lever_board :: proc(
	slug: string,
	label: string,
	opts: Fetch_Options,
	allocator := context.allocator,
) -> ([]Discovered_Role, string, bool) {
	clean := strings.trim_space(slug)
	if !validate_board_slug(clean) {
		return nil, strings.clone("Invalid Lever board slug", allocator), false
	}
	url := fmt.tprintf("https://api.lever.co/v0/postings/%s?mode=json", clean)
	res := safe_http_get(url, opts, context.temp_allocator)
	defer destroy_fetch_result(&res, context.temp_allocator)
	if !res.ok {
		return nil, strings.clone(res.err_msg, allocator), false
	}
	comp := label if len(strings.trim_space(label)) > 0 else humanize_slug(clean, context.temp_allocator)
	roles, ok := parse_lever_json(res.body, comp, allocator)
	if !ok {
		destroy_discovered_roles(roles, allocator)
		return nil, strings.clone("Invalid Lever JSON response", allocator), false
	}
	return roles, "", true
}

fetch_hn_algolia :: proc(
	query: string,
	opts: Fetch_Options,
	allocator := context.allocator,
) -> ([]Discovered_Role, []model.Job_Source, string, bool) {
	q := strings.trim_space(query)
	if len(q) == 0 {
		q = "Who is hiring remote"
	}
	encoded := url_encode_query_component(q, context.temp_allocator)
	url := fmt.tprintf("https://hn.algolia.com/api/v1/search_by_date?query=%s&tags=(comment,story)&hitsPerPage=30", encoded)
	res := safe_http_get(url, opts, context.temp_allocator)
	defer destroy_fetch_result(&res, context.temp_allocator)
	if !res.ok {
		return nil, nil, strings.clone(res.err_msg, allocator), false
	}
	roles, srcs, ok := parse_hn_algolia_json(res.body, allocator)
	if !ok {
		destroy_discovered_roles(roles, allocator)
		for i in 0 ..< len(srcs) {
			model.destroy_job_source(&srcs[i], allocator)
		}
		delete(srcs, allocator)
		return nil, nil, strings.clone("Invalid HN Algolia JSON response", allocator), false
	}
	return roles, srcs, "", true
}
