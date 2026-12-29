package hunt

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:sync"
import "../model"

MAX_STALE_FETCH_BYTES   :: 512 * 1024
MAX_STALE_VISIBLE_BYTES :: 64 * 1024
STALE_AUDIT_TIMEOUT_MS  :: i32(8_000)

Skill_Demand_Stat :: struct {
	skill:             string,
	count:             int,
	covered_in_resume: bool,
}

Channel_Stat :: struct {
	source: string,
	count:  int,
}

Market_Trends :: struct {
	total_roles:         int,
	stale_count:         int,
	comp_listed_count:   int,
	comp_unlisted_count: int,
	comp_min_k:          int,
	comp_median_k:       int,
	comp_max_k:          int,
	solid_fit_count:     int,
	stretch_count:       int,
	avg_fit_score:       int,
	stage_up_next:       int,
	stage_applied:       int,
	stage_interviewing:  int,
	stage_offer:         int,
	age_fresh_3d:        int,
	age_aging_4_14d:     int,
	age_stale_15d_plus:  int,
	top_skills:          []Skill_Demand_Stat,
	top_channels:        []Channel_Stat,
}

destroy_market_trends :: proc(mt: ^Market_Trends, alloc := context.allocator) {
	if mt == nil {
		return
	}
	for s in mt.top_skills {
		if len(s.skill) > 0 { delete(s.skill, alloc) }
	}
	delete(mt.top_skills, alloc)
	for c in mt.top_channels {
		if len(c.source) > 0 { delete(c.source, alloc) }
	}
	delete(mt.top_channels, alloc)
	mt^ = {}
}

Link_Check_Result :: struct {
	role_id:  i64,
	checked:  bool,
	is_stale: bool,
	reason:   string,
}

Stale_Audit_Outcome :: struct {
	profile_id:    i64,
	checked_count: int,
	stale_count:   int,
	updates:       []model.Stale_Audit_Update,
}

destroy_stale_audit_outcome :: proc(o: ^Stale_Audit_Outcome, alloc := context.allocator) {
	if o == nil {
		return
	}
	for u in o.updates {
		if len(u.stale_reason) > 0 { delete(u.stale_reason, alloc) }
	}
	delete(o.updates, alloc)
	o^ = {}
}

@(private="file")
skill_mask_for_text :: proc(s: string) -> u32 {
	if len(s) == 0 {
		return 0
	}
	mask: u32 = 0
	n := len(s)
	i := 0
	prev_buf: [32]u8
	prev_len := 0
	tok_buf: [32]u8
	for i < n {
		c := s[i]
		is_word := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '/'
		if !is_word {
			i += 1
			continue
		}
		tok_len := 0
		for i < n {
			ch := s[i]
			w := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '-' || ch == '/'
			if !w {
				break
			}
			if tok_len < len(tok_buf) {
				tok_buf[tok_len] = ch + 32 if (ch >= 'A' && ch <= 'Z') else ch
				tok_len += 1
			}
			i += 1
		}
		tok := string(tok_buf[:tok_len])
		prev := string(prev_buf[:prev_len])

		switch tok {
		case "go", "golang":                                             mask |= (1 << 0)
		case "rust":                                                     mask |= (1 << 1)
		case "typescript":                                               mask |= (1 << 2)
		case "python":                                                   mask |= (1 << 3)
		case "react":                                                    mask |= (1 << 4)
		case "graphql":                                                  mask |= (1 << 5)
		case "kubernetes", "k8s":                                        mask |= (1 << 6)
		case "postgres", "postgresql":                                   mask |= (1 << 7)
		case "terraform":                                                mask |= (1 << 8)
		case "kafka":                                                    mask |= (1 << 9)
		case "observability", "opentelemetry", "datadog", "telemetry":   mask |= (1 << 10)
		case "multi-region", "failover", "partitioning":                 mask |= (1 << 11)
		case "systems":
			if prev == "distributed" { mask |= (1 << 11) }
		case "soc2", "compliance", "security":                           mask |= (1 << 12)
		case "llm", "ai-assisted":                                       mask |= (1 << 13)
		case "enablement":
			if prev == "ai" { mask |= (1 << 13) }
		case "learning":
			if prev == "machine" { mask |= (1 << 13) }
		case "columnar":                                                 mask |= (1 << 14)
		case "query":
			if prev == "analytical" { mask |= (1 << 14) }
		case "tuning":
			if prev == "sql" { mask |= (1 << 14) }
		case "warehouse":
			if prev == "data" { mask |= (1 << 14) }
		case "executive":                                                mask |= (1 << 15)
		case "review", "update", "packet", "reviews", "updates", "packets":
			if prev == "board" { mask |= (1 << 15) }
		case "offsite", "offsites", "retreat", "retreats", "event", "events":
			mask |= (1 << 16)
		case "travel":
			if prev == "international" { mask |= (1 << 17) }
		case "itinerary", "itineraries", "logistics":
			if prev == "travel" { mask |= (1 << 17) }
		case "calendar", "calendars", "multi-timezone", "scheduling":    mask |= (1 << 18)
		case "vendor", "vendors", "budgets":                         mask |= (1 << 19)
		case "budget":
			mask |= (1 << 19)
			if prev == "error" { mask |= (1 << 21) }
		case "ci/cd":                                                    mask |= (1 << 20)
		case "cache", "caches":
			if prev == "build" { mask |= (1 << 20) }
		case "platform":
			if prev == "developer" { mask |= (1 << 20) }
		case "developer":
			if prev == "internal" { mask |= (1 << 20) }
		case "incident", "incidents", "on-call", "error-budget", "postmortem", "postmortems":
			mask |= (1 << 21)
		}

		copy(prev_buf[:tok_len], tok_buf[:tok_len])
		prev_len = tok_len
	}
	return mask
}

compute_market_trends :: proc(
	roles: []model.Role,
	resume_text: string,
	allocator := context.allocator,
) -> Market_Trends {
	mt := Market_Trends{}
	if len(roles) == 0 {
		return mt
	}

	catalog := skill_catalog()
	skill_counts := make([]int, len(catalog), context.temp_allocator)
	pays := make([dynamic]int, 0, len(roles), context.temp_allocator)
	chan_map := make(map[string]int, 16, context.temp_allocator)
	fit_sum := 0

	for r in roles {
		if r.is_archived {
			continue
		}
		mt.total_roles += 1
		if r.is_stale {
			mt.stale_count += 1
		}
		if r.pay_max_k > 0 {
			append(&pays, r.pay_max_k)
			mt.comp_listed_count += 1
		} else {
			mt.comp_unlisted_count += 1
		}
		if r.fit_tier == .Stretch {
			mt.stretch_count += 1
		} else {
			mt.solid_fit_count += 1
		}
		fit_sum += r.fit_score

		switch r.stage {
		case .Up_Next:      mt.stage_up_next += 1
		case .Applied:      mt.stage_applied += 1
		case .Interviewing: mt.stage_interviewing += 1
		case .Offer:        mt.stage_offer += 1
		}

		if r.age_days <= 3 {
			mt.age_fresh_3d += 1
		} else if r.age_days <= 14 {
			mt.age_aging_4_14d += 1
		} else {
			mt.age_stale_15d_plus += 1
		}

		src := strings.trim_space(r.source)
		if len(src) == 0 {
			src = "Direct"
		}
		chan_map[src] = chan_map[src] + 1

		mask := skill_mask_for_text(r.title) |
			skill_mask_for_text(r.full_jd_requirements) |
			skill_mask_for_text(r.full_jd_responsibilities) |
			skill_mask_for_text(r.full_jd_mandate)
		for s_idx in 0 ..< min(len(catalog), 32) {
			if (mask & (u32(1) << u32(s_idx))) != 0 {
				skill_counts[s_idx] += 1
			}
		}
	}

	if mt.total_roles > 0 {
		mt.avg_fit_score = (fit_sum + mt.total_roles / 2) / mt.total_roles
	}

	if len(pays) > 0 {
		slice.sort(pays[:])
		mt.comp_min_k = pays[0]
		mt.comp_max_k = pays[len(pays) - 1]
		mid := len(pays) / 2
		if len(pays) % 2 == 1 {
			mt.comp_median_k = pays[mid]
		} else {
			mt.comp_median_k = (pays[mid - 1] + pays[mid]) / 2
		}
	}

	res_padded := fmt.tprintf(" %s ", strings.to_lower(resume_text, context.temp_allocator))
	skills_dyn := make([dynamic]Skill_Demand_Stat, 0, len(catalog), context.temp_allocator)
	for entry, s_idx in catalog {
		if skill_counts[s_idx] == 0 {
			continue
		}
		append(&skills_dyn, Skill_Demand_Stat{
			skill             = entry.label,
			count             = skill_counts[s_idx],
			covered_in_resume = text_matches_skill(res_padded, entry),
		})
	}
	slice.sort_by(skills_dyn[:], proc(a, b: Skill_Demand_Stat) -> bool {
		if a.count != b.count {
			return a.count > b.count
		}
		return a.skill < b.skill
	})
	sk_limit := min(len(skills_dyn), 10)
	if sk_limit > 0 {
		mt.top_skills = make([]Skill_Demand_Stat, sk_limit, allocator)
		for i in 0 ..< sk_limit {
			mt.top_skills[i] = Skill_Demand_Stat{
				skill             = strings.clone(skills_dyn[i].skill, allocator),
				count             = skills_dyn[i].count,
				covered_in_resume = skills_dyn[i].covered_in_resume,
			}
		}
	}

	chans_dyn := make([dynamic]Channel_Stat, 0, len(chan_map), context.temp_allocator)
	for k, v in chan_map {
		append(&chans_dyn, Channel_Stat{source = k, count = v})
	}
	slice.sort_by(chans_dyn[:], proc(a, b: Channel_Stat) -> bool {
		if a.count != b.count {
			return a.count > b.count
		}
		return a.source < b.source
	})
	ch_limit := min(len(chans_dyn), 6)
	if ch_limit > 0 {
		mt.top_channels = make([]Channel_Stat, ch_limit, allocator)
		for i in 0 ..< ch_limit {
			mt.top_channels[i] = Channel_Stat{
				source = strings.clone(chans_dyn[i].source, allocator),
				count  = chans_dyn[i].count,
			}
		}
	}

	return mt
}

@(private="file")
detect_closed_posting_copy :: proc(raw_html: string) -> (string, bool) {
	plain, html_title, first_h1 := html_to_structured_text(raw_html, context.temp_allocator)
	capped := truncate_utf8(plain, MAX_STALE_VISIBLE_BYTES, context.temp_allocator)
	visible_lower := strings.to_lower(capped, context.temp_allocator)

	closed_phrases := [5]string{
		"no longer accepting",
		"job not found",
		"position has been filled",
		"posting has closed",
		"this job is no longer available",
	}
	for phrase in closed_phrases {
		if strings.contains(visible_lower, phrase) {
			return "Posting closed", true
		}
	}

	title_h1_lower := strings.to_lower(fmt.tprintf("%s %s", html_title, first_h1), context.temp_allocator)
	short_markers := [2]string{"page not found", "404 not found"}
	for m in short_markers {
		if strings.contains(title_h1_lower, m) {
			return "Page not found", true
		}
		if len(visible_lower) < 1500 && strings.contains(visible_lower, m) {
			return "Page not found", true
		}
	}
	return "", false
}

check_single_link_stale :: proc(
	role_id: i64,
	apply_url: string,
	opts: Fetch_Options,
	allocator := context.allocator,
) -> Link_Check_Result {
	trimmed := strings.trim_space(apply_url)
	if len(trimmed) == 0 {
		return Link_Check_Result{role_id = role_id, checked = false, is_stale = false}
	}

	eff_opts := opts
	eff_opts.max_bytes = MAX_STALE_FETCH_BYTES
	if eff_opts.timeout_ms <= 0 {
		eff_opts.timeout_ms = STALE_AUDIT_TIMEOUT_MS
	}

	head_res := safe_http_head(trimmed, eff_opts, context.temp_allocator)
	if head_res.status_code == 404 {
		return Link_Check_Result{
			role_id  = role_id,
			checked  = true,
			is_stale = true,
			reason   = strings.clone("HTTP 404 Not Found", allocator),
		}
	}
	if head_res.status_code == 410 {
		return Link_Check_Result{
			role_id  = role_id,
			checked  = true,
			is_stale = true,
			reason   = strings.clone("HTTP 410 Gone", allocator),
		}
	}

	should_get := (head_res.status_code >= 200 && head_res.status_code < 300) ||
		head_res.status_code == 405 ||
		head_res.status_code == 501 ||
		head_res.status_code == 400
	if !should_get {
		return Link_Check_Result{role_id = role_id, checked = false, is_stale = false}
	}

	get_res := safe_http_get(trimmed, eff_opts, context.temp_allocator)
	if get_res.status_code == 404 {
		return Link_Check_Result{
			role_id  = role_id,
			checked  = true,
			is_stale = true,
			reason   = strings.clone("HTTP 404 Not Found", allocator),
		}
	}
	if get_res.status_code == 410 {
		return Link_Check_Result{
			role_id  = role_id,
			checked  = true,
			is_stale = true,
			reason   = strings.clone("HTTP 410 Gone", allocator),
		}
	}
	if !get_res.ok {
		return Link_Check_Result{role_id = role_id, checked = false, is_stale = false}
	}

	if reason, closed := detect_closed_posting_copy(get_res.body); closed {
		return Link_Check_Result{
			role_id  = role_id,
			checked  = true,
			is_stale = true,
			reason   = strings.clone(reason, allocator),
		}
	}
	return Link_Check_Result{role_id = role_id, checked = true, is_stale = false}
}

audit_stale_links :: proc(
	roles: []model.Role,
	opts: Fetch_Options,
	progress_checked: ^int = nil,
	allocator := context.allocator,
) -> []model.Stale_Audit_Update {
	if len(roles) == 0 {
		return nil
	}
	out := make([dynamic]model.Stale_Audit_Update, 0, len(roles), allocator)
	for r in roles {
		if opts.cancel_flag != nil && sync.atomic_load(opts.cancel_flag) {
			break
		}
		if r.is_archived || len(strings.trim_space(r.apply_url)) == 0 {
			if progress_checked != nil {
				sync.atomic_add(progress_checked, 1)
			}
			continue
		}
		res := check_single_link_stale(r.id, r.apply_url, opts, allocator)
		if progress_checked != nil {
			sync.atomic_add(progress_checked, 1)
		}
		if res.checked {
			append(&out, model.Stale_Audit_Update{
				role_id      = r.id,
				is_stale     = res.is_stale,
				stale_reason = res.reason,
			})
		} else if len(res.reason) > 0 {
			delete(res.reason, allocator)
		}
	}
	return out[:]
}
