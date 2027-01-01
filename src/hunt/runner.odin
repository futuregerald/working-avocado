package hunt

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:thread"
import "../model"

MAX_DISCOVERED_SOURCES_PER_HUNT :: 32

Runner_Status :: enum u8 {
	Idle,
	Hunting,
	Fetching_JD,
	Researching_Prep,
	Auditing_Links,
	Importing_URL,
}

Source_Run_Outcome :: struct {
	source_id:     i64,
	err_msg:       string,
	posting_count: int,
}

Hunt_Batch_Result :: struct {
	profile_id:         i64,
	schedule_id:        i64,
	roles:              []model.Role,
	discovered_sources: []model.Job_Source,
	source_outcomes:    []Source_Run_Outcome,
	checked_count:      int,
	err_msg:            string,
}

JD_Fetch_Outcome :: struct {
	profile_id:         i64,
	role_id:            i64,
	ok:                 bool,
	jd:                 Extracted_JD,
	discovered_sources: []model.Job_Source,
	err_msg:            string,
}

URL_Import_Outcome :: struct {
	profile_id:         i64,
	ok:                 bool,
	role:               Discovered_Role,
	discovered_sources: []model.Job_Source,
	err_msg:            string,
}

destroy_url_import_outcome :: proc(o: ^URL_Import_Outcome, alloc := context.allocator) {
	if o == nil {
		return
	}
	destroy_discovered_role(&o.role, alloc)
	for i in 0 ..< len(o.discovered_sources) {
		model.destroy_job_source(&o.discovered_sources[i], alloc)
	}
	delete(o.discovered_sources, alloc)
	if len(o.err_msg) > 0 {
		delete(o.err_msg, alloc)
	}
	o^ = {}
}

destroy_hunt_batch_result :: proc(b: ^Hunt_Batch_Result, alloc := context.allocator) {
	if b == nil {
		return
	}
	for i in 0 ..< len(b.roles) {
		model.destroy_role(&b.roles[i], alloc)
	}
	delete(b.roles, alloc)
	for i in 0 ..< len(b.discovered_sources) {
		model.destroy_job_source(&b.discovered_sources[i], alloc)
	}
	delete(b.discovered_sources, alloc)
	for i in 0 ..< len(b.source_outcomes) {
		if len(b.source_outcomes[i].err_msg) > 0 {
			delete(b.source_outcomes[i].err_msg, alloc)
		}
	}
	delete(b.source_outcomes, alloc)
	if len(b.err_msg) > 0 {
		delete(b.err_msg, alloc)
	}
	b^ = {}
}

destroy_jd_fetch_outcome :: proc(o: ^JD_Fetch_Outcome, alloc := context.allocator) {
	if o == nil {
		return
	}
	destroy_extracted_jd(&o.jd, alloc)
	for i in 0 ..< len(o.discovered_sources) {
		model.destroy_job_source(&o.discovered_sources[i], alloc)
	}
	delete(o.discovered_sources, alloc)
	if len(o.err_msg) > 0 {
		delete(o.err_msg, alloc)
	}
	o^ = {}
}

@(private="file")
Streamed_Hunt_Role :: struct {
	profile_id: i64,
	generation: u64,
	role:       model.Role,
}

Async_Runner :: struct {
	mu:                    sync.Mutex,
	worker:                ^thread.Thread,
	generation:            u64,
	status:                Runner_Status,
	cancel_flag:           bool,
	audit_checked:         int,
	audit_total:           int,
	wake_cb:               proc(user: rawptr),
	wake_user:             rawptr,
	streamed_roles:        [dynamic]Streamed_Hunt_Role,
	has_hunt_result:       bool,
	hunt_result:           Hunt_Batch_Result,
	has_jd_result:         bool,
	jd_result:             JD_Fetch_Outcome,
	has_prep_result:       bool,
	prep_result:           Prep_Research_Outcome,
	has_audit_result:      bool,
	audit_result:          Stale_Audit_Outcome,
	has_url_import_result: bool,
	url_import_result:     URL_Import_Outcome,
	allocator:             mem.Allocator,
}

@(private="file")
Job_Kind :: enum u8 {
	Hunt,
	Fetch_JD,
	Prep_Research,
	Audit_Links,
	Import_URL,
}

@(private="file")
Runner_Job :: struct {
	runner:           ^Async_Runner,
	kind:             Job_Kind,
	generation:       u64,
	profile_id:       i64,
	schedule_id:      i64,
	role_id:          i64,
	profile_subtitle: string,
	resume_text:      string,
	taste:            model.Profile_Taste,
	sources:          []model.Job_Source,
	blocklist:        []model.Blocklist_Rule,
	custom_queries:   []string,
	existing_urls:    []string,
	existing_keys:    []string,
	suppressed_urls:  []string,
	suppressed_keys:  []string,
	raw_url:          string,
	prep_role:        model.Role,
	prep_notes:       []model.Role_Note,
	audit_roles:      []model.Role,
	opts:             Fetch_Options,
	allocator:        mem.Allocator,
}

@(private="file")
clone_taste :: proc(t: model.Profile_Taste, alloc: mem.Allocator) -> model.Profile_Taste {
	return model.Profile_Taste{
		profile_id           = t.profile_id,
		target_titles        = strings.clone(t.target_titles, alloc) if len(t.target_titles) > 0 else "",
		target_keywords      = strings.clone(t.target_keywords, alloc) if len(t.target_keywords) > 0 else "",
		avoid_keywords       = strings.clone(t.avoid_keywords, alloc) if len(t.avoid_keywords) > 0 else "",
		preferred_industries = strings.clone(t.preferred_industries, alloc) if len(t.preferred_industries) > 0 else "",
		avoided_industries   = strings.clone(t.avoided_industries, alloc) if len(t.avoided_industries) > 0 else "",
		preferred_work_mode  = t.preferred_work_mode,
		min_comp_k           = t.min_comp_k,
		learned_boosts       = strings.clone(t.learned_boosts, alloc) if len(t.learned_boosts) > 0 else "",
		learned_penalties    = strings.clone(t.learned_penalties, alloc) if len(t.learned_penalties) > 0 else "",
		resume_hash          = strings.clone(t.resume_hash, alloc) if len(t.resume_hash) > 0 else "",
		updated_at           = strings.clone(t.updated_at, alloc) if len(t.updated_at) > 0 else "",
	}
}

@(private="file")
clone_job_sources :: proc(srcs: []model.Job_Source, alloc: mem.Allocator) -> []model.Job_Source {
	if len(srcs) == 0 {
		return nil
	}
	out := make([]model.Job_Source, len(srcs), alloc)
	for s, i in srcs {
		out[i] = model.Job_Source{
			id                 = s.id,
			profile_id         = s.profile_id,
			kind               = s.kind,
			slug_or_url        = strings.clone(s.slug_or_url, alloc) if len(s.slug_or_url) > 0 else "",
			label              = strings.clone(s.label, alloc) if len(s.label) > 0 else "",
			enabled            = s.enabled,
			auto_discovered    = s.auto_discovered,
			last_checked_at    = strings.clone(s.last_checked_at, alloc) if len(s.last_checked_at) > 0 else "",
			last_error         = strings.clone(s.last_error, alloc) if len(s.last_error) > 0 else "",
			last_posting_count = s.last_posting_count,
			created_at         = strings.clone(s.created_at, alloc) if len(s.created_at) > 0 else "",
		}
	}
	return out
}

@(private="file")
clone_string_slice :: proc(items: []string, alloc: mem.Allocator) -> []string {
	if len(items) == 0 {
		return nil
	}
	out := make([]string, len(items), alloc)
	for s, i in items {
		out[i] = strings.clone(s, alloc) if len(s) > 0 else ""
	}
	return out
}

@(private="file")
clone_blocklist_rules :: proc(rules: []model.Blocklist_Rule, alloc: mem.Allocator) -> []model.Blocklist_Rule {
	if len(rules) == 0 {
		return nil
	}
	out := make([]model.Blocklist_Rule, len(rules), alloc)
	for br, i in rules {
		out[i] = model.Blocklist_Rule{
			id         = br.id,
			profile_id = br.profile_id,
			scope      = br.scope,
			pattern    = strings.clone(br.pattern, alloc) if len(br.pattern) > 0 else "",
			note       = strings.clone(br.note, alloc) if len(br.note) > 0 else "",
			enabled    = br.enabled,
			created_at = strings.clone(br.created_at, alloc) if len(br.created_at) > 0 else "",
		}
	}
	return out
}

@(private="file")
destroy_runner_job :: proc(job: ^Runner_Job) {
	if job == nil {
		return
	}
	alloc := job.allocator
	if len(job.profile_subtitle) > 0 { delete(job.profile_subtitle, alloc) }
	if len(job.resume_text) > 0 { delete(job.resume_text, alloc) }
	model.destroy_profile_taste(&job.taste, alloc)
	for i in 0 ..< len(job.sources) {
		model.destroy_job_source(&job.sources[i], alloc)
	}
	delete(job.sources, alloc)
	for i in 0 ..< len(job.blocklist) {
		model.destroy_blocklist_rule(&job.blocklist[i], alloc)
	}
	delete(job.blocklist, alloc)
	for s in job.custom_queries { if len(s) > 0 { delete(s, alloc) } }
	delete(job.custom_queries, alloc)
	for s in job.existing_urls { if len(s) > 0 { delete(s, alloc) } }
	delete(job.existing_urls, alloc)
	for s in job.existing_keys { if len(s) > 0 { delete(s, alloc) } }
	delete(job.existing_keys, alloc)
	for s in job.suppressed_urls { if len(s) > 0 { delete(s, alloc) } }
	delete(job.suppressed_urls, alloc)
	for s in job.suppressed_keys { if len(s) > 0 { delete(s, alloc) } }
	delete(job.suppressed_keys, alloc)
	if len(job.raw_url) > 0 { delete(job.raw_url, alloc) }
	model.destroy_role(&job.prep_role, alloc)
	for i in 0 ..< len(job.prep_notes) {
		model.destroy_role_note(&job.prep_notes[i], alloc)
	}
	delete(job.prep_notes, alloc)
	for i in 0 ..< len(job.audit_roles) {
		model.destroy_role(&job.audit_roles[i], alloc)
	}
	delete(job.audit_roles, alloc)
	free(job, alloc)
}

@(private="file")
clone_role_shallow :: proc(r: model.Role, alloc: mem.Allocator) -> model.Role {
	return model.Role{
		id                       = r.id,
		profile_id               = r.profile_id,
		company                  = strings.clone(r.company, alloc) if len(r.company) > 0 else "",
		title                    = strings.clone(r.title, alloc) if len(r.title) > 0 else "",
		apply_url                = strings.clone(r.apply_url, alloc) if len(r.apply_url) > 0 else "",
		why_fits                 = strings.clone(r.why_fits, alloc) if len(r.why_fits) > 0 else "",
		stretch_note             = strings.clone(r.stretch_note, alloc) if len(r.stretch_note) > 0 else "",
		full_jd_mandate          = strings.clone(r.full_jd_mandate, alloc) if len(r.full_jd_mandate) > 0 else "",
		full_jd_responsibilities = strings.clone(r.full_jd_responsibilities, alloc) if len(r.full_jd_responsibilities) > 0 else "",
		full_jd_requirements     = strings.clone(r.full_jd_requirements, alloc) if len(r.full_jd_requirements) > 0 else "",
		is_archived              = r.is_archived,
	}
}

@(private="file")
clone_opted_in_notes :: proc(notes: []model.Role_Note, alloc: mem.Allocator) -> []model.Role_Note {
	if len(notes) == 0 {
		return nil
	}
	out := make([dynamic]model.Role_Note, 0, len(notes), alloc)
	for n in notes {
		if !n.ai_learn || len(strings.trim_space(n.body)) == 0 {
			continue
		}
		append(&out, model.Role_Note{
			id       = n.id,
			role_id  = n.role_id,
			body     = strings.clone(n.body, alloc),
			ai_learn = true,
		})
	}
	return out[:]
}

@(private="file")
clone_role_full :: proc(r: model.Role, alloc: mem.Allocator) -> model.Role {
	return model.Role{
		id                       = r.id,
		profile_id               = r.profile_id,
		slug                     = strings.clone(r.slug, alloc) if len(r.slug) > 0 else "",
		company                  = strings.clone(r.company, alloc) if len(r.company) > 0 else "",
		title                    = strings.clone(r.title, alloc) if len(r.title) > 0 else "",
		comp_display             = strings.clone(r.comp_display, alloc) if len(r.comp_display) > 0 else "",
		pay_max_k                = r.pay_max_k,
		location                 = strings.clone(r.location, alloc) if len(r.location) > 0 else "",
		work_mode                = r.work_mode,
		fit_score                = r.fit_score,
		fit_tier                 = r.fit_tier,
		age_label                = strings.clone(r.age_label, alloc) if len(r.age_label) > 0 else "",
		age_days                 = r.age_days,
		stage                    = r.stage,
		stage_note               = strings.clone(r.stage_note, alloc) if len(r.stage_note) > 0 else "",
		source                   = strings.clone(r.source, alloc) if len(r.source) > 0 else "",
		org_note                 = strings.clone(r.org_note, alloc) if len(r.org_note) > 0 else "",
		apply_url                = strings.clone(r.apply_url, alloc) if len(r.apply_url) > 0 else "",
		why_fits                 = strings.clone(r.why_fits, alloc) if len(r.why_fits) > 0 else "",
		vibe_source              = strings.clone(r.vibe_source, alloc) if len(r.vibe_source) > 0 else "",
		vibe_text                = strings.clone(r.vibe_text, alloc) if len(r.vibe_text) > 0 else "",
		stretch_note             = strings.clone(r.stretch_note, alloc) if len(r.stretch_note) > 0 else "",
		full_jd_mandate          = strings.clone(r.full_jd_mandate, alloc) if len(r.full_jd_mandate) > 0 else "",
		full_jd_responsibilities = strings.clone(r.full_jd_responsibilities, alloc) if len(r.full_jd_responsibilities) > 0 else "",
		full_jd_requirements     = strings.clone(r.full_jd_requirements, alloc) if len(r.full_jd_requirements) > 0 else "",
		full_jd_benefits         = strings.clone(r.full_jd_benefits, alloc) if len(r.full_jd_benefits) > 0 else "",
		feedback                 = r.feedback,
		is_new                   = r.is_new,
		sort_order               = r.sort_order,
		is_stale                 = r.is_stale,
		last_checked_at          = strings.clone(r.last_checked_at, alloc) if len(r.last_checked_at) > 0 else "",
		stale_reason             = strings.clone(r.stale_reason, alloc) if len(r.stale_reason) > 0 else "",
		is_archived              = r.is_archived,
		created_at               = strings.clone(r.created_at, alloc) if len(r.created_at) > 0 else "",
		updated_at               = strings.clone(r.updated_at, alloc) if len(r.updated_at) > 0 else "",
	}
}

@(private="file")
clear_streamed_roles_locked :: proc(r: ^Async_Runner) {
	for i in 0 ..< len(r.streamed_roles) {
		model.destroy_role(&r.streamed_roles[i].role, r.allocator)
	}
	clear(&r.streamed_roles)
}

runner_init :: proc(r: ^Async_Runner, allocator := context.allocator) {
	if r == nil {
		return
	}
	r^ = Async_Runner{
		status         = .Idle,
		streamed_roles = make([dynamic]Streamed_Hunt_Role, 0, 16, allocator),
		allocator      = allocator,
	}
}

runner_set_wake :: proc(r: ^Async_Runner, cb: proc(user: rawptr), user: rawptr = nil) {
	if r == nil {
		return
	}
	sync.mutex_lock(&r.mu)
	r.wake_cb = cb
	r.wake_user = user
	sync.mutex_unlock(&r.mu)
}

@(private="file")
join_runner_worker :: proc(r: ^Async_Runner) {
	sync.mutex_lock(&r.mu)
	w := r.worker
	r.worker = nil
	sync.mutex_unlock(&r.mu)
	if w != nil {
		thread.join(w)
		thread.destroy(w)
	}
}

runner_cancel :: proc(r: ^Async_Runner) {
	if r == nil {
		return
	}
	sync.atomic_store(&r.cancel_flag, true)
	sync.mutex_lock(&r.mu)
	r.generation += 1
	r.status = .Idle
	clear_streamed_roles_locked(r)
	sync.mutex_unlock(&r.mu)
}

runner_status :: proc(r: ^Async_Runner) -> Runner_Status {
	if r == nil {
		return .Idle
	}
	sync.mutex_lock(&r.mu)
	st := r.status
	sync.mutex_unlock(&r.mu)
	return st
}

runner_destroy :: proc(r: ^Async_Runner) {
	if r == nil {
		return
	}
	sync.atomic_store(&r.cancel_flag, true)
	sync.mutex_lock(&r.mu)
	r.wake_cb = nil
	r.wake_user = nil
	r.generation += 1
	sync.mutex_unlock(&r.mu)

	join_runner_worker(r)

	sync.mutex_lock(&r.mu)
	alloc := r.allocator
	clear_streamed_roles_locked(r)
	delete(r.streamed_roles)
	r.streamed_roles = nil
	if r.has_hunt_result {
		destroy_hunt_batch_result(&r.hunt_result, alloc)
		r.has_hunt_result = false
	}
	if r.has_jd_result {
		destroy_jd_fetch_outcome(&r.jd_result, alloc)
		r.has_jd_result = false
	}
	if r.has_prep_result {
		destroy_prep_research_outcome(&r.prep_result, alloc)
		r.has_prep_result = false
	}
	if r.has_audit_result {
		destroy_stale_audit_outcome(&r.audit_result, alloc)
		r.has_audit_result = false
	}
	if r.has_url_import_result {
		destroy_url_import_outcome(&r.url_import_result, alloc)
		r.has_url_import_result = false
	}
	r.status = .Idle
	sync.mutex_unlock(&r.mu)
}

run_hunt_sync :: proc(
	profile_id: i64,
	profile_subtitle: string,
	resume_text: string,
	taste: model.Profile_Taste,
	sources: []model.Job_Source,
	custom_queries: []string,
	existing_urls: []string,
	existing_keys: []string,
	opts: Fetch_Options,
	schedule_id: i64 = 0,
	allocator := context.allocator,
	blocklist: []model.Blocklist_Rule = nil,
	on_role_cb: proc(user: rawptr, role: model.Role) = nil,
	on_role_user: rawptr = nil,
	suppressed_urls: []string = nil,
	suppressed_keys: []string = nil,
) -> Hunt_Batch_Result {
	alloc := allocator

	seen_urls := make(map[string]bool, len(existing_urls) + len(suppressed_urls) + 32, context.temp_allocator)
	for u in existing_urls {
		cu := canonicalize_job_url(u, context.temp_allocator)
		if len(cu) > 0 {
			seen_urls[cu] = true
		}
	}
	for u in suppressed_urls {
		cu := canonicalize_job_url(u, context.temp_allocator)
		if len(cu) > 0 {
			seen_urls[cu] = true
		}
	}
	seen_keys := make(map[string]bool, len(existing_keys) + len(suppressed_keys) + 32, context.temp_allocator)
	for k in existing_keys {
		lk := strings.to_lower(strings.trim_space(k), context.temp_allocator)
		if len(lk) > 0 {
			seen_keys[lk] = true
		}
	}
	for k in suppressed_keys {
		lk := strings.to_lower(strings.trim_space(k), context.temp_allocator)
		if len(lk) > 0 {
			seen_keys[lk] = true
		}
	}
	seen_srcs := make(map[string]bool, len(sources) + 16, context.temp_allocator)
	for s in sources {
		sk := fmt.tprintf("%s:%s", model.job_source_kind_label(s.kind), strings.to_lower(strings.trim_space(s.slug_or_url), context.temp_allocator))
		seen_srcs[sk] = true
	}

	sctx: Scorer_Context
	scorer_context_init(&sctx, resume_text, profile_subtitle, taste, context.temp_allocator)
	defer scorer_context_destroy(&sctx)

	roles_out := make([dynamic]model.Role, 0, 16, alloc)
	srcs_out := make([dynamic]model.Job_Source, 0, 8, alloc)
	outcomes := make([dynamic]Source_Run_Outcome, 0, len(sources), alloc)
	checked := 0

	all_tasks := make([dynamic]model.Job_Source, 0, len(sources) + len(custom_queries), context.temp_allocator)
	for src in sources {
		if src.enabled {
			append(&all_tasks, src)
		}
	}
	for cq in custom_queries {
		trimmed_cq := strings.trim_space(cq)
		if len(trimmed_cq) > 0 {
			append(&all_tasks, model.Job_Source{
				id          = 0,
				profile_id  = profile_id,
				kind        = .HN_Algolia,
				slug_or_url = trimmed_cq,
				label       = trimmed_cq,
				enabled     = true,
			})
		}
	}

	for src in all_tasks {
		if opts.cancel_flag != nil && sync.atomic_load(opts.cancel_flag) {
			break
		}
		checked += 1
		disc_roles: []Discovered_Role
		disc_srcs: []model.Job_Source
		err_msg := ""
		ok := false

		switch src.kind {
		case .Ashby:
			disc_roles, err_msg, ok = fetch_ashby_board(src.slug_or_url, src.label, opts, context.temp_allocator)
		case .Greenhouse:
			disc_roles, err_msg, ok = fetch_greenhouse_board(src.slug_or_url, src.label, opts, context.temp_allocator)
		case .Lever:
			disc_roles, err_msg, ok = fetch_lever_board(src.slug_or_url, src.label, opts, context.temp_allocator)
		case .SmartRecruiters:
			disc_roles, err_msg, ok = fetch_smartrecruiters_board(src.slug_or_url, src.label, opts, context.temp_allocator)
		case .Workable:
			disc_roles, err_msg, ok = fetch_workable_board(src.slug_or_url, src.label, opts, context.temp_allocator)
		case .Recruitee:
			disc_roles, err_msg, ok = fetch_recruitee_board(src.slug_or_url, src.label, opts, context.temp_allocator)
		case .Pinpoint:
			disc_roles, err_msg, ok = fetch_pinpoint_board(src.slug_or_url, src.label, opts, context.temp_allocator)
		case .HN_Algolia:
			disc_roles, disc_srcs, err_msg, ok = fetch_hn_algolia(src.slug_or_url, opts, context.temp_allocator)
		case .Careers_URL, .RSS_Blog:
			disc_roles, disc_srcs, err_msg, ok = fetch_rss_or_careers_source(src.slug_or_url, src.label, opts, context.temp_allocator)
		}

		if src.id > 0 {
			append(&outcomes, Source_Run_Outcome{
				source_id     = src.id,
				err_msg       = strings.clone(err_msg, alloc) if (!ok && len(err_msg) > 0) else "",
				posting_count = len(disc_roles) if ok else 0,
			})
		}

		if !ok {
			continue
		}

		for ns in disc_srcs {
			if len(srcs_out) >= MAX_DISCOVERED_SOURCES_PER_HUNT {
				break
			}
			sk := fmt.tprintf("%s:%s", model.job_source_kind_label(ns.kind), strings.to_lower(strings.trim_space(ns.slug_or_url), context.temp_allocator))
			if seen_srcs[sk] {
				continue
			}
			seen_srcs[sk] = true
			append(&srcs_out, model.Job_Source{
				profile_id      = profile_id,
				kind            = ns.kind,
				slug_or_url     = strings.clone(ns.slug_or_url, alloc),
				label           = strings.clone(ns.label, alloc),
				enabled         = true,
				auto_discovered = true,
			})
		}

		for dr in disc_roles {
			canon_url := canonicalize_job_url(dr.apply_url, context.temp_allocator)
			if blocked, _ := model.role_matches_blocklist(dr.company, dr.title, canon_url, blocklist); blocked {
				continue
			}
			key := strings.to_lower(fmt.tprintf("%s|%s", strings.trim_space(dr.company), strings.trim_space(dr.title)), context.temp_allocator)
			if len(canon_url) > 0 && seen_urls[canon_url] {
				continue
			}
			if len(key) > 0 && seen_keys[key] {
				continue
			}
			if len(canon_url) > 0 { seen_urls[canon_url] = true }
			if len(key) > 0 { seen_keys[key] = true }

			cand := model.Role{
				profile_id               = profile_id,
				company                  = dr.company,
				title                    = dr.title,
				comp_display             = dr.comp_display,
				pay_max_k                = dr.pay_max_k,
				location                 = dr.location,
				work_mode                = dr.work_mode,
				age_label                = dr.age_label if len(dr.age_label) > 0 else "Today",
				age_days                 = dr.age_days,
				stage                    = .Up_Next,
				source                   = dr.source_label,
				org_note                 = dr.org_note,
				apply_url                = canon_url,
				vibe_source              = dr.vibe_source,
				vibe_text                = dr.vibe_text,
				full_jd_mandate          = dr.full_jd_mandate,
				full_jd_responsibilities = dr.full_jd_responsibilities,
				full_jd_requirements     = dr.full_jd_requirements,
				full_jd_benefits         = dr.full_jd_benefits,
				is_new                   = true,
			}
			scored := score_role_with_ctx(cand, &sctx, context.temp_allocator)
			vibe_txt := dr.vibe_text if len(dr.vibe_text) > 0 else scored.company_vibe_signals

			append(&roles_out, model.Role{
				profile_id               = profile_id,
				company                  = strings.clone(dr.company, alloc),
				title                    = strings.clone(dr.title, alloc),
				comp_display             = strings.clone(dr.comp_display, alloc) if len(dr.comp_display) > 0 else "",
				pay_max_k                = dr.pay_max_k,
				location                 = strings.clone(dr.location, alloc) if len(dr.location) > 0 else "",
				work_mode                = dr.work_mode,
				fit_score                = scored.fit_score,
				fit_tier                 = scored.fit_tier,
				age_label                = strings.clone(cand.age_label, alloc),
				age_days                 = dr.age_days,
				stage                    = .Up_Next,
				source                   = strings.clone(dr.source_label, alloc) if len(dr.source_label) > 0 else "",
				org_note                 = strings.clone(dr.org_note, alloc) if len(dr.org_note) > 0 else "",
				apply_url                = strings.clone(canon_url, alloc) if len(canon_url) > 0 else "",
				why_fits                 = strings.clone(scored.fit_summary, alloc) if len(scored.fit_summary) > 0 else "",
				vibe_source              = strings.clone(dr.vibe_source, alloc) if len(dr.vibe_source) > 0 else "",
				vibe_text                = strings.clone(vibe_txt, alloc) if len(vibe_txt) > 0 else "",
				stretch_note             = strings.clone(scored.stretch_reason, alloc) if len(scored.stretch_reason) > 0 else "",
				full_jd_mandate          = strings.clone(dr.full_jd_mandate, alloc) if len(dr.full_jd_mandate) > 0 else "",
				full_jd_responsibilities = strings.clone(dr.full_jd_responsibilities, alloc) if len(dr.full_jd_responsibilities) > 0 else "",
				full_jd_requirements     = strings.clone(dr.full_jd_requirements, alloc) if len(dr.full_jd_requirements) > 0 else "",
				full_jd_benefits         = strings.clone(dr.full_jd_benefits, alloc) if len(dr.full_jd_benefits) > 0 else "",
				is_new                   = true,
			})
			if on_role_cb != nil {
				on_role_cb(on_role_user, roles_out[len(roles_out) - 1])
			}
		}
	}

	return Hunt_Batch_Result{
		profile_id         = profile_id,
		schedule_id        = schedule_id,
		roles              = roles_out[:],
		discovered_sources = srcs_out[:],
		source_outcomes    = outcomes[:],
		checked_count      = checked,
	}
}

@(private="file")
runner_on_streamed_role :: proc(user: rawptr, role: model.Role) {
	job := cast(^Runner_Job)user
	if job == nil || job.runner == nil {
		return
	}
	r := job.runner
	if sync.atomic_load(&r.cancel_flag) {
		return
	}
	wake_cb: proc(user: rawptr) = nil
	wake_user: rawptr = nil
	sync.mutex_lock(&r.mu)
	if job.generation == r.generation && !sync.atomic_load(&r.cancel_flag) {
		append(&r.streamed_roles, Streamed_Hunt_Role{
			profile_id = job.profile_id,
			generation = job.generation,
			role       = clone_role_full(role, r.allocator),
		})
		wake_cb = r.wake_cb
		wake_user = r.wake_user
	}
	sync.mutex_unlock(&r.mu)
	if wake_cb != nil {
		wake_cb(wake_user)
	}
}

@(private="file")
execute_hunt_job :: proc(job: ^Runner_Job) -> Hunt_Batch_Result {
	opts := job.opts
	opts.cancel_flag = &job.runner.cancel_flag
	return run_hunt_sync(
		job.profile_id,
		job.profile_subtitle,
		job.resume_text,
		job.taste,
		job.sources,
		job.custom_queries,
		job.existing_urls,
		job.existing_keys,
		opts,
		job.schedule_id,
		job.allocator,
		job.blocklist,
		runner_on_streamed_role,
		job,
		job.suppressed_urls,
		job.suppressed_keys,
	)
}

@(private="file")
runner_worker_proc :: proc(t: ^thread.Thread) {
	job := cast(^Runner_Job)t.data
	if job == nil {
		return
	}
	context.allocator = job.allocator
	defer free_all(context.temp_allocator)
	defer destroy_runner_job(job)

	r := job.runner
	switch job.kind {
	case .Hunt:
		batch := execute_hunt_job(job)
		wake_cb: proc(user: rawptr) = nil
		wake_user: rawptr = nil
		sync.mutex_lock(&r.mu)
		if job.generation == r.generation && !sync.atomic_load(&r.cancel_flag) {
			if r.has_hunt_result {
				destroy_hunt_batch_result(&r.hunt_result, r.allocator)
			}
			r.hunt_result = batch
			r.has_hunt_result = true
			r.status = .Idle
			wake_cb = r.wake_cb
			wake_user = r.wake_user
		} else {
			destroy_hunt_batch_result(&batch, r.allocator)
			if job.generation == r.generation {
				r.status = .Idle
			}
		}
		sync.mutex_unlock(&r.mu)
		if wake_cb != nil {
			wake_cb(wake_user)
		}

	case .Fetch_JD:
		opts := job.opts
		opts.cancel_flag = &r.cancel_flag
		jd, srcs, err_msg, ok := fetch_and_parse_jd(job.raw_url, opts, r.allocator)
		outcome := JD_Fetch_Outcome{
			profile_id         = job.profile_id,
			role_id            = job.role_id,
			ok                 = ok,
			jd                 = jd,
			discovered_sources = srcs,
			err_msg            = err_msg,
		}
		wake_cb: proc(user: rawptr) = nil
		wake_user: rawptr = nil
		sync.mutex_lock(&r.mu)
		if job.generation == r.generation && !sync.atomic_load(&r.cancel_flag) {
			if r.has_jd_result {
				destroy_jd_fetch_outcome(&r.jd_result, r.allocator)
			}
			r.jd_result = outcome
			r.has_jd_result = true
			r.status = .Idle
			wake_cb = r.wake_cb
			wake_user = r.wake_user
		} else {
			destroy_jd_fetch_outcome(&outcome, r.allocator)
			if job.generation == r.generation {
				r.status = .Idle
			}
		}
		sync.mutex_unlock(&r.mu)
		if wake_cb != nil {
			wake_cb(wake_user)
		}

	case .Prep_Research:
		opts := job.opts
		opts.cancel_flag = &r.cancel_flag
		outcome := generate_study_prep(job.profile_id, job.prep_role, job.resume_text, job.prep_notes, opts, r.allocator)
		wake_cb: proc(user: rawptr) = nil
		wake_user: rawptr = nil
		sync.mutex_lock(&r.mu)
		if job.generation == r.generation && !sync.atomic_load(&r.cancel_flag) {
			if r.has_prep_result {
				destroy_prep_research_outcome(&r.prep_result, r.allocator)
			}
			r.prep_result = outcome
			r.has_prep_result = true
			r.status = .Idle
			wake_cb = r.wake_cb
			wake_user = r.wake_user
		} else {
			destroy_prep_research_outcome(&outcome, r.allocator)
			if job.generation == r.generation {
				r.status = .Idle
			}
		}
		sync.mutex_unlock(&r.mu)
		if wake_cb != nil {
			wake_cb(wake_user)
		}

	case .Audit_Links:
		opts := job.opts
		opts.cancel_flag = &r.cancel_flag
		manual_cnt := 0
		updates := audit_stale_links(job.audit_roles, opts, &r.audit_checked, r.allocator, &manual_cnt)
		stale_cnt := 0
		for u in updates {
			if u.is_stale {
				stale_cnt += 1
			}
		}
		outcome := Stale_Audit_Outcome{
			profile_id         = job.profile_id,
			checked_count      = len(updates),
			stale_count        = stale_cnt,
			manual_check_count = manual_cnt,
			updates            = updates,
		}
		wake_cb: proc(user: rawptr) = nil
		wake_user: rawptr = nil
		sync.mutex_lock(&r.mu)
		if job.generation == r.generation && !sync.atomic_load(&r.cancel_flag) {
			if r.has_audit_result {
				destroy_stale_audit_outcome(&r.audit_result, r.allocator)
			}
			r.audit_result = outcome
			r.has_audit_result = true
			r.status = .Idle
			wake_cb = r.wake_cb
			wake_user = r.wake_user
		} else {
			destroy_stale_audit_outcome(&outcome, r.allocator)
			if job.generation == r.generation {
				r.status = .Idle
			}
		}
		sync.mutex_unlock(&r.mu)
		if wake_cb != nil {
			wake_cb(wake_user)
		}

	case .Import_URL:
		opts := job.opts
		opts.cancel_flag = &r.cancel_flag
		role, srcs, err_msg, ok := fetch_and_extract_role_from_url(job.raw_url, opts, r.allocator)
		outcome := URL_Import_Outcome{
			profile_id         = job.profile_id,
			ok                 = ok,
			role               = role,
			discovered_sources = srcs,
			err_msg            = err_msg,
		}
		wake_cb: proc(user: rawptr) = nil
		wake_user: rawptr = nil
		sync.mutex_lock(&r.mu)
		if job.generation == r.generation && !sync.atomic_load(&r.cancel_flag) {
			if r.has_url_import_result {
				destroy_url_import_outcome(&r.url_import_result, r.allocator)
			}
			r.url_import_result = outcome
			r.has_url_import_result = true
			r.status = .Idle
			wake_cb = r.wake_cb
			wake_user = r.wake_user
		} else {
			destroy_url_import_outcome(&outcome, r.allocator)
			if job.generation == r.generation {
				r.status = .Idle
			}
		}
		sync.mutex_unlock(&r.mu)
		if wake_cb != nil {
			wake_cb(wake_user)
		}
	}
}

@(private="file")
launch_runner_job :: proc(r: ^Async_Runner, job: ^Runner_Job, status: Runner_Status) -> bool {
	if r == nil || job == nil {
		return false
	}
	w := thread.create(runner_worker_proc)
	if w == nil {
		destroy_runner_job(job)
		sync.mutex_lock(&r.mu)
		r.status = .Idle
		sync.mutex_unlock(&r.mu)
		return false
	}
	w.data = job
	sync.mutex_lock(&r.mu)
	r.worker = w
	r.status = status
	sync.mutex_unlock(&r.mu)
	thread.start(w)
	return true
}

runner_start_hunt :: proc(
	r: ^Async_Runner,
	profile_id: i64,
	profile_subtitle: string,
	resume_text: string,
	taste: model.Profile_Taste,
	sources: []model.Job_Source,
	existing_urls: []string,
	existing_keys: []string,
	opts: Fetch_Options,
	custom_queries: []string = nil,
	schedule_id: i64 = 0,
	blocklist: []model.Blocklist_Rule = nil,
	suppressed_urls: []string = nil,
	suppressed_keys: []string = nil,
) -> bool {
	if r == nil {
		return false
	}
	sync.atomic_store(&r.cancel_flag, true)
	join_runner_worker(r)

	sync.mutex_lock(&r.mu)
	r.generation += 1
	gen := r.generation
	alloc := r.allocator
	clear_streamed_roles_locked(r)
	if r.has_hunt_result {
		destroy_hunt_batch_result(&r.hunt_result, alloc)
		r.has_hunt_result = false
	}
	sync.mutex_unlock(&r.mu)

	sync.atomic_store(&r.cancel_flag, false)

	job := new(Runner_Job, alloc)
	job^ = Runner_Job{
		runner           = r,
		kind             = .Hunt,
		generation       = gen,
		profile_id       = profile_id,
		schedule_id      = schedule_id,
		profile_subtitle = strings.clone(profile_subtitle, alloc) if len(profile_subtitle) > 0 else "",
		resume_text      = strings.clone(resume_text, alloc) if len(resume_text) > 0 else "",
		taste            = clone_taste(taste, alloc),
		sources          = clone_job_sources(sources, alloc),
		blocklist        = clone_blocklist_rules(blocklist, alloc),
		custom_queries   = clone_string_slice(custom_queries, alloc),
		existing_urls    = clone_string_slice(existing_urls, alloc),
		existing_keys    = clone_string_slice(existing_keys, alloc),
		suppressed_urls  = clone_string_slice(suppressed_urls, alloc),
		suppressed_keys  = clone_string_slice(suppressed_keys, alloc),
		opts             = opts,
		allocator        = alloc,
	}
	return launch_runner_job(r, job, .Hunting)
}

runner_start_fetch_jd :: proc(
	r: ^Async_Runner,
	profile_id: i64,
	role_id: i64,
	raw_url: string,
	opts: Fetch_Options,
) -> bool {
	if r == nil || len(strings.trim_space(raw_url)) == 0 {
		return false
	}
	sync.atomic_store(&r.cancel_flag, true)
	join_runner_worker(r)

	sync.mutex_lock(&r.mu)
	r.generation += 1
	gen := r.generation
	alloc := r.allocator
	if r.has_jd_result {
		destroy_jd_fetch_outcome(&r.jd_result, alloc)
		r.has_jd_result = false
	}
	sync.mutex_unlock(&r.mu)

	sync.atomic_store(&r.cancel_flag, false)

	job := new(Runner_Job, alloc)
	job^ = Runner_Job{
		runner     = r,
		kind       = .Fetch_JD,
		generation = gen,
		profile_id = profile_id,
		role_id    = role_id,
		raw_url    = strings.clone(strings.trim_space(raw_url), alloc),
		opts       = opts,
		allocator  = alloc,
	}
	return launch_runner_job(r, job, .Fetching_JD)
}

runner_poll_streamed_roles :: proc(
	r: ^Async_Runner,
	out: ^[dynamic]model.Role,
	expected_profile_id: i64 = 0,
	allocator := context.allocator,
) -> int {
	if r == nil {
		return 0
	}
	sync.mutex_lock(&r.mu)
	defer sync.mutex_unlock(&r.mu)
	count := 0
	for &sr in r.streamed_roles {
		if sr.generation == r.generation && (expected_profile_id <= 0 || sr.profile_id == expected_profile_id) && out != nil {
			append(out, clone_role_full(sr.role, allocator))
			count += 1
		}
		model.destroy_role(&sr.role, r.allocator)
	}
	clear(&r.streamed_roles)
	return count
}

runner_poll_hunt :: proc(r: ^Async_Runner) -> (Hunt_Batch_Result, bool) {
	if r == nil {
		return {}, false
	}
	sync.mutex_lock(&r.mu)
	defer sync.mutex_unlock(&r.mu)
	if !r.has_hunt_result {
		return {}, false
	}
	out := r.hunt_result
	r.hunt_result = {}
	r.has_hunt_result = false
	return out, true
}

runner_poll_jd :: proc(r: ^Async_Runner) -> (JD_Fetch_Outcome, bool) {
	if r == nil {
		return {}, false
	}
	sync.mutex_lock(&r.mu)
	defer sync.mutex_unlock(&r.mu)
	if !r.has_jd_result {
		return {}, false
	}
	out := r.jd_result
	r.jd_result = {}
	r.has_jd_result = false
	return out, true
}

runner_start_prep_research :: proc(
	r: ^Async_Runner,
	profile_id: i64,
	role: model.Role,
	resume_text: string,
	notes: []model.Role_Note,
	opts: Fetch_Options,
) -> bool {
	if r == nil || role.id <= 0 {
		return false
	}
	sync.atomic_store(&r.cancel_flag, true)
	join_runner_worker(r)

	sync.mutex_lock(&r.mu)
	r.generation += 1
	gen := r.generation
	alloc := r.allocator
	if r.has_prep_result {
		destroy_prep_research_outcome(&r.prep_result, alloc)
		r.has_prep_result = false
	}
	sync.mutex_unlock(&r.mu)

	sync.atomic_store(&r.cancel_flag, false)

	job := new(Runner_Job, alloc)
	job^ = Runner_Job{
		runner      = r,
		kind        = .Prep_Research,
		generation  = gen,
		profile_id  = profile_id,
		role_id     = role.id,
		resume_text = strings.clone(resume_text, alloc) if len(resume_text) > 0 else "",
		prep_role   = clone_role_shallow(role, alloc),
		prep_notes  = clone_opted_in_notes(notes, alloc),
		opts        = opts,
		allocator   = alloc,
	}
	return launch_runner_job(r, job, .Researching_Prep)
}

runner_poll_prep_research :: proc(r: ^Async_Runner) -> (Prep_Research_Outcome, bool) {
	if r == nil {
		return {}, false
	}
	sync.mutex_lock(&r.mu)
	defer sync.mutex_unlock(&r.mu)
	if !r.has_prep_result {
		return {}, false
	}
	out := r.prep_result
	r.prep_result = {}
	r.has_prep_result = false
	return out, true
}

runner_start_stale_audit :: proc(
	r: ^Async_Runner,
	profile_id: i64,
	roles: []model.Role,
	opts: Fetch_Options,
) -> bool {
	if r == nil || len(roles) == 0 {
		return false
	}
	sync.atomic_store(&r.cancel_flag, true)
	join_runner_worker(r)

	sync.mutex_lock(&r.mu)
	r.generation += 1
	gen := r.generation
	alloc := r.allocator
	if r.has_audit_result {
		destroy_stale_audit_outcome(&r.audit_result, alloc)
		r.has_audit_result = false
	}
	sync.mutex_unlock(&r.mu)

	sync.atomic_store(&r.cancel_flag, false)
	sync.atomic_store(&r.audit_checked, 0)
	sync.atomic_store(&r.audit_total, len(roles))

	cloned := make([]model.Role, len(roles), alloc)
	for role, i in roles {
		cloned[i] = clone_role_shallow(role, alloc)
	}

	job := new(Runner_Job, alloc)
	job^ = Runner_Job{
		runner      = r,
		kind        = .Audit_Links,
		generation  = gen,
		profile_id  = profile_id,
		audit_roles = cloned,
		opts        = opts,
		allocator   = alloc,
	}
	return launch_runner_job(r, job, .Auditing_Links)
}

runner_poll_stale_audit :: proc(r: ^Async_Runner) -> (Stale_Audit_Outcome, bool) {
	if r == nil {
		return {}, false
	}
	sync.mutex_lock(&r.mu)
	defer sync.mutex_unlock(&r.mu)
	if !r.has_audit_result {
		return {}, false
	}
	out := r.audit_result
	r.audit_result = {}
	r.has_audit_result = false
	return out, true
}

runner_audit_progress :: proc(r: ^Async_Runner) -> (checked: int, total: int) {
	if r == nil {
		return 0, 0
	}
	return sync.atomic_load(&r.audit_checked), sync.atomic_load(&r.audit_total)
}

runner_start_import_url :: proc(
	r: ^Async_Runner,
	profile_id: i64,
	raw_url: string,
	opts: Fetch_Options,
) -> bool {
	if r == nil || len(strings.trim_space(raw_url)) == 0 {
		return false
	}
	sync.atomic_store(&r.cancel_flag, true)
	join_runner_worker(r)

	sync.mutex_lock(&r.mu)
	r.generation += 1
	gen := r.generation
	alloc := r.allocator
	if r.has_url_import_result {
		destroy_url_import_outcome(&r.url_import_result, alloc)
		r.has_url_import_result = false
	}
	sync.mutex_unlock(&r.mu)

	sync.atomic_store(&r.cancel_flag, false)

	job := new(Runner_Job, alloc)
	job^ = Runner_Job{
		runner     = r,
		kind       = .Import_URL,
		generation = gen,
		profile_id = profile_id,
		raw_url    = strings.clone(strings.trim_space(raw_url), alloc),
		opts       = opts,
		allocator  = alloc,
	}
	return launch_runner_job(r, job, .Importing_URL)
}

runner_poll_import_url :: proc(r: ^Async_Runner) -> (URL_Import_Outcome, bool) {
	if r == nil {
		return {}, false
	}
	sync.mutex_lock(&r.mu)
	defer sync.mutex_unlock(&r.mu)
	if !r.has_url_import_result {
		return {}, false
	}
	out := r.url_import_result
	r.url_import_result = {}
	r.has_url_import_result = false
	return out, true
}
