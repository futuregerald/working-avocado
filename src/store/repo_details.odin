package wa_store

import "core:strings"
import "jatelo:db"
import "../model"
import "../sec"

@(private="file")
Note_Row :: struct {
	id:          i64,
	profile_id:  i64,
	role_id:     i64,
	body:        string,
	ai_learn:    bool,
	enc_version: int,
	created_at:  string,
	updated_at:  string,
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
		`SELECT id, profile_id, role_id, body, ai_learn, enc_version, created_at, updated_at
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
		dec_body, derr := decrypt_col(s.cipher, r.body, r.enc_version, r.profile_id, "role_notes", "body", allocator)
		if !db.error_ok(derr) {
			for k in 0 ..< i {
				model.destroy_role_note(&out[k], allocator)
			}
			delete(out, allocator)
			for j in i ..< len(rows) {
				if len(rows[j].body) > 0 { delete(rows[j].body, allocator) }
				if len(rows[j].created_at) > 0 { delete(rows[j].created_at, allocator) }
				if len(rows[j].updated_at) > 0 { delete(rows[j].updated_at, allocator) }
			}
			delete(rows, allocator)
			return nil, derr
		}
		if len(r.body) > 0 { delete(r.body, allocator) }
		out[i] = model.Role_Note{
			id         = r.id,
			profile_id = r.profile_id,
			role_id    = r.role_id,
			body       = dec_body,
			ai_learn   = r.ai_learn,
			created_at = r.created_at,
			updated_at = r.updated_at,
		}
	}
	delete(rows, allocator)
	return out, {}
}

list_notes_by_profile :: proc(
	s: ^Store,
	profile_id: i64,
	allocator := context.allocator,
) -> (map[i64][]model.Role_Note, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	rows, err := db.query(
		Note_Row,
		s.conn,
		`SELECT id, profile_id, role_id, body, ai_learn, enc_version, created_at, updated_at
		 FROM role_notes WHERE profile_id = ? ORDER BY id DESC`,
		db.arg(profile_id),
		allocator = context.temp_allocator,
	)
	if !db.error_ok(err) {
		return nil, err
	}
	defer db.free_rows(Note_Row, rows, context.temp_allocator)
	if len(rows) == 0 {
		return nil, {}
	}

	counts := make(map[i64]int, 16, context.temp_allocator)
	for r in rows {
		counts[r.role_id] = counts[r.role_id] + 1
	}

	out := make(map[i64][]model.Role_Note, len(counts) + 2, allocator)
	pos := make(map[i64]int, len(counts) + 2, context.temp_allocator)
	for rid, cnt in counts {
		out[rid] = make([]model.Role_Note, cnt, allocator)
	}

	for r in rows {
		dec_body, derr := decrypt_col(s.cipher, r.body, r.enc_version, r.profile_id, "role_notes", "body", allocator)
		if !db.error_ok(derr) {
			for _, slice_notes in out {
				for i in 0 ..< len(slice_notes) {
					model.destroy_role_note(&slice_notes[i], allocator)
				}
				delete(slice_notes, allocator)
			}
			delete(out)
			return nil, derr
		}
		idx := pos[r.role_id]
		out[r.role_id][idx] = model.Role_Note{
			id         = r.id,
			profile_id = r.profile_id,
			role_id    = r.role_id,
			body       = dec_body,
			ai_learn   = r.ai_learn,
			created_at = strings.clone(r.created_at, allocator) if len(r.created_at) > 0 else "",
			updated_at = strings.clone(r.updated_at, allocator) if len(r.updated_at) > 0 else "",
		}
		pos[r.role_id] = idx + 1
	}
	return out, {}
}

@(private="file")
Create_Note_Ctx :: struct {
	profile_id:  i64,
	role_id:     i64,
	body:        string,
	enc_version: int,
	omit_notes:  bool,
	ai_learn:    bool,
	created_at:  string,
	out_id:      i64,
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
	enc_body, enc_ver, eerr := encrypt_col(s.cipher, trimmed, profile_id, "role_notes", "body", context.temp_allocator)
	if !db.error_ok(eerr) {
		return 0, eerr
	}
	ctx := Create_Note_Ctx{
		profile_id  = profile_id,
		role_id     = role_id,
		body        = enc_body,
		enc_version = enc_ver,
		omit_notes  = is_encrypted(s),
		ai_learn    = ai_learn,
		created_at  = created_at,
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
			 VALUES(?, ?, ?, ?, ?, ?, datetime('now'))`,
			db.arg(p.profile_id),
			db.arg(p.role_id),
			db.arg(p.body),
			db.arg(p.ai_learn),
			db.arg(p.enc_version),
			db.arg(ts),
		)
		if !db.error_ok(ierr) {
			return ierr
		}
		p.out_id = res.last_insert_rowid
		return sync_role_fts_locked(c, p.role_id, p.omit_notes)
	})
	return ctx.out_id, err
}

@(private="file")
Update_Note_Ctx :: struct {
	profile_id:  i64,
	note_id:     i64,
	body:        string,
	enc_version: int,
	omit_notes:  bool,
}

update_note_body :: proc(s: ^Store, profile_id: i64, note_id: i64, body: string) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	trimmed := strings.trim_space(body)
	if len(trimmed) == 0 {
		return db.make_error(.Invalid_Arg, "note body cannot be empty")
	}
	enc_body, enc_ver, eerr := encrypt_col(s.cipher, trimmed, profile_id, "role_notes", "body", context.temp_allocator)
	if !db.error_ok(eerr) {
		return eerr
	}
	ctx := Update_Note_Ctx{
		profile_id  = profile_id,
		note_id     = note_id,
		body        = enc_body,
		enc_version = enc_ver,
		omit_notes  = is_encrypted(s),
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
			"UPDATE role_notes SET body = ?, enc_version = ?, updated_at = datetime('now') WHERE id = ? AND profile_id = ?",
			db.arg(p.body),
			db.arg(p.enc_version),
			db.arg(p.note_id),
			db.arg(p.profile_id),
		)
		if !db.error_ok(uerr) {
			return uerr
		}
		return sync_role_fts_locked(c, rid, p.omit_notes)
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
	omit_notes: bool,
}

delete_note :: proc(s: ^Store, profile_id: i64, note_id: i64) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	ctx := Delete_Note_Ctx{profile_id = profile_id, note_id = note_id, omit_notes = is_encrypted(s)}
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
		return sync_role_fts_locked(c, rid, p.omit_notes)
	})
}

@(private="file")
Cover_Letter_Row :: struct {
	id:          i64,
	profile_id:  i64,
	role_id:     i64,
	body:        string,
	file_path:   string,
	saved:       bool,
	enc_version: int,
	updated_at:  string,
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
		"SELECT id, profile_id, role_id, body, file_path, saved, enc_version, updated_at FROM cover_letters WHERE profile_id = ? AND role_id = ?",
		db.arg(profile_id),
		db.arg(role_id),
		allocator = allocator,
	)
	if !db.error_ok(err) || !found {
		return {}, false, err
	}
	dec_body, e1 := decrypt_col(s.cipher, row.body, row.enc_version, row.profile_id, "cover_letters", "body", allocator)
	dec_fp, e2 := decrypt_col(s.cipher, row.file_path, row.enc_version, row.profile_id, "cover_letters", "file_path", allocator)
	if len(row.body) > 0 { delete(row.body, allocator) }
	if len(row.file_path) > 0 { delete(row.file_path, allocator) }
	if !db.error_ok(e1) || !db.error_ok(e2) {
		if len(dec_body) > 0 { delete(dec_body, allocator) }
		if len(dec_fp) > 0 { delete(dec_fp, allocator) }
		if len(row.updated_at) > 0 { delete(row.updated_at, allocator) }
		return {}, false, e1 if !db.error_ok(e1) else e2
	}
	return model.Cover_Letter{
		id         = row.id,
		profile_id = row.profile_id,
		role_id    = row.role_id,
		body       = dec_body,
		file_path  = dec_fp,
		saved      = row.saved,
		updated_at = row.updated_at,
	}, true, {}
}

@(private="file")
Existing_Cover_Letter_Row :: struct {
	body:        string,
	file_path:   string,
	saved:       bool,
	enc_version: int,
}

@(private="file")
Upsert_Cover_Letter_Ctx :: struct {
	profile_id:       i64,
	role_id:          i64,
	body:             string,
	file_path:        string,
	saved:            bool,
	update_body:      bool,
	update_file_path: bool,
	cipher:           ^sec.Cipher,
}

@(private="file")
upsert_cover_letter_tx :: proc(c: ^db.DB, u: rawptr) -> db.Error {
	p := cast(^Upsert_Cover_Letter_Ctx)u
	ok, berr := role_belongs_to_profile(c, p.profile_id, p.role_id)
	if !db.error_ok(berr) {
		return berr
	}
	if !ok {
		return db.make_error(.Not_Found, "role not found in profile")
	}

	existing, found, qerr := db.query_one(
		Existing_Cover_Letter_Row,
		c,
		"SELECT body, file_path, saved, enc_version FROM cover_letters WHERE profile_id = ? AND role_id = ?",
		db.arg(p.profile_id),
		db.arg(p.role_id),
		allocator = context.temp_allocator,
	)
	if !db.error_ok(qerr) {
		return qerr
	}
	defer if found { db.free_row(Existing_Cover_Letter_Row, &existing, context.temp_allocator) }

	if !found && p.update_file_path && !p.update_body && len(p.file_path) == 0 {
		return {}
	}

	final_body := p.body
	if !p.update_body {
		if found {
			dec_b, e1 := decrypt_col(p.cipher, existing.body, existing.enc_version, p.profile_id, "cover_letters", "body", context.temp_allocator)
			if !db.error_ok(e1) { return e1 }
			final_body = dec_b
		} else {
			final_body = ""
		}
	}

	final_fp := p.file_path
	if !p.update_file_path {
		if found {
			dec_fp, e2 := decrypt_col(p.cipher, existing.file_path, existing.enc_version, p.profile_id, "cover_letters", "file_path", context.temp_allocator)
			if !db.error_ok(e2) { return e2 }
			final_fp = dec_fp
		} else {
			final_fp = ""
		}
	}

	final_saved := p.saved if p.update_body else (existing.saved if found else false)

	enc_body, enc_ver, eb_err := encrypt_col(p.cipher, final_body, p.profile_id, "cover_letters", "body", context.temp_allocator)
	if !db.error_ok(eb_err) {
		return eb_err
	}
	enc_fp, _, ef_err := encrypt_col(p.cipher, final_fp, p.profile_id, "cover_letters", "file_path", context.temp_allocator)
	if !db.error_ok(ef_err) {
		return ef_err
	}

	res, err := db.exec(
		c,
		`INSERT INTO cover_letters(profile_id, role_id, body, file_path, saved, enc_version, updated_at)
		 VALUES(?, ?, ?, ?, ?, ?, datetime('now'))
		 ON CONFLICT(role_id) DO UPDATE SET
		   body = excluded.body,
		   file_path = excluded.file_path,
		   saved = excluded.saved,
		   enc_version = excluded.enc_version,
		   updated_at = datetime('now')
		 WHERE cover_letters.profile_id = excluded.profile_id`,
		db.arg(p.profile_id),
		db.arg(p.role_id),
		db.arg(enc_body),
		db.arg(enc_fp),
		db.arg(final_saved),
		db.arg(enc_ver),
	)
	if !db.error_ok(err) {
		return err
	}
	if res.rows_affected == 0 {
		return db.make_error(.Not_Found, "cover letter not found in profile")
	}
	return {}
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
		profile_id  = profile_id,
		role_id     = role_id,
		body        = body,
		saved       = saved,
		update_body = true,
		cipher      = s.cipher,
	}
	return db.tx_with_user(s.conn, &ctx, upsert_cover_letter_tx)
}

set_cover_letter_file_path :: proc(
	s: ^Store,
	profile_id: i64,
	role_id: i64,
	file_path: string,
) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	ctx := Upsert_Cover_Letter_Ctx{
		profile_id       = profile_id,
		role_id          = role_id,
		file_path        = strings.trim_space(file_path),
		update_file_path = true,
		cipher           = s.cipher,
	}
	return db.tx_with_user(s.conn, &ctx, upsert_cover_letter_tx)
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
		`SELECT cl.role_id
		 FROM cover_letters cl
		 JOIN roles r ON r.id = cl.role_id AND r.profile_id = cl.profile_id
		 WHERE cl.profile_id = ? AND r.is_archived = 0 AND (length(cl.body) > 0 OR length(cl.file_path) > 0)`,
		db.arg(profile_id),
		allocator = allocator,
	)
}

@(private="file")
Resume_Row :: struct {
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

list_resumes :: proc(s: ^Store, profile_id: i64, allocator := context.allocator) -> ([]model.Resume_Record, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	rows, err := db.query(
		Resume_Row,
		s.conn,
		"SELECT id, profile_id, label, mode, file_path, body_text, is_primary, enc_version, updated_at FROM resumes WHERE profile_id = ? ORDER BY is_primary DESC, id ASC",
		db.arg(profile_id),
		allocator = allocator,
	)
	if !db.error_ok(err) || len(rows) == 0 {
		return nil, err
	}
	out := make([]model.Resume_Record, len(rows), allocator)
	for r, i in rows {
		dec_fp, e1 := decrypt_col(s.cipher, r.file_path, r.enc_version, r.profile_id, "resumes", "file_path", allocator)
		dec_bt, e2 := decrypt_col(s.cipher, r.body_text, r.enc_version, r.profile_id, "resumes", "body_text", allocator)
		if !db.error_ok(e1) || !db.error_ok(e2) {
			if len(dec_fp) > 0 { delete(dec_fp, allocator) }
			if len(dec_bt) > 0 { delete(dec_bt, allocator) }
			for k in 0 ..< i {
				model.destroy_resume_record(&out[k], allocator)
			}
			delete(out, allocator)
			for j in i ..< len(rows) {
				if len(rows[j].label) > 0 { delete(rows[j].label, allocator) }
				if len(rows[j].mode) > 0 { delete(rows[j].mode, allocator) }
				if len(rows[j].file_path) > 0 { delete(rows[j].file_path, allocator) }
				if len(rows[j].body_text) > 0 { delete(rows[j].body_text, allocator) }
				if len(rows[j].updated_at) > 0 { delete(rows[j].updated_at, allocator) }
			}
			delete(rows, allocator)
			return nil, e1 if !db.error_ok(e1) else e2
		}
		m := model.resume_mode_from_label(r.mode)
		if len(r.mode) > 0 { delete(r.mode, allocator) }
		if len(r.file_path) > 0 { delete(r.file_path, allocator) }
		if len(r.body_text) > 0 { delete(r.body_text, allocator) }
		out[i] = model.Resume_Record{
			id         = r.id,
			profile_id = r.profile_id,
			label      = r.label,
			mode       = m,
			file_path  = dec_fp,
			body_text  = dec_bt,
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
		"SELECT id, profile_id, label, mode, file_path, body_text, is_primary, enc_version, updated_at FROM resumes WHERE profile_id = ? AND is_primary = 1 LIMIT 1",
		db.arg(profile_id),
		allocator = allocator,
	)
	if !db.error_ok(err) || !found {
		return {}, false, err
	}
	dec_fp, e1 := decrypt_col(s.cipher, row.file_path, row.enc_version, row.profile_id, "resumes", "file_path", allocator)
	dec_bt, e2 := decrypt_col(s.cipher, row.body_text, row.enc_version, row.profile_id, "resumes", "body_text", allocator)
	m := model.resume_mode_from_label(row.mode)
	if len(row.mode) > 0 { delete(row.mode, allocator) }
	if len(row.file_path) > 0 { delete(row.file_path, allocator) }
	if len(row.body_text) > 0 { delete(row.body_text, allocator) }
	if !db.error_ok(e1) || !db.error_ok(e2) {
		if len(dec_fp) > 0 { delete(dec_fp, allocator) }
		if len(dec_bt) > 0 { delete(dec_bt, allocator) }
		if len(row.label) > 0 { delete(row.label, allocator) }
		if len(row.updated_at) > 0 { delete(row.updated_at, allocator) }
		return {}, false, e1 if !db.error_ok(e1) else e2
	}
	return model.Resume_Record{
		id         = row.id,
		profile_id = row.profile_id,
		label      = row.label,
		mode       = m,
		file_path  = dec_fp,
		body_text  = dec_bt,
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
	enc_fp, enc_ver, e1 := encrypt_col(s.cipher, file_path, profile_id, "resumes", "file_path", context.temp_allocator)
	if !db.error_ok(e1) {
		return e1
	}
	enc_bt, _, e2 := encrypt_col(s.cipher, body_text, profile_id, "resumes", "body_text", context.temp_allocator)
	if !db.error_ok(e2) {
		return e2
	}
	res, err := db.exec(
		s.conn,
		`INSERT INTO resumes(profile_id, label, mode, file_path, body_text, is_primary, enc_version, updated_at)
		 VALUES(?, 'Primary Resume', ?, ?, ?, 1, ?, datetime('now'))
		 ON CONFLICT(profile_id) WHERE is_primary = 1 DO UPDATE SET
		   mode = excluded.mode,
		   file_path = excluded.file_path,
		   body_text = excluded.body_text,
		   enc_version = excluded.enc_version,
		   updated_at = datetime('now')`,
		db.arg(profile_id),
		db.arg(model.resume_mode_label(mode)),
		db.arg(enc_fp),
		db.arg(enc_bt),
		db.arg(enc_ver),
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
	source:     string,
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
		"SELECT id, profile_id, role_id, kind, prompt, hint, user_notes, source, done, sort_order FROM prep_items WHERE profile_id = ? AND role_id = ? ORDER BY sort_order ASC, id ASC",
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
			source     = r.source,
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
		`INSERT INTO prep_items(profile_id, role_id, kind, prompt, hint, user_notes, source, done, sort_order)
		 VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		db.arg(profile_id),
		db.arg(role_id),
		db.arg(model.prep_kind_label(item.kind)),
		db.arg(item.prompt),
		db.arg(item.hint),
		db.arg(item.user_notes),
		db.arg(item.source),
		db.arg(item.done),
		db.arg(item.sort_order),
	)
	if !db.error_ok(err) {
		return 0, err
	}
	return res.last_insert_rowid, {}
}

@(private="file")
Upsert_Prep_Ctx :: struct {
	profile_id: i64,
	role_id:    i64,
	items:      []model.Prep_Item,
	inserted:   int,
}

upsert_generated_prep_items :: proc(
	s: ^Store,
	profile_id: i64,
	role_id: i64,
	items: []model.Prep_Item,
) -> (int, db.Error) {
	if s == nil || s.conn == nil {
		return 0, db.make_error(.Closed, "store is closed")
	}
	if len(items) == 0 {
		return 0, {}
	}
	ctx := Upsert_Prep_Ctx{
		profile_id = profile_id,
		role_id    = role_id,
		items      = items,
	}
	err := db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Upsert_Prep_Ctx)u
		ok, berr := role_belongs_to_profile(c, p.profile_id, p.role_id)
		if !db.error_ok(berr) {
			return berr
		}
		if !ok {
			return db.make_error(.Not_Found, "role not found in profile")
		}
		max_ord, has_max, merr := db.query_one(
			int,
			c,
			"SELECT COALESCE(MAX(sort_order), -1) FROM prep_items WHERE profile_id = ? AND role_id = ?",
			db.arg(p.profile_id),
			db.arg(p.role_id),
		)
		if !db.error_ok(merr) {
			return merr
		}
		next_ord := (max_ord + 1) if has_max else 0
		for item in p.items {
			trimmed := strings.trim_space(item.prompt)
			if len(trimmed) == 0 {
				continue
			}
			kind_lbl := model.prep_kind_label(item.kind)
			_, exists, qerr := db.query_one(
				i64,
				c,
				"SELECT id FROM prep_items WHERE profile_id = ? AND role_id = ? AND kind = ? AND LOWER(TRIM(prompt)) = LOWER(?) LIMIT 1",
				db.arg(p.profile_id),
				db.arg(p.role_id),
				db.arg(kind_lbl),
				db.arg(trimmed),
			)
			if !db.error_ok(qerr) {
				return qerr
			}
			if exists {
				continue
			}
			_, ierr := db.exec(
				c,
				`INSERT INTO prep_items(profile_id, role_id, kind, prompt, hint, user_notes, source, done, sort_order)
				 VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)`,
				db.arg(p.profile_id),
				db.arg(p.role_id),
				db.arg(kind_lbl),
				db.arg(trimmed),
				db.arg(item.hint),
				db.arg(item.user_notes),
				db.arg(item.source),
				db.arg(item.done),
				db.arg(next_ord),
			)
			if !db.error_ok(ierr) {
				return ierr
			}
			next_ord += 1
			p.inserted += 1
		}
		return {}
	})
	return ctx.inserted, err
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
	enc_version:  int,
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
		`SELECT id, profile_id, role_id, base_salary, annual_bonus, equity, sign_on, deadline, benefits, notes, enc_version, updated_at
		 FROM offer_details WHERE profile_id = ? AND role_id = ?`,
		db.arg(profile_id),
		db.arg(role_id),
		allocator = allocator,
	)
	if !db.error_ok(err) || !found {
		return {}, false, err
	}
	dec_notes, derr := decrypt_col(s.cipher, row.notes, row.enc_version, row.profile_id, "offer_details", "notes", allocator)
	if len(row.notes) > 0 { delete(row.notes, allocator) }
	if !db.error_ok(derr) {
		if len(row.equity) > 0 { delete(row.equity, allocator) }
		if len(row.deadline) > 0 { delete(row.deadline, allocator) }
		if len(row.benefits) > 0 { delete(row.benefits, allocator) }
		if len(row.updated_at) > 0 { delete(row.updated_at, allocator) }
		return {}, false, derr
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
		notes        = dec_notes,
		updated_at   = row.updated_at,
	}, true, {}
}

@(private="file")
Upsert_Offer_Ctx :: struct {
	profile_id:  i64,
	role_id:     i64,
	offer:       model.Offer_Details,
	enc_notes:   string,
	enc_version: int,
}

upsert_offer :: proc(s: ^Store, profile_id: i64, role_id: i64, offer: model.Offer_Details) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	enc_notes, enc_ver, eerr := encrypt_col(s.cipher, offer.notes, profile_id, "offer_details", "notes", context.temp_allocator)
	if !db.error_ok(eerr) {
		return eerr
	}
	ctx := Upsert_Offer_Ctx{
		profile_id  = profile_id,
		role_id     = role_id,
		offer       = offer,
		enc_notes   = enc_notes,
		enc_version = enc_ver,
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
			 VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, datetime('now'))
			 ON CONFLICT(role_id) DO UPDATE SET
			   base_salary = excluded.base_salary,
			   annual_bonus = excluded.annual_bonus,
			   equity = excluded.equity,
			   sign_on = excluded.sign_on,
			   deadline = excluded.deadline,
			   benefits = excluded.benefits,
			   notes = excluded.notes,
			   enc_version = excluded.enc_version,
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
			db.arg(p.enc_notes),
			db.arg(p.enc_version),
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
	equity:       string,
	benefits:     string,
	deadline:     string,
	work_mode:    string,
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
		        COALESCE(o.equity, '') AS equity,
		        COALESCE(o.benefits, '') AS benefits,
		        COALESCE(o.deadline, '') AS deadline,
		        COALESCE(r.work_mode, 'Remote') AS work_mode,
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
		 WHERE r.profile_id = ? AND r.is_archived = 0 AND (o.id IS NOT NULL OR r.stage = 'Offer')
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
		wm := model.work_mode_from_label(r.work_mode)
		if len(r.work_mode) > 0 {
			delete(r.work_mode, allocator)
		}
		out[i] = model.Offer_Summary{
			role_id      = r.role_id,
			company      = r.company,
			title        = r.title,
			base_salary  = r.base_salary,
			annual_bonus = r.annual_bonus,
			sign_on      = r.sign_on,
			equity       = r.equity,
			benefits     = r.benefits,
			deadline     = r.deadline,
			work_mode    = wm,
			vault_total  = r.vault_total,
			vault_shared = r.vault_shared,
		}
	}
	delete(rows, allocator)
	return out, {}
}

@(private="file")
Vault_Row :: struct {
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
		`SELECT id, profile_id, role_id, kind, title, category, meta, file_path, content, ai_learn, enc_version, created_at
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
		dec_fp, e1 := decrypt_col(s.cipher, r.file_path, r.enc_version, r.profile_id, "offer_vault_items", "file_path", allocator)
		dec_ct, e2 := decrypt_col(s.cipher, r.content, r.enc_version, r.profile_id, "offer_vault_items", "content", allocator)
		if !db.error_ok(e1) || !db.error_ok(e2) {
			if len(dec_fp) > 0 { delete(dec_fp, allocator) }
			if len(dec_ct) > 0 { delete(dec_ct, allocator) }
			for k in 0 ..< i {
				model.destroy_offer_vault_item(&out[k], allocator)
			}
			delete(out, allocator)
			for j in i ..< len(rows) {
				if len(rows[j].kind) > 0 { delete(rows[j].kind, allocator) }
				if len(rows[j].title) > 0 { delete(rows[j].title, allocator) }
				if len(rows[j].category) > 0 { delete(rows[j].category, allocator) }
				if len(rows[j].meta) > 0 { delete(rows[j].meta, allocator) }
				if len(rows[j].file_path) > 0 { delete(rows[j].file_path, allocator) }
				if len(rows[j].content) > 0 { delete(rows[j].content, allocator) }
				if len(rows[j].created_at) > 0 { delete(rows[j].created_at, allocator) }
			}
			delete(rows, allocator)
			return nil, e1 if !db.error_ok(e1) else e2
		}
		k := model.vault_kind_from_label(r.kind)
		if len(r.kind) > 0 { delete(r.kind, allocator) }
		if len(r.file_path) > 0 { delete(r.file_path, allocator) }
		if len(r.content) > 0 { delete(r.content, allocator) }
		out[i] = model.Offer_Vault_Item{
			id         = r.id,
			profile_id = r.profile_id,
			role_id    = r.role_id,
			kind       = k,
			title      = r.title,
			category   = r.category,
			meta       = r.meta,
			file_path  = dec_fp,
			content    = dec_ct,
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
	enc_fp, enc_ver, e1 := encrypt_col(s.cipher, item.file_path, profile_id, "offer_vault_items", "file_path", context.temp_allocator)
	if !db.error_ok(e1) {
		return 0, e1
	}
	enc_ct, _, e2 := encrypt_col(s.cipher, item.content, profile_id, "offer_vault_items", "content", context.temp_allocator)
	if !db.error_ok(e2) {
		return 0, e2
	}
	ts := item.created_at if len(item.created_at) > 0 else "Just now"
	res, err := db.exec(
		s.conn,
		`INSERT INTO offer_vault_items(profile_id, role_id, kind, title, category, meta, file_path, content, ai_learn, enc_version, created_at)
		 VALUES(?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?)`,
		db.arg(profile_id),
		db.arg(role_id),
		db.arg(model.vault_kind_label(item.kind)),
		db.arg(title),
		db.arg(item.category),
		db.arg(item.meta),
		db.arg(enc_fp),
		db.arg(enc_ct),
		db.arg(enc_ver),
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
