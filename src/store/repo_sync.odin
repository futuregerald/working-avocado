package wa_store

import "core:fmt"
import "core:mem"
import "core:strings"
import "jatelo:db"
import "../model"
import "../sec"
import "../sys"

@(private="file")
Export_Profile_Row :: struct {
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
	enc_version:            int,
	quote_idx:              int,
	created_at:             string,
	updated_at:             string,
}

@(private="file")
Export_Resume_Row :: struct {
	id:          i64,
	profile_id:  i64,
	label:       string,
	mode:        string,
	file_path:   string,
	body_text:   string,
	is_primary:  bool,
	enc_version: int,
	updated_at:  string,
}

@(private="file")
Export_Source_Row :: struct {
	id:              i64,
	profile_id:      i64,
	kind:            string,
	slug_or_url:     string,
	label:           string,
	enabled:         bool,
	auto_discovered: bool,
	last_checked_at: string,
	last_error:      string,
	created_at:      string,
}

@(private="file")
Export_Taste_Row :: struct {
	profile_id:           i64,
	target_titles:        string,
	target_keywords:      string,
	avoid_keywords:       string,
	preferred_industries: string,
	avoided_industries:   string,
	preferred_work_mode:  string,
	min_comp_k:           int,
	learned_boosts:       string,
	learned_penalties:    string,
	resume_hash:          string,
	enc_version:          int,
	updated_at:           string,
}

@(private="file")
Export_Note_Row :: struct {
	id:          i64,
	profile_id:  i64,
	role_id:     i64,
	body:        string,
	ai_learn:    bool,
	enc_version: int,
	created_at:  string,
	updated_at:  string,
}

@(private="file")
Export_Letter_Row :: struct {
	id:          i64,
	profile_id:  i64,
	role_id:     i64,
	body:        string,
	file_path:   string,
	saved:       bool,
	enc_version: int,
	updated_at:  string,
}

@(private="file")
Export_Offer_Row :: struct {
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
	enc_version:  int,
	updated_at:   string,
}

@(private="file")
Export_Vault_Row :: struct {
	id:          i64,
	profile_id:  i64,
	role_id:     i64,
	kind:        string,
	title:       string,
	category:    string,
	meta:        string,
	file_path:   string,
	content:     string,
	ai_learn:    bool,
	enc_version: int,
	created_at:  string,
}

@(private="file")
Export_Prep_Row :: struct {
	id:         i64,
	profile_id: i64,
	role_id:    i64,
	kind:       string,
	prompt:     string,
	hint:       string,
	user_notes: string,
	source:     string,
	done:       bool,
	sort_order: int,
}

@(private="file")
Export_Snapshot_Ctx :: struct {
	profile_id: i64,
	cipher:     ^sec.Cipher,
	allocator:  mem.Allocator,
	snap:       model.Workspace_Snapshot,
}

export_profile_snapshot :: proc(
	s: ^Store,
	profile_id: i64,
	allocator := context.allocator,
) -> (model.Workspace_Snapshot, db.Error) {
	if s == nil || s.conn == nil {
		return {}, db.make_error(.Closed, "store is closed")
	}

	ctx := Export_Snapshot_Ctx{
		profile_id = profile_id,
		cipher     = s.cipher,
		allocator  = allocator,
	}

	err := db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Export_Snapshot_Ctx)u
		alloc := p.allocator

		prow, found, perr := db.query_one(
			Export_Profile_Row,
			c,
			"SELECT id, slug, display_name, first_name, email, monogram, subtitle, agent_instructions, target_role, target_location, target_min_comp, base_cover_letter_path, enc_version, quote_idx, created_at, updated_at FROM profiles WHERE id = ?",
			db.arg(p.profile_id),
			allocator = alloc,
		)
		if !db.error_ok(perr) {
			return perr
		}
		if !found {
			return db.make_error(.Not_Found, "profile not found")
		}

		dec_instr, ierr := decrypt_col(p.cipher, prow.agent_instructions, prow.enc_version, prow.id, "profiles", "agent_instructions", alloc)
		if len(prow.agent_instructions) > 0 { delete(prow.agent_instructions, alloc); prow.agent_instructions = "" }
		if !db.error_ok(ierr) {
			db.free_row(Export_Profile_Row, &prow, alloc)
			return ierr
		}

		dec_base_cl, berr := decrypt_col(p.cipher, prow.base_cover_letter_path, prow.enc_version, prow.id, "profiles", "base_cover_letter_path", alloc)
		if len(prow.base_cover_letter_path) > 0 { delete(prow.base_cover_letter_path, alloc); prow.base_cover_letter_path = "" }
		if !db.error_ok(berr) {
			if len(dec_instr) > 0 { delete(dec_instr, alloc) }
			db.free_row(Export_Profile_Row, &prow, alloc)
			return berr
		}

		ts, _, terr := db.query_one(string, c, "SELECT strftime('%Y-%m-%dT%H:%M:%SZ', 'now')", allocator = alloc)
		if !db.error_ok(terr) {
			if len(dec_instr) > 0 { delete(dec_instr, alloc) }
			if len(dec_base_cl) > 0 { delete(dec_base_cl, alloc) }
			db.free_row(Export_Profile_Row, &prow, alloc)
			return terr
		}

		p.snap = model.Workspace_Snapshot{
			schema_version = CURRENT_SCHEMA_VERSION,
			exported_at    = ts,
			profile = model.Profile{
				id                     = prow.id,
				slug                   = prow.slug,
				display_name           = prow.display_name,
				first_name             = prow.first_name,
				email                  = prow.email,
				monogram               = prow.monogram,
				subtitle               = prow.subtitle,
				agent_instructions     = dec_instr,
				target_role            = prow.target_role,
				target_location        = prow.target_location,
				target_min_comp        = prow.target_min_comp,
				base_cover_letter_path = dec_base_cl,
				quote_idx              = prow.quote_idx,
				created_at             = prow.created_at,
				updated_at             = prow.updated_at,
			},
		}

		res_rows, rerr := db.query(
			Export_Resume_Row,
			c,
			"SELECT id, profile_id, label, mode, file_path, body_text, is_primary, enc_version, updated_at FROM resumes WHERE profile_id = ? ORDER BY is_primary DESC, id ASC",
			db.arg(p.profile_id),
			allocator = context.temp_allocator,
		)
		if !db.error_ok(rerr) {
			return rerr
		}
		defer db.free_rows(Export_Resume_Row, res_rows, context.temp_allocator)
		if len(res_rows) > 0 {
			res_out := make([]model.Resume_Record, len(res_rows), alloc)
			p.snap.resumes = res_out
			for row, i in res_rows {
				dec_fp, e1 := decrypt_col(p.cipher, row.file_path, row.enc_version, row.profile_id, "resumes", "file_path", alloc)
				if !db.error_ok(e1) { return e1 }
				dec_bt, e2 := decrypt_col(p.cipher, row.body_text, row.enc_version, row.profile_id, "resumes", "body_text", alloc)
				if !db.error_ok(e2) {
					if len(dec_fp) > 0 { delete(dec_fp, alloc) }
					return e2
				}
				res_out[i] = model.Resume_Record{
					id         = row.id,
					profile_id = row.profile_id,
					label      = strings.clone(row.label, alloc) if len(row.label) > 0 else "",
					mode       = model.resume_mode_from_label(row.mode),
					file_path  = dec_fp,
					body_text  = dec_bt,
					is_primary = row.is_primary,
					updated_at = strings.clone(row.updated_at, alloc) if len(row.updated_at) > 0 else "",
				}
			}
		}

		src_rows, serr := db.query(
			Export_Source_Row,
			c,
			"SELECT id, profile_id, kind, slug_or_url, label, enabled, auto_discovered, last_checked_at, last_error, created_at FROM job_sources WHERE profile_id = ? ORDER BY enabled DESC, id ASC",
			db.arg(p.profile_id),
			allocator = context.temp_allocator,
		)
		if !db.error_ok(serr) {
			return serr
		}
		defer db.free_rows(Export_Source_Row, src_rows, context.temp_allocator)
		if len(src_rows) > 0 {
			src_out := make([]model.Job_Source, len(src_rows), alloc)
			p.snap.job_sources = src_out
			for row, i in src_rows {
				src_out[i] = model.Job_Source{
					id              = row.id,
					profile_id      = row.profile_id,
					kind            = model.job_source_kind_from_label(row.kind),
					slug_or_url     = strings.clone(row.slug_or_url, alloc) if len(row.slug_or_url) > 0 else "",
					label           = strings.clone(row.label, alloc) if len(row.label) > 0 else "",
					enabled         = row.enabled,
					auto_discovered = row.auto_discovered,
					last_checked_at = strings.clone(row.last_checked_at, alloc) if len(row.last_checked_at) > 0 else "",
					last_error      = strings.clone(row.last_error, alloc) if len(row.last_error) > 0 else "",
					created_at      = strings.clone(row.created_at, alloc) if len(row.created_at) > 0 else "",
				}
			}
		}

		trow, has_taste, tterr := db.query_one(
			Export_Taste_Row,
			c,
			`SELECT profile_id, target_titles, target_keywords, avoid_keywords,
			        preferred_industries, avoided_industries, preferred_work_mode,
			        min_comp_k, learned_boosts, learned_penalties, resume_hash,
			        enc_version, updated_at
			 FROM profile_taste WHERE profile_id = ?`,
			db.arg(p.profile_id),
			allocator = context.temp_allocator,
		)
		if !db.error_ok(tterr) {
			return tterr
		}
		if has_taste {
			defer db.free_row(Export_Taste_Row, &trow, context.temp_allocator)
			dec_b, e1 := decrypt_col(p.cipher, trow.learned_boosts, trow.enc_version, trow.profile_id, "profile_taste", "learned_boosts", alloc)
			if !db.error_ok(e1) { return e1 }
			dec_p, e2 := decrypt_col(p.cipher, trow.learned_penalties, trow.enc_version, trow.profile_id, "profile_taste", "learned_penalties", alloc)
			if !db.error_ok(e2) {
				if len(dec_b) > 0 { delete(dec_b, alloc) }
				return e2
			}
			p.snap.has_taste = true
			p.snap.taste = model.Profile_Taste{
				profile_id           = trow.profile_id,
				target_titles        = strings.clone(trow.target_titles, alloc) if len(trow.target_titles) > 0 else "",
				target_keywords      = strings.clone(trow.target_keywords, alloc) if len(trow.target_keywords) > 0 else "",
				avoid_keywords       = strings.clone(trow.avoid_keywords, alloc) if len(trow.avoid_keywords) > 0 else "",
				preferred_industries = strings.clone(trow.preferred_industries, alloc) if len(trow.preferred_industries) > 0 else "",
				avoided_industries   = strings.clone(trow.avoided_industries, alloc) if len(trow.avoided_industries) > 0 else "",
				preferred_work_mode  = model.work_mode_from_label(trow.preferred_work_mode),
				min_comp_k           = trow.min_comp_k,
				learned_boosts       = dec_b,
				learned_penalties    = dec_p,
				resume_hash          = strings.clone(trow.resume_hash, alloc) if len(trow.resume_hash) > 0 else "",
				updated_at           = strings.clone(trow.updated_at, alloc) if len(trow.updated_at) > 0 else "",
			}
		}

		bl_rules, blerr := list_blocklist_rules_locked(c, p.profile_id, false, alloc)
		if !db.error_ok(blerr) {
			return blerr
		}
		p.snap.blocklist_rules = bl_rules

		dl_rows, dlerr := db.query(
			model.Discovery_Lead,
			c,
			`SELECT id, profile_id, lead_key, channel, source, title, url, summary, companies_mentioned, checked_at
			 FROM discovery_leads WHERE profile_id = ? ORDER BY checked_at DESC, id DESC`,
			db.arg(p.profile_id),
			allocator = alloc,
		)
		if !db.error_ok(dlerr) {
			return dlerr
		}
		p.snap.discovery_leads = dl_rows

		Export_Discovery_Memory_Row :: struct {
			id:            i64,
			profile_id:    i64,
			canonical_key: string,
			company:       string,
			title:         string,
			url:           string,
			status:        string,
			reason:        string,
			recheck_after: string,
			evaluated_at:  string,
			created_at:    string,
		}
		dm_rows, dmerr := db.query(
			Export_Discovery_Memory_Row,
			c,
			`SELECT id, profile_id, canonical_key, company, title, url, status, reason, recheck_after, evaluated_at, created_at
			 FROM discovery_memory WHERE profile_id = ? ORDER BY evaluated_at DESC, id DESC`,
			db.arg(p.profile_id),
			allocator = alloc,
		)
		if !db.error_ok(dmerr) {
			return dmerr
		}
		if len(dm_rows) > 0 {
			dm_out := make([]model.Discovery_Memory_Entry, len(dm_rows), alloc)
			for row, i in dm_rows {
				st, _ := model.discovery_memory_status_from_label(row.status)
				if len(row.status) > 0 { delete(row.status, alloc) }
				dm_out[i] = model.Discovery_Memory_Entry{
					id            = row.id,
					profile_id    = row.profile_id,
					canonical_key = row.canonical_key,
					company       = row.company,
					title         = row.title,
					url           = row.url,
					status        = st,
					reason        = row.reason,
					recheck_after = row.recheck_after,
					evaluated_at  = row.evaluated_at,
					created_at    = row.created_at,
				}
			}
			delete(dm_rows, alloc)
			p.snap.discovery_memory = dm_out
		}

		role_rows, lerr := db.query(
			Role_Row,
			c,
			"SELECT " + ROLE_SELECT_COLS + " FROM roles r WHERE r.profile_id = ? ORDER BY r.fit_score DESC, r.id ASC",
			db.arg(p.profile_id),
			allocator = alloc,
		)
		if !db.error_ok(lerr) {
			return lerr
		}
		if len(role_rows) == 0 {
			return {}
		}

		entries := make([]model.Role_Snapshot_Entry, len(role_rows), alloc)
		role_idx := make(map[i64]int, len(role_rows) + 4, context.temp_allocator)
		for &rr, i in role_rows {
			entries[i].role = role_from_row(&rr, alloc)
			role_idx[entries[i].role.id] = i
		}
		delete(role_rows, alloc)
		p.snap.roles = entries

		note_rows, nerr := db.query(
			Export_Note_Row,
			c,
			"SELECT id, profile_id, role_id, body, ai_learn, enc_version, created_at, updated_at FROM role_notes WHERE profile_id = ? ORDER BY id ASC",
			db.arg(p.profile_id),
			allocator = context.temp_allocator,
		)
		if !db.error_ok(nerr) {
			return nerr
		}
		defer db.free_rows(Export_Note_Row, note_rows, context.temp_allocator)
		if len(note_rows) > 0 {
			note_counts := make([]int, len(entries), context.temp_allocator)
			for row in note_rows {
				if idx, ok := role_idx[row.role_id]; ok {
					note_counts[idx] += 1
				}
			}
			note_pos := make([]int, len(entries), context.temp_allocator)
			for cnt, i in note_counts {
				if cnt > 0 {
					entries[i].notes = make([]model.Role_Note, cnt, alloc)
				}
			}
			for row in note_rows {
				idx, ok := role_idx[row.role_id]
				if !ok { continue }
				dec_body, derr := decrypt_col(p.cipher, row.body, row.enc_version, row.profile_id, "role_notes", "body", alloc)
				if !db.error_ok(derr) { return derr }
				pos := note_pos[idx]
				entries[idx].notes[pos] = model.Role_Note{
					id         = row.id,
					profile_id = row.profile_id,
					role_id    = row.role_id,
					body       = dec_body,
					ai_learn   = row.ai_learn,
					created_at = strings.clone(row.created_at, alloc) if len(row.created_at) > 0 else "",
					updated_at = strings.clone(row.updated_at, alloc) if len(row.updated_at) > 0 else "",
				}
				note_pos[idx] = pos + 1
			}
		}

		cl_rows, clerr := db.query(
			Export_Letter_Row,
			c,
			"SELECT id, profile_id, role_id, body, file_path, saved, enc_version, updated_at FROM cover_letters WHERE profile_id = ?",
			db.arg(p.profile_id),
			allocator = context.temp_allocator,
		)
		if !db.error_ok(clerr) {
			return clerr
		}
		defer db.free_rows(Export_Letter_Row, cl_rows, context.temp_allocator)
		for row in cl_rows {
			idx, ok := role_idx[row.role_id]
			if !ok { continue }
			dec_body, derr := decrypt_col(p.cipher, row.body, row.enc_version, row.profile_id, "cover_letters", "body", alloc)
			if !db.error_ok(derr) { return derr }
			dec_fp, dfperr := decrypt_col(p.cipher, row.file_path, row.enc_version, row.profile_id, "cover_letters", "file_path", alloc)
			if !db.error_ok(dfperr) {
				if len(dec_body) > 0 { delete(dec_body, alloc) }
				return dfperr
			}
			entries[idx].has_cover_letter = true
			entries[idx].cover_letter = model.Cover_Letter{
				id         = row.id,
				profile_id = row.profile_id,
				role_id    = row.role_id,
				body       = dec_body,
				file_path  = dec_fp,
				saved      = row.saved,
				updated_at = strings.clone(row.updated_at, alloc) if len(row.updated_at) > 0 else "",
			}
		}

		off_rows, oerr := db.query(
			Export_Offer_Row,
			c,
			"SELECT id, profile_id, role_id, base_salary, annual_bonus, equity, sign_on, deadline, benefits, notes, enc_version, updated_at FROM offer_details WHERE profile_id = ?",
			db.arg(p.profile_id),
			allocator = context.temp_allocator,
		)
		if !db.error_ok(oerr) {
			return oerr
		}
		defer db.free_rows(Export_Offer_Row, off_rows, context.temp_allocator)
		for row in off_rows {
			idx, ok := role_idx[row.role_id]
			if !ok { continue }
			dec_notes, derr := decrypt_col(p.cipher, row.notes, row.enc_version, row.profile_id, "offer_details", "notes", alloc)
			if !db.error_ok(derr) { return derr }
			entries[idx].has_offer = true
			entries[idx].offer = model.Offer_Details{
				id           = row.id,
				profile_id   = row.profile_id,
				role_id      = row.role_id,
				base_salary  = row.base_salary,
				annual_bonus = row.annual_bonus,
				equity       = strings.clone(row.equity, alloc) if len(row.equity) > 0 else "",
				sign_on      = row.sign_on,
				deadline     = strings.clone(row.deadline, alloc) if len(row.deadline) > 0 else "",
				benefits     = strings.clone(row.benefits, alloc) if len(row.benefits) > 0 else "",
				notes        = dec_notes,
				updated_at   = strings.clone(row.updated_at, alloc) if len(row.updated_at) > 0 else "",
			}
		}

		vault_rows, verr := db.query(
			Export_Vault_Row,
			c,
			"SELECT id, profile_id, role_id, kind, title, category, meta, file_path, content, ai_learn, enc_version, created_at FROM offer_vault_items WHERE profile_id = ? ORDER BY id ASC",
			db.arg(p.profile_id),
			allocator = context.temp_allocator,
		)
		if !db.error_ok(verr) {
			return verr
		}
		defer db.free_rows(Export_Vault_Row, vault_rows, context.temp_allocator)
		if len(vault_rows) > 0 {
			v_counts := make([]int, len(entries), context.temp_allocator)
			for row in vault_rows {
				if idx, ok := role_idx[row.role_id]; ok {
					v_counts[idx] += 1
				}
			}
			v_pos := make([]int, len(entries), context.temp_allocator)
			for cnt, i in v_counts {
				if cnt > 0 {
					entries[i].vault_items = make([]model.Offer_Vault_Item, cnt, alloc)
				}
			}
			for row in vault_rows {
				idx, ok := role_idx[row.role_id]
				if !ok { continue }
				dec_fp, e1 := decrypt_col(p.cipher, row.file_path, row.enc_version, row.profile_id, "offer_vault_items", "file_path", alloc)
				if !db.error_ok(e1) { return e1 }
				dec_ct, e2 := decrypt_col(p.cipher, row.content, row.enc_version, row.profile_id, "offer_vault_items", "content", alloc)
				if !db.error_ok(e2) {
					if len(dec_fp) > 0 { delete(dec_fp, alloc) }
					return e2
				}
				pos := v_pos[idx]
				entries[idx].vault_items[pos] = model.Offer_Vault_Item{
					id         = row.id,
					profile_id = row.profile_id,
					role_id    = row.role_id,
					kind       = model.vault_kind_from_label(row.kind),
					title      = strings.clone(row.title, alloc) if len(row.title) > 0 else "",
					category   = strings.clone(row.category, alloc) if len(row.category) > 0 else "",
					meta       = strings.clone(row.meta, alloc) if len(row.meta) > 0 else "",
					file_path  = dec_fp,
					content    = dec_ct,
					ai_learn   = row.ai_learn,
					created_at = strings.clone(row.created_at, alloc) if len(row.created_at) > 0 else "",
				}
				v_pos[idx] = pos + 1
			}
		}

		prep_rows, prerr := db.query(
			Export_Prep_Row,
			c,
			"SELECT id, profile_id, role_id, kind, prompt, hint, user_notes, source, done, sort_order FROM prep_items WHERE profile_id = ? ORDER BY sort_order ASC, id ASC",
			db.arg(p.profile_id),
			allocator = context.temp_allocator,
		)
		if !db.error_ok(prerr) {
			return prerr
		}
		defer db.free_rows(Export_Prep_Row, prep_rows, context.temp_allocator)
		if len(prep_rows) > 0 {
			pr_counts := make([]int, len(entries), context.temp_allocator)
			for row in prep_rows {
				if idx, ok := role_idx[row.role_id]; ok {
					pr_counts[idx] += 1
				}
			}
			pr_pos := make([]int, len(entries), context.temp_allocator)
			for cnt, i in pr_counts {
				if cnt > 0 {
					entries[i].prep_items = make([]model.Prep_Item, cnt, alloc)
				}
			}
			for row in prep_rows {
				idx, ok := role_idx[row.role_id]
				if !ok { continue }
				pos := pr_pos[idx]
				entries[idx].prep_items[pos] = model.Prep_Item{
					id         = row.id,
					profile_id = row.profile_id,
					role_id    = row.role_id,
					kind       = model.prep_kind_from_label(row.kind),
					prompt     = strings.clone(row.prompt, alloc) if len(row.prompt) > 0 else "",
					hint       = strings.clone(row.hint, alloc) if len(row.hint) > 0 else "",
					user_notes = strings.clone(row.user_notes, alloc) if len(row.user_notes) > 0 else "",
					source     = strings.clone(row.source, alloc) if len(row.source) > 0 else "",
					done       = row.done,
					sort_order = row.sort_order,
				}
				pr_pos[idx] = pos + 1
			}
		}

		return {}
	})

	if !db.error_ok(err) {
		model.destroy_workspace_snapshot(&ctx.snap, allocator)
		return {}, err
	}
	return ctx.snap, {}
}

@(private="file")
Existing_Secondary_Resume :: struct {
	label_lower: string,
	mode:        model.Resume_Mode,
	file_path:   string,
	body_text:   string,
}

@(private="file")
Import_Snapshot_Ctx :: struct {
	profile_id:        i64,
	snap:              model.Workspace_Snapshot,
	preserve_ai_learn: bool,
	cipher:            ^sec.Cipher,
	omit_notes:        bool,
	imported_roles:    int,
	skipped_roles:     int,
}

@(private="file")
role_exists_locked :: proc(c: ^db.DB, profile_id: i64, canon_url: string, company: string, title: string) -> (bool, db.Error) {
	if len(canon_url) > 0 {
		_, found, qerr := db.query_one(
			i64,
			c,
			"SELECT id FROM roles WHERE profile_id = ? AND apply_url = ? LIMIT 1",
			db.arg(profile_id),
			db.arg(canon_url),
		)
		if !db.error_ok(qerr) {
			return false, qerr
		}
		if found {
			return true, {}
		}
	}
	_, found2, qerr2 := db.query_one(
		i64,
		c,
		"SELECT id FROM roles WHERE profile_id = ? AND LOWER(company) = LOWER(?) AND LOWER(title) = LOWER(?) LIMIT 1",
		db.arg(profile_id),
		db.arg(strings.trim_space(company)),
		db.arg(strings.trim_space(title)),
	)
	return found2, qerr2
}

import_profile_snapshot :: proc(
	s: ^Store,
	profile_id: i64,
	snap: model.Workspace_Snapshot,
	preserve_ai_learn := false,
) -> (int, int, db.Error) {
	if s == nil || s.conn == nil {
		return 0, 0, db.make_error(.Closed, "store is closed")
	}
	ctx := Import_Snapshot_Ctx{
		profile_id        = profile_id,
		snap              = snap,
		preserve_ai_learn = preserve_ai_learn,
		cipher            = s.cipher,
		omit_notes        = is_encrypted(s),
	}
	err := db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Import_Snapshot_Ctx)u
		existing_prof, pfound, pcheck := db.query_one(
			Export_Profile_Row,
			c,
			"SELECT id, slug, display_name, first_name, email, monogram, subtitle, agent_instructions, target_role, target_location, target_min_comp, base_cover_letter_path, enc_version, quote_idx, created_at, updated_at FROM profiles WHERE id = ?",
			db.arg(p.profile_id),
			allocator = context.temp_allocator,
		)
		if !db.error_ok(pcheck) {
			return pcheck
		}
		if !pfound {
			return db.make_error(.Not_Found, "profile not found")
		}
		defer db.free_row(Export_Profile_Row, &existing_prof, context.temp_allocator)

		trimmed_instr := strings.trim_space(p.snap.profile.agent_instructions)
		trimmed_base_cl := strings.trim_space(p.snap.profile.base_cover_letter_path)
		trimmed_tr := strings.trim_space(p.snap.profile.target_role)
		trimmed_tl := strings.trim_space(p.snap.profile.target_location)
		trimmed_tc := strings.trim_space(p.snap.profile.target_min_comp)

		has_new_instr := len(trimmed_instr) > 0 && len(trimmed_instr) <= MAX_AGENT_INSTRUCTIONS_BYTES
		has_new_base_cl := len(trimmed_base_cl) > 0 && len(trimmed_base_cl) <= 4096 && !sys.has_control_bytes(trimmed_base_cl) && !sys.has_dotdot_segment(trimmed_base_cl)
		if has_new_instr || has_new_base_cl {
			final_instr := trimmed_instr
			if !has_new_instr {
				dec_i, dierr := decrypt_col(p.cipher, existing_prof.agent_instructions, existing_prof.enc_version, p.profile_id, "profiles", "agent_instructions", context.temp_allocator)
				if !db.error_ok(dierr) { return dierr }
				final_instr = dec_i
			}
			final_base_cl := trimmed_base_cl
			if !has_new_base_cl {
				dec_b, dberr := decrypt_col(p.cipher, existing_prof.base_cover_letter_path, existing_prof.enc_version, p.profile_id, "profiles", "base_cover_letter_path", context.temp_allocator)
				if !db.error_ok(dberr) { return dberr }
				final_base_cl = dec_b
			}
			enc_in, in_ver, ein := encrypt_col(p.cipher, final_instr, p.profile_id, "profiles", "agent_instructions", context.temp_allocator)
			if !db.error_ok(ein) { return ein }
			enc_cl, _, ecl := encrypt_col(p.cipher, final_base_cl, p.profile_id, "profiles", "base_cover_letter_path", context.temp_allocator)
			if !db.error_ok(ecl) { return ecl }
			if _, pierr := db.exec(
				c,
				"UPDATE profiles SET agent_instructions = ?, base_cover_letter_path = ?, enc_version = ?, updated_at = datetime('now') WHERE id = ?",
				db.arg(enc_in),
				db.arg(enc_cl),
				db.arg(in_ver),
				db.arg(p.profile_id),
			); !db.error_ok(pierr) {
				return pierr
			}
		}

		final_tr := trimmed_tr if (len(trimmed_tr) > 0 && len(trimmed_tr) <= MAX_PROFILE_SEARCH_PREF_BYTES && !sys.has_control_bytes(trimmed_tr)) else existing_prof.target_role
		final_tl := trimmed_tl if (len(trimmed_tl) > 0 && len(trimmed_tl) <= MAX_PROFILE_SEARCH_PREF_BYTES && !sys.has_control_bytes(trimmed_tl)) else existing_prof.target_location
		final_tc := trimmed_tc if (len(trimmed_tc) > 0 && len(trimmed_tc) <= MAX_PROFILE_SEARCH_PREF_BYTES && !sys.has_control_bytes(trimmed_tc)) else existing_prof.target_min_comp
		if final_tr != existing_prof.target_role || final_tl != existing_prof.target_location || final_tc != existing_prof.target_min_comp {
			if _, sperr := db.exec(
				c,
				"UPDATE profiles SET target_role = ?, target_location = ?, target_min_comp = ?, updated_at = datetime('now') WHERE id = ?",
				db.arg(final_tr),
				db.arg(final_tl),
				db.arg(final_tc),
				db.arg(p.profile_id),
			); !db.error_ok(sperr) {
				return sperr
			}
		}

		for rule in p.snap.blocklist_rules {
			if len(strings.trim_space(rule.pattern)) == 0 {
				continue
			}
			if _, _, blerr := upsert_blocklist_rule_locked(c, p.profile_id, rule); !db.error_ok(blerr) {
				return blerr
			}
		}

		for lead in p.snap.discovery_leads {
			if len(strings.trim_space(lead.lead_key)) == 0 && len(strings.trim_space(lead.url)) == 0 && len(strings.trim_space(lead.title)) == 0 {
				continue
			}
			if _, _, dlerr := upsert_discovery_lead_locked(c, p.profile_id, lead, true); !db.error_ok(dlerr) {
				return dlerr
			}
		}

		for mem_entry in p.snap.discovery_memory {
			if len(strings.trim_space(mem_entry.canonical_key)) == 0 && len(strings.trim_space(mem_entry.url)) == 0 && (len(strings.trim_space(mem_entry.company)) == 0 || len(strings.trim_space(mem_entry.title)) == 0) {
				continue
			}
			if _, _, dmerr := upsert_discovery_memory_locked(c, p.profile_id, mem_entry, 0, true); !db.error_ok(dmerr) {
				return dmerr
			}
		}

		existing_sec := make([dynamic]Existing_Secondary_Resume, 0, 4, context.temp_allocator)
		sec_rows, sec_err := db.query(
			Export_Resume_Row,
			c,
			"SELECT id, profile_id, label, mode, file_path, body_text, is_primary, enc_version, updated_at FROM resumes WHERE profile_id = ? AND is_primary = 0 ORDER BY id ASC",
			db.arg(p.profile_id),
			allocator = context.temp_allocator,
		)
		if !db.error_ok(sec_err) {
			return sec_err
		}
		defer db.free_rows(Export_Resume_Row, sec_rows, context.temp_allocator)
		for sr in sec_rows {
			dfp, e1 := decrypt_col(p.cipher, sr.file_path, sr.enc_version, sr.profile_id, "resumes", "file_path", context.temp_allocator)
			if !db.error_ok(e1) { return e1 }
			dbt, e2 := decrypt_col(p.cipher, sr.body_text, sr.enc_version, sr.profile_id, "resumes", "body_text", context.temp_allocator)
			if !db.error_ok(e2) { return e2 }
			append(&existing_sec, Existing_Secondary_Resume{
				label_lower = strings.to_lower(strings.trim_space(sr.label), context.temp_allocator),
				mode        = model.resume_mode_from_label(sr.mode),
				file_path   = dfp,
				body_text   = dbt,
			})
		}

		for res in p.snap.resumes {
			lbl := res.label if len(strings.trim_space(res.label)) > 0 else "Primary Resume"
			if !res.is_primary {
				lbl_low := strings.to_lower(strings.trim_space(lbl), context.temp_allocator)
				dup := false
				for ex in existing_sec {
					if ex.label_lower == lbl_low && ex.mode == res.mode && ex.file_path == res.file_path && ex.body_text == res.body_text {
						dup = true
						break
					}
				}
				if dup {
					continue
				}
				append(&existing_sec, Existing_Secondary_Resume{
					label_lower = lbl_low,
					mode        = res.mode,
					file_path   = res.file_path,
					body_text   = res.body_text,
				})
			}

			enc_fp, enc_ver, e1 := encrypt_col(p.cipher, res.file_path, p.profile_id, "resumes", "file_path", context.temp_allocator)
			if !db.error_ok(e1) { return e1 }
			enc_bt, _, e2 := encrypt_col(p.cipher, res.body_text, p.profile_id, "resumes", "body_text", context.temp_allocator)
			if !db.error_ok(e2) { return e2 }
			if res.is_primary {
				_, rerr := db.exec(
					c,
					`INSERT INTO resumes(profile_id, label, mode, file_path, body_text, is_primary, enc_version, updated_at)
					 VALUES(?, ?, ?, ?, ?, 1, ?, datetime('now'))
					 ON CONFLICT(profile_id) WHERE is_primary = 1 DO UPDATE SET
					   label = excluded.label,
					   mode = excluded.mode,
					   file_path = excluded.file_path,
					   body_text = excluded.body_text,
					   enc_version = excluded.enc_version,
					   updated_at = datetime('now')`,
					db.arg(p.profile_id),
					db.arg(lbl),
					db.arg(model.resume_mode_label(res.mode)),
					db.arg(enc_fp),
					db.arg(enc_bt),
					db.arg(enc_ver),
				)
				if !db.error_ok(rerr) { return rerr }
			} else {
				_, rerr := db.exec(
					c,
					`INSERT INTO resumes(profile_id, label, mode, file_path, body_text, is_primary, enc_version, updated_at)
					 VALUES(?, ?, ?, ?, ?, 0, ?, datetime('now'))`,
					db.arg(p.profile_id),
					db.arg(lbl),
					db.arg(model.resume_mode_label(res.mode)),
					db.arg(enc_fp),
					db.arg(enc_bt),
					db.arg(enc_ver),
				)
				if !db.error_ok(rerr) { return rerr }
			}
		}

		for src in p.snap.job_sources {
			if len(strings.trim_space(src.slug_or_url)) == 0 {
				continue
			}
			if _, _, serr := upsert_job_source_locked(c, p.profile_id, src); !db.error_ok(serr) {
				return serr
			}
		}

		if p.snap.has_taste {
			t := p.snap.taste
			enc_b, t_ver, et1 := encrypt_col(p.cipher, t.learned_boosts, p.profile_id, "profile_taste", "learned_boosts", context.temp_allocator)
			if !db.error_ok(et1) { return et1 }
			enc_p, _, et2 := encrypt_col(p.cipher, t.learned_penalties, p.profile_id, "profile_taste", "learned_penalties", context.temp_allocator)
			if !db.error_ok(et2) { return et2 }
			_, terr := db.exec(
				c,
				`INSERT INTO profile_taste(
					profile_id, target_titles, target_keywords, avoid_keywords,
					preferred_industries, avoided_industries, preferred_work_mode,
					min_comp_k, learned_boosts, learned_penalties, resume_hash,
					enc_version, updated_at
				) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, datetime('now'))
				ON CONFLICT(profile_id) DO UPDATE SET
					target_titles = excluded.target_titles,
					target_keywords = excluded.target_keywords,
					avoid_keywords = excluded.avoid_keywords,
					preferred_industries = excluded.preferred_industries,
					avoided_industries = excluded.avoided_industries,
					preferred_work_mode = excluded.preferred_work_mode,
					min_comp_k = excluded.min_comp_k,
					learned_boosts = excluded.learned_boosts,
					learned_penalties = excluded.learned_penalties,
					resume_hash = excluded.resume_hash,
					enc_version = excluded.enc_version,
					updated_at = datetime('now')`,
				db.arg(p.profile_id),
				db.arg(t.target_titles),
				db.arg(t.target_keywords),
				db.arg(t.avoid_keywords),
				db.arg(t.preferred_industries),
				db.arg(t.avoided_industries),
				db.arg(model.work_mode_label(t.preferred_work_mode)),
				db.arg(t.min_comp_k),
				db.arg(enc_b),
				db.arg(enc_p),
				db.arg(t.resume_hash),
				db.arg(t_ver),
			)
			if !db.error_ok(terr) { return terr }
		}

		for entry in p.snap.roles {
			r := entry.role
			company := strings.trim_space(r.company)
			title := strings.trim_space(r.title)
			if len(company) == 0 || len(title) == 0 {
				p.skipped_roles += 1
				continue
			}
			canon := model.canonicalize_job_url(r.apply_url, context.temp_allocator)
			exists, eerr := role_exists_locked(c, p.profile_id, canon, company, title)
			if !db.error_ok(eerr) { return eerr }
			if exists {
				p.skipped_roles += 1
				continue
			}

			eff_slug := r.slug
			if len(eff_slug) == 0 {
				eff_slug = make_slug(fmt.tprintf("%s-%s", company, title), context.temp_allocator)
			}
			eff_age := r.age_label if len(r.age_label) > 0 else "Today"
			rres, rierr := db.exec(
				c,
				`INSERT INTO roles(
					profile_id, slug, company, title, comp_display, pay_max_k,
					location, work_mode, fit_score, fit_tier, age_label, age_days,
					stage, stage_note, source, org_note, apply_url, why_fits,
					vibe_source, vibe_text, stretch_note, full_jd_mandate,
					full_jd_responsibilities, full_jd_requirements, full_jd_benefits,
					feedback, is_new, sort_order, is_stale, last_checked_at,
					stale_reason, is_archived, created_at, updated_at
				) VALUES(
					?, ?, ?, ?, ?, ?,
					?, ?, ?, ?, ?, ?,
					?, ?, ?, ?, ?, ?,
					?, ?, ?, ?,
					?, ?, ?,
					?, ?, ?, ?, ?,
					?, ?, datetime('now'), datetime('now')
				)`,
				db.arg(p.profile_id),
				db.arg(eff_slug),
				db.arg(company),
				db.arg(title),
				db.arg(r.comp_display),
				db.arg(r.pay_max_k),
				db.arg(r.location),
				db.arg(model.work_mode_label(r.work_mode)),
				db.arg(r.fit_score),
				db.arg(model.fit_tier_label(r.fit_tier)),
				db.arg(eff_age),
				db.arg(r.age_days),
				db.arg(model.stage_label(r.stage)),
				db.arg(r.stage_note),
				db.arg(r.source),
				db.arg(r.org_note),
				db.arg(canon),
				db.arg(r.why_fits),
				db.arg(r.vibe_source),
				db.arg(r.vibe_text),
				db.arg(r.stretch_note),
				db.arg(r.full_jd_mandate),
				db.arg(r.full_jd_responsibilities),
				db.arg(r.full_jd_requirements),
				db.arg(r.full_jd_benefits),
				db.arg(model.feedback_label(r.feedback)),
				db.arg(r.is_new),
				db.arg(r.sort_order),
				db.arg(r.is_stale),
				db.arg(r.last_checked_at),
				db.arg(r.stale_reason),
				db.arg(r.is_archived),
			)
			if !db.error_ok(rierr) { return rierr }
			new_rid := rres.last_insert_rowid

			for nt in entry.notes {
				trimmed_body := strings.trim_space(nt.body)
				if len(trimmed_body) == 0 {
					continue
				}
				enc_nt, nt_ver, ent := encrypt_col(p.cipher, trimmed_body, p.profile_id, "role_notes", "body", context.temp_allocator)
				if !db.error_ok(ent) { return ent }
				ai_flag := nt.ai_learn if p.preserve_ai_learn else false
				ts := nt.created_at if len(nt.created_at) > 0 else "Imported"
				if _, nerr := db.exec(
					c,
					`INSERT INTO role_notes(profile_id, role_id, body, ai_learn, enc_version, created_at, updated_at)
					 VALUES(?, ?, ?, ?, ?, ?, datetime('now'))`,
					db.arg(p.profile_id),
					db.arg(new_rid),
					db.arg(enc_nt),
					db.arg(ai_flag),
					db.arg(nt_ver),
					db.arg(ts),
				); !db.error_ok(nerr) {
					return nerr
				}
			}

			if entry.has_cover_letter {
				enc_cl, cl_ver, ecl := encrypt_col(p.cipher, entry.cover_letter.body, p.profile_id, "cover_letters", "body", context.temp_allocator)
				if !db.error_ok(ecl) { return ecl }
				enc_cl_fp, _, ecl2 := encrypt_col(p.cipher, entry.cover_letter.file_path, p.profile_id, "cover_letters", "file_path", context.temp_allocator)
				if !db.error_ok(ecl2) { return ecl2 }
				if _, clerr := db.exec(
					c,
					`INSERT INTO cover_letters(profile_id, role_id, body, file_path, saved, enc_version, updated_at)
					 VALUES(?, ?, ?, ?, ?, ?, datetime('now'))`,
					db.arg(p.profile_id),
					db.arg(new_rid),
					db.arg(enc_cl),
					db.arg(enc_cl_fp),
					db.arg(entry.cover_letter.saved),
					db.arg(cl_ver),
				); !db.error_ok(clerr) {
					return clerr
				}
			}

			if entry.has_offer {
				o := entry.offer
				enc_on, o_ver, eo := encrypt_col(p.cipher, o.notes, p.profile_id, "offer_details", "notes", context.temp_allocator)
				if !db.error_ok(eo) { return eo }
				if _, oerr := db.exec(
					c,
					`INSERT INTO offer_details(profile_id, role_id, base_salary, annual_bonus, equity, sign_on, deadline, benefits, notes, enc_version, updated_at)
					 VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, datetime('now'))`,
					db.arg(p.profile_id),
					db.arg(new_rid),
					db.arg(o.base_salary),
					db.arg(o.annual_bonus),
					db.arg(o.equity),
					db.arg(o.sign_on),
					db.arg(o.deadline),
					db.arg(o.benefits),
					db.arg(enc_on),
					db.arg(o_ver),
				); !db.error_ok(oerr) {
					return oerr
				}
			}

			for vt in entry.vault_items {
				vtitle := strings.trim_space(vt.title)
				if len(vtitle) == 0 {
					continue
				}
				enc_vfp, v_ver, ev1 := encrypt_col(p.cipher, vt.file_path, p.profile_id, "offer_vault_items", "file_path", context.temp_allocator)
				if !db.error_ok(ev1) { return ev1 }
				enc_vct, _, ev2 := encrypt_col(p.cipher, vt.content, p.profile_id, "offer_vault_items", "content", context.temp_allocator)
				if !db.error_ok(ev2) { return ev2 }
				ai_flag := vt.ai_learn if p.preserve_ai_learn else false
				ts := vt.created_at if len(vt.created_at) > 0 else "Imported"
				if _, verr := db.exec(
					c,
					`INSERT INTO offer_vault_items(profile_id, role_id, kind, title, category, meta, file_path, content, ai_learn, enc_version, created_at)
					 VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
					db.arg(p.profile_id),
					db.arg(new_rid),
					db.arg(model.vault_kind_label(vt.kind)),
					db.arg(vtitle),
					db.arg(vt.category),
					db.arg(vt.meta),
					db.arg(enc_vfp),
					db.arg(enc_vct),
					db.arg(ai_flag),
					db.arg(v_ver),
					db.arg(ts),
				); !db.error_ok(verr) {
					return verr
				}
			}

			for pr, p_idx in entry.prep_items {
				if len(strings.trim_space(pr.prompt)) == 0 {
					continue
				}
				ord := pr.sort_order if pr.sort_order > 0 else p_idx
				if _, prerr := db.exec(
					c,
					`INSERT INTO prep_items(profile_id, role_id, kind, prompt, hint, user_notes, source, done, sort_order)
					 VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)`,
					db.arg(p.profile_id),
					db.arg(new_rid),
					db.arg(model.prep_kind_label(pr.kind)),
					db.arg(pr.prompt),
					db.arg(pr.hint),
					db.arg(pr.user_notes),
					db.arg(pr.source),
					db.arg(pr.done),
					db.arg(ord),
				); !db.error_ok(prerr) {
					return prerr
				}
			}

			if ferr := sync_role_fts_locked(c, new_rid, p.omit_notes); !db.error_ok(ferr) {
				return ferr
			}
			p.imported_roles += 1
		}

		return {}
	})
	if !db.error_ok(err) {
		return 0, 0, err
	}
	return ctx.imported_roles, ctx.skipped_roles, {}
}

@(private="file")
Import_CSV_Ctx :: struct {
	profile_id:      i64,
	entries:         []model.CSV_Role_Import,
	cipher:          ^sec.Cipher,
	omit_notes:      bool,
	imported:        int,
	dup_skipped:     int,
	blocked_skipped: int,
}

import_csv_roles_batch_detailed :: proc(
	s: ^Store,
	profile_id: i64,
	entries: []model.CSV_Role_Import,
) -> (imported: int, dup_skipped: int, blocked_skipped: int, err: db.Error) {
	if s == nil || s.conn == nil {
		return 0, 0, 0, db.make_error(.Closed, "store is closed")
	}
	ctx := Import_CSV_Ctx{
		profile_id = profile_id,
		entries    = entries,
		cipher     = s.cipher,
		omit_notes = is_encrypted(s),
	}
	tx_err := db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Import_CSV_Ctx)u
		_, pfound, pcheck := db.query_one(i64, c, "SELECT id FROM profiles WHERE id = ?", db.arg(p.profile_id))
		if !db.error_ok(pcheck) {
			return pcheck
		}
		if !pfound {
			return db.make_error(.Not_Found, "profile not found")
		}
		if len(p.entries) == 0 {
			return {}
		}
		bl_rules, bl_err := list_blocklist_rules_locked(c, p.profile_id, true, context.temp_allocator)
		if !db.error_ok(bl_err) {
			return bl_err
		}
		for entry in p.entries {
			r := entry.role
			company := strings.trim_space(r.company)
			title := strings.trim_space(r.title)
			if len(company) == 0 || len(title) == 0 {
				p.dup_skipped += 1
				continue
			}
			canon := model.canonicalize_job_url(r.apply_url, context.temp_allocator)
			if blocked, _ := model.role_matches_blocklist(company, title, canon, bl_rules); blocked {
				p.blocked_skipped += 1
				continue
			}
			exists, eerr := role_exists_locked(c, p.profile_id, canon, company, title)
			if !db.error_ok(eerr) { return eerr }
			if exists {
				p.dup_skipped += 1
				continue
			}

			eff_slug := r.slug
			if len(eff_slug) == 0 {
				eff_slug = make_slug(fmt.tprintf("%s-%s", company, title), context.temp_allocator)
			}
			eff_age := r.age_label if len(r.age_label) > 0 else "Today"
			rres, rierr := db.exec(
				c,
				`INSERT INTO roles(
					profile_id, slug, company, title, comp_display, pay_max_k,
					location, work_mode, fit_score, fit_tier, age_label, age_days,
					stage, stage_note, source, org_note, apply_url, why_fits,
					vibe_source, vibe_text, stretch_note, full_jd_mandate,
					full_jd_responsibilities, full_jd_requirements, full_jd_benefits,
					feedback, is_new, sort_order, is_stale, last_checked_at,
					stale_reason, is_archived, created_at, updated_at
				) VALUES(
					?, ?, ?, ?, ?, ?,
					?, ?, ?, ?, ?, ?,
					?, ?, ?, ?, ?, ?,
					?, ?, ?, ?,
					?, ?, ?,
					?, 1, ?, ?, ?,
					?, ?, datetime('now'), datetime('now')
				)`,
				db.arg(p.profile_id),
				db.arg(eff_slug),
				db.arg(company),
				db.arg(title),
				db.arg(r.comp_display),
				db.arg(r.pay_max_k),
				db.arg(r.location),
				db.arg(model.work_mode_label(r.work_mode)),
				db.arg(r.fit_score),
				db.arg(model.fit_tier_label(r.fit_tier)),
				db.arg(eff_age),
				db.arg(r.age_days),
				db.arg(model.stage_label(r.stage)),
				db.arg(r.stage_note),
				db.arg(r.source),
				db.arg(r.org_note),
				db.arg(canon),
				db.arg(r.why_fits),
				db.arg(r.vibe_source),
				db.arg(r.vibe_text),
				db.arg(r.stretch_note),
				db.arg(r.full_jd_mandate),
				db.arg(r.full_jd_responsibilities),
				db.arg(r.full_jd_requirements),
				db.arg(r.full_jd_benefits),
				db.arg(model.feedback_label(r.feedback)),
				db.arg(r.sort_order),
				db.arg(r.is_stale),
				db.arg(r.last_checked_at),
				db.arg(r.stale_reason),
				db.arg(r.is_archived),
			)
			if !db.error_ok(rierr) { return rierr }
			new_rid := rres.last_insert_rowid

			trimmed_note := strings.trim_space(entry.note_body)
			if len(trimmed_note) > 0 {
				enc_nt, nt_ver, ent := encrypt_col(p.cipher, trimmed_note, p.profile_id, "role_notes", "body", context.temp_allocator)
				if !db.error_ok(ent) { return ent }
				if _, nerr := db.exec(
					c,
					`INSERT INTO role_notes(profile_id, role_id, body, ai_learn, enc_version, created_at, updated_at)
					 VALUES(?, ?, ?, 0, ?, 'Imported', datetime('now'))`,
					db.arg(p.profile_id),
					db.arg(new_rid),
					db.arg(enc_nt),
					db.arg(nt_ver),
				); !db.error_ok(nerr) {
					return nerr
				}
			}

			if ferr := sync_role_fts_locked(c, new_rid, p.omit_notes); !db.error_ok(ferr) {
				return ferr
			}
			p.imported += 1
		}
		return {}
	})
	if !db.error_ok(tx_err) {
		return 0, 0, 0, tx_err
	}
	return ctx.imported, ctx.dup_skipped, ctx.blocked_skipped, {}
}

import_csv_roles_batch :: proc(
	s: ^Store,
	profile_id: i64,
	entries: []model.CSV_Role_Import,
) -> (int, int, db.Error) {
	imp, dup, blk, err := import_csv_roles_batch_detailed(s, profile_id, entries)
	return imp, dup + blk, err
}
