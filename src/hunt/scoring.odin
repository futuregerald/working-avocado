package hunt

import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strconv"
import "core:strings"
import "../model"

UNVERIFIED_VIBE_TEXT :: "Unverified public culture footprint"

Role_Score_Result :: struct {
	fit_score:            int,
	fit_tier:             model.Fit_Tier,
	fit_summary:          string,
	stretch_reason:       string,
	company_vibe_signals: string,
}

@(private="file")
Token_Flag :: enum u8 {
	Resume,
	Target_Title,
	Target_KW,
	Avoid_KW,
	Pref_Ind,
	Avoid_Ind,
}

@(private="file")
Token_Flags :: bit_set[Token_Flag; u8]

@(private="file")
Token_Info :: struct {
	flags:           Token_Flags,
	boost_weight:    int,
	penalty_weight:  int,
	last_seen_gen:   u32,
	last_title_gen:  u32,
}

Scorer_Context :: struct {
	resume_tokens:       map[string]bool,
	target_title_tokens: map[string]bool,
	target_kw_tokens:    map[string]bool,
	avoid_kw_tokens:     map[string]bool,
	pref_ind_tokens:     map[string]bool,
	avoid_ind_tokens:    map[string]bool,
	boost_weights:       map[string]int,
	penalty_weights:     map[string]int,
	token_info:          map[string]Token_Info,
	owned_keys:          [dynamic]string,
	scan_gen:            u32,
	preferred_work_mode: model.Work_Mode,
	min_comp_k:          int,
	allocator:           mem.Allocator,
}

destroy_role_score_result :: proc(r: ^Role_Score_Result, alloc := context.allocator) {
	if r == nil {
		return
	}
	if len(r.fit_summary) > 0 { delete(r.fit_summary, alloc); r.fit_summary = "" }
	if len(r.stretch_reason) > 0 { delete(r.stretch_reason, alloc); r.stretch_reason = "" }
	if len(r.company_vibe_signals) > 0 { delete(r.company_vibe_signals, alloc); r.company_vibe_signals = "" }
}

compute_resume_hash :: proc(resume_text: string, allocator := context.temp_allocator) -> string {
	trimmed := strings.trim_space(resume_text)
	if len(trimmed) == 0 {
		return ""
	}
	digest: [32]u8
	hash.hash_string_to_buffer(.SHA256, trimmed, digest[:])
	encoded := hex.encode(digest[:], context.temp_allocator)
	return strings.to_lower(string(encoded), allocator)
}

@(private="file")
is_stop_word :: proc(w: string) -> bool {
	if len(w) < 3 {
		return true
	}
	switch w {
	case "the", "and", "for", "with", "that", "this", "from", "your", "our", "are", "you", "will",
		"have", "has", "not", "but", "all", "can", "more", "about", "into", "over", "across",
		"role", "team", "work", "company", "experience", "years", "strong", "looking", "build",
		"building", "help", "make", "join", "what", "who", "they", "their", "them", "been",
		"also", "well", "high", "new", "one", "two", "using", "based", "full", "time", "remote",
		"hybrid", "onsite", "united", "states", "salary", "equity", "benefits":
		return true
	}
	return false
}

@(private="file")
is_word_char :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
}

@(private="file")
extract_unique_tokens :: proc(text: string, out: ^map[string]bool, alloc: mem.Allocator) {
	i := 0
	n := len(text)
	buf: [64]u8
	for i < n {
		for i < n && !is_word_char(text[i]) {
			i += 1
		}
		if i >= n {
			break
		}
		bn := 0
		for i < n && is_word_char(text[i]) {
			if bn < len(buf) {
				ch := text[i]
				if ch >= 'A' && ch <= 'Z' {
					ch += 32
				}
				buf[bn] = ch
				bn += 1
			}
			i += 1
		}
		if bn >= 3 {
			w := string(buf[:bn])
			if !is_stop_word(w) {
				if !(w in out^) {
					out^[strings.clone(w, alloc)] = true
				}
			}
		}
	}
}

@(private="file")
parse_weight_list :: proc(raw: string, out: ^map[string]int, alloc: mem.Allocator) {
	if len(strings.trim_space(raw)) == 0 {
		return
	}
	items := strings.split(raw, ",", context.temp_allocator)
	for item in items {
		t := strings.trim_space(item)
		if len(t) == 0 {
			continue
		}
		tok := t
		weight := 2
		if colon := strings.index_byte(t, ':'); colon > 0 {
			tok = strings.trim_space(t[:colon])
			if v, ok := strconv.parse_int(strings.trim_space(t[colon + 1:]), 10); ok {
				weight = clamp(v, 1, 10)
			}
		}
		lower := strings.to_lower(tok, context.temp_allocator)
		if len(lower) >= 3 && !is_stop_word(lower) {
			if lower in out^ {
				out^[lower] = clamp(max(out^[lower], weight), 1, 10)
			} else {
				out^[strings.clone(lower, alloc)] = weight
			}
		}
	}
}

@(private="file")
Weight_Pair :: struct {
	tok:    string,
	weight: int,
}

@(private="file")
serialize_top_weights :: proc(weights: map[string]int, max_count: int, allocator: mem.Allocator) -> string {
	if len(weights) == 0 {
		return ""
	}
	pairs := make([dynamic]Weight_Pair, 0, len(weights), context.temp_allocator)
	for k, v in weights {
		if v > 0 {
			append(&pairs, Weight_Pair{tok = k, weight = v})
		}
	}
	slice.sort_by(pairs[:], proc(a, b: Weight_Pair) -> bool {
		if a.weight != b.weight {
			return a.weight > b.weight
		}
		return a.tok < b.tok
	})
	limit := min(len(pairs), max_count)
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, limit * 16, allocator)
	for i in 0 ..< limit {
		if i > 0 {
			strings.write_byte(&sb, ',')
		}
		fmt.sbprintf(&sb, "%s:%d", pairs[i].tok, pairs[i].weight)
	}
	return strings.to_string(sb)
}

rebuild_taste_profile :: proc(
	base: model.Profile_Taste,
	resume_text: string,
	profile_subtitle: string,
	feedback: []model.Feedback_Signal,
	opted_in_texts: []string,
	allocator := context.allocator,
	resume_fingerprint: string = "",
) -> (taste: model.Profile_Taste, resume_changed: bool) {
	hash_input := resume_fingerprint if len(strings.trim_space(resume_fingerprint)) > 0 else resume_text
	new_hash := compute_resume_hash(hash_input, allocator)
	resume_changed = new_hash != base.resume_hash

	net_weights := make(map[string]int, 64, context.temp_allocator)

	add_tokens := proc(text: string, delta: int, net_map: ^map[string]int) {
		seen := make(map[string]bool, 32, context.temp_allocator)
		extract_unique_tokens(text, &seen, context.temp_allocator)
		for tok in seen {
			net_map^[tok] = clamp(net_map^[tok] + delta, -10, 10)
		}
	}

	for fb in feedback {
		delta := 0
		if fb.kind == .Like {
			delta = 3
		} else if fb.kind == .Pass {
			delta = -3
		} else {
			continue
		}
		combined := strings.concatenate([]string{fb.title, " ", fb.why_fits, " ", fb.reason}, context.temp_allocator)
		add_tokens(combined, delta, &net_weights)
	}

	for txt in opted_in_texts {
		lower := strings.to_lower(txt, context.temp_allocator)
		delta := 2
		if strings.contains(lower, "avoid") || strings.contains(lower, "pass") || strings.contains(lower, "red flag") {
			delta = -2
		}
		add_tokens(txt, delta, &net_weights)
	}

	_ = profile_subtitle
	boosts_map := make(map[string]int, 32, context.temp_allocator)
	penalties_map := make(map[string]int, 32, context.temp_allocator)
	for k, v in net_weights {
		if v > 0 {
			boosts_map[k] = min(v, 10)
		} else if v < 0 {
			penalties_map[k] = min(-v, 10)
		}
	}

	taste = model.Profile_Taste{
		profile_id           = base.profile_id,
		target_titles        = strings.clone(base.target_titles, allocator) if len(base.target_titles) > 0 else "",
		target_keywords      = strings.clone(base.target_keywords, allocator) if len(base.target_keywords) > 0 else "",
		avoid_keywords       = strings.clone(base.avoid_keywords, allocator) if len(base.avoid_keywords) > 0 else "",
		preferred_industries = strings.clone(base.preferred_industries, allocator) if len(base.preferred_industries) > 0 else "",
		avoided_industries   = strings.clone(base.avoided_industries, allocator) if len(base.avoided_industries) > 0 else "",
		preferred_work_mode  = base.preferred_work_mode,
		min_comp_k           = base.min_comp_k,
		learned_boosts       = serialize_top_weights(boosts_map, 24, allocator),
		learned_penalties    = serialize_top_weights(penalties_map, 24, allocator),
		resume_hash          = new_hash,
		updated_at           = strings.clone(base.updated_at, allocator) if len(base.updated_at) > 0 else "",
	}
	return taste, resume_changed
}

@(private="file")
register_token_info :: proc(ctx: ^Scorer_Context, tok: string, flag: Token_Flag, boost: int = 0, penalty: int = 0) {
	if existing, ok := &ctx.token_info[tok]; ok {
		existing.flags += {flag}
		if boost > existing.boost_weight { existing.boost_weight = boost }
		if penalty > existing.penalty_weight { existing.penalty_weight = penalty }
		return
	}
	k := strings.clone(tok, ctx.allocator)
	append(&ctx.owned_keys, k)
	info := Token_Info{
		flags          = {flag},
		boost_weight   = boost,
		penalty_weight = penalty,
	}
	ctx.token_info[k] = info
}

@(private="file")
register_weight_only :: proc(ctx: ^Scorer_Context, tok: string, boost: int, penalty: int) {
	if existing, ok := &ctx.token_info[tok]; ok {
		if boost > existing.boost_weight { existing.boost_weight = boost }
		if penalty > existing.penalty_weight { existing.penalty_weight = penalty }
		return
	}
	k := strings.clone(tok, ctx.allocator)
	append(&ctx.owned_keys, k)
	ctx.token_info[k] = Token_Info{
		boost_weight   = boost,
		penalty_weight = penalty,
	}
}

scorer_context_init :: proc(
	ctx: ^Scorer_Context,
	resume_text: string,
	profile_subtitle: string,
	taste: model.Profile_Taste,
	allocator := context.allocator,
) {
	ctx^ = Scorer_Context{
		resume_tokens       = make(map[string]bool, 64, allocator),
		target_title_tokens = make(map[string]bool, 16, allocator),
		target_kw_tokens    = make(map[string]bool, 32, allocator),
		avoid_kw_tokens     = make(map[string]bool, 16, allocator),
		pref_ind_tokens     = make(map[string]bool, 16, allocator),
		avoid_ind_tokens    = make(map[string]bool, 16, allocator),
		boost_weights       = make(map[string]int, 32, allocator),
		penalty_weights     = make(map[string]int, 32, allocator),
		token_info          = make(map[string]Token_Info, 128, allocator),
		owned_keys          = make([dynamic]string, 0, 128, allocator),
		preferred_work_mode = taste.preferred_work_mode,
		min_comp_k          = taste.min_comp_k,
		allocator           = allocator,
	}

	extract_unique_tokens(resume_text, &ctx.resume_tokens, allocator)
	extract_unique_tokens(profile_subtitle, &ctx.target_title_tokens, allocator)
	extract_unique_tokens(taste.target_titles, &ctx.target_title_tokens, allocator)
	extract_unique_tokens(taste.target_keywords, &ctx.target_kw_tokens, allocator)
	extract_unique_tokens(taste.avoid_keywords, &ctx.avoid_kw_tokens, allocator)
	extract_unique_tokens(taste.preferred_industries, &ctx.pref_ind_tokens, allocator)
	extract_unique_tokens(taste.avoided_industries, &ctx.avoid_ind_tokens, allocator)
	parse_weight_list(taste.learned_boosts, &ctx.boost_weights, allocator)
	parse_weight_list(taste.learned_penalties, &ctx.penalty_weights, allocator)

	for k in ctx.resume_tokens { register_token_info(ctx, k, .Resume) }
	for k in ctx.target_title_tokens { register_token_info(ctx, k, .Target_Title) }
	for k in ctx.target_kw_tokens { register_token_info(ctx, k, .Target_KW) }
	for k in ctx.avoid_kw_tokens { register_token_info(ctx, k, .Avoid_KW) }
	for k in ctx.pref_ind_tokens { register_token_info(ctx, k, .Pref_Ind) }
	for k in ctx.avoid_ind_tokens { register_token_info(ctx, k, .Avoid_Ind) }
	for k, w in ctx.boost_weights { register_weight_only(ctx, k, w, 0) }
	for k, w in ctx.penalty_weights { register_weight_only(ctx, k, 0, w) }
}

@(private="file")
destroy_bool_map :: proc(m: ^map[string]bool, alloc: mem.Allocator) {
	for k in m^ {
		if len(k) > 0 { delete(k, alloc) }
	}
	delete(m^)
}

@(private="file")
destroy_int_map :: proc(m: ^map[string]int, alloc: mem.Allocator) {
	for k in m^ {
		if len(k) > 0 { delete(k, alloc) }
	}
	delete(m^)
}

scorer_context_destroy :: proc(ctx: ^Scorer_Context) {
	if ctx == nil {
		return
	}
	alloc := ctx.allocator
	destroy_bool_map(&ctx.resume_tokens, alloc)
	destroy_bool_map(&ctx.target_title_tokens, alloc)
	destroy_bool_map(&ctx.target_kw_tokens, alloc)
	destroy_bool_map(&ctx.avoid_kw_tokens, alloc)
	destroy_bool_map(&ctx.pref_ind_tokens, alloc)
	destroy_bool_map(&ctx.avoid_ind_tokens, alloc)
	destroy_int_map(&ctx.boost_weights, alloc)
	destroy_int_map(&ctx.penalty_weights, alloc)
	delete(ctx.token_info)
	for k in ctx.owned_keys {
		if len(k) > 0 { delete(k, alloc) }
	}
	delete(ctx.owned_keys)
	ctx^ = {}
}

@(private="file")
Scan_Stats :: struct {
	resume_hits:       int,
	title_hits:        int,
	target_kw_hits:    int,
	avoid_kw_hits:     int,
	pref_ind_hits:     int,
	avoid_ind_hits:    int,
	boost_score:       int,
	penalty_score:     int,
	matched_highlights: [4]string,
	highlight_count:   int,
}

@(private="file")
scan_text_against_ctx :: proc(ctx: ^Scorer_Context, text: string, is_title: bool, stats: ^Scan_Stats) {
	i := 0
	n := len(text)
	buf: [64]u8
	gen := ctx.scan_gen
	for i < n {
		for i < n && !is_word_char(text[i]) {
			i += 1
		}
		if i >= n {
			break
		}
		bn := 0
		for i < n && is_word_char(text[i]) {
			if bn < len(buf) {
				ch := text[i]
				if ch >= 'A' && ch <= 'Z' {
					ch += 32
				}
				buf[bn] = ch
				bn += 1
			}
			i += 1
		}
		if bn < 3 {
			continue
		}
		w := string(buf[:bn])
		info, ok := &ctx.token_info[w]
		if !ok {
			continue
		}
		if is_title && .Target_Title in info.flags && info.last_title_gen != gen {
			info.last_title_gen = gen
			stats.title_hits += 1
		}
		if info.last_seen_gen == gen {
			continue
		}
		info.last_seen_gen = gen
		if .Resume in info.flags {
			stats.resume_hits += 1
		}
		if .Target_KW in info.flags {
			stats.target_kw_hits += 1
			if stats.highlight_count < len(stats.matched_highlights) {
				stats.matched_highlights[stats.highlight_count] = strings.clone(w, context.temp_allocator)
				stats.highlight_count += 1
			}
		} else if .Resume in info.flags && stats.highlight_count < len(stats.matched_highlights) {
			stats.matched_highlights[stats.highlight_count] = strings.clone(w, context.temp_allocator)
			stats.highlight_count += 1
		}
		if .Avoid_KW in info.flags {
			stats.avoid_kw_hits += 1
		}
		if .Pref_Ind in info.flags {
			stats.pref_ind_hits += 1
		}
		if .Avoid_Ind in info.flags {
			stats.avoid_ind_hits += 1
		}
		if info.boost_weight > 0 {
			stats.boost_score += info.boost_weight
		}
		if info.penalty_weight > 0 {
			stats.penalty_score += info.penalty_weight
		}
	}
}

score_role_with_ctx :: proc(
	role: model.Role,
	ctx: ^Scorer_Context,
	allocator := context.allocator,
) -> Role_Score_Result {
	ctx.scan_gen += 1
	stats: Scan_Stats
	scan_text_against_ctx(ctx, role.title, true, &stats)
	scan_text_against_ctx(ctx, role.company, false, &stats)
	scan_text_against_ctx(ctx, role.full_jd_mandate, false, &stats)
	scan_text_against_ctx(ctx, role.full_jd_responsibilities, false, &stats)
	scan_text_against_ctx(ctx, role.full_jd_requirements, false, &stats)
	scan_text_against_ctx(ctx, role.why_fits, false, &stats)

	score := 56

	score += min(stats.title_hits * 7, 16)
	score += min(stats.resume_hits * 3, 18)
	score += min(stats.target_kw_hits * 4, 12)
	score += min(stats.pref_ind_hits * 3, 6)
	score += min(stats.boost_score * 2, 14)

	score -= min(stats.avoid_kw_hits * 12, 24)
	score -= min(stats.avoid_ind_hits * 12, 24)
	score -= min(stats.penalty_score * 2, 16)

	gaps := make([dynamic]string, 0, 4, context.temp_allocator)
	if role.work_mode == ctx.preferred_work_mode {
		score += 6
	} else if ctx.preferred_work_mode == .Remote && role.work_mode == .Onsite {
		score -= 14
		append(&gaps, "Onsite work mode differs from your Remote preference")
	} else if ctx.preferred_work_mode == .Remote && role.work_mode == .Hybrid {
		score -= 6
		append(&gaps, "Hybrid schedule differs from your Remote preference")
	} else {
		score -= 4
		append(&gaps, fmt.tprintf("%s schedule differs from your %s preference", model.work_mode_label(role.work_mode), model.work_mode_label(ctx.preferred_work_mode)))
	}

	if ctx.min_comp_k > 0 && role.pay_max_k > 0 {
		if role.pay_max_k >= ctx.min_comp_k {
			score += 5
		} else {
			score -= 12
			append(&gaps, fmt.tprintf("Listed max pay ($%dk) sits below your $%dk floor", role.pay_max_k, ctx.min_comp_k))
		}
	}

	if stats.avoid_kw_hits > 0 || stats.avoid_ind_hits > 0 {
		append(&gaps, "Role touches keywords or industries on your avoid list")
	}

	has_target_expectations := len(ctx.target_title_tokens) > 0 || len(ctx.resume_tokens) > 0
	if has_target_expectations && stats.title_hits == 0 && stats.resume_hits < 2 {
		score -= 10
		append(&gaps, "Limited title and resume skill overlap with this mandate")
	}

	trimmed_vibe_src := strings.trim_space(role.vibe_source)
	trimmed_vibe_txt := strings.trim_space(role.vibe_text)
	is_sentinel_vibe := len(trimmed_vibe_src) == 0 && strings.equal_fold(trimmed_vibe_txt, UNVERIFIED_VIBE_TEXT)
	vibe_verified := len(trimmed_vibe_src) > 0 || (len(trimmed_vibe_txt) > 0 && !is_sentinel_vibe)
	vibe_signals := ""
	if vibe_verified {
		vibe_signals = trimmed_vibe_txt if len(trimmed_vibe_txt) > 0 else trimmed_vibe_src
	} else {
		if score > 84 {
			score = 84
		}
		vibe_signals = UNVERIFIED_VIBE_TEXT
	}

	score = clamp(score, 15, 98)

	is_stretch := score < 78 || len(gaps) > 0
	tier := model.Fit_Tier.Stretch if is_stretch else model.Fit_Tier.Solid_Fit

	stretch_reason := ""
	if is_stretch {
		if len(gaps) > 0 {
			stretch_reason = strings.join(gaps[:], "; ", allocator)
		} else {
			stretch_reason = strings.clone("Moderate alignment with your resume and target scope; verify mandate details before investing deeply.", allocator)
		}
	}

	fit_summary := ""
	if stats.highlight_count > 0 {
		hl := strings.join(stats.matched_highlights[:stats.highlight_count], ", ", context.temp_allocator)
		fit_summary = fmt.aprintf("Aligns with your background in %s (%s).", hl, model.work_mode_label(role.work_mode), allocator = allocator)
	} else {
		fit_summary = fmt.aprintf("Scored against your active profile preferences (%s).", model.work_mode_label(role.work_mode), allocator = allocator)
	}

	return Role_Score_Result{
		fit_score            = score,
		fit_tier             = tier,
		fit_summary          = fit_summary,
		stretch_reason       = stretch_reason,
		company_vibe_signals = strings.clone(vibe_signals, allocator),
	}
}

score_role :: proc(
	role: model.Role,
	resume_text: string,
	profile_subtitle: string,
	taste: model.Profile_Taste,
	allocator := context.allocator,
) -> Role_Score_Result {
	sctx: Scorer_Context
	scorer_context_init(&sctx, resume_text, profile_subtitle, taste, context.temp_allocator)
	defer scorer_context_destroy(&sctx)
	return score_role_with_ctx(role, &sctx, allocator)
}

format_taste_summary_for_ai :: proc(taste: model.Profile_Taste, allocator := context.temp_allocator) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, 256, allocator)
	strings.write_string(&sb, "Target titles: ")
	strings.write_string(&sb, taste.target_titles if len(taste.target_titles) > 0 else "Any")
	strings.write_string(&sb, " | Preferred mode: ")
	strings.write_string(&sb, model.work_mode_label(taste.preferred_work_mode))
	if taste.min_comp_k > 0 {
		fmt.sbprintf(&sb, " | Floor: $%dk", taste.min_comp_k)
	}
	if len(taste.target_keywords) > 0 {
		strings.write_string(&sb, " | Target keywords: ")
		strings.write_string(&sb, taste.target_keywords)
	}
	if len(taste.avoid_keywords) > 0 {
		strings.write_string(&sb, " | Avoid: ")
		strings.write_string(&sb, taste.avoid_keywords)
	}
	if len(taste.learned_boosts) > 0 {
		strings.write_string(&sb, " | Learned boosts: ")
		strings.write_string(&sb, taste.learned_boosts)
	}
	if len(taste.learned_penalties) > 0 {
		strings.write_string(&sb, " | Learned penalties: ")
		strings.write_string(&sb, taste.learned_penalties)
	}
	return strings.to_string(sb)
}
