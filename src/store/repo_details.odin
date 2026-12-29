package wa_store

import "core:strings"
import "jatelo:db"
import "../model"

@(private="file")
Note_Row :: struct {
	id:         i64,
	profile_id: i64,
	role_id:    i64,
	body:       string,
	ai_learn:   bool,
	created_at: string,
	updated_at: string,
}

list_notes :: proc(
	s: ^Store,
	profile_id: i64,
	role_id: i64,
	allocator := context.allocator,
) -> ([]model.Role_Note, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	rows, err := db.query(
		Note_Row,
		s.conn,
		`SELECT id, profile_id, role_id, body, ai_learn, created_at, updated_at
		 FROM role_notes WHERE profile_id = ? AND role_id = ? ORDER BY id DESC`,
		db.arg(profile_id),
		db.arg(role_id),
		allocator = allocator,
	)
	if !db.error_ok(err) || len(rows) == 0 {
		return nil, err
	}
	out := make([]model.Role_Note, len(rows), allocator)
	for r, i in rows {
		out[i] = model.Role_Note{
			id         = r.id,
			profile_id = r.profile_id,
			role_id    = r.role_id,
			body       = r.body,
			ai_learn   = r.ai_learn,
			created_at = r.created_at,
			updated_at = r.updated_at,
		}
	}
	delete(rows, allocator)
	return out, {}
}

@(private="file")
Create_Note_Ctx :: struct {
	profile_id: i64,
	role_id:    i64,
	body:       string,
	ai_learn:   bool,
	created_at: string,
	out_id:     i64,
}

create_note :: proc(
	s: ^Store,
	profile_id: i64,
	role_id: i64,
	body: string,
	ai_learn := false,
	created_at := "",
) -> (i64, db.Error) {
	if s == nil || s.conn == nil {
		return 0, db.make_error(.Closed, "store is closed")
	}
	trimmed := strings.trim_space(body)
	if len(trimmed) == 0 {
		return 0, db.make_error(.Invalid_Arg, "note body cannot be empty")
	}
	ctx := Create_Note_Ctx{
		profile_id = profile_id,
		role_id    = role_id,
		body       = trimmed,
		ai_learn   = ai_learn,
		created_at = created_at,
	}
	err := db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Create_Note_Ctx)u
		ok, berr := role_belongs_to_profile(c, p.profile_id, p.role_id)
		if !db.error_ok(berr) {
			return berr
		}
		if !ok {
			return db.make_error(.Not_Found, "role not found in profile")
		}
		ts := p.created_at if len(p.created_at) > 0 else "Just now"
		res, ierr := db.exec(
			c,
			`INSERT INTO role_notes(profile_id, role_id, body, ai_learn, enc_version, created_at, updated_at)
			 VALUES(?, ?, ?, ?, 0, ?, datetime('now'))`,
			db.arg(p.profile_id),
			db.arg(p.role_id),
			db.arg(p.body),
			db.arg(p.ai_learn),
			db.arg(ts),
		)
		if !db.error_ok(ierr) {
			return ierr
		}
		p.out_id = res.last_insert_rowid
		return sync_role_fts_locked(c, p.role_id)
	})
	return ctx.out_id, err
}

@(private="file")
Update_Note_Ctx :: struct {
	profile_id: i64,
	note_id:    i64,
	body:       string,
}

update_note_body :: proc(s: ^Store, profile_id: i64, note_id: i64, body: string) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	trimmed := strings.trim_space(body)
	if len(trimmed) == 0 {
		return db.make_error(.Invalid_Arg, "note body cannot be empty")
	}
	ctx := Update_Note_Ctx{
		profile_id = profile_id,
		note_id    = note_id,
		body       = trimmed,
	}
	return db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Update_Note_Ctx)u
		rid, found, qerr := db.query_one(
			i64,
			c,
			"SELECT role_id FROM role_notes WHERE id = ? AND profile_id = ?",
			db.arg(p.note_id),
			db.arg(p.profile_id),
		)
		if !db.error_ok(qerr) {
			return qerr
		}
		if !found {
			return db.make_error(.Not_Found, "note not found in profile")
		}
		_, uerr := db.exec(
			c,
			"UPDATE role_notes SET body = ?, updated_at = datetime('now') WHERE id = ? AND profile_id = ?",
			db.arg(p.body),
			db.arg(p.note_id),
			db.arg(p.profile_id),
		)
		if !db.error_ok(uerr) {
			return uerr
		}
		return sync_role_fts_locked(c, rid)
	})
}

set_note_ai_learn :: proc(s: ^Store, profile_id: i64, note_id: i64, ai_learn: bool) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	res, err := db.exec(
		s.conn,
		"UPDATE role_notes SET ai_learn = ?, updated_at = datetime('now') WHERE id = ? AND profile_id = ?",
		db.arg(ai_learn),
		db.arg(note_id),
		db.arg(profile_id),
	)
	if !db.error_ok(err) {
		return err
	}
	if res.rows_affected == 0 {
		return db.make_error(.Not_Found, "note not found in profile")
	}
	return {}
}

@(private="file")
Delete_Note_Ctx :: struct {
	profile_id: i64,
	note_id:    i64,
}

delete_note :: proc(s: ^Store, profile_id: i64, note_id: i64) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	ctx := Delete_Note_Ctx{profile_id = profile_id, note_id = note_id}
	return db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Delete_Note_Ctx)u
		rid, found, qerr := db.query_one(
			i64,
			c,
			"SELECT role_id FROM role_notes WHERE id = ? AND profile_id = ?",
			db.arg(p.note_id),
			db.arg(p.profile_id),
		)
		if !db.error_ok(qerr) {
			return qerr
		}
		if !found {
			return db.make_error(.Not_Found, "note not found in profile")
		}
		_, derr := db.exec(
			c,
			"DELETE FROM role_notes WHERE id = ? AND profile_id = ?",
			db.arg(p.note_id),
			db.arg(p.profile_id),
		)
		if !db.error_ok(derr) {
			return derr
		}
		return sync_role_fts_locked(c, rid)
	})
}

@(private="file")
Cover_Letter_Row :: struct {
	id:         i64,
	profile_id: i64,
	role_id:    i64,
	body:       string,
	saved:      bool,
	updated_at: string,
}

get_cover_letter :: proc(
	s: ^Store,
	profile_id: i64,
	role_id: i64,
	allocator := context.allocator,
) -> (model.Cover_Letter, bool, db.Error) {
	if s == nil || s.conn == nil {
		return {}, false, db.make_error(.Closed, "store is closed")
	}
	row, found, err := db.query_one(
		Cover_Letter_Row,
		s.conn,
		"SELECT id, profile_id, role_id, body, saved, updated_at FROM cover_letters WHERE profile_id = ? AND role_id = ?",
		db.arg(profile_id),
		db.arg(role_id),
		allocator = allocator,
	)
	if !db.error_ok(err) || !found {
		return {}, false, err
	}
	return model.Cover_Letter{
		id         = row.id,
		profile_id = row.profile_id,
		role_id    = row.role_id,
		body       = row.body,
		saved      = row.saved,
		updated_at = row.updated_at,
	}, true, {}
}

@(private="file")
Upsert_Cover_Letter_Ctx :: struct {
	profile_id: i64,
	role_id:    i64,
	body:       string,
	saved:      bool,
}

upsert_cover_letter :: proc(
	s: ^Store,
	profile_id: i64,
	role_id: i64,
	body: string,
	saved: bool,
) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	ctx := Upsert_Cover_Letter_Ctx{
		profile_id = profile_id,
		role_id    = role_id,
		body       = body,
		saved      = saved,
	}
	return db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Upsert_Cover_Letter_Ctx)u
		ok, berr := role_belongs_to_profile(c, p.profile_id, p.role_id)
		if !db.error_ok(berr) {
			return berr
		}
		if !ok {
			return db.make_error(.Not_Found, "role not found in profile")
		}
		res, err := db.exec(
			c,
			`INSERT INTO cover_letters(profile_id, role_id, body, saved, enc_version, updated_at)
			 VALUES(?, ?, ?, ?, 0, datetime('now'))
			 ON CONFLICT(role_id) DO UPDATE SET body = excluded.body, saved = excluded.saved, updated_at = datetime('now')
			 WHERE cover_letters.profile_id = excluded.profile_id`,
			db.arg(p.profile_id),
			db.arg(p.role_id),
			db.arg(p.body),
			db.arg(p.saved),
		)
		if !db.error_ok(err) {
			return err
		}
		if res.rows_affected == 0 {
			return db.make_error(.Not_Found, "cover letter not found in profile")
		}
		return {}
	})
}

list_cover_letter_role_ids :: proc(
	s: ^Store,
	profile_id: i64,
	allocator := context.allocator,
) -> ([]i64, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	return db.query(
		i64,
		s.conn,
		"SELECT role_id FROM cover_letters WHERE profile_id = ? AND length(body) > 0",
		db.arg(profile_id),
		allocator = allocator,
	)
}

@(private="file")
Resume_Row :: struct {
	id:         i64,
	profile_id: i64,
	label:      string,
	mode:       string,
	file_path:  string,
	body_text:  string,
	is_primary: bool,
	updated_at: string,
}

list_resumes :: proc(s: ^Store, profile_id: i64, allocator := context.allocator) -> ([]model.Resume_Record, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	rows, err := db.query(
		Resume_Row,
		s.conn,
		"SELECT id, profile_id, label, mode, file_path, body_text, is_primary, updated_at FROM resumes WHERE profile_id = ? ORDER BY is_primary DESC, id ASC",
		db.arg(profile_id),
		allocator = allocator,
	)
	if !db.error_ok(err) || len(rows) == 0 {
		return nil, err
	}
	out := make([]model.Resume_Record, len(rows), allocator)
	for r, i in rows {
		m := model.resume_mode_from_label(r.mode)
		if len(r.mode) > 0 { delete(r.mode, allocator) }
		out[i] = model.Resume_Record{
			id         = r.id,
			profile_id = r.profile_id,
			label      = r.label,
			mode       = m,
			file_path  = r.file_path,
			body_text  = r.body_text,
			is_primary = r.is_primary,
			updated_at = r.updated_at,
		}
	}
	delete(rows, allocator)
	return out, {}
}

get_primary_resume :: proc(
	s: ^Store,
	profile_id: i64,
	allocator := context.allocator,
) -> (model.Resume_Record, bool, db.Error) {
	if s == nil || s.conn == nil {
		return {}, false, db.make_error(.Closed, "store is closed")
	}
	row, found, err := db.query_one(
		Resume_Row,
		s.conn,
		"SELECT id, profile_id, label, mode, file_path, body_text, is_primary, updated_at FROM resumes WHERE profile_id = ? AND is_primary = 1 LIMIT 1",
		db.arg(profile_id),
		allocator = allocator,
	)
	if !db.error_ok(err) || !found {
		return {}, false, err
	}
	m := model.resume_mode_from_label(row.mode)
	if len(row.mode) > 0 { delete(row.mode, allocator) }
	return model.Resume_Record{
		id         = row.id,
		profile_id = row.profile_id,
		label      = row.label,
		mode       = m,
		file_path  = row.file_path,
		body_text  = row.body_text,
		is_primary = row.is_primary,
		updated_at = row.updated_at,
	}, true, {}
}

upsert_primary_resume :: proc(
	s: ^Store,
	profile_id: i64,
	mode: model.Resume_Mode,
	file_path: string,
	body_text: string,
) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	res, err := db.exec(
		s.conn,
		`INSERT INTO resumes(profile_id, label, mode, file_path, body_text, is_primary, enc_version, updated_at)
		 VALUES(?, 'Primary Resume', ?, ?, ?, 1, 0, datetime('now'))
		 ON CONFLICT(profile_id) WHERE is_primary = 1 DO UPDATE SET
		   mode = excluded.mode,
		   file_path = excluded.file_path,
		   body_text = excluded.body_text,
		   updated_at = datetime('now')`,
		db.arg(profile_id),
		db.arg(model.resume_mode_label(mode)),
		db.arg(file_path),
		db.arg(body_text),
	)
	if !db.error_ok(err) {
		return err
	}
	if res.rows_affected == 0 {
		return db.make_error(.Not_Found, "primary resume not updated")
	}
	return {}
}

@(private="file")
Prep_Row :: struct {
	id:         i64,
	profile_id: i64,
	role_id:    i64,
	kind:       string,
	prompt:     string,
	hint:       string,
	user_notes: string,
	done:       bool,
	sort_order: int,
}

list_prep_items :: proc(
	s: ^Store,
	profile_id: i64,
	role_id: i64,
	allocator := context.allocator,
) -> ([]model.Prep_Item, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	rows, err := db.query(
		Prep_Row,
		s.conn,
		"SELECT id, profile_id, role_id, kind, prompt, hint, user_notes, done, sort_order FROM prep_items WHERE profile_id = ? AND role_id = ? ORDER BY sort_order ASC, id ASC",
		db.arg(profile_id),
		db.arg(role_id),
		allocator = allocator,
	)
	if !db.error_ok(err) || len(rows) == 0 {
		return nil, err
	}
	out := make([]model.Prep_Item, len(rows), allocator)
	for r, i in rows {
		k := model.prep_kind_from_label(r.kind)
		if len(r.kind) > 0 { delete(r.kind, allocator) }
		out[i] = model.Prep_Item{
			id         = r.id,
			profile_id = r.profile_id,
			role_id    = r.role_id,
			kind       = k,
			prompt     = r.prompt,
			hint       = r.hint,
			user_notes = r.user_notes,
			done       = r.done,
			sort_order = r.sort_order,
		}
	}
	delete(rows, allocator)
	return out, {}
}

create_prep_item :: proc(
	s: ^Store,
	profile_id: i64,
	role_id: i64,
	item: model.Prep_Item,
) -> (i64, db.Error) {
	if s == nil || s.conn == nil {
		return 0, db.make_error(.Closed, "store is closed")
	}
	ok, berr := role_belongs_to_profile(s.conn, profile_id, role_id)
	if !db.error_ok(berr) {
		return 0, berr
	}
	if !ok {
		return 0, db.make_error(.Not_Found, "role not found in profile")
	}
	res, err := db.exec(
		s.conn,
		`INSERT INTO prep_items(profile_id, role_id, kind, prompt, hint, user_notes, done, sort_order)
		 VALUES(?, ?, ?, ?, ?, ?, ?, ?)`,
		db.arg(profile_id),
		db.arg(role_id),
		db.arg(model.prep_kind_label(item.kind)),
		db.arg(item.prompt),
		db.arg(item.hint),
		db.arg(item.user_notes),
		db.arg(item.done),
		db.arg(item.sort_order),
	)
	if !db.error_ok(err) {
		return 0, err
	}
	return res.last_insert_rowid, {}
}

update_prep_notes :: proc(s: ^Store, profile_id: i64, item_id: i64, notes: string) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	res, err := db.exec(
		s.conn,
		"UPDATE prep_items SET user_notes = ? WHERE id = ? AND profile_id = ?",
		db.arg(notes),
		db.arg(item_id),
		db.arg(profile_id),
	)
	if !db.error_ok(err) {
		return err
	}
	if res.rows_affected == 0 {
		return db.make_error(.Not_Found, "prep item not found in profile")
	}
	return {}
}

toggle_prep_done :: proc(s: ^Store, profile_id: i64, item_id: i64, done: bool) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	res, err := db.exec(
		s.conn,
		"UPDATE prep_items SET done = ? WHERE id = ? AND profile_id = ?",
		db.arg(done),
		db.arg(item_id),
		db.arg(profile_id),
	)
	if !db.error_ok(err) {
		return err
	}
	if res.rows_affected == 0 {
		return db.make_error(.Not_Found, "prep item not found in profile")
	}
	return {}
}

@(private="file")
Offer_Row :: struct {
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

get_offer :: proc(
	s: ^Store,
	profile_id: i64,
	role_id: i64,
	allocator := context.allocator,
) -> (model.Offer_Details, bool, db.Error) {
	if s == nil || s.conn == nil {
		return {}, false, db.make_error(.Closed, "store is closed")
	}
	row, found, err := db.query_one(
		Offer_Row,
		s.conn,
		`SELECT id, profile_id, role_id, base_salary, annual_bonus, equity, sign_on, deadline, benefits, notes, updated_at
		 FROM offer_details WHERE profile_id = ? AND role_id = ?`,
		db.arg(profile_id),
		db.arg(role_id),
		allocator = allocator,
	)
	if !db.error_ok(err) || !found {
		return {}, false, err
	}
	return model.Offer_Details{
		id           = row.id,
		profile_id   = row.profile_id,
		role_id      = row.role_id,
		base_salary  = row.base_salary,
		annual_bonus = row.annual_bonus,
		equity       = row.equity,
		sign_on      = row.sign_on,
		deadline     = row.deadline,
		benefits     = row.benefits,
		notes        = row.notes,
		updated_at   = row.updated_at,
	}, true, {}
}

@(private="file")
Upsert_Offer_Ctx :: struct {
	profile_id: i64,
	role_id:    i64,
	offer:      model.Offer_Details,
}

upsert_offer :: proc(s: ^Store, profile_id: i64, role_id: i64, offer: model.Offer_Details) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	ctx := Upsert_Offer_Ctx{
		profile_id = profile_id,
		role_id    = role_id,
		offer      = offer,
	}
	return db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Upsert_Offer_Ctx)u
		ok, berr := role_belongs_to_profile(c, p.profile_id, p.role_id)
		if !db.error_ok(berr) {
			return berr
		}
		if !ok {
			return db.make_error(.Not_Found, "role not found in profile")
		}
		o := p.offer
		ires, ierr := db.exec(
			c,
			`INSERT INTO offer_details(profile_id, role_id, base_salary, annual_bonus, equity, sign_on, deadline, benefits, notes, enc_version, updated_at)
			 VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, 0, datetime('now'))
			 ON CONFLICT(role_id) DO UPDATE SET
			   base_salary = excluded.base_salary,
			   annual_bonus = excluded.annual_bonus,
			   equity = excluded.equity,
			   sign_on = excluded.sign_on,
			   deadline = excluded.deadline,
			   benefits = excluded.benefits,
			   notes = excluded.notes,
			   updated_at = datetime('now')
			 WHERE offer_details.profile_id = excluded.profile_id`,
			db.arg(p.profile_id),
			db.arg(p.role_id),
			db.arg(o.base_salary),
			db.arg(o.annual_bonus),
			db.arg(o.equity),
			db.arg(o.sign_on),
			db.arg(o.deadline),
			db.arg(o.benefits),
			db.arg(o.notes),
		)
		if !db.error_ok(ierr) {
			return ierr
		}
		if ires.rows_affected == 0 {
			return db.make_error(.Not_Found, "offer not found in profile")
		}
		_, uerr := db.exec(
			c,
			"UPDATE roles SET stage = 'Offer', updated_at = datetime('now') WHERE id = ? AND profile_id = ? AND stage != 'Offer'",
			db.arg(p.role_id),
			db.arg(p.profile_id),
		)
		return uerr
	})
}

@(private="file")
Offer_Summary_Row :: struct {
	role_id:      i64,
	company:      string,
	title:        string,
	base_salary:  i64,
	annual_bonus: i64,
	sign_on:      i64,
	vault_total:  int,
	vault_shared: int,
}

list_offer_summaries :: proc(
	s: ^Store,
	profile_id: i64,
	allocator := context.allocator,
) -> ([]model.Offer_Summary, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	rows, err := db.query(
		Offer_Summary_Row,
		s.conn,
		`SELECT r.id AS role_id, r.company, r.title,
		        COALESCE(o.base_salary, 0) AS base_salary,
		        COALESCE(o.annual_bonus, 0) AS annual_bonus,
		        COALESCE(o.sign_on, 0) AS sign_on,
		        COALESCE(v.vault_total, 0) AS vault_total,
		        COALESCE(v.vault_shared, 0) AS vault_shared
		 FROM roles r
		 LEFT JOIN offer_details o ON o.profile_id = r.profile_id AND o.role_id = r.id
		 LEFT JOIN (
		   SELECT role_id,
		          COUNT(*) AS vault_total,
		          COALESCE(SUM(CASE WHEN ai_learn = 1 THEN 1 ELSE 0 END), 0) AS vault_shared
		   FROM offer_vault_items
		   WHERE profile_id = ?
		   GROUP BY role_id
		 ) v ON v.role_id = r.id
		 WHERE r.profile_id = ? AND (o.id IS NOT NULL OR r.stage = 'Offer')
		 ORDER BY r.fit_score DESC, r.id ASC`,
		db.arg(profile_id),
		db.arg(profile_id),
		allocator = allocator,
	)
	if !db.error_ok(err) || len(rows) == 0 {
		return nil, err
	}
	out := make([]model.Offer_Summary, len(rows), allocator)
	for r, i in rows {
		out[i] = model.Offer_Summary{
			role_id      = r.role_id,
			company      = r.company,
			title        = r.title,
			base_salary  = r.base_salary,
			annual_bonus = r.annual_bonus,
			sign_on      = r.sign_on,
			vault_total  = r.vault_total,
			vault_shared = r.vault_shared,
		}
	}
	delete(rows, allocator)
	return out, {}
}

@(private="file")
Vault_Row :: struct {
	id:         i64,
	profile_id: i64,
	role_id:    i64,
	kind:       string,
	title:      string,
	category:   string,
	meta:       string,
	file_path:  string,
	content:    string,
	ai_learn:   bool,
	created_at: string,
}

list_vault_items :: proc(
	s: ^Store,
	profile_id: i64,
	role_id: i64,
	allocator := context.allocator,
) -> ([]model.Offer_Vault_Item, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	rows, err := db.query(
		Vault_Row,
		s.conn,
		`SELECT id, profile_id, role_id, kind, title, category, meta, file_path, content, ai_learn, created_at
		 FROM offer_vault_items WHERE profile_id = ? AND role_id = ? ORDER BY id DESC`,
		db.arg(profile_id),
		db.arg(role_id),
		allocator = allocator,
	)
	if !db.error_ok(err) || len(rows) == 0 {
		return nil, err
	}
	out := make([]model.Offer_Vault_Item, len(rows), allocator)
	for r, i in rows {
		k := model.vault_kind_from_label(r.kind)
		if len(r.kind) > 0 { delete(r.kind, allocator) }
		out[i] = model.Offer_Vault_Item{
			id         = r.id,
			profile_id = r.profile_id,
			role_id    = r.role_id,
			kind       = k,
			title      = r.title,
			category   = r.category,
			meta       = r.meta,
			file_path  = r.file_path,
			content    = r.content,
			ai_learn   = r.ai_learn,
			created_at = r.created_at,
		}
	}
	delete(rows, allocator)
	return out, {}
}

create_vault_item :: proc(
	s: ^Store,
	profile_id: i64,
	role_id: i64,
	item: model.Offer_Vault_Item,
) -> (i64, db.Error) {
	if s == nil || s.conn == nil {
		return 0, db.make_error(.Closed, "store is closed")
	}
	ok, berr := role_belongs_to_profile(s.conn, profile_id, role_id)
	if !db.error_ok(berr) {
		return 0, berr
	}
	if !ok {
		return 0, db.make_error(.Not_Found, "role not found in profile")
	}
	title := strings.trim_space(item.title)
	if len(title) == 0 {
		return 0, db.make_error(.Invalid_Arg, "vault item title cannot be empty")
	}
	ts := item.created_at if len(item.created_at) > 0 else "Just now"
	res, err := db.exec(
		s.conn,
		`INSERT INTO offer_vault_items(profile_id, role_id, kind, title, category, meta, file_path, content, ai_learn, enc_version, created_at)
		 VALUES(?, ?, ?, ?, ?, ?, ?, ?, 0, 0, ?)`,
		db.arg(profile_id),
		db.arg(role_id),
		db.arg(model.vault_kind_label(item.kind)),
		db.arg(title),
		db.arg(item.category),
		db.arg(item.meta),
		db.arg(item.file_path),
		db.arg(item.content),
		db.arg(ts),
	)
	if !db.error_ok(err) {
		return 0, err
	}
	return res.last_insert_rowid, {}
}

set_vault_item_ai_learn :: proc(s: ^Store, profile_id: i64, item_id: i64, ai_learn: bool) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	res, err := db.exec(
		s.conn,
		"UPDATE offer_vault_items SET ai_learn = ? WHERE id = ? AND profile_id = ?",
		db.arg(ai_learn),
		db.arg(item_id),
		db.arg(profile_id),
	)
	if !db.error_ok(err) {
		return err
	}
	if res.rows_affected == 0 {
		return db.make_error(.Not_Found, "vault item not found in profile")
	}
	return {}
}

delete_vault_item :: proc(s: ^Store, profile_id: i64, item_id: i64) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	res, err := db.exec(
		s.conn,
		"DELETE FROM offer_vault_items WHERE id = ? AND profile_id = ?",
		db.arg(item_id),
		db.arg(profile_id),
	)
	if !db.error_ok(err) {
		return err
	}
	if res.rows_affected == 0 {
		return db.make_error(.Not_Found, "vault item not found in profile")
	}
	return {}
}
