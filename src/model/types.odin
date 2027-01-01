package model

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import "core:unicode/utf8"

Stage :: enum u8 {
	Up_Next,
	Applied,
	Interviewing,
	Offer,
}

Fit_Tier :: enum u8 {
	Solid_Fit,
	Stretch,
}

Work_Mode :: enum u8 {
	Remote,
	Hybrid,
	Onsite,
}

Feedback_Kind :: enum u8 {
	None,
	Like,
	Pass,
}

Resume_Mode :: enum u8 {
	File,
	Paste,
}

Vault_Kind :: enum u8 {
	File,
	Text,
}

Prep_Kind :: enum u8 {
	Question,
	Improvement,
}

Sort_By :: enum u8 {
	Best_Match,
	Newest,
	Highest_Pay,
	Company_AZ,
	Stage,
}

Fit_Filter :: enum u8 {
	All,
	Solid_Fit,
	Stretch,
}

Work_Mode_Filter :: enum u8 {
	Any,
	Remote,
	Hybrid,
}

Recency_Filter :: enum u8 {
	Any,
	Days_3,
	Days_7,
}

Role_Filter :: struct {
	search:    string,
	fit:       Fit_Filter,
	work_mode: Work_Mode_Filter,
	recency:   Recency_Filter,
	stage:     Maybe(Stage),
	sort:      Sort_By,
}

Profile :: struct {
	id:                     i64,
	slug:                   string,
	display_name:           string,
	first_name:             string,
	email:                  string,
	monogram:               string,
	subtitle:               string,
	agent_instructions:     string,
	target_role:            string,
	target_location:        string,
	target_min_comp:        string,
	base_cover_letter_path: string,
	quote_idx:              int,
	created_at:             string,
	updated_at:             string,
}

Role :: struct {
	id:                       i64,
	profile_id:               i64,
	slug:                     string,
	company:                  string,
	title:                    string,
	comp_display:             string,
	pay_max_k:                int,
	location:                 string,
	work_mode:                Work_Mode,
	fit_score:                int,
	fit_tier:                 Fit_Tier,
	age_label:                string,
	age_days:                 int,
	stage:                    Stage,
	stage_note:               string,
	source:                   string,
	org_note:                 string,
	apply_url:                string,
	why_fits:                 string,
	vibe_source:              string,
	vibe_text:                string,
	stretch_note:             string,
	full_jd_mandate:          string,
	full_jd_responsibilities: string,
	full_jd_requirements:     string,
	full_jd_benefits:         string,
	feedback:                 Feedback_Kind,
	is_new:                   bool,
	sort_order:               int,
	is_stale:                 bool,
	last_checked_at:          string,
	stale_reason:             string,
	is_archived:              bool,
	created_at:               string,
	updated_at:               string,
}

Role_Note :: struct {
	id:         i64,
	profile_id: i64,
	role_id:    i64,
	body:       string,
	ai_learn:   bool,
	created_at: string,
	updated_at: string,
}

Offer_Details :: struct {
	id:           i64,
	profile_id:   i64,
	role_id:      i64,
	base_salary:  i64,
	annual_bonus: i64,
	equity:       string,
	sign_on:      i64,
	deadline:     string,
	benefits:     string,
	notes:        string,
	updated_at:   string,
}

Offer_Vault_Item :: struct {
	id:         i64,
	profile_id: i64,
	role_id:    i64,
	kind:       Vault_Kind,
	title:      string,
	category:   string,
	meta:       string,
	file_path:  string,
	content:    string,
	ai_learn:   bool,
	created_at: string,
}

Resume_Record :: struct {
	id:         i64,
	profile_id: i64,
	label:      string,
	mode:       Resume_Mode,
	file_path:  string,
	body_text:  string,
	is_primary: bool,
	updated_at: string,
}

Cover_Letter :: struct {
	id:         i64,
	profile_id: i64,
	role_id:    i64,
	body:       string,
	file_path:  string,
	saved:      bool,
	updated_at: string,
}

Prep_Item :: struct {
	id:         i64,
	profile_id: i64,
	role_id:    i64,
	kind:       Prep_Kind,
	prompt:     string,
	hint:       string,
	user_notes: string,
	source:     string,
	done:       bool,
	sort_order: int,
}

Feedback_Event :: struct {
	id:         i64,
	profile_id: i64,
	role_id:    i64,
	kind:       Feedback_Kind,
	reason:     string,
	created_at: string,
}

Job_Source_Kind :: enum u8 {
	Ashby,
	Greenhouse,
	Lever,
	SmartRecruiters,
	Workable,
	Recruitee,
	Pinpoint,
	HN_Algolia,
	Careers_URL,
	RSS_Blog,
}

Job_Source :: struct {
	id:                 i64,
	profile_id:         i64,
	kind:               Job_Source_Kind,
	slug_or_url:        string,
	label:              string,
	enabled:            bool,
	auto_discovered:    bool,
	last_checked_at:    string,
	last_error:         string,
	last_posting_count: int,
	created_at:         string,
}

Discovery_Memory_Status :: enum u8 {
	Rejected,
	Held_Reach,
	Held_Runner_Up,
	Closed,
}

Discovery_Lead :: struct {
	id:                  i64,
	profile_id:          i64,
	lead_key:            string,
	channel:             string,
	source:              string,
	title:               string,
	url:                 string,
	summary:             string,
	companies_mentioned: string,
	checked_at:          string,
}

Discovery_Memory_Entry :: struct {
	id:            i64,
	profile_id:    i64,
	canonical_key: string,
	company:       string,
	title:         string,
	url:           string,
	status:        Discovery_Memory_Status,
	reason:        string,
	recheck_after: string,
	evaluated_at:  string,
	created_at:    string,
}

Blocklist_Scope :: enum u8 {
	Any,
	Company,
	Domain,
	Title,
}

Blocklist_Rule :: struct {
	id:         i64,
	profile_id: i64,
	scope:      Blocklist_Scope,
	pattern:    string,
	note:       string,
	enabled:    bool,
	created_at: string,
}

Profile_Taste :: struct {
	profile_id:           i64,
	target_titles:        string,
	target_keywords:      string,
	avoid_keywords:       string,
	preferred_industries: string,
	avoided_industries:   string,
	preferred_work_mode:  Work_Mode,
	min_comp_k:           int,
	learned_boosts:       string,
	learned_penalties:    string,
	resume_hash:          string,
	updated_at:           string,
}

Role_Fit_Update :: struct {
	role_id:      i64,
	fit_score:    int,
	fit_tier:     Fit_Tier,
	why_fits:     string,
	stretch_note: string,
	vibe_source:  string,
	vibe_text:    string,
}

Feedback_Signal :: struct {
	role_id:  i64,
	company:  string,
	title:    string,
	source:   string,
	location: string,
	why_fits: string,
	kind:     Feedback_Kind,
	reason:   string,
}

Desk_Vibe :: enum u8 {
	Sunshine,
	Quiet_Linen,
}

App_Settings :: struct {
	dark_theme:             bool,
	desk_vibe:              Desk_Vibe,
	reduced_motion:         bool,
	cap_60hz:               bool,
	active_profile_id:      i64,
	open_resume_folder:     bool,
	quote_collapsed:        bool,
	vault_mode:             string,
	ai_engine:              string,
	provider_mode:          string,
	ai_model:               string,
	ai_thinking_level:      string,
	search_model:           string,
	search_thinking_level:  string,
	writing_model:          string,
	writing_thinking_level: string,
	custom_acp_cmd:         string,
	custom_base_url:        string,
	allow_local_endpoint:   bool,
	op_secret_ref:          string,
	backup_dir:             string,
	last_backup_at:         string,
	voice_stt_mode:         Voice_STT_Mode,
	voice_model_preset:     Voice_Model_Preset,
	voice_cloud_opt_in:     bool,
	voice_cloud_provider:   string,
	voice_whisper_bin:      string,
}

Schedule_Cadence :: enum u8 {
	Daily,
	Weekdays,
	Weekly,
	Interval_Hours,
}

Voice_STT_Mode :: enum u8 {
	Local,
	Cloud,
}

Voice_Model_Preset :: enum u8 {
	Tiny_En,
	Base_En,
}

Hunt_Schedule :: struct {
	id:                  i64,
	profile_id:          i64,
	name:                string,
	cadence:             Schedule_Cadence,
	interval_hours:      int,
	weekday:             int,
	run_hour:            int,
	run_minute:          int,
	timezone_offset_min: int,
	include_stale_audit: bool,
	custom_queries:      string,
	enabled:             bool,
	last_run_at:         i64,
	next_run_at:         i64,
	last_status:         string,
	last_summary:        string,
	created_at:          string,
	updated_at:          string,
}

Schedule_Run :: struct {
	id:              i64,
	profile_id:      i64,
	schedule_id:     i64,
	started_at:      i64,
	finished_at:     i64,
	status:          string,
	sources_checked: int,
	new_roles:       int,
	new_sources:     int,
	stale_flagged:   int,
	summary:         string,
	err_msg:         string,
}

AI_Action_Log :: struct {
	id:          i64,
	profile_id:  i64,
	tool_name:   string,
	target_kind: string,
	target_id:   i64,
	summary:     string,
	status:      string,
	origin:      string,
	created_at:  string,
}

Role_Field_Patch :: struct {
	has_company:      bool,
	company:          string,
	has_title:        bool,
	title:            string,
	has_comp:         bool,
	comp_display:     string,
	has_pay_max_k:    bool,
	pay_max_k:        int,
	has_location:     bool,
	location:         string,
	has_work_mode:    bool,
	work_mode:        Work_Mode,
	has_apply_url:    bool,
	apply_url:        string,
	has_stage:        bool,
	stage:            Stage,
	has_stage_note:   bool,
	stage_note:       string,
	has_org_note:     bool,
	org_note:         string,
	has_why_fits:     bool,
	why_fits:         string,
	has_stretch_note: bool,
	stretch_note:     string,
}

Stale_Audit_Update :: struct {
	role_id:      i64,
	is_stale:     bool,
	stale_reason: string,
}

CSV_Role_Import :: struct {
	role:      Role,
	note_body: string,
}

Role_Snapshot_Entry :: struct {
	role:             Role,
	notes:            []Role_Note,
	cover_letter:     Cover_Letter,
	has_cover_letter: bool,
	offer:            Offer_Details,
	has_offer:        bool,
	vault_items:      []Offer_Vault_Item,
	prep_items:       []Prep_Item,
}

Workspace_Snapshot :: struct {
	schema_version:   int,
	exported_at:      string,
	profile:          Profile,
	resumes:          []Resume_Record,
	job_sources:      []Job_Source,
	blocklist_rules:  []Blocklist_Rule,
	taste:            Profile_Taste,
	has_taste:        bool,
	roles:            []Role_Snapshot_Entry,
	discovery_leads:  []Discovery_Lead,
	discovery_memory: []Discovery_Memory_Entry,
}

Stage_Counts :: struct {
	up_next:       int,
	applied:       int,
	interviewing:  int,
	offer:         int,
	total:         int,
	fresh_up_next: int,
}

Offer_Summary :: struct {
	role_id:      i64,
	company:      string,
	title:        string,
	base_salary:  i64,
	annual_bonus: i64,
	sign_on:      i64,
	equity:       string,
	benefits:     string,
	deadline:     string,
	work_mode:    Work_Mode,
	vault_total:  int,
	vault_shared: int,
}

default_settings :: proc(allocator := context.allocator) -> App_Settings {
	return App_Settings{
		dark_theme             = false,
		desk_vibe              = .Sunshine,
		reduced_motion         = false,
		cap_60hz               = false,
		active_profile_id      = 0,
		open_resume_folder     = true,
		quote_collapsed        = false,
		vault_mode             = strings.clone("keychain", allocator),
		ai_engine              = strings.clone("acp-claude", allocator),
		provider_mode          = strings.clone("acp", allocator),
		ai_model               = "",
		ai_thinking_level      = "",
		search_model           = "",
		search_thinking_level  = "",
		writing_model          = "",
		writing_thinking_level = "",
		custom_acp_cmd         = "",
		custom_base_url        = "",
		allow_local_endpoint   = false,
		op_secret_ref          = "",
		backup_dir             = "",
		last_backup_at         = "",
		voice_stt_mode         = .Local,
		voice_model_preset     = .Tiny_En,
		voice_cloud_opt_in     = false,
		voice_cloud_provider   = strings.clone("openai", allocator),
		voice_whisper_bin      = "",
	}
}

stage_label :: proc(s: Stage) -> string {
	switch s {
	case .Up_Next:      return "Up Next"
	case .Applied:      return "Applied"
	case .Interviewing: return "Interviewing"
	case .Offer:        return "Offer"
	}
	return "Up Next"
}

stage_from_label :: proc(label: string) -> (Stage, bool) {
	t := strings.trim_space(label)
	switch t {
	case "Up Next", "up_next":           return .Up_Next, true
	case "Applied", "applied":           return .Applied, true
	case "Interviewing", "interviewing": return .Interviewing, true
	case "Offer", "offer":               return .Offer, true
	}
	return .Up_Next, false
}

stage_order :: proc(s: Stage) -> int {
	switch s {
	case .Up_Next:      return 0
	case .Applied:      return 1
	case .Interviewing: return 2
	case .Offer:        return 3
	}
	return 0
}

fit_tier_label :: proc(t: Fit_Tier) -> string {
	switch t {
	case .Solid_Fit: return "Solid Fit"
	case .Stretch:   return "Stretch"
	}
	return "Solid Fit"
}

fit_tier_from_label :: proc(label: string) -> Fit_Tier {
	t := strings.trim_space(label)
	if t == "Stretch" || t == "stretch" {
		return .Stretch
	}
	return .Solid_Fit
}

work_mode_label :: proc(m: Work_Mode) -> string {
	switch m {
	case .Remote: return "Remote"
	case .Hybrid: return "Hybrid"
	case .Onsite: return "Onsite"
	}
	return "Remote"
}

work_mode_from_label :: proc(label: string) -> Work_Mode {
	t := strings.trim_space(label)
	switch t {
	case "Hybrid", "hybrid": return .Hybrid
	case "Onsite", "onsite": return .Onsite
	case:                    return .Remote
	}
}

feedback_label :: proc(f: Feedback_Kind) -> string {
	switch f {
	case .None: return ""
	case .Like: return "like"
	case .Pass: return "pass"
	}
	return ""
}

feedback_from_label :: proc(label: string) -> Feedback_Kind {
	t := strings.trim_space(label)
	switch t {
	case "like": return .Like
	case "pass": return .Pass
	case:        return .None
	}
}

resume_mode_label :: proc(m: Resume_Mode) -> string {
	return "paste" if m == .Paste else "file"
}

resume_mode_from_label :: proc(label: string) -> Resume_Mode {
	return .Paste if strings.trim_space(label) == "paste" else .File
}

vault_kind_label :: proc(k: Vault_Kind) -> string {
	return "file" if k == .File else "text"
}

vault_kind_from_label :: proc(label: string) -> Vault_Kind {
	return .File if strings.trim_space(label) == "file" else .Text
}

prep_kind_label :: proc(k: Prep_Kind) -> string {
	return "improvement" if k == .Improvement else "question"
}

prep_kind_from_label :: proc(label: string) -> Prep_Kind {
	return .Improvement if strings.trim_space(label) == "improvement" else .Question
}

sort_by_label :: proc(s: Sort_By) -> string {
	switch s {
	case .Best_Match:  return "Best match"
	case .Newest:      return "Newest first"
	case .Highest_Pay: return "Highest pay"
	case .Company_AZ:  return "Company A-Z"
	case .Stage:       return "Stage"
	}
	return "Best match"
}

sort_by_from_label :: proc(label: string) -> Sort_By {
	switch strings.trim_space(label) {
	case "Newest first": return .Newest
	case "Highest pay":  return .Highest_Pay
	case "Company A-Z":  return .Company_AZ
	case "Stage":        return .Stage
	case:                return .Best_Match
	}
}

offer_total_annual_cash :: proc(o: Offer_Details) -> i64 {
	b := o.base_salary if o.base_salary > 0 else 0
	n := o.annual_bonus if o.annual_bonus > 0 else 0
	return b + n
}

offer_first_year_cash :: proc(o: Offer_Details) -> i64 {
	s := o.sign_on if o.sign_on > 0 else 0
	return offer_total_annual_cash(o) + s
}

@(private="file")
parse_first_usd_amount :: proc(raw: string, allow_plain_large: bool) -> (i64, bool) {
	n := len(raw)
	i := 0
	for i < n {
		has_dollar := false
		if raw[i] == '$' {
			has_dollar = true
			i += 1
			for i < n && raw[i] == ' ' {
				i += 1
			}
		}
		if i >= n || raw[i] < '0' || raw[i] > '9' {
			if !has_dollar {
				i += 1
			}
			continue
		}
		if !has_dollar && i > 0 {
			prev := raw[i - 1]
			if (prev >= 'a' && prev <= 'z') || (prev >= 'A' && prev <= 'Z') || (prev >= '0' && prev <= '9') || prev == '.' {
				i += 1
				continue
			}
		}

		int_part: f64 = 0
		for i < n {
			c := raw[i]
			if c >= '0' && c <= '9' {
				int_part = int_part * 10 + f64(c - '0')
				i += 1
			} else if c == ',' && i + 1 < n && raw[i + 1] >= '0' && raw[i + 1] <= '9' {
				i += 1
			} else {
				break
			}
		}

		frac_part: f64 = 0
		frac_scale: f64 = 1
		frac_digits := 0
		if i < n && raw[i] == '.' && i + 1 < n && raw[i + 1] >= '0' && raw[i + 1] <= '9' {
			i += 1
			for i < n && raw[i] >= '0' && raw[i] <= '9' {
				if frac_digits < 9 {
					frac_part = frac_part * 10 + f64(raw[i] - '0')
					frac_scale *= 10
					frac_digits += 1
				}
				i += 1
			}
		}

		val := int_part + (frac_part / frac_scale)
		if i < n && raw[i] == '%' {
			i += 1
			continue
		}

		has_scale := false
		if i < n && (raw[i] == 'k' || raw[i] == 'K') {
			val *= 1000
			has_scale = true
			i += 1
		} else if i < n && (raw[i] == 'm' || raw[i] == 'M') {
			val *= 1_000_000
			has_scale = true
			i += 1
		}

		j := i
		for j < n && raw[j] == ' ' {
			j += 1
		}
		if !has_dollar && !has_scale && j < n {
			rem := strings.to_lower(raw[j:], context.temp_allocator)
			if strings.has_prefix(rem, "yr") || strings.has_prefix(rem, "year") || strings.has_prefix(rem, "mo") || strings.has_prefix(rem, "month") {
				continue
			}
		}

		if math.is_nan(val) || math.is_inf(val, 0) || val <= 0 || val > 1e12 {
			continue
		}
		amt := i64(val + 0.5)
		if amt <= 0 {
			continue
		}
		if has_dollar || has_scale || (allow_plain_large && amt >= 1000) {
			return amt, true
		}
	}
	return 0, false
}

equity_string_is_annual :: proc(raw: string) -> bool {
	lower := strings.to_lower(strings.trim_space(raw), context.temp_allocator)
	return strings.contains(lower, "/yr") ||
		strings.contains(lower, "/year") ||
		strings.contains(lower, "/ yr") ||
		strings.contains(lower, "per year") ||
		strings.contains(lower, "annually")
}

parse_annualized_equity_usd :: proc(raw: string) -> (annual_usd: i64, ok: bool) {
	trimmed := strings.trim_space(raw)
	if len(trimmed) == 0 {
		return 0, false
	}
	amt, found := parse_first_usd_amount(trimmed, true)
	if !found || amt <= 0 {
		return 0, false
	}
	if equity_string_is_annual(trimmed) {
		return amt, true
	}
	return amt / 4, true
}

parse_target_floor_usd :: proc(raw: string) -> (floor_usd: i64, ok: bool) {
	trimmed := strings.trim_space(raw)
	if len(trimmed) == 0 {
		return 0, false
	}
	amt, found := parse_first_usd_amount(trimmed, true)
	if !found || amt <= 0 {
		return 0, false
	}
	return amt, true
}

format_usd :: proc(amount: i64, allocator := context.temp_allocator) -> string {
	val := amount if amount > 0 else 0
	raw := fmt.tprintf("%d", val)
	n := len(raw)
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, n + n / 3 + 2, allocator)
	strings.write_byte(&sb, '$')
	for i in 0 ..< n {
		if i > 0 && (n - i) % 3 == 0 {
			strings.write_byte(&sb, ',')
		}
		strings.write_byte(&sb, raw[i])
	}
	return strings.to_string(sb)
}

@(private="file")
upper_ascii_rune :: proc(r: rune) -> rune {
	if r >= 'a' && r <= 'z' {
		return r - 32
	}
	return r
}

make_monogram :: proc(display_name: string, allocator := context.allocator) -> string {
	trimmed := strings.trim_space(display_name)
	if len(trimmed) == 0 {
		return strings.clone("WA", allocator)
	}
	parts := strings.fields(trimmed, context.temp_allocator)
	if len(parts) == 0 {
		return strings.clone("WA", allocator)
	}
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, 8, allocator)
	if len(parts) >= 2 {
		r1, _ := utf8.decode_rune_in_string(parts[0])
		r2, _ := utf8.decode_rune_in_string(parts[len(parts) - 1])
		strings.write_rune(&sb, upper_ascii_rune(r1))
		strings.write_rune(&sb, upper_ascii_rune(r2))
	} else {
		w := parts[0]
		r1, sz1 := utf8.decode_rune_in_string(w)
		strings.write_rune(&sb, upper_ascii_rune(r1))
		if sz1 < len(w) {
			r2, _ := utf8.decode_rune_in_string(w[sz1:])
			strings.write_rune(&sb, upper_ascii_rune(r2))
		}
	}
	return strings.to_string(sb)
}

@(private="file")
free_str :: proc(s: ^string, alloc: mem.Allocator) {
	if len(s^) > 0 {
		delete(s^, alloc)
		s^ = ""
	}
}

destroy_profile :: proc(p: ^Profile, alloc := context.allocator) {
	if p == nil { return }
	free_str(&p.slug, alloc)
	free_str(&p.display_name, alloc)
	free_str(&p.first_name, alloc)
	free_str(&p.email, alloc)
	free_str(&p.monogram, alloc)
	free_str(&p.subtitle, alloc)
	free_str(&p.agent_instructions, alloc)
	free_str(&p.target_role, alloc)
	free_str(&p.target_location, alloc)
	free_str(&p.target_min_comp, alloc)
	free_str(&p.base_cover_letter_path, alloc)
	free_str(&p.created_at, alloc)
	free_str(&p.updated_at, alloc)
}

destroy_role :: proc(r: ^Role, alloc := context.allocator) {
	if r == nil { return }
	free_str(&r.slug, alloc)
	free_str(&r.company, alloc)
	free_str(&r.title, alloc)
	free_str(&r.comp_display, alloc)
	free_str(&r.location, alloc)
	free_str(&r.age_label, alloc)
	free_str(&r.stage_note, alloc)
	free_str(&r.source, alloc)
	free_str(&r.org_note, alloc)
	free_str(&r.apply_url, alloc)
	free_str(&r.why_fits, alloc)
	free_str(&r.vibe_source, alloc)
	free_str(&r.vibe_text, alloc)
	free_str(&r.stretch_note, alloc)
	free_str(&r.full_jd_mandate, alloc)
	free_str(&r.full_jd_responsibilities, alloc)
	free_str(&r.full_jd_requirements, alloc)
	free_str(&r.full_jd_benefits, alloc)
	free_str(&r.last_checked_at, alloc)
	free_str(&r.stale_reason, alloc)
	free_str(&r.created_at, alloc)
	free_str(&r.updated_at, alloc)
}

destroy_role_note :: proc(n: ^Role_Note, alloc := context.allocator) {
	if n == nil { return }
	free_str(&n.body, alloc)
	free_str(&n.created_at, alloc)
	free_str(&n.updated_at, alloc)
}

destroy_offer_details :: proc(o: ^Offer_Details, alloc := context.allocator) {
	if o == nil { return }
	free_str(&o.equity, alloc)
	free_str(&o.deadline, alloc)
	free_str(&o.benefits, alloc)
	free_str(&o.notes, alloc)
	free_str(&o.updated_at, alloc)
}

destroy_offer_vault_item :: proc(v: ^Offer_Vault_Item, alloc := context.allocator) {
	if v == nil { return }
	free_str(&v.title, alloc)
	free_str(&v.category, alloc)
	free_str(&v.meta, alloc)
	free_str(&v.file_path, alloc)
	free_str(&v.content, alloc)
	free_str(&v.created_at, alloc)
}

destroy_resume_record :: proc(r: ^Resume_Record, alloc := context.allocator) {
	if r == nil { return }
	free_str(&r.label, alloc)
	free_str(&r.file_path, alloc)
	free_str(&r.body_text, alloc)
	free_str(&r.updated_at, alloc)
}

destroy_cover_letter :: proc(c: ^Cover_Letter, alloc := context.allocator) {
	if c == nil { return }
	free_str(&c.body, alloc)
	free_str(&c.file_path, alloc)
	free_str(&c.updated_at, alloc)
}

destroy_prep_item :: proc(p: ^Prep_Item, alloc := context.allocator) {
	if p == nil { return }
	free_str(&p.prompt, alloc)
	free_str(&p.hint, alloc)
	free_str(&p.user_notes, alloc)
	free_str(&p.source, alloc)
}

destroy_settings :: proc(s: ^App_Settings, alloc := context.allocator) {
	if s == nil { return }
	free_str(&s.vault_mode, alloc)
	free_str(&s.ai_engine, alloc)
	free_str(&s.provider_mode, alloc)
	free_str(&s.ai_model, alloc)
	free_str(&s.ai_thinking_level, alloc)
	free_str(&s.search_model, alloc)
	free_str(&s.search_thinking_level, alloc)
	free_str(&s.writing_model, alloc)
	free_str(&s.writing_thinking_level, alloc)
	free_str(&s.custom_acp_cmd, alloc)
	free_str(&s.custom_base_url, alloc)
	free_str(&s.op_secret_ref, alloc)
	free_str(&s.backup_dir, alloc)
	free_str(&s.last_backup_at, alloc)
	free_str(&s.voice_cloud_provider, alloc)
	free_str(&s.voice_whisper_bin, alloc)
}

schedule_cadence_label :: proc(c: Schedule_Cadence) -> string {
	switch c {
	case .Daily:          return "daily"
	case .Weekdays:       return "weekdays"
	case .Weekly:         return "weekly"
	case .Interval_Hours: return "interval_hours"
	}
	return "daily"
}

schedule_cadence_from_label :: proc(label: string) -> (Schedule_Cadence, bool) {
	t := strings.to_lower(strings.trim_space(label), context.temp_allocator)
	switch t {
	case "daily":                          return .Daily, true
	case "weekdays", "weekday":            return .Weekdays, true
	case "weekly":                         return .Weekly, true
	case "interval_hours", "interval":     return .Interval_Hours, true
	}
	return .Daily, false
}

desk_vibe_label :: proc(v: Desk_Vibe) -> string {
	return "quiet_linen" if v == .Quiet_Linen else "sunshine"
}

desk_vibe_from_label :: proc(label: string) -> Desk_Vibe {
	t := strings.to_lower(strings.trim_space(label), context.temp_allocator)
	if t == "quiet_linen" || t == "quiet-linen" || t == "linen" {
		return .Quiet_Linen
	}
	return .Sunshine
}

voice_stt_mode_label :: proc(m: Voice_STT_Mode) -> string {
	return "cloud" if m == .Cloud else "local"
}

voice_stt_mode_from_label :: proc(label: string) -> Voice_STT_Mode {
	if strings.to_lower(strings.trim_space(label), context.temp_allocator) == "cloud" {
		return .Cloud
	}
	return .Local
}

voice_model_preset_label :: proc(p: Voice_Model_Preset) -> string {
	return "base.en" if p == .Base_En else "tiny.en"
}

voice_model_preset_from_label :: proc(label: string) -> Voice_Model_Preset {
	t := strings.to_lower(strings.trim_space(label), context.temp_allocator)
	if t == "base.en" || t == "base" {
		return .Base_En
	}
	return .Tiny_En
}

destroy_hunt_schedule :: proc(sc: ^Hunt_Schedule, alloc := context.allocator) {
	if sc == nil { return }
	free_str(&sc.name, alloc)
	free_str(&sc.custom_queries, alloc)
	free_str(&sc.last_status, alloc)
	free_str(&sc.last_summary, alloc)
	free_str(&sc.created_at, alloc)
	free_str(&sc.updated_at, alloc)
}

destroy_schedule_run :: proc(sr: ^Schedule_Run, alloc := context.allocator) {
	if sr == nil { return }
	free_str(&sr.status, alloc)
	free_str(&sr.summary, alloc)
	free_str(&sr.err_msg, alloc)
}

destroy_ai_action_log :: proc(entry: ^AI_Action_Log, alloc := context.allocator) {
	if entry == nil { return }
	free_str(&entry.tool_name, alloc)
	free_str(&entry.target_kind, alloc)
	free_str(&entry.summary, alloc)
	free_str(&entry.status, alloc)
	free_str(&entry.origin, alloc)
	free_str(&entry.created_at, alloc)
}

destroy_csv_role_import :: proc(c: ^CSV_Role_Import, alloc := context.allocator) {
	if c == nil { return }
	destroy_role(&c.role, alloc)
	free_str(&c.note_body, alloc)
}

destroy_role_snapshot_entry :: proc(e: ^Role_Snapshot_Entry, alloc := context.allocator) {
	if e == nil { return }
	destroy_role(&e.role, alloc)
	for i in 0 ..< len(e.notes) {
		destroy_role_note(&e.notes[i], alloc)
	}
	if len(e.notes) > 0 { delete(e.notes, alloc) }
	e.notes = nil
	if e.has_cover_letter {
		destroy_cover_letter(&e.cover_letter, alloc)
	}
	if e.has_offer {
		destroy_offer_details(&e.offer, alloc)
	}
	for i in 0 ..< len(e.vault_items) {
		destroy_offer_vault_item(&e.vault_items[i], alloc)
	}
	if len(e.vault_items) > 0 { delete(e.vault_items, alloc) }
	e.vault_items = nil
	for i in 0 ..< len(e.prep_items) {
		destroy_prep_item(&e.prep_items[i], alloc)
	}
	if len(e.prep_items) > 0 { delete(e.prep_items, alloc) }
	e.prep_items = nil
}

destroy_workspace_snapshot :: proc(snap: ^Workspace_Snapshot, alloc := context.allocator) {
	if snap == nil { return }
	free_str(&snap.exported_at, alloc)
	destroy_profile(&snap.profile, alloc)
	for i in 0 ..< len(snap.resumes) {
		destroy_resume_record(&snap.resumes[i], alloc)
	}
	if len(snap.resumes) > 0 { delete(snap.resumes, alloc) }
	snap.resumes = nil
	for i in 0 ..< len(snap.job_sources) {
		destroy_job_source(&snap.job_sources[i], alloc)
	}
	if len(snap.job_sources) > 0 { delete(snap.job_sources, alloc) }
	snap.job_sources = nil
	for i in 0 ..< len(snap.blocklist_rules) {
		destroy_blocklist_rule(&snap.blocklist_rules[i], alloc)
	}
	if len(snap.blocklist_rules) > 0 { delete(snap.blocklist_rules, alloc) }
	snap.blocklist_rules = nil
	if snap.has_taste {
		destroy_profile_taste(&snap.taste, alloc)
	}
	for i in 0 ..< len(snap.roles) {
		destroy_role_snapshot_entry(&snap.roles[i], alloc)
	}
	if len(snap.roles) > 0 { delete(snap.roles, alloc) }
	snap.roles = nil
	for i in 0 ..< len(snap.discovery_leads) {
		destroy_discovery_lead(&snap.discovery_leads[i], alloc)
	}
	if len(snap.discovery_leads) > 0 { delete(snap.discovery_leads, alloc) }
	snap.discovery_leads = nil
	for i in 0 ..< len(snap.discovery_memory) {
		destroy_discovery_memory_entry(&snap.discovery_memory[i], alloc)
	}
	if len(snap.discovery_memory) > 0 { delete(snap.discovery_memory, alloc) }
	snap.discovery_memory = nil
}

destroy_offer_summary :: proc(s: ^Offer_Summary, alloc := context.allocator) {
	if s == nil { return }
	free_str(&s.company, alloc)
	free_str(&s.title, alloc)
	free_str(&s.equity, alloc)
	free_str(&s.benefits, alloc)
	free_str(&s.deadline, alloc)
}

job_source_kind_label :: proc(k: Job_Source_Kind) -> string {
	switch k {
	case .Ashby:           return "ashby"
	case .Greenhouse:      return "greenhouse"
	case .Lever:           return "lever"
	case .SmartRecruiters: return "smartrecruiters"
	case .Workable:        return "workable"
	case .Recruitee:       return "recruitee"
	case .Pinpoint:        return "pinpoint"
	case .HN_Algolia:      return "hn_algolia"
	case .Careers_URL:     return "careers_url"
	case .RSS_Blog:        return "rss_blog"
	}
	return "ashby"
}

job_source_kind_from_label :: proc(label: string) -> Job_Source_Kind {
	t := strings.to_lower(strings.trim_space(label), context.temp_allocator)
	switch t {
	case "greenhouse":              return .Greenhouse
	case "lever":                   return .Lever
	case "smartrecruiters":         return .SmartRecruiters
	case "workable":                return .Workable
	case "recruitee":               return .Recruitee
	case "pinpoint":                return .Pinpoint
	case "hn_algolia", "hn":        return .HN_Algolia
	case "careers_url", "careers":  return .Careers_URL
	case "rss_blog", "rss", "blog": return .RSS_Blog
	case:                           return .Ashby
	}
}

discovery_memory_status_label :: proc(st: Discovery_Memory_Status) -> string {
	switch st {
	case .Rejected:       return "rejected"
	case .Held_Reach:     return "held_reach"
	case .Held_Runner_Up: return "held_runner_up"
	case .Closed:         return "closed"
	}
	return "rejected"
}

discovery_memory_status_from_label :: proc(label: string) -> (Discovery_Memory_Status, bool) {
	t := strings.to_lower(strings.trim_space(label), context.temp_allocator)
	switch t {
	case "rejected":       return .Rejected, true
	case "held_reach":     return .Held_Reach, true
	case "held_runner_up": return .Held_Runner_Up, true
	case "closed":         return .Closed, true
	}
	return .Rejected, false
}

destroy_discovery_lead :: proc(l: ^Discovery_Lead, alloc := context.allocator) {
	if l == nil { return }
	free_str(&l.lead_key, alloc)
	free_str(&l.channel, alloc)
	free_str(&l.source, alloc)
	free_str(&l.title, alloc)
	free_str(&l.url, alloc)
	free_str(&l.summary, alloc)
	free_str(&l.companies_mentioned, alloc)
	free_str(&l.checked_at, alloc)
}

destroy_discovery_memory_entry :: proc(e: ^Discovery_Memory_Entry, alloc := context.allocator) {
	if e == nil { return }
	free_str(&e.canonical_key, alloc)
	free_str(&e.company, alloc)
	free_str(&e.title, alloc)
	free_str(&e.url, alloc)
	free_str(&e.reason, alloc)
	free_str(&e.recheck_after, alloc)
	free_str(&e.evaluated_at, alloc)
	free_str(&e.created_at, alloc)
}

destroy_job_source :: proc(js: ^Job_Source, alloc := context.allocator) {
	if js == nil { return }
	free_str(&js.slug_or_url, alloc)
	free_str(&js.label, alloc)
	free_str(&js.last_checked_at, alloc)
	free_str(&js.last_error, alloc)
	free_str(&js.created_at, alloc)
}

blocklist_scope_label :: proc(sc: Blocklist_Scope) -> string {
	switch sc {
	case .Any:     return "any"
	case .Company: return "company"
	case .Domain:  return "domain"
	case .Title:   return "title"
	}
	return "any"
}

blocklist_scope_from_label :: proc(label: string) -> (Blocklist_Scope, bool) {
	t := strings.to_lower(strings.trim_space(label), context.temp_allocator)
	switch t {
	case "any", "all", "":  return .Any, true
	case "company", "org":  return .Company, true
	case "domain", "host":  return .Domain, true
	case "title", "role":   return .Title, true
	}
	return .Any, false
}

destroy_blocklist_rule :: proc(br: ^Blocklist_Rule, alloc := context.allocator) {
	if br == nil { return }
	free_str(&br.pattern, alloc)
	free_str(&br.note, alloc)
	free_str(&br.created_at, alloc)
}

destroy_profile_taste :: proc(pt: ^Profile_Taste, alloc := context.allocator) {
	if pt == nil { return }
	free_str(&pt.target_titles, alloc)
	free_str(&pt.target_keywords, alloc)
	free_str(&pt.avoid_keywords, alloc)
	free_str(&pt.preferred_industries, alloc)
	free_str(&pt.avoided_industries, alloc)
	free_str(&pt.learned_boosts, alloc)
	free_str(&pt.learned_penalties, alloc)
	free_str(&pt.resume_hash, alloc)
	free_str(&pt.updated_at, alloc)
}

destroy_feedback_signal :: proc(fs: ^Feedback_Signal, alloc := context.allocator) {
	if fs == nil { return }
	free_str(&fs.company, alloc)
	free_str(&fs.title, alloc)
	free_str(&fs.source, alloc)
	free_str(&fs.location, alloc)
	free_str(&fs.why_fits, alloc)
	free_str(&fs.reason, alloc)
}

@(private="file")
is_tracking_query_param :: proc(key: string) -> bool {
	lower := strings.to_lower(key, context.temp_allocator)
	if strings.has_prefix(lower, "utm_") {
		return true
	}
	switch lower {
	case "ref", "gh_src", "fbclid", "gclid", "mc_cid", "mc_eid":
		return true
	}
	return false
}

canonicalize_job_url :: proc(raw_url: string, allocator := context.temp_allocator) -> string {
	trimmed := strings.trim_space(raw_url)
	if len(trimmed) == 0 {
		return ""
	}
	if frag_idx := strings.index_byte(trimmed, '#'); frag_idx >= 0 {
		trimmed = trimmed[:frag_idx]
	}
	scheme_sep := strings.index(trimmed, "://")
	if scheme_sep <= 0 {
		return strings.clone(strings.trim_right(trimmed, "/"), allocator)
	}
	scheme := strings.to_lower(trimmed[:scheme_sep], context.temp_allocator)
	rest := trimmed[scheme_sep + 3:]

	query := ""
	if q_idx := strings.index_byte(rest, '?'); q_idx >= 0 {
		query = rest[q_idx + 1:]
		rest = rest[:q_idx]
	}

	host := rest
	path := ""
	if slash_idx := strings.index_byte(rest, '/'); slash_idx >= 0 {
		host = rest[:slash_idx]
		path = rest[slash_idx:]
	}
	host_lower := strings.to_lower(host, context.temp_allocator)
	clean_path := strings.trim_right(path, "/")

	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(trimmed) + 4, allocator)
	strings.write_string(&sb, scheme)
	strings.write_string(&sb, "://")
	strings.write_string(&sb, host_lower)
	strings.write_string(&sb, clean_path)

	if len(query) > 0 {
		pairs := strings.split(query, "&", context.temp_allocator)
		wrote_q := false
		for pair in pairs {
			if len(pair) == 0 {
				continue
			}
			key := pair
			if eq := strings.index_byte(pair, '='); eq >= 0 {
				key = pair[:eq]
			}
			if is_tracking_query_param(key) {
				continue
			}
			strings.write_byte(&sb, '&' if wrote_q else '?')
			strings.write_string(&sb, pair)
			wrote_q = true
		}
	}
	return strings.to_string(sb)
}
