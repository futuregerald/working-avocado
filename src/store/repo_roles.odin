package wa_store

import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import "jatelo:db"
import "../model"
import "../sec"
import "../sys"

MAX_AGENT_INSTRUCTIONS_BYTES :: 8192
MAX_PROFILE_SEARCH_PREF_BYTES :: 256

@(private="file")
Profile_Row :: struct {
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

@(private="package")
Role_Row :: struct {
	id:                       i64,
	profile_id:               i64,
	slug:                     string,
	company:                  string,
	title:                    string,
	comp_display:             string,
	pay_max_k:                int,
	location:                 string,
	work_mode:                string,
	fit_score:                int,
	fit_tier:                 string,
	age_label:                string,
	age_days:                 int,
	stage:                    string,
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
	feedback:                 string,
	is_new:                   bool,
	sort_order:               int,
	is_stale:                 bool,
	last_checked_at:          string,
	stale_reason:             string,
	is_archived:              bool,
	created_at:               string,
	updated_at:               string,
}

@(private="package")
role_from_row :: proc(r: ^Role_Row, allocator: mem.Allocator) -> model.Role {
	st, _ := model.stage_from_label(r.stage)
	wm := model.work_mode_from_label(r.work_mode)
	ft := model.fit_tier_from_label(r.fit_tier)
	fb := model.feedback_from_label(r.feedback)
	if len(r.work_mode) > 0 { delete(r.work_mode, allocator) }
	if len(r.fit_tier) > 0 { delete(r.fit_tier, allocator) }
	if len(r.stage) > 0 { delete(r.stage, allocator) }
	if len(r.feedback) > 0 { delete(r.feedback, allocator) }
	return model.Role{
		id                       = r.id,
		profile_id               = r.profile_id,
		slug                     = r.slug,
		company                  = r.company,
		title                    = r.title,
		comp_display             = r.comp_display,
		pay_max_k                = r.pay_max_k,
		location                 = r.location,
		work_mode                = wm,
		fit_score                = r.fit_score,
		fit_tier                 = ft,
		age_label                = r.age_label,
		age_days                 = r.age_days,
		stage                    = st,
		stage_note               = r.stage_note,
		source                   = r.source,
		org_note                 = r.org_note,
		apply_url                = r.apply_url,
		why_fits                 = r.why_fits,
		vibe_source              = r.vibe_source,
		vibe_text                = r.vibe_text,
		stretch_note             = r.stretch_note,
		full_jd_mandate          = r.full_jd_mandate,
		full_jd_responsibilities = r.full_jd_responsibilities,
		full_jd_requirements     = r.full_jd_requirements,
		full_jd_benefits         = r.full_jd_benefits,
		feedback                 = fb,
		is_new                   = r.is_new,
		sort_order               = r.sort_order,
		is_stale                 = r.is_stale,
		last_checked_at          = r.last_checked_at,
		stale_reason             = r.stale_reason,
		is_archived              = r.is_archived,
		created_at               = r.created_at,
		updated_at               = r.updated_at,
	}
}

@(private="package")
ROLE_SELECT_COLS :: `
	r.id, r.profile_id, r.slug, r.company, r.title, r.comp_display, r.pay_max_k,
	r.location, r.work_mode, r.fit_score, r.fit_tier, r.age_label, r.age_days,
	r.stage, r.stage_note, r.source, r.org_note, r.apply_url, r.why_fits,
	r.vibe_source, r.vibe_text, r.stretch_note, r.full_jd_mandate,
	r.full_jd_responsibilities, r.full_jd_requirements, r.full_jd_benefits,
	r.feedback, r.is_new, r.sort_order, r.is_stale, r.last_checked_at,
	r.stale_reason, r.is_archived, r.created_at, r.updated_at`

@(private="package")
FTS_Source_Row :: struct {
	company:         string,
	title:           string,
	why_fits:        string,
	vibe_text:       string,
	full_jd_mandate: string,
	notes_text:      string,
}

@(private="package")
sync_role_fts_locked :: proc(conn: ^db.DB, role_id: i64, omit_notes := false) -> db.Error {
	if _, derr := db.exec(conn, "DELETE FROM roles_fts WHERE rowid = ?", db.arg(role_id)); !db.error_ok(derr) {
		return derr
	}
	src, found, qerr := db.query_one(
		FTS_Source_Row,
		conn,
		`SELECT r.company, r.title, r.why_fits, r.vibe_text,
		        TRIM(r.full_jd_mandate || ' ' || r.full_jd_responsibilities || ' ' || r.full_jd_requirements) AS full_jd_mandate,
		        CASE WHEN ? = 1 THEN '' ELSE COALESCE((SELECT GROUP_CONCAT(n.body, ' ') FROM role_notes n WHERE n.profile_id = r.profile_id AND n.role_id = r.id AND n.enc_version = 0 AND n.body NOT LIKE 'waenc1:%'), '') END AS notes_text
		 FROM roles r WHERE r.id = ?`,
		db.arg(omit_notes),
		db.arg(role_id),
		allocator = context.temp_allocator,
	)
	if !db.error_ok(qerr) {
		return qerr
	}
	if !found {
		return {}
	}
	defer db.free_row(FTS_Source_Row, &src, context.temp_allocator)
	_, ierr := db.exec(
		conn,
		`INSERT INTO roles_fts(rowid, company, title, why_fits, vibe_text, full_jd_mandate, notes_text)
		 VALUES(?, ?, ?, ?, ?, ?, ?)`,
		db.arg(role_id),
		db.arg(src.company),
		db.arg(src.title),
		db.arg(src.why_fits),
		db.arg(src.vibe_text),
		db.arg(src.full_jd_mandate),
		db.arg(src.notes_text),
	)
	return ierr
}

@(private="package")
role_belongs_to_profile :: proc(conn: ^db.DB, profile_id: i64, role_id: i64) -> (bool, db.Error) {
	_, found, err := db.query_one(
		i64,
		conn,
		"SELECT id FROM roles WHERE id = ? AND profile_id = ?",
		db.arg(role_id),
		db.arg(profile_id),
	)
	return found, err
}

list_profiles :: proc(s: ^Store, allocator := context.allocator) -> ([]model.Profile, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	rows, err := db.query(
		Profile_Row,
		s.conn,
		"SELECT id, slug, display_name, first_name, email, monogram, subtitle, agent_instructions, target_role, target_location, target_min_comp, base_cover_letter_path, enc_version, quote_idx, created_at, updated_at FROM profiles ORDER BY id ASC",
		allocator = allocator,
	)
	if !db.error_ok(err) || len(rows) == 0 {
		return nil, err
	}
	out := make([]model.Profile, len(rows), allocator)
	for r, i in rows {
		dec_instr, derr1 := decrypt_col(s.cipher, r.agent_instructions, r.enc_version, r.id, "profiles", "agent_instructions", allocator)
		dec_base_cl, derr2 := decrypt_col(s.cipher, r.base_cover_letter_path, r.enc_version, r.id, "profiles", "base_cover_letter_path", allocator)
		if !db.error_ok(derr1) || !db.error_ok(derr2) {
			if len(dec_instr) > 0 { delete(dec_instr, allocator) }
			if len(dec_base_cl) > 0 { delete(dec_base_cl, allocator) }
			for k in 0 ..< i {
				model.destroy_profile(&out[k], allocator)
			}
			delete(out, allocator)
			for j in i ..< len(rows) {
				db.free_row(Profile_Row, &rows[j], allocator)
			}
			delete(rows, allocator)
			return nil, derr1 if !db.error_ok(derr1) else derr2
		}
		if len(r.agent_instructions) > 0 { delete(r.agent_instructions, allocator) }
		if len(r.base_cover_letter_path) > 0 { delete(r.base_cover_letter_path, allocator) }
		out[i] = model.Profile{
			id                     = r.id,
			slug                   = r.slug,
			display_name           = r.display_name,
			first_name             = r.first_name,
			email                  = r.email,
			monogram               = r.monogram,
			subtitle               = r.subtitle,
			agent_instructions     = dec_instr,
			target_role            = r.target_role,
			target_location        = r.target_location,
			target_min_comp        = r.target_min_comp,
			base_cover_letter_path = dec_base_cl,
			quote_idx              = r.quote_idx,
			created_at             = r.created_at,
			updated_at             = r.updated_at,
		}
	}
	delete(rows, allocator)
	return out, {}
}

@(private="file")
Existing_Profile_Enc_Row :: struct {
	agent_instructions:     string,
	base_cover_letter_path: string,
	enc_version:            int,
}

@(private="file")
Update_Profile_Enc_Ctx :: struct {
	profile_id:             i64,
	agent_instructions:     string,
	base_cover_letter_path: string,
	update_instructions:    bool,
	update_base_cl:         bool,
	cipher:                 ^sec.Cipher,
}

@(private="file")
update_profile_enc_cols_tx :: proc(c: ^db.DB, u: rawptr) -> db.Error {
	p := cast(^Update_Profile_Enc_Ctx)u
	existing, found, qerr := db.query_one(
		Existing_Profile_Enc_Row,
		c,
		"SELECT agent_instructions, base_cover_letter_path, enc_version FROM profiles WHERE id = ?",
		db.arg(p.profile_id),
		allocator = context.temp_allocator,
	)
	if !db.error_ok(qerr) {
		return qerr
	}
	if !found {
		return db.make_error(.Not_Found, "profile not found")
	}
	defer db.free_row(Existing_Profile_Enc_Row, &existing, context.temp_allocator)

	final_instr := p.agent_instructions
	if !p.update_instructions {
		dec_i, e1 := decrypt_col(p.cipher, existing.agent_instructions, existing.enc_version, p.profile_id, "profiles", "agent_instructions", context.temp_allocator)
		if !db.error_ok(e1) {
			return e1
		}
		final_instr = dec_i
	}

	final_base_cl := p.base_cover_letter_path
	if !p.update_base_cl {
		dec_b, e2 := decrypt_col(p.cipher, existing.base_cover_letter_path, existing.enc_version, p.profile_id, "profiles", "base_cover_letter_path", context.temp_allocator)
		if !db.error_ok(e2) {
			return e2
		}
		final_base_cl = dec_b
	}

	enc_instr, enc_ver, ei_err := encrypt_col(p.cipher, final_instr, p.profile_id, "profiles", "agent_instructions", context.temp_allocator)
	if !db.error_ok(ei_err) {
		return ei_err
	}
	enc_base_cl, _, eb_err := encrypt_col(p.cipher, final_base_cl, p.profile_id, "profiles", "base_cover_letter_path", context.temp_allocator)
	if !db.error_ok(eb_err) {
		return eb_err
	}

	res, uerr := db.exec(
		c,
		"UPDATE profiles SET agent_instructions = ?, base_cover_letter_path = ?, enc_version = ?, updated_at = datetime('now') WHERE id = ?",
		db.arg(enc_instr),
		db.arg(enc_base_cl),
		db.arg(enc_ver),
		db.arg(p.profile_id),
	)
	if !db.error_ok(uerr) {
		return uerr
	}
	if res.rows_affected == 0 {
		return db.make_error(.Not_Found, "profile not found")
	}
	return {}
}

update_profile_agent_instructions :: proc(s: ^Store, profile_id: i64, instructions: string) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	trimmed := strings.trim_space(instructions)
	if len(trimmed) > MAX_AGENT_INSTRUCTIONS_BYTES {
		return db.make_error(.Invalid_Arg, "agent instructions exceed 8192 byte limit")
	}
	ctx := Update_Profile_Enc_Ctx{
		profile_id          = profile_id,
		agent_instructions  = trimmed,
		update_instructions = true,
		cipher              = s.cipher,
	}
	return db.tx_with_user(s.conn, &ctx, update_profile_enc_cols_tx)
}

set_profile_base_cover_letter_path :: proc(s: ^Store, profile_id: i64, file_path: string) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	trimmed := strings.trim_space(file_path)
	if len(trimmed) > 4096 || sys.has_control_bytes(trimmed) || sys.has_dotdot_segment(trimmed) {
		return db.make_error(.Invalid_Arg, "invalid base cover letter file path")
	}
	ctx := Update_Profile_Enc_Ctx{
		profile_id             = profile_id,
		base_cover_letter_path = trimmed,
		update_base_cl         = true,
		cipher                 = s.cipher,
	}
	return db.tx_with_user(s.conn, &ctx, update_profile_enc_cols_tx)
}

@(private="file")
parse_min_comp_k :: proc(raw: string) -> (int, bool) {
	t := strings.to_lower(strings.trim_space(raw), context.temp_allocator)
	if len(t) == 0 {
		return 0, false
	}
	digits: [16]u8
	dn := 0
	saw_k := false
	for i in 0 ..< len(t) {
		ch := t[i]
		if ch >= '0' && ch <= '9' {
			if dn < len(digits) {
				digits[dn] = ch
				dn += 1
			}
		} else if ch == 'k' && dn > 0 {
			saw_k = true
			break
		} else if (ch == '-' || ch == ' ' || ch == '+') && dn > 0 {
			break
		}
	}
	if dn == 0 {
		return 0, false
	}
	val, ok := strconv.parse_int(string(digits[:dn]))
	if !ok || val <= 0 {
		return 0, false
	}
	if !saw_k && val >= 10_000 {
		val = val / 1000
	}
	if val > 5000 {
		val = 5000
	}
	return val, true
}

@(private="file")
infer_work_mode_from_location :: proc(loc: string) -> (model.Work_Mode, bool) {
	low := strings.to_lower(strings.trim_space(loc), context.temp_allocator)
	if len(low) == 0 {
		return .Remote, false
	}
	if strings.contains(low, "remote") {
		return .Remote, true
	}
	if strings.contains(low, "hybrid") {
		return .Hybrid, true
	}
	if strings.contains(low, "onsite") || strings.contains(low, "on-site") || strings.contains(low, "in-office") {
		return .Onsite, true
	}
	return .Remote, false
}

@(private="file")
Update_Search_Prefs_Ctx :: struct {
	profile_id:      i64,
	target_role:     string,
	target_location: string,
	target_min_comp: string,
	cipher:          ^sec.Cipher,
}

update_profile_search_prefs :: proc(
	s: ^Store,
	profile_id: i64,
	target_role: string,
	target_location: string,
	target_min_comp: string,
) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	tr := strings.trim_space(target_role)
	tl := strings.trim_space(target_location)
	tc := strings.trim_space(target_min_comp)
	if len(tr) > MAX_PROFILE_SEARCH_PREF_BYTES || len(tl) > MAX_PROFILE_SEARCH_PREF_BYTES || len(tc) > MAX_PROFILE_SEARCH_PREF_BYTES {
		return db.make_error(.Invalid_Arg, "search preference exceeds 256 byte limit")
	}
	if sys.has_control_bytes(tr) || sys.has_control_bytes(tl) || sys.has_control_bytes(tc) {
		return db.make_error(.Invalid_Arg, "search preference cannot contain control characters")
	}
	ctx := Update_Search_Prefs_Ctx{
		profile_id      = profile_id,
		target_role     = tr,
		target_location = tl,
		target_min_comp = tc,
		cipher          = s.cipher,
	}
	return db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Update_Search_Prefs_Ctx)u
		res, uerr := db.exec(
			c,
			"UPDATE profiles SET target_role = ?, target_location = ?, target_min_comp = ?, updated_at = datetime('now') WHERE id = ?",
			db.arg(p.target_role),
			db.arg(p.target_location),
			db.arg(p.target_min_comp),
			db.arg(p.profile_id),
		)
		if !db.error_ok(uerr) {
			return uerr
		}
		if res.rows_affected == 0 {
			return db.make_error(.Not_Found, "profile not found")
		}

		_, has_taste, terr := db.query_one(i64, c, "SELECT profile_id FROM profile_taste WHERE profile_id = ?", db.arg(p.profile_id))
		if !db.error_ok(terr) {
			return terr
		}
		wm, has_wm := infer_work_mode_from_location(p.target_location)
		min_k, has_k := parse_min_comp_k(p.target_min_comp)
		if !has_taste {
			enc_ver := 1 if (p.cipher != nil && p.cipher.initialized) else 0
			eff_wm := wm if has_wm else model.Work_Mode.Remote
			eff_k := min_k if has_k else 0
			_, ierr := db.exec(
				c,
				`INSERT INTO profile_taste(
					profile_id, target_titles, preferred_work_mode, min_comp_k, enc_version, updated_at
				) VALUES(?, ?, ?, ?, ?, datetime('now'))`,
				db.arg(p.profile_id),
				db.arg(p.target_role),
				db.arg(model.work_mode_label(eff_wm)),
				db.arg(eff_k),
				db.arg(enc_ver),
			)
			return ierr
		}

		if len(p.target_role) > 0 {
			if _, e1 := db.exec(
				c,
				"UPDATE profile_taste SET target_titles = ?, updated_at = datetime('now') WHERE profile_id = ?",
				db.arg(p.target_role),
				db.arg(p.profile_id),
			); !db.error_ok(e1) {
				return e1
			}
		}
		if has_wm {
			if _, e2 := db.exec(
				c,
				"UPDATE profile_taste SET preferred_work_mode = ?, updated_at = datetime('now') WHERE profile_id = ?",
				db.arg(model.work_mode_label(wm)),
				db.arg(p.profile_id),
			); !db.error_ok(e2) {
				return e2
			}
		}
		if has_k {
			if _, e3 := db.exec(
				c,
				"UPDATE profile_taste SET min_comp_k = ?, updated_at = datetime('now') WHERE profile_id = ?",
				db.arg(min_k),
				db.arg(p.profile_id),
			); !db.error_ok(e3) {
				return e3
			}
		}
		return {}
	})
}

@(private="package")
make_slug :: proc(name: string, allocator := context.temp_allocator) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(name) + 8, allocator)
	prev_dash := false
	for i in 0 ..< len(name) {
		ch := name[i]
		if ch >= 'A' && ch <= 'Z' {
			strings.write_byte(&sb, ch + 32)
			prev_dash = false
		} else if (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') {
			strings.write_byte(&sb, ch)
			prev_dash = false
		} else if !prev_dash && strings.builder_len(sb) > 0 {
			strings.write_byte(&sb, '-')
			prev_dash = true
		}
	}
	res := strings.trim_right(strings.to_string(sb), "-")
	if len(res) == 0 {
		return "workspace"
	}
	return res
}

@(private="file")
Create_Profile_Ctx :: struct {
	slug:         string,
	display_name: string,
	first_name:   string,
	email:        string,
	monogram:     string,
	subtitle:     string,
	resume_label: string,
	resume_mode:  model.Resume_Mode,
	resume_file:  string,
	resume_text:  string,
	cipher:       ^sec.Cipher,
	out_id:       i64,
}

create_profile :: proc(
	s: ^Store,
	display_name: string,
	subtitle: string = "",
	email: string = "",
	slug: string = "",
	resume_file: string = "",
	resume_text: string = "",
	resume_mode: model.Resume_Mode = .File,
) -> (i64, db.Error) {
	if s == nil || s.conn == nil {
		return 0, db.make_error(.Closed, "store is closed")
	}
	trimmed := strings.trim_space(display_name)
	if len(trimmed) == 0 {
		return 0, db.make_error(.Invalid_Arg, "profile name cannot be empty")
	}
	fields := strings.fields(trimmed, context.temp_allocator)
	first := fields[0] if len(fields) > 0 else trimmed
	mono := model.make_monogram(trimmed, context.temp_allocator)

	base_slug := strings.trim_space(slug)
	if len(base_slug) == 0 {
		base_slug = make_slug(trimmed, context.temp_allocator)
	}

	ctx := Create_Profile_Ctx{
		slug         = base_slug,
		display_name = trimmed,
		first_name   = first,
		email        = strings.trim_space(email),
		monogram     = mono,
		subtitle     = strings.trim_space(subtitle),
		resume_label = fmt.tprintf("%s Primary Resume", trimmed),
		resume_mode  = resume_mode,
		resume_file  = strings.trim_space(resume_file),
		resume_text  = resume_text,
		cipher       = s.cipher,
	}
	err := db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Create_Profile_Ctx)u
		eff_slug := p.slug
		for suffix := 1; suffix < 1000; suffix += 1 {
			_, exists, qerr := db.query_one(i64, c, "SELECT id FROM profiles WHERE slug = ?", db.arg(eff_slug))
			if !db.error_ok(qerr) {
				return qerr
			}
			if !exists {
				break
			}
			eff_slug = fmt.tprintf("%s-%d", p.slug, suffix + 1)
		}
		p_ver := 1 if (p.cipher != nil && p.cipher.initialized) else 0
		res, ierr := db.exec(
			c,
			`INSERT INTO profiles(slug, display_name, first_name, email, monogram, subtitle, quote_idx, enc_version, created_at, updated_at)
			 VALUES(?, ?, ?, ?, ?, ?, 0, ?, datetime('now'), datetime('now'))`,
			db.arg(eff_slug),
			db.arg(p.display_name),
			db.arg(p.first_name),
			db.arg(p.email),
			db.arg(p.monogram),
			db.arg(p.subtitle),
			db.arg(p_ver),
		)
		if !db.error_ok(ierr) {
			return ierr
		}
		p.out_id = res.last_insert_rowid
		enc_fp, enc_ver, e1 := encrypt_col(p.cipher, p.resume_file, p.out_id, "resumes", "file_path", context.temp_allocator)
		if !db.error_ok(e1) {
			return e1
		}
		enc_bt, _, e2 := encrypt_col(p.cipher, p.resume_text, p.out_id, "resumes", "body_text", context.temp_allocator)
		if !db.error_ok(e2) {
			return e2
		}
		_, rerr := db.exec(
			c,
			`INSERT INTO resumes(profile_id, label, mode, file_path, body_text, is_primary, enc_version, updated_at)
			 VALUES(?, ?, ?, ?, ?, 1, ?, datetime('now'))`,
			db.arg(p.out_id),
			db.arg(p.resume_label),
			db.arg(model.resume_mode_label(p.resume_mode)),
			db.arg(enc_fp),
			db.arg(enc_bt),
			db.arg(enc_ver),
		)
		return rerr
	})
	return ctx.out_id, err
}

update_profile_quote_idx :: proc(s: ^Store, profile_id: i64, quote_idx: int) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	res, err := db.exec(
		s.conn,
		"UPDATE profiles SET quote_idx = ?, updated_at = datetime('now') WHERE id = ?",
		db.arg(quote_idx),
		db.arg(profile_id),
	)
	if !db.error_ok(err) {
		return err
	}
	if res.rows_affected == 0 {
		return db.make_error(.Not_Found, "profile not found")
	}
	return {}
}

@(private="file")
Delete_Profile_Ctx :: struct {
	profile_id: i64,
}

delete_profile :: proc(s: ^Store, profile_id: i64) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	ctx := Delete_Profile_Ctx{profile_id = profile_id}
	return db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Delete_Profile_Ctx)u
		if _, ferr := db.exec(
			c,
			"DELETE FROM roles_fts WHERE rowid IN (SELECT id FROM roles WHERE profile_id = ?)",
			db.arg(p.profile_id),
		); !db.error_ok(ferr) {
			return ferr
		}
		res, derr := db.exec(c, "DELETE FROM profiles WHERE id = ?", db.arg(p.profile_id))
		if !db.error_ok(derr) {
			return derr
		}
		if res.rows_affected == 0 {
			return db.make_error(.Not_Found, "profile not found")
		}
		return {}
	})
}

list_roles :: proc(
	s: ^Store,
	profile_id: i64,
	allocator := context.allocator,
	include_archived := false,
) -> ([]model.Role, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	sql := "SELECT " + ROLE_SELECT_COLS + " FROM roles r WHERE r.profile_id = ? AND r.is_archived = 0 ORDER BY r.fit_score DESC, r.id ASC"
	if include_archived {
		sql = "SELECT " + ROLE_SELECT_COLS + " FROM roles r WHERE r.profile_id = ? ORDER BY r.fit_score DESC, r.id ASC"
	}
	rows, err := db.query(Role_Row, s.conn, sql, db.arg(profile_id), allocator = allocator)
	if !db.error_ok(err) || len(rows) == 0 {
		return nil, err
	}
	out := make([]model.Role, len(rows), allocator)
	for &r, i in rows {
		out[i] = role_from_row(&r, allocator)
	}
	delete(rows, allocator)
	return out, {}
}

@(private="file")
has_alnum_rune :: proc(s: string) -> bool {
	i := 0
	for i < len(s) {
		r, sz := utf8.decode_rune_in_string(s[i:])
		if sz <= 0 {
			sz = 1
		}
		if unicode.is_letter(r) || unicode.is_digit(r) {
			return true
		}
		i += sz
	}
	return false
}

@(private="file")
sanitize_fts_tokens :: proc(raw: string, allocator := context.temp_allocator) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(raw) + 8, allocator)
	prev_space := true
	i := 0
	for i < len(raw) {
		r, sz := utf8.decode_rune_in_string(raw[i:])
		if sz <= 0 {
			sz = 1
		}
		if unicode.is_letter(r) || unicode.is_digit(r) {
			strings.write_rune(&sb, r)
			prev_space = false
		} else if !prev_space {
			strings.write_byte(&sb, ' ')
			prev_space = true
		}
		i += sz
	}
	return strings.trim_space(strings.to_string(sb))
}

search_roles :: proc(
	s: ^Store,
	profile_id: i64,
	filter: model.Role_Filter,
	ignore_stage_filter := false,
	allocator := context.allocator,
	include_archived := false,
) -> ([]model.Role, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}

	trimmed_q := strings.trim_space(filter.search)
	use_fts := len(trimmed_q) > 0
	fts_match := ""
	if use_fts {
		if !has_alnum_rune(trimmed_q) {
			return nil, {}
		}
		cleaned := sanitize_fts_tokens(trimmed_q, context.temp_allocator)
		if len(cleaned) == 0 {
			return nil, {}
		}
		fts_match = db.escape_fts5_query(cleaned, prefix = true, allocator = context.temp_allocator)
		if len(fts_match) == 0 {
			return nil, {}
		}
	}

	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, 512, context.temp_allocator)
	args := make([dynamic]db.Value, 0, 8, context.temp_allocator)

	strings.write_string(&sb, "SELECT ")
	strings.write_string(&sb, ROLE_SELECT_COLS)
	strings.write_string(&sb, " FROM roles r")
	if use_fts {
		strings.write_string(&sb, " JOIN roles_fts f ON f.rowid = r.id")
	}
	strings.write_string(&sb, " WHERE r.profile_id = ?")
	append(&args, db.arg(profile_id))

	if !include_archived {
		strings.write_string(&sb, " AND r.is_archived = 0")
	}

	if use_fts {
		strings.write_string(&sb, " AND roles_fts MATCH ?")
		append(&args, db.arg(fts_match))
	}

	switch filter.fit {
	case .All:
	case .Solid_Fit:
		strings.write_string(&sb, " AND r.fit_tier = 'Solid Fit'")
	case .Stretch:
		strings.write_string(&sb, " AND r.fit_tier = 'Stretch'")
	}

	switch filter.work_mode {
	case .Any:
	case .Remote:
		strings.write_string(&sb, " AND r.work_mode = 'Remote'")
	case .Hybrid:
		strings.write_string(&sb, " AND r.work_mode = 'Hybrid'")
	}

	switch filter.recency {
	case .Any:
	case .Days_3:
		strings.write_string(&sb, " AND r.age_days <= 3")
	case .Days_7:
		strings.write_string(&sb, " AND r.age_days <= 7")
	}

	if !ignore_stage_filter {
		if st, ok := filter.stage.?; ok {
			strings.write_string(&sb, " AND r.stage = ?")
			append(&args, db.arg(model.stage_label(st)))
		}
	}

	switch filter.sort {
	case .Best_Match:
		strings.write_string(&sb, " ORDER BY r.fit_score DESC, r.id ASC")
	case .Newest:
		strings.write_string(&sb, " ORDER BY r.age_days ASC, r.fit_score DESC, r.id ASC")
	case .Highest_Pay:
		strings.write_string(&sb, " ORDER BY r.pay_max_k DESC, r.fit_score DESC, r.id ASC")
	case .Company_AZ:
		strings.write_string(&sb, " ORDER BY LOWER(r.company) ASC, r.id ASC")
	case .Stage:
		strings.write_string(&sb, " ORDER BY CASE r.stage WHEN 'Up Next' THEN 0 WHEN 'Applied' THEN 1 WHEN 'Interviewing' THEN 2 WHEN 'Offer' THEN 3 ELSE 4 END ASC, r.fit_score DESC, r.id ASC")
	}

	rows, err := db.query_slice(Role_Row, s.conn, strings.to_string(sb), args[:], allocator)
	if !db.error_ok(err) || len(rows) == 0 {
		return nil, err
	}
	out := make([]model.Role, len(rows), allocator)
	for &r, i in rows {
		out[i] = role_from_row(&r, allocator)
	}
	delete(rows, allocator)
	return out, {}
}

@(private="file")
Create_Role_Ctx :: struct {
	profile_id: i64,
	role:       model.Role,
	omit_notes: bool,
	out_id:     i64,
}

find_duplicate_role_id :: proc(
	s: ^Store,
	profile_id: i64,
	company: string,
	title: string,
	raw_url: string,
) -> (dup_id: i64, found: bool, err: db.Error) {
	if s == nil || s.conn == nil {
		return 0, false, db.make_error(.Closed, "store is closed")
	}
	canon_url := model.canonicalize_job_url(raw_url, context.temp_allocator)
	if len(canon_url) > 0 {
		id, ok, qerr := db.query_one(
			i64,
			s.conn,
			"SELECT id FROM roles WHERE profile_id = ? AND apply_url != '' AND LOWER(apply_url) = LOWER(?) LIMIT 1",
			db.arg(profile_id),
			db.arg(canon_url),
		)
		if !db.error_ok(qerr) {
			return 0, false, qerr
		}
		if ok {
			return id, true, {}
		}
	}
	trimmed_comp := strings.trim_space(company)
	trimmed_title := strings.trim_space(title)
	if len(trimmed_comp) > 0 && len(trimmed_title) > 0 {
		id, ok, qerr := db.query_one(
			i64,
			s.conn,
			"SELECT id FROM roles WHERE profile_id = ? AND LOWER(TRIM(company)) = LOWER(?) AND LOWER(TRIM(title)) = LOWER(?) LIMIT 1",
			db.arg(profile_id),
			db.arg(trimmed_comp),
			db.arg(trimmed_title),
		)
		if !db.error_ok(qerr) {
			return 0, false, qerr
		}
		if ok {
			return id, true, {}
		}
	}
	return 0, false, {}
}

create_role :: proc(s: ^Store, profile_id: i64, role: model.Role) -> (i64, db.Error) {
	if s == nil || s.conn == nil {
		return 0, db.make_error(.Closed, "store is closed")
	}
	canon_role := role
	canon_role.apply_url = model.canonicalize_job_url(role.apply_url, context.temp_allocator)
	ctx := Create_Role_Ctx{
		profile_id = profile_id,
		role       = canon_role,
		omit_notes = is_encrypted(s),
	}
	err := db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Create_Role_Ctx)u
		r := p.role
		res, ierr := db.exec(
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
			db.arg(r.slug),
			db.arg(r.company),
			db.arg(r.title),
			db.arg(r.comp_display),
			db.arg(r.pay_max_k),
			db.arg(r.location),
			db.arg(model.work_mode_label(r.work_mode)),
			db.arg(r.fit_score),
			db.arg(model.fit_tier_label(r.fit_tier)),
			db.arg(r.age_label),
			db.arg(r.age_days),
			db.arg(model.stage_label(r.stage)),
			db.arg(r.stage_note),
			db.arg(r.source),
			db.arg(r.org_note),
			db.arg(r.apply_url),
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
		if !db.error_ok(ierr) {
			return ierr
		}
		p.out_id = res.last_insert_rowid
		return sync_role_fts_locked(c, p.out_id, p.omit_notes)
	})
	return ctx.out_id, err
}

update_role_stage :: proc(
	s: ^Store,
	profile_id: i64,
	role_id: i64,
	stage: model.Stage,
	stage_note: string = "",
) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	res, err := db.exec(
		s.conn,
		"UPDATE roles SET stage = ?, stage_note = ?, updated_at = datetime('now') WHERE id = ? AND profile_id = ?",
		db.arg(model.stage_label(stage)),
		db.arg(stage_note),
		db.arg(role_id),
		db.arg(profile_id),
	)
	if !db.error_ok(err) {
		return err
	}
	if res.rows_affected == 0 {
		return db.make_error(.Not_Found, "role not found in profile")
	}
	return {}
}

@(private="file")
Set_Feedback_Ctx :: struct {
	profile_id: i64,
	role_id:    i64,
	kind:       model.Feedback_Kind,
	reason:     string,
}

set_role_feedback :: proc(
	s: ^Store,
	profile_id: i64,
	role_id: i64,
	kind: model.Feedback_Kind,
	reason: string = "",
) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	ctx := Set_Feedback_Ctx{
		profile_id = profile_id,
		role_id    = role_id,
		kind       = kind,
		reason     = reason,
	}
	return db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Set_Feedback_Ctx)u
		lbl := model.feedback_label(p.kind)
		res, uerr := db.exec(
			c,
			"UPDATE roles SET feedback = ?, updated_at = datetime('now') WHERE id = ? AND profile_id = ?",
			db.arg(lbl),
			db.arg(p.role_id),
			db.arg(p.profile_id),
		)
		if !db.error_ok(uerr) {
			return uerr
		}
		if res.rows_affected == 0 {
			return db.make_error(.Not_Found, "role not found in profile")
		}
		if p.kind != .None {
			_, ierr := db.exec(
				c,
				"INSERT INTO feedback_events(profile_id, role_id, kind, reason, created_at) VALUES(?, ?, ?, ?, datetime('now'))",
				db.arg(p.profile_id),
				db.arg(p.role_id),
				db.arg(lbl),
				db.arg(p.reason),
			)
			return ierr
		}
		return {}
	})
}

@(private="file")
Update_JD_Ctx :: struct {
	profile_id:       i64,
	role_id:          i64,
	mandate:          string,
	responsibilities: string,
	requirements:     string,
	benefits:         string,
	omit_notes:       bool,
}

update_role_full_jd :: proc(
	s: ^Store,
	profile_id: i64,
	role_id: i64,
	mandate: string,
	responsibilities: string,
	requirements: string,
	benefits: string,
) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	ctx := Update_JD_Ctx{
		profile_id       = profile_id,
		role_id          = role_id,
		mandate          = mandate,
		responsibilities = responsibilities,
		requirements     = requirements,
		benefits         = benefits,
		omit_notes       = is_encrypted(s),
	}
	return db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Update_JD_Ctx)u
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
		return sync_role_fts_locked(c, p.role_id, p.omit_notes)
	})
}

@(private="file")
Update_Fit_Ctx :: struct {
	profile_id: i64,
	updates:    []model.Role_Fit_Update,
	omit_notes: bool,
}

update_role_fit_scores :: proc(
	s: ^Store,
	profile_id: i64,
	updates: []model.Role_Fit_Update,
) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	if len(updates) == 0 {
		return {}
	}
	ctx := Update_Fit_Ctx{
		profile_id = profile_id,
		updates    = updates,
		omit_notes = is_encrypted(s),
	}
	return db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Update_Fit_Ctx)u
		for upd in p.updates {
			res, uerr := db.exec(
				c,
				`UPDATE roles
				 SET fit_score = ?,
				     fit_tier = ?,
				     why_fits = ?,
				     stretch_note = ?,
				     vibe_source = CASE WHEN ? != '' THEN ? ELSE vibe_source END,
				     vibe_text = CASE WHEN ? != '' THEN ? ELSE vibe_text END,
				     updated_at = datetime('now')
				 WHERE id = ? AND profile_id = ?`,
				db.arg(upd.fit_score),
				db.arg(model.fit_tier_label(upd.fit_tier)),
				db.arg(upd.why_fits),
				db.arg(upd.stretch_note),
				db.arg(upd.vibe_source),
				db.arg(upd.vibe_source),
				db.arg(upd.vibe_text),
				db.arg(upd.vibe_text),
				db.arg(upd.role_id),
				db.arg(p.profile_id),
			)
			if !db.error_ok(uerr) {
				return uerr
			}
			if res.rows_affected > 0 {
				if ferr := sync_role_fts_locked(c, upd.role_id, p.omit_notes); !db.error_ok(ferr) {
					return ferr
				}
			}
		}
		return {}
	})
}

@(private="file")
Upsert_Disc_Role_Ctx :: struct {
	profile_id:   i64,
	role:         model.Role,
	canon_url:    string,
	omit_notes:   bool,
	out_id:       i64,
	inserted_new: bool,
}

@(private="package")
upsert_discovered_role_locked :: proc(
	c: ^db.DB,
	profile_id: i64,
	r: model.Role,
	canon_url: string,
	omit_notes: bool,
) -> (i64, bool, db.Error) {
	existing_id: i64
	found := false
	if len(canon_url) > 0 {
		eid, ok, qerr := db.query_one(
			i64,
			c,
			"SELECT id FROM roles WHERE profile_id = ? AND apply_url = ? LIMIT 1",
			db.arg(profile_id),
			db.arg(canon_url),
		)
		if !db.error_ok(qerr) {
			return 0, false, qerr
		}
		if ok {
			existing_id = eid
			found = true
		}
	}
	if !found {
		eid, ok, qerr := db.query_one(
			i64,
			c,
			"SELECT id FROM roles WHERE profile_id = ? AND LOWER(company) = LOWER(?) AND LOWER(title) = LOWER(?) LIMIT 1",
			db.arg(profile_id),
			db.arg(strings.trim_space(r.company)),
			db.arg(strings.trim_space(r.title)),
		)
		if !db.error_ok(qerr) {
			return 0, false, qerr
		}
		if ok {
			existing_id = eid
			found = true
		}
	}
	if found {
		return existing_id, false, {}
	}

	eff_slug := r.slug
	if len(eff_slug) == 0 {
		eff_slug = make_slug(fmt.tprintf("%s-%s", r.company, r.title), context.temp_allocator)
	}
	eff_age := r.age_label if len(r.age_label) > 0 else "Today"
	res, ierr := db.exec(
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
		db.arg(profile_id),
		db.arg(eff_slug),
		db.arg(strings.trim_space(r.company)),
		db.arg(strings.trim_space(r.title)),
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
		db.arg(canon_url),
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
	if !db.error_ok(ierr) {
		return 0, false, ierr
	}
	out_id := res.last_insert_rowid
	if ferr := sync_role_fts_locked(c, out_id, omit_notes); !db.error_ok(ferr) {
		return 0, false, ferr
	}
	return out_id, true, {}
}

upsert_discovered_role :: proc(
	s: ^Store,
	profile_id: i64,
	role: model.Role,
) -> (i64, bool, db.Error) {
	if s == nil || s.conn == nil {
		return 0, false, db.make_error(.Closed, "store is closed")
	}
	if len(strings.trim_space(role.company)) == 0 || len(strings.trim_space(role.title)) == 0 {
		return 0, false, db.make_error(.Invalid_Arg, "role company and title are required")
	}
	canon := model.canonicalize_job_url(role.apply_url, context.temp_allocator)
	ctx := Upsert_Disc_Role_Ctx{
		profile_id = profile_id,
		role       = role,
		canon_url  = canon,
		omit_notes = is_encrypted(s),
	}
	err := db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Upsert_Disc_Role_Ctx)u
		oid, ins, uerr := upsert_discovered_role_locked(c, p.profile_id, p.role, p.canon_url, p.omit_notes)
		p.out_id = oid
		p.inserted_new = ins
		return uerr
	})
	return ctx.out_id, ctx.inserted_new, err
}

@(private="file")
Feedback_Signal_Row :: struct {
	role_id:  i64,
	company:  string,
	title:    string,
	source:   string,
	location: string,
	why_fits: string,
	feedback: string,
	reason:   string,
}

list_feedback_signals :: proc(
	s: ^Store,
	profile_id: i64,
	allocator := context.allocator,
) -> ([]model.Feedback_Signal, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	rows, err := db.query(
		Feedback_Signal_Row,
		s.conn,
		`SELECT r.id AS role_id, r.company, r.title, r.source, r.location, r.why_fits, r.feedback,
		        COALESCE((SELECT fe.reason FROM feedback_events fe
		                  WHERE fe.profile_id = r.profile_id AND fe.role_id = r.id AND LOWER(fe.kind) = LOWER(r.feedback)
		                  ORDER BY fe.id DESC LIMIT 1), '') AS reason
		 FROM roles r
		 WHERE r.profile_id = ? AND LOWER(r.feedback) IN ('like', 'pass')
		 ORDER BY r.id ASC`,
		db.arg(profile_id),
		allocator = allocator,
	)
	if !db.error_ok(err) || len(rows) == 0 {
		return nil, err
	}
	out := make([]model.Feedback_Signal, len(rows), allocator)
	for r, i in rows {
		k := model.feedback_from_label(strings.to_lower(r.feedback, context.temp_allocator))
		if len(r.feedback) > 0 { delete(r.feedback, allocator) }
		out[i] = model.Feedback_Signal{
			role_id  = r.role_id,
			company  = r.company,
			title    = r.title,
			source   = r.source,
			location = r.location,
			why_fits = r.why_fits,
			kind     = k,
			reason   = r.reason,
		}
	}
	delete(rows, allocator)
	return out, {}
}

@(private="file")
Update_Stale_Ctx :: struct {
	profile_id: i64,
	updates:    []model.Stale_Audit_Update,
}

update_roles_stale_status :: proc(
	s: ^Store,
	profile_id: i64,
	updates: []model.Stale_Audit_Update,
) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	if len(updates) == 0 {
		return {}
	}
	ctx := Update_Stale_Ctx{
		profile_id = profile_id,
		updates    = updates,
	}
	return db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Update_Stale_Ctx)u
		for upd in p.updates {
			_, uerr := db.exec(
				c,
				`UPDATE roles
				 SET is_stale = ?,
				     stale_reason = ?,
				     last_checked_at = datetime('now'),
				     updated_at = datetime('now')
				 WHERE id = ? AND profile_id = ?`,
				db.arg(upd.is_stale),
				db.arg(upd.stale_reason),
				db.arg(upd.role_id),
				db.arg(p.profile_id),
			)
			if !db.error_ok(uerr) {
				return uerr
			}
		}
		return {}
	})
}

archive_stale_roles :: proc(s: ^Store, profile_id: i64) -> (int, db.Error) {
	if s == nil || s.conn == nil {
		return 0, db.make_error(.Closed, "store is closed")
	}
	res, err := db.exec(
		s.conn,
		`UPDATE roles
		 SET is_archived = 1, updated_at = datetime('now')
		 WHERE profile_id = ? AND is_stale = 1 AND is_archived = 0`,
		db.arg(profile_id),
	)
	if !db.error_ok(err) {
		return 0, err
	}
	return int(res.rows_affected), {}
}

@(private="file")
Update_Role_Fields_Ctx :: struct {
	profile_id: i64,
	role_id:    i64,
	patch:      model.Role_Field_Patch,
	omit_notes: bool,
}

update_role_fields :: proc(
	s: ^Store,
	profile_id: i64,
	role_id: i64,
	patch: model.Role_Field_Patch,
) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	if patch.has_company && len(strings.trim_space(patch.company)) == 0 {
		return db.make_error(.Invalid_Arg, "company cannot be empty")
	}
	if patch.has_title && len(strings.trim_space(patch.title)) == 0 {
		return db.make_error(.Invalid_Arg, "title cannot be empty")
	}
	if patch.has_pay_max_k && patch.pay_max_k < 0 {
		return db.make_error(.Invalid_Arg, "pay_max_k cannot be negative")
	}

	ctx := Update_Role_Fields_Ctx{
		profile_id = profile_id,
		role_id    = role_id,
		patch      = patch,
		omit_notes = is_encrypted(s),
	}
	return db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Update_Role_Fields_Ctx)u
		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, 256, context.temp_allocator)
		args := make([dynamic]db.Value, 0, 14, context.temp_allocator)
		strings.write_string(&sb, "UPDATE roles SET updated_at = datetime('now')")

		if p.patch.has_company {
			strings.write_string(&sb, ", company = ?")
			append(&args, db.arg(strings.trim_space(p.patch.company)))
		}
		if p.patch.has_title {
			strings.write_string(&sb, ", title = ?")
			append(&args, db.arg(strings.trim_space(p.patch.title)))
		}
		if p.patch.has_comp {
			strings.write_string(&sb, ", comp_display = ?")
			append(&args, db.arg(strings.trim_space(p.patch.comp_display)))
		}
		if p.patch.has_pay_max_k {
			strings.write_string(&sb, ", pay_max_k = ?")
			append(&args, db.arg(p.patch.pay_max_k))
		}
		if p.patch.has_location {
			strings.write_string(&sb, ", location = ?")
			append(&args, db.arg(strings.trim_space(p.patch.location)))
		}
		if p.patch.has_work_mode {
			strings.write_string(&sb, ", work_mode = ?")
			append(&args, db.arg(model.work_mode_label(p.patch.work_mode)))
		}
		if p.patch.has_apply_url {
			canon := model.canonicalize_job_url(p.patch.apply_url, context.temp_allocator)
			strings.write_string(&sb, ", apply_url = ?")
			append(&args, db.arg(canon))
		}
		if p.patch.has_stage {
			strings.write_string(&sb, ", stage = ?")
			append(&args, db.arg(model.stage_label(p.patch.stage)))
		}
		if p.patch.has_stage_note {
			strings.write_string(&sb, ", stage_note = ?")
			append(&args, db.arg(strings.trim_space(p.patch.stage_note)))
		}
		if p.patch.has_org_note {
			strings.write_string(&sb, ", org_note = ?")
			append(&args, db.arg(strings.trim_space(p.patch.org_note)))
		}
		if p.patch.has_why_fits {
			strings.write_string(&sb, ", why_fits = ?")
			append(&args, db.arg(strings.trim_space(p.patch.why_fits)))
		}
		if p.patch.has_stretch_note {
			strings.write_string(&sb, ", stretch_note = ?")
			append(&args, db.arg(strings.trim_space(p.patch.stretch_note)))
		}

		strings.write_string(&sb, " WHERE id = ? AND profile_id = ?")
		append(&args, db.arg(p.role_id))
		append(&args, db.arg(p.profile_id))

		res, uerr := db.exec_slice(c, strings.to_string(sb), args[:])
		if !db.error_ok(uerr) {
			return uerr
		}
		if res.rows_affected == 0 {
			return db.make_error(.Not_Found, "role not found in profile")
		}
		return sync_role_fts_locked(c, p.role_id, p.omit_notes)
	})
}
