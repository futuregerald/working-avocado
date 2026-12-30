package wa_store

import "core:mem"
import "core:strings"
import "jatelo:db"
import "../model"
import "../sys"

@(private="file")
Job_Source_Row :: struct {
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

list_job_sources :: proc(
	s: ^Store,
	profile_id: i64,
	enabled_only := false,
	allocator := context.allocator,
) -> ([]model.Job_Source, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	sql := `SELECT id, profile_id, kind, slug_or_url, label, enabled, auto_discovered, last_checked_at, last_error, created_at
		FROM job_sources WHERE profile_id = ? ORDER BY enabled DESC, id ASC`
	if enabled_only {
		sql = `SELECT id, profile_id, kind, slug_or_url, label, enabled, auto_discovered, last_checked_at, last_error, created_at
			FROM job_sources WHERE profile_id = ? AND enabled = 1 ORDER BY id ASC`
	}
	rows, err := db.query(Job_Source_Row, s.conn, sql, db.arg(profile_id), allocator = allocator)
	if !db.error_ok(err) || len(rows) == 0 {
		return nil, err
	}
	out := make([]model.Job_Source, len(rows), allocator)
	for r, i in rows {
		k := model.job_source_kind_from_label(r.kind)
		if len(r.kind) > 0 { delete(r.kind, allocator) }
		out[i] = model.Job_Source{
			id              = r.id,
			profile_id      = r.profile_id,
			kind            = k,
			slug_or_url     = r.slug_or_url,
			label           = r.label,
			enabled         = r.enabled,
			auto_discovered = r.auto_discovered,
			last_checked_at = r.last_checked_at,
			last_error      = r.last_error,
			created_at      = r.created_at,
		}
	}
	delete(rows, allocator)
	return out, {}
}

@(private="package")
upsert_job_source_locked :: proc(
	c: ^db.DB,
	profile_id: i64,
	src: model.Job_Source,
) -> (i64, bool, db.Error) {
	trimmed := strings.trim_space(src.slug_or_url)
	if len(trimmed) == 0 {
		return 0, false, db.make_error(.Invalid_Arg, "job source slug_or_url cannot be empty")
	}
	norm := trimmed
	if src.kind == .Careers_URL || src.kind == .RSS_Blog {
		norm = model.canonicalize_job_url(trimmed, context.temp_allocator)
	} else {
		norm = strings.to_lower(trimmed, context.temp_allocator)
	}
	lbl := strings.trim_space(src.label)
	if len(lbl) == 0 {
		lbl = norm
	}
	kind_lbl := model.job_source_kind_label(src.kind)
	existing_id, found, qerr := db.query_one(
		i64,
		c,
		"SELECT id FROM job_sources WHERE profile_id = ? AND kind = ? AND slug_or_url = ?",
		db.arg(profile_id),
		db.arg(kind_lbl),
		db.arg(norm),
	)
	if !db.error_ok(qerr) {
		return 0, false, qerr
	}
	if found {
		if len(lbl) > 0 {
			_, uerr := db.exec(
				c,
				"UPDATE job_sources SET label = CASE WHEN label = '' THEN ? ELSE label END WHERE id = ? AND profile_id = ?",
				db.arg(lbl),
				db.arg(existing_id),
				db.arg(profile_id),
			)
			if !db.error_ok(uerr) {
				return 0, false, uerr
			}
		}
		return existing_id, false, {}
	}
	res, ierr := db.exec(
		c,
		`INSERT INTO job_sources(profile_id, kind, slug_or_url, label, enabled, auto_discovered, last_checked_at, last_error, created_at)
		 VALUES(?, ?, ?, ?, ?, ?, '', '', datetime('now'))`,
		db.arg(profile_id),
		db.arg(kind_lbl),
		db.arg(norm),
		db.arg(lbl),
		db.arg(src.enabled),
		db.arg(src.auto_discovered),
	)
	if !db.error_ok(ierr) {
		return 0, false, ierr
	}
	return res.last_insert_rowid, true, {}
}

@(private="file")
Upsert_Job_Source_Ctx :: struct {
	profile_id:   i64,
	src:          model.Job_Source,
	out_id:       i64,
	inserted_new: bool,
}

upsert_job_source :: proc(
	s: ^Store,
	profile_id: i64,
	src: model.Job_Source,
) -> (i64, bool, db.Error) {
	if s == nil || s.conn == nil {
		return 0, false, db.make_error(.Closed, "store is closed")
	}
	if len(strings.trim_space(src.slug_or_url)) == 0 {
		return 0, false, db.make_error(.Invalid_Arg, "job source slug_or_url cannot be empty")
	}
	ctx := Upsert_Job_Source_Ctx{
		profile_id = profile_id,
		src        = src,
	}
	err := db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Upsert_Job_Source_Ctx)u
		oid, ins, uerr := upsert_job_source_locked(c, p.profile_id, p.src)
		p.out_id = oid
		p.inserted_new = ins
		return uerr
	})
	return ctx.out_id, ctx.inserted_new, err
}

Source_Status_Update :: struct {
	source_id:  i64,
	last_error: string,
}

@(private="file")
Apply_Hunt_Batch_Ctx :: struct {
	profile_id:         i64,
	source_updates:     []Source_Status_Update,
	discovered_sources: []model.Job_Source,
	roles:              []model.Role,
	omit_notes:         bool,
	new_roles:          int,
	new_sources:        int,
}

apply_hunt_batch :: proc(
	s: ^Store,
	profile_id: i64,
	source_updates: []Source_Status_Update,
	discovered_sources: []model.Job_Source,
	roles: []model.Role,
) -> (new_roles: int, new_sources: int, err: db.Error) {
	if s == nil || s.conn == nil {
		return 0, 0, db.make_error(.Closed, "store is closed")
	}
	ctx := Apply_Hunt_Batch_Ctx{
		profile_id         = profile_id,
		source_updates     = source_updates,
		discovered_sources = discovered_sources,
		roles              = roles,
		omit_notes         = is_encrypted(s),
	}
	tx_err := db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Apply_Hunt_Batch_Ctx)u
		for su in p.source_updates {
			if su.source_id <= 0 {
				continue
			}
			_, uerr := db.exec(
				c,
				"UPDATE job_sources SET last_checked_at = datetime('now'), last_error = ? WHERE id = ? AND profile_id = ?",
				db.arg(su.last_error),
				db.arg(su.source_id),
				db.arg(p.profile_id),
			)
			if !db.error_ok(uerr) {
				return uerr
			}
		}
		for ns in p.discovered_sources {
			if len(strings.trim_space(ns.slug_or_url)) == 0 {
				continue
			}
			_, ins, serr := upsert_job_source_locked(c, p.profile_id, ns)
			if !db.error_ok(serr) {
				return serr
			}
			if ins {
				p.new_sources += 1
			}
		}
		bl_rules, bl_err := list_blocklist_rules_locked(c, p.profile_id, true, context.temp_allocator)
		if !db.error_ok(bl_err) {
			return bl_err
		}
		for r in p.roles {
			if len(strings.trim_space(r.company)) == 0 || len(strings.trim_space(r.title)) == 0 {
				continue
			}
			canon := model.canonicalize_job_url(r.apply_url, context.temp_allocator)
			if blocked, _ := model.role_matches_blocklist(r.company, r.title, canon, bl_rules); blocked {
				continue
			}
			_, ins, rerr := upsert_discovered_role_locked(c, p.profile_id, r, canon, p.omit_notes)
			if !db.error_ok(rerr) {
				return rerr
			}
			if ins {
				p.new_roles += 1
			}
		}
		return {}
	})
	return ctx.new_roles, ctx.new_sources, tx_err
}

@(private="file")
Apply_JD_Refresh_Ctx :: struct {
	profile_id:         i64,
	role_id:            i64,
	mandate:            string,
	responsibilities:   string,
	requirements:       string,
	benefits:           string,
	discovered_sources: []model.Job_Source,
	omit_notes:         bool,
}

apply_jd_refresh_batch :: proc(
	s: ^Store,
	profile_id: i64,
	role_id: i64,
	mandate: string,
	responsibilities: string,
	requirements: string,
	benefits: string,
	discovered_sources: []model.Job_Source,
) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	ctx := Apply_JD_Refresh_Ctx{
		profile_id         = profile_id,
		role_id            = role_id,
		mandate            = mandate,
		responsibilities   = responsibilities,
		requirements       = requirements,
		benefits           = benefits,
		discovered_sources = discovered_sources,
		omit_notes         = is_encrypted(s),
	}
	return db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Apply_JD_Refresh_Ctx)u
		res, uerr := db.exec(
			c,
			`UPDATE roles
			 SET full_jd_mandate = ?, full_jd_responsibilities = ?, full_jd_requirements = ?, full_jd_benefits = ?, updated_at = datetime('now')
			 WHERE id = ? AND profile_id = ?`,
			db.arg(p.mandate),
			db.arg(p.responsibilities),
			db.arg(p.requirements),
			db.arg(p.benefits),
			db.arg(p.role_id),
			db.arg(p.profile_id),
		)
		if !db.error_ok(uerr) {
			return uerr
		}
		if res.rows_affected == 0 {
			return db.make_error(.Not_Found, "role not found in profile")
		}
		if ferr := sync_role_fts_locked(c, p.role_id, p.omit_notes); !db.error_ok(ferr) {
			return ferr
		}
		for ns in p.discovered_sources {
			if len(strings.trim_space(ns.slug_or_url)) == 0 {
				continue
			}
			if _, _, serr := upsert_job_source_locked(c, p.profile_id, ns); !db.error_ok(serr) {
				return serr
			}
		}
		return {}
	})
}

set_job_source_enabled :: proc(s: ^Store, profile_id: i64, source_id: i64, enabled: bool) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	res, err := db.exec(
		s.conn,
		"UPDATE job_sources SET enabled = ? WHERE id = ? AND profile_id = ?",
		db.arg(enabled),
		db.arg(source_id),
		db.arg(profile_id),
	)
	if !db.error_ok(err) {
		return err
	}
	if res.rows_affected == 0 {
		return db.make_error(.Not_Found, "job source not found in profile")
	}
	return {}
}

update_job_source_status :: proc(s: ^Store, profile_id: i64, source_id: i64, last_error: string) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	res, err := db.exec(
		s.conn,
		"UPDATE job_sources SET last_checked_at = datetime('now'), last_error = ? WHERE id = ? AND profile_id = ?",
		db.arg(last_error),
		db.arg(source_id),
		db.arg(profile_id),
	)
	if !db.error_ok(err) {
		return err
	}
	if res.rows_affected == 0 {
		return db.make_error(.Not_Found, "job source not found in profile")
	}
	return {}
}

delete_job_source :: proc(s: ^Store, profile_id: i64, source_id: i64) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	res, err := db.exec(
		s.conn,
		"DELETE FROM job_sources WHERE id = ? AND profile_id = ?",
		db.arg(source_id),
		db.arg(profile_id),
	)
	if !db.error_ok(err) {
		return err
	}
	if res.rows_affected == 0 {
		return db.make_error(.Not_Found, "job source not found in profile")
	}
	return {}
}

@(private="file")
Profile_Taste_Row :: struct {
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

get_profile_taste :: proc(
	s: ^Store,
	profile_id: i64,
	allocator := context.allocator,
) -> (model.Profile_Taste, bool, db.Error) {
	if s == nil || s.conn == nil {
		return {}, false, db.make_error(.Closed, "store is closed")
	}
	row, found, err := db.query_one(
		Profile_Taste_Row,
		s.conn,
		`SELECT profile_id, target_titles, target_keywords, avoid_keywords,
		        preferred_industries, avoided_industries, preferred_work_mode,
		        min_comp_k, learned_boosts, learned_penalties, resume_hash,
		        enc_version, updated_at
		 FROM profile_taste WHERE profile_id = ?`,
		db.arg(profile_id),
		allocator = allocator,
	)
	if !db.error_ok(err) || !found {
		return {}, false, err
	}
	dec_boosts, e1 := decrypt_col(s.cipher, row.learned_boosts, row.enc_version, row.profile_id, "profile_taste", "learned_boosts", allocator)
	dec_penalties, e2 := decrypt_col(s.cipher, row.learned_penalties, row.enc_version, row.profile_id, "profile_taste", "learned_penalties", allocator)
	wm := model.work_mode_from_label(row.preferred_work_mode)
	if len(row.preferred_work_mode) > 0 { delete(row.preferred_work_mode, allocator) }
	if len(row.learned_boosts) > 0 { delete(row.learned_boosts, allocator) }
	if len(row.learned_penalties) > 0 { delete(row.learned_penalties, allocator) }
	if !db.error_ok(e1) || !db.error_ok(e2) {
		if len(dec_boosts) > 0 { delete(dec_boosts, allocator) }
		if len(dec_penalties) > 0 { delete(dec_penalties, allocator) }
		if len(row.target_titles) > 0 { delete(row.target_titles, allocator) }
		if len(row.target_keywords) > 0 { delete(row.target_keywords, allocator) }
		if len(row.avoid_keywords) > 0 { delete(row.avoid_keywords, allocator) }
		if len(row.preferred_industries) > 0 { delete(row.preferred_industries, allocator) }
		if len(row.avoided_industries) > 0 { delete(row.avoided_industries, allocator) }
		if len(row.resume_hash) > 0 { delete(row.resume_hash, allocator) }
		if len(row.updated_at) > 0 { delete(row.updated_at, allocator) }
		return {}, false, e1 if !db.error_ok(e1) else e2
	}
	return model.Profile_Taste{
		profile_id           = row.profile_id,
		target_titles        = row.target_titles,
		target_keywords      = row.target_keywords,
		avoid_keywords       = row.avoid_keywords,
		preferred_industries = row.preferred_industries,
		avoided_industries   = row.avoided_industries,
		preferred_work_mode  = wm,
		min_comp_k           = row.min_comp_k,
		learned_boosts       = dec_boosts,
		learned_penalties    = dec_penalties,
		resume_hash          = row.resume_hash,
		updated_at           = row.updated_at,
	}, true, {}
}

upsert_profile_taste :: proc(s: ^Store, profile_id: i64, taste: model.Profile_Taste) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	enc_boosts, enc_ver, e1 := encrypt_col(s.cipher, taste.learned_boosts, profile_id, "profile_taste", "learned_boosts", context.temp_allocator)
	if !db.error_ok(e1) {
		return e1
	}
	enc_penalties, _, e2 := encrypt_col(s.cipher, taste.learned_penalties, profile_id, "profile_taste", "learned_penalties", context.temp_allocator)
	if !db.error_ok(e2) {
		return e2
	}
	_, err := db.exec(
		s.conn,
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
		db.arg(profile_id),
		db.arg(taste.target_titles),
		db.arg(taste.target_keywords),
		db.arg(taste.avoid_keywords),
		db.arg(taste.preferred_industries),
		db.arg(taste.avoided_industries),
		db.arg(model.work_mode_label(taste.preferred_work_mode)),
		db.arg(taste.min_comp_k),
		db.arg(enc_boosts),
		db.arg(enc_penalties),
		db.arg(taste.resume_hash),
		db.arg(enc_ver),
	)
	return err
}

@(private="file")
Opted_Note_Row :: struct {
	body:        string,
	enc_version: int,
}

@(private="file")
Opted_Vault_Row :: struct {
	title:       string,
	content:     string,
	enc_version: int,
}

list_opted_in_learning_texts :: proc(
	s: ^Store,
	profile_id: i64,
	allocator := context.allocator,
) -> ([]string, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	out := make([dynamic]string, 0, 8, allocator)
	free_out := proc(list: ^[dynamic]string, alloc: mem.Allocator) {
		for item in list^ {
			if len(item) > 0 { delete(item, alloc) }
		}
		delete(list^)
	}

	note_rows, nerr := db.query(
		Opted_Note_Row,
		s.conn,
		"SELECT body, enc_version FROM role_notes WHERE profile_id = ? AND ai_learn = 1 ORDER BY id ASC",
		db.arg(profile_id),
		allocator = context.temp_allocator,
	)
	if !db.error_ok(nerr) {
		free_out(&out, allocator)
		return nil, nerr
	}
	defer db.free_rows(Opted_Note_Row, note_rows, context.temp_allocator)

	for r in note_rows {
		dec, derr := decrypt_col(s.cipher, r.body, r.enc_version, profile_id, "role_notes", "body", allocator)
		if !db.error_ok(derr) {
			free_out(&out, allocator)
			return nil, derr
		}
		if len(strings.trim_space(dec)) > 0 {
			append(&out, dec)
		} else if len(dec) > 0 {
			delete(dec, allocator)
		}
	}

	vault_rows, verr := db.query(
		Opted_Vault_Row,
		s.conn,
		"SELECT title, CASE WHEN kind = 'file' THEN '' ELSE content END AS content, enc_version FROM offer_vault_items WHERE profile_id = ? AND ai_learn = 1 ORDER BY id ASC",
		db.arg(profile_id),
		allocator = context.temp_allocator,
	)
	if !db.error_ok(verr) {
		free_out(&out, allocator)
		return nil, verr
	}
	defer db.free_rows(Opted_Vault_Row, vault_rows, context.temp_allocator)

	for r in vault_rows {
		dec_ct := ""
		if len(r.content) > 0 {
			d, derr := decrypt_col(s.cipher, r.content, r.enc_version, profile_id, "offer_vault_items", "content", context.temp_allocator)
			if !db.error_ok(derr) {
				free_out(&out, allocator)
				return nil, derr
			}
			dec_ct = d
		}
		t_title := strings.trim_space(r.title)
		t_ct := strings.trim_space(dec_ct)
		if len(t_title) > 0 && len(t_ct) > 0 {
			append(&out, strings.concatenate([]string{t_title, ": ", t_ct}, allocator))
		} else if len(t_title) > 0 {
			append(&out, strings.clone(t_title, allocator))
		} else if len(t_ct) > 0 {
			append(&out, strings.clone(t_ct, allocator))
		}
	}

	if len(out) == 0 {
		delete(out)
		return nil, {}
	}
	return out[:], {}
}

@(private="file")
Blocklist_Rule_Row :: struct {
	id:         i64,
	profile_id: i64,
	scope:      string,
	pattern:    string,
	note:       string,
	enabled:    bool,
	created_at: string,
}

@(private="package")
list_blocklist_rules_locked :: proc(
	c: ^db.DB,
	profile_id: i64,
	enabled_only := false,
	allocator := context.allocator,
) -> ([]model.Blocklist_Rule, db.Error) {
	sql := `SELECT id, profile_id, scope, pattern, note, enabled, created_at
		FROM blocklist_rules WHERE profile_id = ? ORDER BY enabled DESC, id ASC`
	if enabled_only {
		sql = `SELECT id, profile_id, scope, pattern, note, enabled, created_at
			FROM blocklist_rules WHERE profile_id = ? AND enabled = 1 ORDER BY id ASC`
	}
	rows, err := db.query(Blocklist_Rule_Row, c, sql, db.arg(profile_id), allocator = allocator)
	if !db.error_ok(err) || len(rows) == 0 {
		return nil, err
	}
	out := make([]model.Blocklist_Rule, len(rows), allocator)
	for r, i in rows {
		sc, _ := model.blocklist_scope_from_label(r.scope)
		if len(r.scope) > 0 { delete(r.scope, allocator) }
		out[i] = model.Blocklist_Rule{
			id         = r.id,
			profile_id = r.profile_id,
			scope      = sc,
			pattern    = r.pattern,
			note       = r.note,
			enabled    = r.enabled,
			created_at = r.created_at,
		}
	}
	delete(rows, allocator)
	return out, {}
}

list_blocklist_rules :: proc(
	s: ^Store,
	profile_id: i64,
	enabled_only := false,
	allocator := context.allocator,
) -> ([]model.Blocklist_Rule, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	return list_blocklist_rules_locked(s.conn, profile_id, enabled_only, allocator)
}

@(private="package")
upsert_blocklist_rule_locked :: proc(
	c: ^db.DB,
	profile_id: i64,
	rule: model.Blocklist_Rule,
) -> (i64, bool, db.Error) {
	pat := strings.trim_space(rule.pattern)
	if len(pat) == 0 || len(pat) > 256 || sys.has_control_bytes(pat) {
		return 0, false, db.make_error(.Invalid_Arg, "blocklist pattern must be 1..256 printable bytes")
	}
	note := strings.trim_space(rule.note)
	if len(note) > 256 || sys.has_control_bytes(note) {
		return 0, false, db.make_error(.Invalid_Arg, "blocklist note invalid")
	}
	scope_lbl := model.blocklist_scope_label(rule.scope)
	existing_id, found, qerr := db.query_one(
		i64,
		c,
		"SELECT id FROM blocklist_rules WHERE profile_id = ? AND scope = ? AND LOWER(pattern) = LOWER(?) LIMIT 1",
		db.arg(profile_id),
		db.arg(scope_lbl),
		db.arg(pat),
	)
	if !db.error_ok(qerr) {
		return 0, false, qerr
	}
	if found {
		_, uerr := db.exec(
			c,
			"UPDATE blocklist_rules SET enabled = ?, note = CASE WHEN ? != '' THEN ? ELSE note END WHERE id = ? AND profile_id = ?",
			db.arg(rule.enabled),
			db.arg(note),
			db.arg(note),
			db.arg(existing_id),
			db.arg(profile_id),
		)
		if !db.error_ok(uerr) {
			return 0, false, uerr
		}
		return existing_id, false, {}
	}
	res, ierr := db.exec(
		c,
		`INSERT INTO blocklist_rules(profile_id, scope, pattern, note, enabled, created_at)
		 VALUES(?, ?, ?, ?, ?, datetime('now'))`,
		db.arg(profile_id),
		db.arg(scope_lbl),
		db.arg(pat),
		db.arg(note),
		db.arg(rule.enabled),
	)
	if !db.error_ok(ierr) {
		return 0, false, ierr
	}
	return res.last_insert_rowid, true, {}
}

@(private="file")
Upsert_Blocklist_Ctx :: struct {
	profile_id:   i64,
	rule:         model.Blocklist_Rule,
	out_id:       i64,
	inserted_new: bool,
}

upsert_blocklist_rule :: proc(
	s: ^Store,
	profile_id: i64,
	rule: model.Blocklist_Rule,
) -> (i64, bool, db.Error) {
	if s == nil || s.conn == nil {
		return 0, false, db.make_error(.Closed, "store is closed")
	}
	ctx := Upsert_Blocklist_Ctx{
		profile_id = profile_id,
		rule       = rule,
	}
	err := db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Upsert_Blocklist_Ctx)u
		oid, ins, uerr := upsert_blocklist_rule_locked(c, p.profile_id, p.rule)
		p.out_id = oid
		p.inserted_new = ins
		return uerr
	})
	return ctx.out_id, ctx.inserted_new, err
}

set_blocklist_rule_enabled :: proc(s: ^Store, profile_id: i64, rule_id: i64, enabled: bool) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	res, err := db.exec(
		s.conn,
		"UPDATE blocklist_rules SET enabled = ? WHERE id = ? AND profile_id = ?",
		db.arg(enabled),
		db.arg(rule_id),
		db.arg(profile_id),
	)
	if !db.error_ok(err) {
		return err
	}
	if res.rows_affected == 0 {
		return db.make_error(.Not_Found, "blocklist rule not found in profile")
	}
	return {}
}

delete_blocklist_rule :: proc(s: ^Store, profile_id: i64, rule_id: i64) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	res, err := db.exec(
		s.conn,
		"DELETE FROM blocklist_rules WHERE id = ? AND profile_id = ?",
		db.arg(rule_id),
		db.arg(profile_id),
	)
	if !db.error_ok(err) {
		return err
	}
	if res.rows_affected == 0 {
		return db.make_error(.Not_Found, "blocklist rule not found in profile")
	}
	return {}
}
