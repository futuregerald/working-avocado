package wa_store

import "core:fmt"
import "core:mem"
import "core:strings"
import "jatelo:db"
import "../model"
import "../sys"

@(private="file")
Job_Source_Row :: struct {
	id:                 i64,
	profile_id:         i64,
	kind:               string,
	slug_or_url:        string,
	label:              string,
	enabled:            bool,
	auto_discovered:    bool,
	last_checked_at:    string,
	last_error:         string,
	last_posting_count: int,
	created_at:         string,
}

@(private="file")
job_sources_from_rows :: proc(rows: []Job_Source_Row, allocator: mem.Allocator) -> []model.Job_Source {
	if len(rows) == 0 {
		return nil
	}
	out := make([]model.Job_Source, len(rows), allocator)
	for r, i in rows {
		k := model.job_source_kind_from_label(r.kind)
		if len(r.kind) > 0 { delete(r.kind, allocator) }
		out[i] = model.Job_Source{
			id                 = r.id,
			profile_id         = r.profile_id,
			kind               = k,
			slug_or_url        = r.slug_or_url,
			label              = r.label,
			enabled            = r.enabled,
			auto_discovered    = r.auto_discovered,
			last_checked_at    = r.last_checked_at,
			last_error         = r.last_error,
			last_posting_count = r.last_posting_count,
			created_at         = r.created_at,
		}
	}
	delete(rows, allocator)
	return out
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
	sql := `SELECT id, profile_id, kind, slug_or_url, label, enabled, auto_discovered, last_checked_at, last_error, last_posting_count, created_at
		FROM job_sources WHERE profile_id = ? ORDER BY enabled DESC, id ASC`
	if enabled_only {
		sql = `SELECT id, profile_id, kind, slug_or_url, label, enabled, auto_discovered, last_checked_at, last_error, last_posting_count, created_at
			FROM job_sources WHERE profile_id = ? AND enabled = 1 ORDER BY id ASC`
	}
	rows, err := db.query(Job_Source_Row, s.conn, sql, db.arg(profile_id), allocator = allocator)
	if !db.error_ok(err) || len(rows) == 0 {
		return nil, err
	}
	return job_sources_from_rows(rows, allocator), {}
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
	source_id:     i64,
	last_error:    string,
	posting_count: int,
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
			if len(su.last_error) == 0 {
				_, uerr := db.exec(
					c,
					"UPDATE job_sources SET last_checked_at = datetime('now'), last_error = '', last_posting_count = ? WHERE id = ? AND profile_id = ?",
					db.arg(max(0, su.posting_count)),
					db.arg(su.source_id),
					db.arg(p.profile_id),
				)
				if !db.error_ok(uerr) {
					return uerr
				}
			} else {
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

@(private="file")
Discovery_Lead_Row :: struct {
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

@(private="file")
Discovery_Memory_Row :: struct {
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

Discovery_Memory_Search_Result :: struct {
	leads:         []model.Discovery_Lead,
	memory_roles:  []model.Discovery_Memory_Entry,
	tracked_roles: []model.Role,
}

destroy_discovery_memory_search_result :: proc(r: ^Discovery_Memory_Search_Result, alloc := context.allocator) {
	if r == nil {
		return
	}
	for i in 0 ..< len(r.leads) {
		model.destroy_discovery_lead(&r.leads[i], alloc)
	}
	if len(r.leads) > 0 { delete(r.leads, alloc) }
	r.leads = nil
	for i in 0 ..< len(r.memory_roles) {
		model.destroy_discovery_memory_entry(&r.memory_roles[i], alloc)
	}
	if len(r.memory_roles) > 0 { delete(r.memory_roles, alloc) }
	r.memory_roles = nil
	for i in 0 ..< len(r.tracked_roles) {
		model.destroy_role(&r.tracked_roles[i], alloc)
	}
	if len(r.tracked_roles) > 0 { delete(r.tracked_roles, alloc) }
	r.tracked_roles = nil
}

@(private="package")
upsert_discovery_lead_locked :: proc(
	c: ^db.DB,
	profile_id: i64,
	lead: model.Discovery_Lead,
	preserve_timestamps := false,
) -> (i64, bool, db.Error) {
	raw_url := strings.trim_space(lead.url)
	canon_url := ""
	if len(raw_url) > 0 {
		if !sys.validate_external_url(raw_url) {
			return 0, false, db.make_error(.Invalid_Arg, "discovery lead url must be valid http(s) url")
		}
		canon_url = model.canonicalize_job_url(raw_url, context.temp_allocator)
	}
	channel := strings.trim_space(lead.channel)
	source := strings.trim_space(lead.source)
	title := strings.trim_space(lead.title)
	summary := strings.trim_space(lead.summary)
	companies := strings.trim_space(lead.companies_mentioned)
	lead_key := strings.to_lower(strings.trim_space(lead.lead_key), context.temp_allocator)
	if len(lead_key) == 0 {
		if len(canon_url) > 0 {
			lead_key = strings.to_lower(canon_url, context.temp_allocator)
		} else if len(title) > 0 {
			lead_key = strings.to_lower(fmt.tprintf("%s|%s", channel, title), context.temp_allocator)
		}
	}
	if len(lead_key) == 0 || len(lead_key) > 1024 || sys.has_control_bytes(lead_key) || sys.has_control_bytes(channel) || sys.has_control_bytes(source) {
		return 0, false, db.make_error(.Invalid_Arg, "discovery lead key or metadata invalid")
	}

	existing_id, found, qerr := db.query_one(
		i64,
		c,
		"SELECT id FROM discovery_leads WHERE profile_id = ? AND lead_key = ? LIMIT 1",
		db.arg(profile_id),
		db.arg(lead_key),
	)
	if !db.error_ok(qerr) {
		return 0, false, qerr
	}

	ts_checked := strings.trim_space(lead.checked_at) if preserve_timestamps else ""
	if found {
		if len(ts_checked) > 0 {
			_, uerr := db.exec(
				c,
				`UPDATE discovery_leads
				 SET channel = ?, source = ?, title = ?, url = ?, summary = ?, companies_mentioned = ?, checked_at = ?
				 WHERE id = ? AND profile_id = ?`,
				db.arg(channel),
				db.arg(source),
				db.arg(title),
				db.arg(canon_url),
				db.arg(summary),
				db.arg(companies),
				db.arg(ts_checked),
				db.arg(existing_id),
				db.arg(profile_id),
			)
			if !db.error_ok(uerr) {
				return 0, false, uerr
			}
		} else {
			_, uerr := db.exec(
				c,
				`UPDATE discovery_leads
				 SET channel = ?, source = ?, title = ?, url = ?, summary = ?, companies_mentioned = ?, checked_at = datetime('now')
				 WHERE id = ? AND profile_id = ?`,
				db.arg(channel),
				db.arg(source),
				db.arg(title),
				db.arg(canon_url),
				db.arg(summary),
				db.arg(companies),
				db.arg(existing_id),
				db.arg(profile_id),
			)
			if !db.error_ok(uerr) {
				return 0, false, uerr
			}
		}
		return existing_id, false, {}
	}

	if len(ts_checked) > 0 {
		res, ierr := db.exec(
			c,
			`INSERT INTO discovery_leads(profile_id, lead_key, channel, source, title, url, summary, companies_mentioned, checked_at)
			 VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)`,
			db.arg(profile_id),
			db.arg(lead_key),
			db.arg(channel),
			db.arg(source),
			db.arg(title),
			db.arg(canon_url),
			db.arg(summary),
			db.arg(companies),
			db.arg(ts_checked),
		)
		if !db.error_ok(ierr) {
			return 0, false, ierr
		}
		return res.last_insert_rowid, true, {}
	}
	res, ierr := db.exec(
		c,
		`INSERT INTO discovery_leads(profile_id, lead_key, channel, source, title, url, summary, companies_mentioned, checked_at)
		 VALUES(?, ?, ?, ?, ?, ?, ?, ?, datetime('now'))`,
		db.arg(profile_id),
		db.arg(lead_key),
		db.arg(channel),
		db.arg(source),
		db.arg(title),
		db.arg(canon_url),
		db.arg(summary),
		db.arg(companies),
	)
	if !db.error_ok(ierr) {
		return 0, false, ierr
	}
	return res.last_insert_rowid, true, {}
}

@(private="file")
Upsert_Discovery_Lead_Ctx :: struct {
	profile_id:   i64,
	lead:         model.Discovery_Lead,
	out_id:       i64,
	inserted_new: bool,
}

upsert_discovery_lead :: proc(
	s: ^Store,
	profile_id: i64,
	lead: model.Discovery_Lead,
) -> (i64, bool, db.Error) {
	if s == nil || s.conn == nil {
		return 0, false, db.make_error(.Closed, "store is closed")
	}
	ctx := Upsert_Discovery_Lead_Ctx{
		profile_id = profile_id,
		lead       = lead,
	}
	err := db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Upsert_Discovery_Lead_Ctx)u
		oid, ins, uerr := upsert_discovery_lead_locked(c, p.profile_id, p.lead, false)
		p.out_id = oid
		p.inserted_new = ins
		return uerr
	})
	return ctx.out_id, ctx.inserted_new, err
}

@(private="package")
upsert_discovery_memory_locked :: proc(
	c: ^db.DB,
	profile_id: i64,
	entry: model.Discovery_Memory_Entry,
	recheck_days: int = 0,
	preserve_timestamps := false,
) -> (i64, bool, db.Error) {
	company := strings.trim_space(entry.company)
	title := strings.trim_space(entry.title)
	reason := strings.trim_space(entry.reason)
	raw_url := strings.trim_space(entry.url)
	canon_url := ""
	if len(raw_url) > 0 {
		if !sys.validate_external_url(raw_url) {
			return 0, false, db.make_error(.Invalid_Arg, "discovery memory url must be valid http(s) url")
		}
		canon_url = model.canonicalize_job_url(raw_url, context.temp_allocator)
	}

	canon_key := ""
	if len(canon_url) > 0 {
		canon_key = canon_url
	} else if len(company) > 0 && len(title) > 0 {
		canon_key = strings.to_lower(fmt.tprintf("%s|%s", company, title), context.temp_allocator)
	} else if len(strings.trim_space(entry.canonical_key)) > 0 {
		canon_key = strings.to_lower(strings.trim_space(entry.canonical_key), context.temp_allocator)
	}
	if len(canon_key) == 0 || len(canon_key) > 1024 || sys.has_control_bytes(canon_key) || sys.has_control_bytes(company) || sys.has_control_bytes(title) {
		return 0, false, db.make_error(.Invalid_Arg, "discovery memory requires valid url or company and title")
	}

	status_lbl := model.discovery_memory_status_label(entry.status)
	existing_id, found, qerr := db.query_one(
		i64,
		c,
		"SELECT id FROM discovery_memory WHERE profile_id = ? AND canonical_key = ? LIMIT 1",
		db.arg(profile_id),
		db.arg(canon_key),
	)
	if !db.error_ok(qerr) {
		return 0, false, qerr
	}

	if preserve_timestamps {
		ts_recheck := "" if entry.status == .Closed else strings.trim_space(entry.recheck_after)
		ts_eval := strings.trim_space(entry.evaluated_at)
		ts_created := strings.trim_space(entry.created_at)
		if found {
			_, uerr := db.exec(
				c,
				`UPDATE discovery_memory
				 SET company = ?, title = ?, url = ?, status = ?, reason = ?,
				     recheck_after = ?,
				     evaluated_at = CASE WHEN ? != '' THEN ? ELSE datetime('now') END
				 WHERE id = ? AND profile_id = ?`,
				db.arg(company),
				db.arg(title),
				db.arg(canon_url),
				db.arg(status_lbl),
				db.arg(reason),
				db.arg(ts_recheck),
				db.arg(ts_eval),
				db.arg(ts_eval),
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
			`INSERT INTO discovery_memory(profile_id, canonical_key, company, title, url, status, reason, recheck_after, evaluated_at, created_at)
			 VALUES(?, ?, ?, ?, ?, ?, ?, ?,
			        CASE WHEN ? != '' THEN ? ELSE datetime('now') END,
			        CASE WHEN ? != '' THEN ? ELSE datetime('now') END)`,
			db.arg(profile_id),
			db.arg(canon_key),
			db.arg(company),
			db.arg(title),
			db.arg(canon_url),
			db.arg(status_lbl),
			db.arg(reason),
			db.arg(ts_recheck),
			db.arg(ts_eval),
			db.arg(ts_eval),
			db.arg(ts_created),
			db.arg(ts_created),
		)
		if !db.error_ok(ierr) {
			return 0, false, ierr
		}
		return res.last_insert_rowid, true, {}
	}

	eff_days := 0
	if entry.status != .Closed {
		if recheck_days <= 0 {
			eff_days = 30 if entry.status == .Rejected else 14
		} else {
			eff_days = clamp(recheck_days, 1, 365)
		}
	}

	if found {
		if entry.status == .Closed {
			_, uerr := db.exec(
				c,
				`UPDATE discovery_memory
				 SET company = ?, title = ?, url = ?, status = ?, reason = ?, recheck_after = '', evaluated_at = datetime('now')
				 WHERE id = ? AND profile_id = ?`,
				db.arg(company),
				db.arg(title),
				db.arg(canon_url),
				db.arg(status_lbl),
				db.arg(reason),
				db.arg(existing_id),
				db.arg(profile_id),
			)
			if !db.error_ok(uerr) {
				return 0, false, uerr
			}
		} else {
			_, uerr := db.exec(
				c,
				`UPDATE discovery_memory
				 SET company = ?, title = ?, url = ?, status = ?, reason = ?,
				     recheck_after = datetime('now', '+' || ? || ' days'),
				     evaluated_at = datetime('now')
				 WHERE id = ? AND profile_id = ?`,
				db.arg(company),
				db.arg(title),
				db.arg(canon_url),
				db.arg(status_lbl),
				db.arg(reason),
				db.arg(eff_days),
				db.arg(existing_id),
				db.arg(profile_id),
			)
			if !db.error_ok(uerr) {
				return 0, false, uerr
			}
		}
		return existing_id, false, {}
	}

	if entry.status == .Closed {
		res, ierr := db.exec(
			c,
			`INSERT INTO discovery_memory(profile_id, canonical_key, company, title, url, status, reason, recheck_after, evaluated_at, created_at)
			 VALUES(?, ?, ?, ?, ?, ?, ?, '', datetime('now'), datetime('now'))`,
			db.arg(profile_id),
			db.arg(canon_key),
			db.arg(company),
			db.arg(title),
			db.arg(canon_url),
			db.arg(status_lbl),
			db.arg(reason),
		)
		if !db.error_ok(ierr) {
			return 0, false, ierr
		}
		return res.last_insert_rowid, true, {}
	}

	res, ierr := db.exec(
		c,
		`INSERT INTO discovery_memory(profile_id, canonical_key, company, title, url, status, reason, recheck_after, evaluated_at, created_at)
		 VALUES(?, ?, ?, ?, ?, ?, ?, datetime('now', '+' || ? || ' days'), datetime('now'), datetime('now'))`,
		db.arg(profile_id),
		db.arg(canon_key),
		db.arg(company),
		db.arg(title),
		db.arg(canon_url),
		db.arg(status_lbl),
		db.arg(reason),
		db.arg(eff_days),
	)
	if !db.error_ok(ierr) {
		return 0, false, ierr
	}
	return res.last_insert_rowid, true, {}
}

@(private="file")
Upsert_Discovery_Memory_Ctx :: struct {
	profile_id:   i64,
	entry:        model.Discovery_Memory_Entry,
	recheck_days: int,
	out_id:       i64,
	inserted_new: bool,
}

upsert_discovery_memory :: proc(
	s: ^Store,
	profile_id: i64,
	entry: model.Discovery_Memory_Entry,
	recheck_days: int = 0,
) -> (i64, bool, db.Error) {
	if s == nil || s.conn == nil {
		return 0, false, db.make_error(.Closed, "store is closed")
	}
	ctx := Upsert_Discovery_Memory_Ctx{
		profile_id   = profile_id,
		entry        = entry,
		recheck_days = recheck_days,
	}
	err := db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Upsert_Discovery_Memory_Ctx)u
		oid, ins, uerr := upsert_discovery_memory_locked(c, p.profile_id, p.entry, p.recheck_days, false)
		p.out_id = oid
		p.inserted_new = ins
		return uerr
	})
	return ctx.out_id, ctx.inserted_new, err
}

@(private="file")
discovery_memory_entries_from_rows :: proc(rows: []Discovery_Memory_Row, allocator: mem.Allocator) -> []model.Discovery_Memory_Entry {
	if len(rows) == 0 {
		return nil
	}
	out := make([]model.Discovery_Memory_Entry, len(rows), allocator)
	for r, i in rows {
		st, _ := model.discovery_memory_status_from_label(r.status)
		if len(r.status) > 0 { delete(r.status, allocator) }
		out[i] = model.Discovery_Memory_Entry{
			id            = r.id,
			profile_id    = r.profile_id,
			canonical_key = r.canonical_key,
			company       = r.company,
			title         = r.title,
			url           = r.url,
			status        = st,
			reason        = r.reason,
			recheck_after = r.recheck_after,
			evaluated_at  = r.evaluated_at,
			created_at    = r.created_at,
		}
	}
	delete(rows, allocator)
	return out
}

search_discovery_memory :: proc(
	s: ^Store,
	profile_id: i64,
	query: string,
	limit: int = 25,
	allocator := context.allocator,
) -> (Discovery_Memory_Search_Result, db.Error) {
	if s == nil || s.conn == nil {
		return {}, db.make_error(.Closed, "store is closed")
	}
	eff_limit := clamp(limit, 1, 100) if limit > 0 else 25
	q := strings.trim_space(query)
	out: Discovery_Memory_Search_Result

	lead_rows: []Discovery_Lead_Row
	lerr: db.Error
	if len(q) == 0 {
		lead_rows, lerr = db.query(
			Discovery_Lead_Row,
			s.conn,
			`SELECT id, profile_id, lead_key, channel, source, title, url, summary, companies_mentioned, checked_at
			 FROM discovery_leads WHERE profile_id = ? ORDER BY checked_at DESC, id DESC LIMIT ?`,
			db.arg(profile_id),
			db.arg(eff_limit),
			allocator = allocator,
		)
	} else {
		lead_rows, lerr = db.query(
			Discovery_Lead_Row,
			s.conn,
			`SELECT id, profile_id, lead_key, channel, source, title, url, summary, companies_mentioned, checked_at
			 FROM discovery_leads
			 WHERE profile_id = ?
			   AND (INSTR(LOWER(lead_key), LOWER(?)) > 0
			     OR INSTR(LOWER(channel), LOWER(?)) > 0
			     OR INSTR(LOWER(source), LOWER(?)) > 0
			     OR INSTR(LOWER(title), LOWER(?)) > 0
			     OR INSTR(LOWER(url), LOWER(?)) > 0
			     OR INSTR(LOWER(summary), LOWER(?)) > 0
			     OR INSTR(LOWER(companies_mentioned), LOWER(?)) > 0)
			 ORDER BY checked_at DESC, id DESC LIMIT ?`,
			db.arg(profile_id),
			db.arg(q),
			db.arg(q),
			db.arg(q),
			db.arg(q),
			db.arg(q),
			db.arg(q),
			db.arg(q),
			db.arg(eff_limit),
			allocator = allocator,
		)
	}
	if !db.error_ok(lerr) {
		return {}, lerr
	}
	if len(lead_rows) > 0 {
		leads := make([]model.Discovery_Lead, len(lead_rows), allocator)
		for r, i in lead_rows {
			leads[i] = model.Discovery_Lead{
				id                  = r.id,
				profile_id          = r.profile_id,
				lead_key            = r.lead_key,
				channel             = r.channel,
				source              = r.source,
				title               = r.title,
				url                 = r.url,
				summary             = r.summary,
				companies_mentioned = r.companies_mentioned,
				checked_at          = r.checked_at,
			}
		}
		delete(lead_rows, allocator)
		out.leads = leads
	}

	mem_rows: []Discovery_Memory_Row
	merr: db.Error
	if len(q) == 0 {
		mem_rows, merr = db.query(
			Discovery_Memory_Row,
			s.conn,
			`SELECT id, profile_id, canonical_key, company, title, url, status, reason, recheck_after, evaluated_at, created_at
			 FROM discovery_memory WHERE profile_id = ? ORDER BY evaluated_at DESC, id DESC LIMIT ?`,
			db.arg(profile_id),
			db.arg(eff_limit),
			allocator = allocator,
		)
	} else {
		mem_rows, merr = db.query(
			Discovery_Memory_Row,
			s.conn,
			`SELECT id, profile_id, canonical_key, company, title, url, status, reason, recheck_after, evaluated_at, created_at
			 FROM discovery_memory
			 WHERE profile_id = ?
			   AND (INSTR(LOWER(canonical_key), LOWER(?)) > 0
			     OR INSTR(LOWER(company), LOWER(?)) > 0
			     OR INSTR(LOWER(title), LOWER(?)) > 0
			     OR INSTR(LOWER(url), LOWER(?)) > 0
			     OR INSTR(LOWER(reason), LOWER(?)) > 0
			     OR INSTR(LOWER(status), LOWER(?)) > 0)
			 ORDER BY evaluated_at DESC, id DESC LIMIT ?`,
			db.arg(profile_id),
			db.arg(q),
			db.arg(q),
			db.arg(q),
			db.arg(q),
			db.arg(q),
			db.arg(q),
			db.arg(eff_limit),
			allocator = allocator,
		)
	}
	if !db.error_ok(merr) {
		destroy_discovery_memory_search_result(&out, allocator)
		return {}, merr
	}
	out.memory_roles = discovery_memory_entries_from_rows(mem_rows, allocator)

	role_rows: []Role_Row
	rerr: db.Error
	if len(q) == 0 {
		role_rows, rerr = db.query(
			Role_Row,
			s.conn,
			"SELECT " + ROLE_SELECT_COLS + " FROM roles r WHERE r.profile_id = ? ORDER BY r.id DESC LIMIT ?",
			db.arg(profile_id),
			db.arg(eff_limit),
			allocator = allocator,
		)
	} else {
		role_rows, rerr = db.query(
			Role_Row,
			s.conn,
			"SELECT " + ROLE_SELECT_COLS + ` FROM roles r
			 WHERE r.profile_id = ?
			   AND (INSTR(LOWER(r.company), LOWER(?)) > 0
			     OR INSTR(LOWER(r.title), LOWER(?)) > 0
			     OR INSTR(LOWER(r.apply_url), LOWER(?)) > 0
			     OR INSTR(LOWER(r.source), LOWER(?)) > 0)
			 ORDER BY r.id DESC LIMIT ?`,
			db.arg(profile_id),
			db.arg(q),
			db.arg(q),
			db.arg(q),
			db.arg(q),
			db.arg(eff_limit),
			allocator = allocator,
		)
	}
	if !db.error_ok(rerr) {
		destroy_discovery_memory_search_result(&out, allocator)
		return {}, rerr
	}
	if len(role_rows) > 0 {
		roles := make([]model.Role, len(role_rows), allocator)
		for &rr, i in role_rows {
			roles[i] = role_from_row(&rr, allocator)
		}
		delete(role_rows, allocator)
		out.tracked_roles = roles
	}

	return out, {}
}

@(private="file")
Suppressed_Memory_Row :: struct {
	canonical_key: string,
	company:       string,
	title:         string,
	url:           string,
}

list_active_suppressed_memory :: proc(
	s: ^Store,
	profile_id: i64,
	allocator := context.allocator,
) -> (urls: []string, keys: []string, err: db.Error) {
	if s == nil || s.conn == nil {
		return nil, nil, db.make_error(.Closed, "store is closed")
	}
	rows, qerr := db.query(
		Suppressed_Memory_Row,
		s.conn,
		`SELECT canonical_key, company, title, url
		 FROM discovery_memory
		 WHERE profile_id = ?
		   AND (status = 'closed' OR (status = 'rejected' AND (recheck_after = '' OR recheck_after > datetime('now'))))`,
		db.arg(profile_id),
		allocator = context.temp_allocator,
	)
	if !db.error_ok(qerr) || len(rows) == 0 {
		return nil, nil, qerr
	}
	defer db.free_rows(Suppressed_Memory_Row, rows, context.temp_allocator)

	u_list := make([dynamic]string, 0, len(rows), allocator)
	k_list := make([dynamic]string, 0, len(rows), allocator)
	for r in rows {
		cu := model.canonicalize_job_url(r.url, context.temp_allocator)
		if len(cu) > 0 {
			append(&u_list, strings.clone(cu, allocator))
		}
		comp := strings.trim_space(r.company)
		tit := strings.trim_space(r.title)
		if len(comp) > 0 && len(tit) > 0 {
			append(&k_list, strings.to_lower(fmt.tprintf("%s|%s", comp, tit), allocator))
		} else if len(r.canonical_key) > 0 && !strings.contains(r.canonical_key, "://") {
			append(&k_list, strings.to_lower(strings.trim_space(r.canonical_key), allocator))
		}
	}
	if len(u_list) == 0 { delete(u_list) }
	if len(k_list) == 0 { delete(k_list) }
	return u_list[:] if len(u_list) > 0 else nil, k_list[:] if len(k_list) > 0 else nil, {}
}

list_due_held_memory :: proc(
	s: ^Store,
	profile_id: i64,
	limit: int = 25,
	allocator := context.allocator,
) -> ([]model.Discovery_Memory_Entry, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	eff_limit := clamp(limit, 1, 100) if limit > 0 else 25
	rows, err := db.query(
		Discovery_Memory_Row,
		s.conn,
		`SELECT id, profile_id, canonical_key, company, title, url, status, reason, recheck_after, evaluated_at, created_at
		 FROM discovery_memory
		 WHERE profile_id = ?
		   AND status IN ('held_reach', 'held_runner_up')
		   AND recheck_after != ''
		   AND recheck_after <= datetime('now')
		 ORDER BY recheck_after ASC, id ASC
		 LIMIT ?`,
		db.arg(profile_id),
		db.arg(eff_limit),
		allocator = allocator,
	)
	if !db.error_ok(err) {
		return nil, err
	}
	return discovery_memory_entries_from_rows(rows, allocator), {}
}

list_due_careers_sources :: proc(
	s: ^Store,
	profile_id: i64,
	days: int = 7,
	limit: int = 25,
	allocator := context.allocator,
) -> ([]model.Job_Source, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	eff_days := clamp(days, 1, 365) if days > 0 else 7
	eff_limit := clamp(limit, 1, 100) if limit > 0 else 25
	rows, err := db.query(
		Job_Source_Row,
		s.conn,
		`SELECT id, profile_id, kind, slug_or_url, label, enabled, auto_discovered, last_checked_at, last_error, last_posting_count, created_at
		 FROM job_sources
		 WHERE profile_id = ?
		   AND kind = 'careers_url'
		   AND enabled = 1
		   AND (last_checked_at = '' OR last_checked_at < datetime('now', '-' || ? || ' days'))
		 ORDER BY last_checked_at ASC, id ASC
		 LIMIT ?`,
		db.arg(profile_id),
		db.arg(eff_days),
		db.arg(eff_limit),
		allocator = allocator,
	)
	if !db.error_ok(err) || len(rows) == 0 {
		return nil, err
	}
	return job_sources_from_rows(rows, allocator), {}
}
