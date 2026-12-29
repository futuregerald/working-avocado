package wa_store

import "core:fmt"
import "core:strings"
import "jatelo:db"
import "../model"
import "../sec"

@(private="file")
Export_Profile_Row :: struct {
	id:           i64,
	slug:         string,
	display_name: string,
	first_name:   string,
	email:        string,
	monogram:     string,
	subtitle:     string,
	quote_idx:    int,
	created_at:   string,
	updated_at:   string,
}

export_profile_snapshot :: proc(
	s: ^Store,
	profile_id: i64,
	allocator := context.allocator,
) -> (model.Workspace_Snapshot, db.Error) {
	if s == nil || s.conn == nil {
		return {}, db.make_error(.Closed, "store is closed")
	}

	prow, found, perr := db.query_one(
		Export_Profile_Row,
		s.conn,
		"SELECT id, slug, display_name, first_name, email, monogram, subtitle, quote_idx, created_at, updated_at FROM profiles WHERE id = ?",
		db.arg(profile_id),
		allocator = allocator,
	)
	if !db.error_ok(perr) {
		return {}, perr
	}
	if !found {
		return {}, db.make_error(.Not_Found, "profile not found")
	}

	ts, _, terr := db.query_one(string, s.conn, "SELECT strftime('%Y-%m-%dT%H:%M:%SZ', 'now')", allocator = allocator)
	if !db.error_ok(terr) {
		db.free_row(Export_Profile_Row, &prow, allocator)
		return {}, terr
	}

	snap := model.Workspace_Snapshot{
		schema_version = CURRENT_SCHEMA_VERSION,
		exported_at    = ts,
		profile = model.Profile{
			id           = prow.id,
			slug         = prow.slug,
			display_name = prow.display_name,
			first_name   = prow.first_name,
			email        = prow.email,
			monogram     = prow.monogram,
			subtitle     = prow.subtitle,
			quote_idx    = prow.quote_idx,
			created_at   = prow.created_at,
			updated_at   = prow.updated_at,
		},
	}

	resumes, rerr := list_resumes(s, profile_id, allocator)
	if !db.error_ok(rerr) {
		model.destroy_workspace_snapshot(&snap, allocator)
		return {}, rerr
	}
	snap.resumes = resumes

	sources, serr := list_job_sources(s, profile_id, false, allocator)
	if !db.error_ok(serr) {
		model.destroy_workspace_snapshot(&snap, allocator)
		return {}, serr
	}
	snap.job_sources = sources

	taste, has_taste, tterr := get_profile_taste(s, profile_id, allocator)
	if !db.error_ok(tterr) {
		model.destroy_workspace_snapshot(&snap, allocator)
		return {}, tterr
	}
	snap.taste = taste
	snap.has_taste = has_taste

	roles, lerr := list_roles(s, profile_id, allocator, true)
	if !db.error_ok(lerr) {
		model.destroy_workspace_snapshot(&snap, allocator)
		return {}, lerr
	}

	if len(roles) > 0 {
		entries := make([]model.Role_Snapshot_Entry, len(roles), allocator)
		for i in 0 ..< len(roles) {
			entries[i].role = roles[i]
		}
		delete(roles, allocator)
		snap.roles = entries

		for i in 0 ..< len(snap.roles) {
			rid := snap.roles[i].role.id
			notes, nerr := list_notes(s, profile_id, rid, allocator)
			if !db.error_ok(nerr) {
				model.destroy_workspace_snapshot(&snap, allocator)
				return {}, nerr
			}
			snap.roles[i].notes = notes

			cl, has_cl, clerr := get_cover_letter(s, profile_id, rid, allocator)
			if !db.error_ok(clerr) {
				model.destroy_workspace_snapshot(&snap, allocator)
				return {}, clerr
			}
			snap.roles[i].cover_letter = cl
			snap.roles[i].has_cover_letter = has_cl

			off, has_off, oerr := get_offer(s, profile_id, rid, allocator)
			if !db.error_ok(oerr) {
				model.destroy_workspace_snapshot(&snap, allocator)
				return {}, oerr
			}
			snap.roles[i].offer = off
			snap.roles[i].has_offer = has_off

			vault, verr := list_vault_items(s, profile_id, rid, allocator)
			if !db.error_ok(verr) {
				model.destroy_workspace_snapshot(&snap, allocator)
				return {}, verr
			}
			snap.roles[i].vault_items = vault

			preps, prerr := list_prep_items(s, profile_id, rid, allocator)
			if !db.error_ok(prerr) {
				model.destroy_workspace_snapshot(&snap, allocator)
				return {}, prerr
			}
			snap.roles[i].prep_items = preps
		}
	}

	return snap, {}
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
		_, pfound, pcheck := db.query_one(i64, c, "SELECT id FROM profiles WHERE id = ?", db.arg(p.profile_id))
		if !db.error_ok(pcheck) {
			return pcheck
		}
		if !pfound {
			return db.make_error(.Not_Found, "profile not found")
		}

		for res in p.snap.resumes {
			enc_fp, enc_ver, e1 := encrypt_col(p.cipher, res.file_path, p.profile_id, "resumes", "file_path", context.temp_allocator)
			if !db.error_ok(e1) { return e1 }
			enc_bt, _, e2 := encrypt_col(p.cipher, res.body_text, p.profile_id, "resumes", "body_text", context.temp_allocator)
			if !db.error_ok(e2) { return e2 }
			lbl := res.label if len(strings.trim_space(res.label)) > 0 else "Primary Resume"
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
				if _, clerr := db.exec(
					c,
					`INSERT INTO cover_letters(profile_id, role_id, body, saved, enc_version, updated_at)
					 VALUES(?, ?, ?, ?, ?, datetime('now'))`,
					db.arg(p.profile_id),
					db.arg(new_rid),
					db.arg(enc_cl),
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
	return ctx.imported_roles, ctx.skipped_roles, err
}

@(private="file")
Import_CSV_Ctx :: struct {
	profile_id: i64,
	entries:    []model.CSV_Role_Import,
	cipher:     ^sec.Cipher,
	omit_notes: bool,
	imported:   int,
	skipped:    int,
}

import_csv_roles_batch :: proc(
	s: ^Store,
	profile_id: i64,
	entries: []model.CSV_Role_Import,
) -> (int, int, db.Error) {
	if s == nil || s.conn == nil {
		return 0, 0, db.make_error(.Closed, "store is closed")
	}
	if len(entries) == 0 {
		return 0, 0, {}
	}
	ctx := Import_CSV_Ctx{
		profile_id = profile_id,
		entries    = entries,
		cipher     = s.cipher,
		omit_notes = is_encrypted(s),
	}
	err := db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Import_CSV_Ctx)u
		for entry in p.entries {
			r := entry.role
			company := strings.trim_space(r.company)
			title := strings.trim_space(r.title)
			if len(company) == 0 || len(title) == 0 {
				p.skipped += 1
				continue
			}
			canon := model.canonicalize_job_url(r.apply_url, context.temp_allocator)
			exists, eerr := role_exists_locked(c, p.profile_id, canon, company, title)
			if !db.error_ok(eerr) { return eerr }
			if exists {
				p.skipped += 1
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
	return ctx.imported, ctx.skipped, err
}
