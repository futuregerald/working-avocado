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
	hybrid_warnings:          string,
	needs_browser:            bool,
	captcha_detected:         bool,
	is_closed:                bool,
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
	free_opt_str(&r.hybrid_warnings, alloc)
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
			struct_comp_disp := ""
			struct_pay_k := 0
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
							} else if ck == "summaryComponents" {
								if c2, ok2 := jnet.json_peek_byte(&sc); ok2 && c2 == '[' {
									_ = jnet.json_expect_byte(&sc, '[')
									sf := true
									for jnet.json_array_next(&sc, &sf) {
										if c3, ok3 := jnet.json_peek_byte(&sc); ok3 && c3 == '{' {
											_ = jnet.json_expect_byte(&sc, '{')
											ctype, ccur, cinterval := "", "", ""
											cmin, cmax: f64 = 0, 0
											cf := true
											for sk, sok := jnet.json_object_next(&sc, &cf, context.temp_allocator); sok; sk, sok = jnet.json_object_next(&sc, &cf, context.temp_allocator) {
												switch sk {
												case "compensationType": ctype, _ = json_read_str_or_skip(&sc)
												case "currencyCode":     ccur, _ = json_read_str_or_skip(&sc)
												case "interval":         cinterval, _ = json_read_str_or_skip(&sc)
												case "minValue":
													v, vok := json_read_number_f64(&sc)
													if vok { cmin = v }
												case "maxValue":
													v, vok := json_read_number_f64(&sc)
													if vok { cmax = v }
												case:
													_ = jnet.json_skip_value(&sc)
												}
											}
											if struct_pay_k == 0 && (len(ctype) == 0 || strings.equal_fold(ctype, "Salary")) && (len(ccur) == 0 || strings.equal_fold(ccur, "USD")) {
												struct_comp_disp, struct_pay_k = format_usd_comp_range(cmin, cmax, cinterval, context.temp_allocator)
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
			if pay_k == 0 && struct_pay_k > 0 {
				comp_disp = struct_comp_disp
				pay_k = struct_pay_k
			} else if pay_k == 0 {
				comp_disp = jd.comp_display
				pay_k = jd.pay_max_k
			} else if len(comp_summary) > 0 && len(comp_summary) <= 64 {
				comp_disp = comp_summary
			}
			append(&out, Discovered_Role{
				company                  = sanitize_untrusted_text(company_label, 120, false, allocator),
				title                    = sanitize_untrusted_text(title, 180, false, allocator),
				location                 = sanitize_untrusted_text(location if len(location) > 0 else model.work_mode_label(wm), 120, false, allocator),
				work_mode                = wm,
				comp_display             = sanitize_untrusted_text(comp_disp, 64, false, allocator),
				pay_max_k                = pay_k,
				apply_url                = sanitize_discovered_https_url(job_url, allocator),
				source_label             = strings.clone("Ashby", allocator),
				age_label                = strings.clone("Today", allocator),
				full_jd_mandate          = strings.clone(jd.mandate, allocator),
				full_jd_responsibilities = strings.clone(jd.responsibilities, allocator),
				full_jd_requirements     = strings.clone(jd.requirements, allocator),
				full_jd_benefits         = strings.clone(jd.benefits, allocator),
				hybrid_warnings          = strings.clone(jd.hybrid_warnings, allocator) if len(jd.hybrid_warnings) > 0 else "",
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
				company                  = sanitize_untrusted_text(company_label, 120, false, allocator),
				title                    = sanitize_untrusted_text(title, 180, false, allocator),
				location                 = sanitize_untrusted_text(location if len(location) > 0 else model.work_mode_label(wm), 120, false, allocator),
				work_mode                = wm,
				comp_display             = sanitize_untrusted_text(jd.comp_display, 64, false, allocator),
				pay_max_k                = jd.pay_max_k,
				apply_url                = sanitize_discovered_https_url(job_url, allocator),
				source_label             = strings.clone("Greenhouse", allocator),
				age_label                = strings.clone("Today", allocator),
				full_jd_mandate          = strings.clone(jd.mandate, allocator),
				full_jd_responsibilities = strings.clone(jd.responsibilities, allocator),
				full_jd_requirements     = strings.clone(jd.requirements, allocator),
				full_jd_benefits         = strings.clone(jd.benefits, allocator),
				hybrid_warnings          = strings.clone(jd.hybrid_warnings, allocator) if len(jd.hybrid_warnings) > 0 else "",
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
		add_plain := ""
		add_html := ""
		workplace := ""
		pay_disp := ""
		pay_k := 0
		lists_sb: strings.Builder
		strings.builder_init_len_cap(&lists_sb, 0, 256, context.temp_allocator)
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
			case "additionalPlain":
				add_plain, _ = json_read_str_or_skip(&sc)
			case "additional":
				add_html, _ = json_read_str_or_skip(&sc)
			case "workplaceType":
				workplace, _ = json_read_str_or_skip(&sc)
			case "salaryRange":
				if ch, pok := jnet.json_peek_byte(&sc); pok && ch == '{' {
					_ = jnet.json_expect_byte(&sc, '{')
					cur, interval := "", ""
					smin, smax: f64 = 0, 0
					sf := true
					for sk, sok := jnet.json_object_next(&sc, &sf, context.temp_allocator); sok; sk, sok = jnet.json_object_next(&sc, &sf, context.temp_allocator) {
						switch sk {
						case "currency": cur, _ = json_read_str_or_skip(&sc)
						case "interval": interval, _ = json_read_str_or_skip(&sc)
						case "min":
							v, vok := json_read_number_f64(&sc)
							if vok { smin = v }
						case "max":
							v, vok := json_read_number_f64(&sc)
							if vok { smax = v }
						case:
							_ = jnet.json_skip_value(&sc)
						}
					}
					if len(cur) == 0 || strings.equal_fold(cur, "USD") {
						pay_disp, pay_k = format_usd_comp_range(smin, smax, interval, context.temp_allocator)
					}
				} else {
					_ = jnet.json_skip_value(&sc)
				}
			case "lists":
				if ch, pok := jnet.json_peek_byte(&sc); pok && ch == '[' {
					_ = jnet.json_expect_byte(&sc, '[')
					lf := true
					for jnet.json_array_next(&sc, &lf) {
						if c2, ok2 := jnet.json_peek_byte(&sc); ok2 && c2 == '{' {
							_ = jnet.json_expect_byte(&sc, '{')
							lt, lc := "", ""
							of := true
							for lk, lok := jnet.json_object_next(&sc, &of, context.temp_allocator); lok; lk, lok = jnet.json_object_next(&sc, &of, context.temp_allocator) {
								if lk == "text" {
									lt, _ = json_read_str_or_skip(&sc)
								} else if lk == "content" {
									lc, _ = json_read_str_or_skip(&sc)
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
		raw_desc := desc_html if len(desc_html) > 0 else desc_plain
		extra := add_html if len(add_html) > 0 else add_plain
		combined := strings.concatenate([]string{raw_desc, "\n", strings.to_string(lists_sb), "\n", extra}, context.temp_allocator)
		jd := extract_readable_jd(combined, job_url, context.temp_allocator)
		wm := jd.work_mode
		if len(workplace) > 0 {
			wm = infer_work_mode(workplace)
		} else if len(location) > 0 {
			wm = infer_work_mode(location)
		}
		final_comp := pay_disp if pay_k > 0 else jd.comp_display
		final_k := pay_k if pay_k > 0 else jd.pay_max_k
		append(&out, Discovered_Role{
			company                  = sanitize_untrusted_text(company_label, 120, false, allocator),
			title                    = sanitize_untrusted_text(title, 180, false, allocator),
			location                 = sanitize_untrusted_text(location if len(location) > 0 else model.work_mode_label(wm), 120, false, allocator),
			work_mode                = wm,
			comp_display             = sanitize_untrusted_text(final_comp, 64, false, allocator),
			pay_max_k                = final_k,
			apply_url                = sanitize_discovered_https_url(job_url, allocator),
			source_label             = strings.clone("Lever", allocator),
			age_label                = strings.clone("Today", allocator),
			full_jd_mandate          = strings.clone(jd.mandate, allocator),
			full_jd_responsibilities = strings.clone(jd.responsibilities, allocator),
			full_jd_requirements     = strings.clone(jd.requirements, allocator),
			full_jd_benefits         = strings.clone(jd.benefits, allocator),
			hybrid_warnings          = strings.clone(jd.hybrid_warnings, allocator) if len(jd.hybrid_warnings) > 0 else "",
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

parse_smartrecruiters_json :: proc(
	body: string,
	company_label: string,
	slug: string,
	allocator := context.allocator,
	out_raw_count: ^int = nil,
) -> (roles: []Discovered_Role, total_found: int, ok: bool) {
	sc := jnet.json_scanner_init(body)
	if !jnet.json_expect_byte(&sc, '{') {
		return nil, 0, false
	}
	out := make([dynamic]Discovered_Role, 0, 16, allocator)
	raw_items := 0
	first := true
	for k, has := jnet.json_object_next(&sc, &first, context.temp_allocator); has; k, has = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		if k == "totalFound" {
			v, vok := json_read_number_f64(&sc)
			if vok && v >= 0 { total_found = int(v) }
			continue
		}
		if k != "content" {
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
			raw_items += 1
			pid := ""
			title := ""
			comp := company_label
			location := ""
			is_remote := false
			is_hybrid := false
			f_first := true
			for fk, fok := jnet.json_object_next(&sc, &f_first, context.temp_allocator); fok; fk, fok = jnet.json_object_next(&sc, &f_first, context.temp_allocator) {
				switch fk {
				case "id":
					pid, _ = json_read_str_or_skip(&sc)
				case "name":
					title, _ = json_read_str_or_skip(&sc)
				case "company":
					if ch, pok := jnet.json_peek_byte(&sc); pok && ch == '{' {
						_ = jnet.json_expect_byte(&sc, '{')
						cf := true
						for ck, cok := jnet.json_object_next(&sc, &cf, context.temp_allocator); cok; ck, cok = jnet.json_object_next(&sc, &cf, context.temp_allocator) {
							if ck == "name" {
								v, vok := json_read_str_or_skip(&sc)
								if vok && len(v) > 0 { comp = v }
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
							case "city":    city, _ = json_read_str_or_skip(&sc)
							case "region":  region, _ = json_read_str_or_skip(&sc)
							case "country": country, _ = json_read_str_or_skip(&sc)
							case "remote":  is_remote, _ = json_read_bool_or_skip(&sc)
							case "hybrid":  is_hybrid, _ = json_read_bool_or_skip(&sc)
							case:           _ = jnet.json_skip_value(&sc)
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
				case:
					_ = jnet.json_skip_value(&sc)
				}
			}
			if len(strings.trim_space(title)) == 0 {
				continue
			}
			wm := model.Work_Mode.Remote
			if is_remote {
				wm = .Remote
			} else if is_hybrid {
				wm = .Hybrid
			} else if len(location) > 0 {
				wm = infer_work_mode(location)
			}
			job_url := fmt.tprintf("https://jobs.smartrecruiters.com/%s/%s", slug, pid) if len(pid) > 0 else ""
			append(&out, Discovered_Role{
				company      = sanitize_untrusted_text(comp, 120, false, allocator),
				title        = sanitize_untrusted_text(title, 180, false, allocator),
				location     = sanitize_untrusted_text(location if len(location) > 0 else model.work_mode_label(wm), 120, false, allocator),
				work_mode    = wm,
				apply_url    = sanitize_discovered_https_url(job_url, allocator),
				source_label = strings.clone("SmartRecruiters", allocator),
				age_label    = strings.clone("Today", allocator),
			})
		}
	}
	if out_raw_count != nil {
		out_raw_count^ = raw_items
	}
	return out[:], total_found, !sc.err
}

fetch_smartrecruiters_board :: proc(
	slug: string,
	label: string,
	opts: Fetch_Options,
	allocator := context.allocator,
) -> ([]Discovered_Role, string, bool) {
	clean := strings.trim_space(slug)
	if !validate_board_slug(clean) {
		return nil, strings.clone("Invalid SmartRecruiters board slug", allocator), false
	}
	comp := label if len(strings.trim_space(label)) > 0 else humanize_slug(clean, context.temp_allocator)
	all_roles := make([dynamic]Discovered_Role, 0, 32, allocator)
	for page := 0; page < 5; page += 1 {
		offset := page * 100
		url := fmt.tprintf("https://api.smartrecruiters.com/v1/companies/%s/postings?limit=100&offset=%d", clean, offset)
		res := safe_http_get(url, opts, context.temp_allocator)
		if !res.ok {
			err_s := strings.clone(res.err_msg, allocator)
			destroy_fetch_result(&res, context.temp_allocator)
			if page == 0 {
				destroy_discovered_roles(all_roles[:], allocator)
				return nil, err_s, false
			}
			delete(err_s, allocator)
			break
		}
		raw_count := 0
		page_roles, total_found, ok := parse_smartrecruiters_json(res.body, comp, clean, allocator, &raw_count)
		destroy_fetch_result(&res, context.temp_allocator)
		if !ok {
			destroy_discovered_roles(page_roles, allocator)
			if page == 0 {
				destroy_discovered_roles(all_roles[:], allocator)
				return nil, strings.clone("Invalid SmartRecruiters JSON response", allocator), false
			}
			break
		}
		n_page := len(page_roles)
		for r in page_roles {
			append(&all_roles, r)
		}
		delete(page_roles, allocator)
		eff_count := max(raw_count, n_page)
		if eff_count < 100 || (total_found > 0 && offset + 100 >= total_found) {
			break
		}
	}
	return all_roles[:], "", true
}

parse_workable_json :: proc(
	body: string,
	company_label: string,
	slug: string,
	allocator := context.allocator,
) -> ([]Discovered_Role, bool) {
	sc := jnet.json_scanner_init(body)
	if !jnet.json_expect_byte(&sc, '{') {
		return nil, false
	}
	out := make([dynamic]Discovered_Role, 0, 16, allocator)
	first := true
	for k, has := jnet.json_object_next(&sc, &first, context.temp_allocator); has; k, has = jnet.json_object_next(&sc, &first, context.temp_allocator) {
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
			title, shortcode, job_url, city, state, country, workplace, desc := "", "", "", "", "", "", "", ""
			telecommuting := false
			f_first := true
			for fk, fok := jnet.json_object_next(&sc, &f_first, context.temp_allocator); fok; fk, fok = jnet.json_object_next(&sc, &f_first, context.temp_allocator) {
				switch fk {
				case "title":          title, _ = json_read_str_or_skip(&sc)
				case "shortcode":      shortcode, _ = json_read_str_or_skip(&sc)
				case "url", "shortlink":
					v, vok := json_read_str_or_skip(&sc)
					if vok && len(job_url) == 0 { job_url = v }
				case "city":           city, _ = json_read_str_or_skip(&sc)
				case "state":          state, _ = json_read_str_or_skip(&sc)
				case "country":        country, _ = json_read_str_or_skip(&sc)
				case "telecommuting":  telecommuting, _ = json_read_bool_or_skip(&sc)
				case "workplace_type": workplace, _ = json_read_str_or_skip(&sc)
				case "description":    desc, _ = json_read_str_or_skip(&sc)
				case:                  _ = jnet.json_skip_value(&sc)
				}
			}
			if len(strings.trim_space(title)) == 0 {
				continue
			}
			if len(job_url) == 0 && len(shortcode) > 0 {
				job_url = fmt.tprintf("https://apply.workable.com/%s/j/%s", slug, shortcode)
			}
			parts := make([dynamic]string, 0, 3, context.temp_allocator)
			if len(city) > 0 { append(&parts, city) }
			if len(state) > 0 { append(&parts, state) }
			if len(country) > 0 { append(&parts, country) }
			location := strings.join(parts[:], ", ", context.temp_allocator) if len(parts) > 0 else ""
			jd := extract_readable_jd(desc, job_url, context.temp_allocator)
			wm := model.Work_Mode.Remote
			if telecommuting {
				wm = .Remote
			} else if len(workplace) > 0 {
				wm = infer_work_mode(workplace)
			} else if len(location) > 0 {
				wm = infer_work_mode(location)
			} else {
				wm = jd.work_mode
			}
			append(&out, Discovered_Role{
				company                  = sanitize_untrusted_text(company_label, 120, false, allocator),
				title                    = sanitize_untrusted_text(title, 180, false, allocator),
				location                 = sanitize_untrusted_text(location if len(location) > 0 else model.work_mode_label(wm), 120, false, allocator),
				work_mode                = wm,
				comp_display             = strings.clone(jd.comp_display, allocator) if len(jd.comp_display) > 0 else "",
				pay_max_k                = jd.pay_max_k,
				apply_url                = sanitize_discovered_https_url(job_url, allocator),
				source_label             = strings.clone("Workable", allocator),
				age_label                = strings.clone("Today", allocator),
				full_jd_mandate          = strings.clone(jd.mandate, allocator),
				full_jd_responsibilities = strings.clone(jd.responsibilities, allocator),
				full_jd_requirements     = strings.clone(jd.requirements, allocator),
				full_jd_benefits         = strings.clone(jd.benefits, allocator),
				hybrid_warnings          = strings.clone(jd.hybrid_warnings, allocator) if len(jd.hybrid_warnings) > 0 else "",
			})
		}
	}
	return out[:], !sc.err
}

fetch_workable_board :: proc(
	slug: string,
	label: string,
	opts: Fetch_Options,
	allocator := context.allocator,
) -> ([]Discovered_Role, string, bool) {
	clean := strings.trim_space(slug)
	if !validate_board_slug(clean) {
		return nil, strings.clone("Invalid Workable board slug", allocator), false
	}
	url := fmt.tprintf("https://apply.workable.com/api/v1/widget/accounts/%s", clean)
	res := safe_http_get(url, opts, context.temp_allocator)
	defer destroy_fetch_result(&res, context.temp_allocator)
	if !res.ok {
		return nil, strings.clone(res.err_msg, allocator), false
	}
	comp := label if len(strings.trim_space(label)) > 0 else humanize_slug(clean, context.temp_allocator)
	roles, ok := parse_workable_json(res.body, comp, clean, allocator)
	if !ok {
		destroy_discovered_roles(roles, allocator)
		return nil, strings.clone("Invalid Workable JSON response", allocator), false
	}
	return roles, "", true
}

parse_recruitee_json :: proc(
	body: string,
	company_label: string,
	allocator := context.allocator,
	slug: string = "",
) -> ([]Discovered_Role, bool) {
	sc := jnet.json_scanner_init(body)
	if !jnet.json_expect_byte(&sc, '{') {
		return nil, false
	}
	out := make([dynamic]Discovered_Role, 0, 16, allocator)
	first := true
	for k, has := jnet.json_object_next(&sc, &first, context.temp_allocator); has; k, has = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		if k != "offers" {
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
			title, offer_slug, location, job_url, desc, reqs, comp_name := "", "", "", "", "", "", company_label
			is_remote, is_hybrid, is_onsite := false, false, false
			f_first := true
			for fk, fok := jnet.json_object_next(&sc, &f_first, context.temp_allocator); fok; fk, fok = jnet.json_object_next(&sc, &f_first, context.temp_allocator) {
				switch fk {
				case "title":        title, _ = json_read_str_or_skip(&sc)
				case "slug":         offer_slug, _ = json_read_str_or_skip(&sc)
				case "location":     location, _ = json_read_str_or_skip(&sc)
				case "careers_url":  job_url, _ = json_read_str_or_skip(&sc)
				case "description":  desc, _ = json_read_str_or_skip(&sc)
				case "requirements": reqs, _ = json_read_str_or_skip(&sc)
				case "company_name":
					v, vok := json_read_str_or_skip(&sc)
					if vok && len(v) > 0 { comp_name = v }
				case "remote":       is_remote, _ = json_read_bool_or_skip(&sc)
				case "hybrid":       is_hybrid, _ = json_read_bool_or_skip(&sc)
				case "on_site":      is_onsite, _ = json_read_bool_or_skip(&sc)
				case:                _ = jnet.json_skip_value(&sc)
				}
			}
			if len(strings.trim_space(title)) == 0 {
				continue
			}
			if len(job_url) == 0 && len(slug) > 0 && len(offer_slug) > 0 {
				job_url = fmt.tprintf("https://%s.recruitee.com/o/%s", slug, offer_slug)
			}
			combined := strings.concatenate([]string{desc, "\n<h3>Requirements</h3>\n", reqs}, context.temp_allocator) if len(reqs) > 0 else desc
			jd := extract_readable_jd(combined, job_url, context.temp_allocator)
			wm := model.Work_Mode.Remote
			if is_remote {
				wm = .Remote
			} else if is_hybrid {
				wm = .Hybrid
			} else if is_onsite {
				wm = .Onsite
			} else if len(location) > 0 {
				wm = infer_work_mode(location)
			} else {
				wm = jd.work_mode
			}
			append(&out, Discovered_Role{
				company                  = sanitize_untrusted_text(comp_name, 120, false, allocator),
				title                    = sanitize_untrusted_text(title, 180, false, allocator),
				location                 = sanitize_untrusted_text(location if len(location) > 0 else model.work_mode_label(wm), 120, false, allocator),
				work_mode                = wm,
				comp_display             = strings.clone(jd.comp_display, allocator) if len(jd.comp_display) > 0 else "",
				pay_max_k                = jd.pay_max_k,
				apply_url                = sanitize_discovered_https_url(job_url, allocator),
				source_label             = strings.clone("Recruitee", allocator),
				age_label                = strings.clone("Today", allocator),
				full_jd_mandate          = strings.clone(jd.mandate, allocator),
				full_jd_responsibilities = strings.clone(jd.responsibilities, allocator),
				full_jd_requirements     = strings.clone(jd.requirements, allocator),
				full_jd_benefits         = strings.clone(jd.benefits, allocator),
				hybrid_warnings          = strings.clone(jd.hybrid_warnings, allocator) if len(jd.hybrid_warnings) > 0 else "",
			})
		}
	}
	return out[:], !sc.err
}

fetch_recruitee_board :: proc(
	slug: string,
	label: string,
	opts: Fetch_Options,
	allocator := context.allocator,
) -> ([]Discovered_Role, string, bool) {
	clean := strings.to_lower(strings.trim_space(slug), context.temp_allocator)
	if !validate_subdomain_slug(clean) {
		return nil, strings.clone("Invalid Recruitee subdomain slug", allocator), false
	}
	url := fmt.tprintf("https://%s.recruitee.com/api/offers/", clean)
	res := safe_http_get(url, opts, context.temp_allocator)
	defer destroy_fetch_result(&res, context.temp_allocator)
	if !res.ok {
		return nil, strings.clone(res.err_msg, allocator), false
	}
	comp := label if len(strings.trim_space(label)) > 0 else humanize_slug(clean, context.temp_allocator)
	roles, ok := parse_recruitee_json(res.body, comp, allocator, clean)
	if !ok {
		destroy_discovered_roles(roles, allocator)
		return nil, strings.clone("Invalid Recruitee JSON response", allocator), false
	}
	return roles, "", true
}

parse_pinpoint_json :: proc(
	body: string,
	company_label: string,
	slug: string,
	allocator := context.allocator,
) -> ([]Discovered_Role, bool) {
	sc := jnet.json_scanner_init(body)
	if !jnet.json_expect_byte(&sc, '{') {
		return nil, false
	}
	out := make([dynamic]Discovered_Role, 0, 16, allocator)
	first := true
	for k, has := jnet.json_object_next(&sc, &first, context.temp_allocator); has; k, has = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		if k != "data" {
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
			pid, title, job_url, location, workplace, workplace_txt, desc, comp_cur, comp_freq := "", "", "", "", "", "", "", "", ""
			comp_min, comp_max: f64 = 0, 0
			f_first := true
			for fk, fok := jnet.json_object_next(&sc, &f_first, context.temp_allocator); fok; fk, fok = jnet.json_object_next(&sc, &f_first, context.temp_allocator) {
				switch fk {
				case "id":
					if ch, pok := jnet.json_peek_byte(&sc); pok && ch == '"' {
						pid, _ = jnet.json_read_string(&sc, context.temp_allocator)
					} else if pok && (ch >= '0' && ch <= '9') {
						if v, vok := jnet.json_read_i64(&sc); vok {
							pid = fmt.tprintf("%d", v)
						}
					} else {
						_ = jnet.json_skip_value(&sc)
					}
				case "title":               title, _ = json_read_str_or_skip(&sc)
				case "url":                 job_url, _ = json_read_str_or_skip(&sc)
				case "workplace_type":      workplace, _ = json_read_str_or_skip(&sc)
				case "workplace_type_text": workplace_txt, _ = json_read_str_or_skip(&sc)
				case "description":         desc, _ = json_read_str_or_skip(&sc)
				case "compensation_currency":  comp_cur, _ = json_read_str_or_skip(&sc)
				case "compensation_frequency": comp_freq, _ = json_read_str_or_skip(&sc)
				case "compensation_minimum":
					v, vok := json_read_number_f64(&sc)
					if vok { comp_min = v }
				case "compensation_maximum":
					v, vok := json_read_number_f64(&sc)
					if vok { comp_max = v }
				case "location":
					if ch, pok := jnet.json_peek_byte(&sc); pok && ch == '{' {
						_ = jnet.json_expect_byte(&sc, '{')
						lf := true
						for lk, lok := jnet.json_object_next(&sc, &lf, context.temp_allocator); lok; lk, lok = jnet.json_object_next(&sc, &lf, context.temp_allocator) {
							if lk == "name" {
								location, _ = json_read_str_or_skip(&sc)
							} else {
								_ = jnet.json_skip_value(&sc)
							}
						}
					} else if pok && ch == '"' {
						location, _ = jnet.json_read_string(&sc, context.temp_allocator)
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
			if len(job_url) == 0 && len(pid) > 0 {
				job_url = fmt.tprintf("https://%s.pinpointhq.com/postings/%s", slug, pid)
			}
			jd := extract_readable_jd(desc, job_url, context.temp_allocator)
			wm := jd.work_mode
			if len(workplace) > 0 {
				wm = infer_work_mode(workplace)
			} else if len(workplace_txt) > 0 {
				wm = infer_work_mode(workplace_txt)
			} else if len(location) > 0 {
				wm = infer_work_mode(location)
			}
			pay_disp, pay_k := "", 0
			if (len(comp_cur) == 0 || strings.equal_fold(comp_cur, "USD")) && (comp_min > 0 || comp_max > 0) {
				pay_disp, pay_k = format_usd_comp_range(comp_min, comp_max, comp_freq, context.temp_allocator)
			}
			if pay_k == 0 {
				pay_disp = jd.comp_display
				pay_k = jd.pay_max_k
			}
			append(&out, Discovered_Role{
				company                  = sanitize_untrusted_text(company_label, 120, false, allocator),
				title                    = sanitize_untrusted_text(title, 180, false, allocator),
				location                 = sanitize_untrusted_text(location if len(location) > 0 else model.work_mode_label(wm), 120, false, allocator),
				work_mode                = wm,
				comp_display             = sanitize_untrusted_text(pay_disp, 64, false, allocator),
				pay_max_k                = pay_k,
				apply_url                = sanitize_discovered_https_url(job_url, allocator),
				source_label             = strings.clone("Pinpoint", allocator),
				age_label                = strings.clone("Today", allocator),
				full_jd_mandate          = strings.clone(jd.mandate, allocator),
				full_jd_responsibilities = strings.clone(jd.responsibilities, allocator),
				full_jd_requirements     = strings.clone(jd.requirements, allocator),
				full_jd_benefits         = strings.clone(jd.benefits, allocator),
				hybrid_warnings          = strings.clone(jd.hybrid_warnings, allocator) if len(jd.hybrid_warnings) > 0 else "",
			})
		}
	}
	return out[:], !sc.err
}

fetch_pinpoint_board :: proc(
	slug: string,
	label: string,
	opts: Fetch_Options,
	allocator := context.allocator,
) -> ([]Discovered_Role, string, bool) {
	clean := strings.to_lower(strings.trim_space(slug), context.temp_allocator)
	if !validate_subdomain_slug(clean) {
		return nil, strings.clone("Invalid Pinpoint subdomain slug", allocator), false
	}
	url := fmt.tprintf("https://%s.pinpointhq.com/postings.json", clean)
	res := safe_http_get(url, opts, context.temp_allocator)
	defer destroy_fetch_result(&res, context.temp_allocator)
	if !res.ok {
		return nil, strings.clone(res.err_msg, allocator), false
	}
	comp := label if len(strings.trim_space(label)) > 0 else humanize_slug(clean, context.temp_allocator)
	roles, ok := parse_pinpoint_json(res.body, comp, clean, allocator)
	if !ok {
		destroy_discovered_roles(roles, allocator)
		return nil, strings.clone("Invalid Pinpoint JSON response", allocator), false
	}
	return roles, "", true
}
