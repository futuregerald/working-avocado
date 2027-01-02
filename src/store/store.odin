package wa_store

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "jatelo:db"
import "jatelo:reactive"
import "../model"
import "../sec"
import "../sys"

Store :: struct {
	conn:      ^db.DB,
	db_path:   string,
	cipher:    ^sec.Cipher,
	allocator: mem.Allocator,
}

open_store :: proc(
	db_path: string,
	rt: ^reactive.Runtime = nil,
	allocator := context.allocator,
	cipher: ^sec.Cipher = nil,
) -> (^Store, db.Error) {
	if len(db_path) == 0 {
		return nil, db.make_error(.Invalid_Path, "database path cannot be empty")
	}
	is_mem := db_path == ":memory:"
	if !is_mem {
		parent := os.dir(db_path)
		if len(parent) > 0 && parent != "." {
			if !sys.ensure_db_parent_dir(parent) {
				return nil, db.make_error(.IO_Failed, "failed to create private database directory")
			}
		}
		if !sys.prepare_private_db_path(db_path) {
			return nil, db.make_error(.IO_Failed, "database path failed private file safety check")
		}
	}

	conn, oerr := db.open(db_path, db.Open_Options{rt = rt}, allocator)
	if !db.error_ok(oerr) {
		return nil, oerr
	}

	if !is_mem {
		if serr := db.exec_ddl(conn, "PRAGMA secure_delete = ON;"); !db.error_ok(serr) {
			db.close(conn)
			return nil, serr
		}
	}

	if merr := migrate_schema(conn); !db.error_ok(merr) {
		db.close(conn)
		return nil, merr
	}

	if !is_mem {
		if !sys.ensure_private_file(db_path) {
			db.close(conn)
			return nil, db.make_error(.IO_Failed, "failed to enforce 0600 permissions on database files")
		}
	}

	s := new(Store, allocator)
	s^ = Store{
		conn      = conn,
		db_path   = strings.clone(db_path, allocator),
		cipher    = cipher,
		allocator = allocator,
	}
	return s, {}
}

attach_cipher :: proc(s: ^Store, cipher: ^sec.Cipher) {
	if s == nil {
		return
	}
	s.cipher = cipher
}

is_encrypted :: proc(s: ^Store) -> bool {
	return s != nil && s.cipher != nil && s.cipher.initialized
}

@(private="package")
encrypt_col :: proc(
	cipher: ^sec.Cipher,
	plaintext: string,
	profile_id: i64,
	table: string,
	column: string,
	allocator := context.temp_allocator,
) -> (string, int, db.Error) {
	if cipher == nil || !cipher.initialized {
		return plaintext, 0, {}
	}
	if len(plaintext) == 0 {
		return "", 1, {}
	}
	ct, cerr := sec.cipher_encrypt_field(cipher, plaintext, profile_id, table, column, allocator)
	if cerr != .None {
		return "", 0, db.make_error(.IO_Failed, "failed to encrypt database field")
	}
	return ct, 1, {}
}

@(private="package")
decrypt_col :: proc(
	cipher: ^sec.Cipher,
	stored: string,
	enc_version: int,
	profile_id: i64,
	table: string,
	column: string,
	allocator := context.allocator,
) -> (string, db.Error) {
	if len(stored) == 0 {
		return "", {}
	}
	if enc_version >= 1 && !sec.is_encrypted_value(stored) {
		return "", db.make_error(.IO_Failed, "encrypted database field missing authentication envelope")
	}
	if !sec.is_encrypted_value(stored) {
		return strings.clone(stored, allocator), {}
	}
	if cipher == nil || !cipher.initialized {
		return "", db.make_error(.IO_Failed, "encrypted field requires an unlocked cipher")
	}
	pt, derr := sec.cipher_decrypt_field(cipher, stored, profile_id, table, column, allocator)
	if derr != .None {
		return "", db.make_error(.IO_Failed, "failed to authenticate encrypted database field")
	}
	return pt, {}
}

has_encrypted_rows :: proc(s: ^Store) -> (bool, db.Error) {
	if s == nil || s.conn == nil {
		return false, db.make_error(.Closed, "store is closed")
	}
	queries := [7]string{
		"SELECT 1 FROM resumes WHERE enc_version >= 1 OR file_path LIKE 'waenc1:%' OR body_text LIKE 'waenc1:%' LIMIT 1",
		"SELECT 1 FROM cover_letters WHERE enc_version >= 1 OR body LIKE 'waenc1:%' OR file_path LIKE 'waenc1:%' LIMIT 1",
		"SELECT 1 FROM role_notes WHERE enc_version >= 1 OR body LIKE 'waenc1:%' LIMIT 1",
		"SELECT 1 FROM offer_details WHERE enc_version >= 1 OR notes LIKE 'waenc1:%' LIMIT 1",
		"SELECT 1 FROM offer_vault_items WHERE enc_version >= 1 OR file_path LIKE 'waenc1:%' OR content LIKE 'waenc1:%' LIMIT 1",
		"SELECT 1 FROM profile_taste WHERE enc_version >= 1 OR learned_boosts LIKE 'waenc1:%' OR learned_penalties LIKE 'waenc1:%' LIMIT 1",
		"SELECT 1 FROM profiles WHERE enc_version >= 1 OR agent_instructions LIKE 'waenc1:%' OR base_cover_letter_path LIKE 'waenc1:%' LIMIT 1",
	}
	for q in queries {
		_, found, err := db.query_one(int, s.conn, q)
		if !db.error_ok(err) {
			return false, err
		}
		if found {
			return true, {}
		}
	}
	return false, {}
}

has_any_data :: proc(s: ^Store) -> (bool, db.Error) {
	if s == nil || s.conn == nil {
		return false, db.make_error(.Closed, "store is closed")
	}
	_, found, err := db.query_one(int, s.conn, "SELECT 1 FROM profiles LIMIT 1")
	if !db.error_ok(err) {
		return false, err
	}
	return found, {}
}

@(private="file")
Mig_Resume_Row :: struct {
	id:         i64,
	profile_id: i64,
	file_path:  string,
	body_text:  string,
}

@(private="file")
Mig_Letter_Row :: struct {
	id:         i64,
	profile_id: i64,
	body:       string,
	file_path:  string,
}

@(private="file")
Mig_Profile_Row :: struct {
	id:                     i64,
	agent_instructions:     string,
	base_cover_letter_path: string,
}

@(private="file")
Mig_Note_Row :: struct {
	id:         i64,
	profile_id: i64,
	body:       string,
}

@(private="file")
Mig_Offer_Row :: struct {
	id:         i64,
	profile_id: i64,
	notes:      string,
}

@(private="file")
Mig_Vault_Row :: struct {
	id:         i64,
	profile_id: i64,
	file_path:  string,
	content:    string,
}

@(private="file")
Mig_Taste_Row :: struct {
	profile_id:        i64,
	learned_boosts:    string,
	learned_penalties: string,
}

@(private="file")
Migrate_Enc_Ctx :: struct {
	cipher:      ^sec.Cipher,
	migrated:    int,
	scrubbed_fts: bool,
}

migrate_encrypt_plaintext :: proc(s: ^Store) -> (int, db.Error) {
	if s == nil || s.conn == nil {
		return 0, db.make_error(.Closed, "store is closed")
	}
	if !is_encrypted(s) {
		return 0, {}
	}

	ctx := Migrate_Enc_Ctx{cipher = s.cipher}
	tx_err := db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Migrate_Enc_Ctx)u

		res_rows, rerr := db.query(
			Mig_Resume_Row,
			c,
			"SELECT id, profile_id, file_path, body_text FROM resumes WHERE enc_version = 0",
			allocator = context.temp_allocator,
		)
		if !db.error_ok(rerr) {
			return rerr
		}
		defer db.free_rows(Mig_Resume_Row, res_rows, context.temp_allocator)
		for row in res_rows {
			efp := row.file_path
			if len(efp) > 0 {
				enc_v, _, e1 := encrypt_col(p.cipher, efp, row.profile_id, "resumes", "file_path", context.temp_allocator)
				if !db.error_ok(e1) { return e1 }
				efp = enc_v
			}
			ebt := row.body_text
			if len(ebt) > 0 {
				enc_v, _, e2 := encrypt_col(p.cipher, ebt, row.profile_id, "resumes", "body_text", context.temp_allocator)
				if !db.error_ok(e2) { return e2 }
				ebt = enc_v
			}
			if _, uerr := db.exec(
				c,
				"UPDATE resumes SET file_path = ?, body_text = ?, enc_version = 1 WHERE id = ?",
				db.arg(efp),
				db.arg(ebt),
				db.arg(row.id),
			); !db.error_ok(uerr) {
				return uerr
			}
			p.migrated += 1
		}

		cl_rows, cerr := db.query(
			Mig_Letter_Row,
			c,
			"SELECT id, profile_id, body, file_path FROM cover_letters WHERE enc_version = 0",
			allocator = context.temp_allocator,
		)
		if !db.error_ok(cerr) {
			return cerr
		}
		defer db.free_rows(Mig_Letter_Row, cl_rows, context.temp_allocator)
		for row in cl_rows {
			eb := row.body
			if len(eb) > 0 {
				enc_v, _, e1 := encrypt_col(p.cipher, eb, row.profile_id, "cover_letters", "body", context.temp_allocator)
				if !db.error_ok(e1) { return e1 }
				eb = enc_v
			}
			efp := row.file_path
			if len(efp) > 0 {
				enc_v, _, e2 := encrypt_col(p.cipher, efp, row.profile_id, "cover_letters", "file_path", context.temp_allocator)
				if !db.error_ok(e2) { return e2 }
				efp = enc_v
			}
			if _, uerr := db.exec(
				c,
				"UPDATE cover_letters SET body = ?, file_path = ?, enc_version = 1 WHERE id = ?",
				db.arg(eb),
				db.arg(efp),
				db.arg(row.id),
			); !db.error_ok(uerr) {
				return uerr
			}
			p.migrated += 1
		}

		prof_rows, pferr := db.query(
			Mig_Profile_Row,
			c,
			"SELECT id, agent_instructions, base_cover_letter_path FROM profiles WHERE enc_version = 0",
			allocator = context.temp_allocator,
		)
		if !db.error_ok(pferr) {
			return pferr
		}
		defer db.free_rows(Mig_Profile_Row, prof_rows, context.temp_allocator)
		for row in prof_rows {
			ei := row.agent_instructions
			did_mig := false
			if len(ei) > 0 {
				enc_v, _, e1 := encrypt_col(p.cipher, ei, row.id, "profiles", "agent_instructions", context.temp_allocator)
				if !db.error_ok(e1) { return e1 }
				ei = enc_v
				did_mig = true
			}
			ebl := row.base_cover_letter_path
			if len(ebl) > 0 {
				enc_v, _, e2 := encrypt_col(p.cipher, ebl, row.id, "profiles", "base_cover_letter_path", context.temp_allocator)
				if !db.error_ok(e2) { return e2 }
				ebl = enc_v
				did_mig = true
			}
			if did_mig {
				p.migrated += 1
			}
			if _, uerr := db.exec(
				c,
				"UPDATE profiles SET agent_instructions = ?, base_cover_letter_path = ?, enc_version = 1 WHERE id = ?",
				db.arg(ei),
				db.arg(ebl),
				db.arg(row.id),
			); !db.error_ok(uerr) {
				return uerr
			}
		}

		note_rows, nerr := db.query(
			Mig_Note_Row,
			c,
			"SELECT id, profile_id, body FROM role_notes WHERE enc_version = 0",
			allocator = context.temp_allocator,
		)
		if !db.error_ok(nerr) {
			return nerr
		}
		defer db.free_rows(Mig_Note_Row, note_rows, context.temp_allocator)
		for row in note_rows {
			eb := row.body
			if len(eb) > 0 {
				enc_v, _, e1 := encrypt_col(p.cipher, eb, row.profile_id, "role_notes", "body", context.temp_allocator)
				if !db.error_ok(e1) { return e1 }
				eb = enc_v
			}
			if _, uerr := db.exec(
				c,
				"UPDATE role_notes SET body = ?, enc_version = 1 WHERE id = ?",
				db.arg(eb),
				db.arg(row.id),
			); !db.error_ok(uerr) {
				return uerr
			}
			p.migrated += 1
		}

		off_rows, oerr := db.query(
			Mig_Offer_Row,
			c,
			"SELECT id, profile_id, notes FROM offer_details WHERE enc_version = 0",
			allocator = context.temp_allocator,
		)
		if !db.error_ok(oerr) {
			return oerr
		}
		defer db.free_rows(Mig_Offer_Row, off_rows, context.temp_allocator)
		for row in off_rows {
			en := row.notes
			if len(en) > 0 {
				enc_v, _, e1 := encrypt_col(p.cipher, en, row.profile_id, "offer_details", "notes", context.temp_allocator)
				if !db.error_ok(e1) { return e1 }
				en = enc_v
			}
			if _, uerr := db.exec(
				c,
				"UPDATE offer_details SET notes = ?, enc_version = 1 WHERE id = ?",
				db.arg(en),
				db.arg(row.id),
			); !db.error_ok(uerr) {
				return uerr
			}
			p.migrated += 1
		}

		v_rows, verr := db.query(
			Mig_Vault_Row,
			c,
			"SELECT id, profile_id, file_path, content FROM offer_vault_items WHERE enc_version = 0",
			allocator = context.temp_allocator,
		)
		if !db.error_ok(verr) {
			return verr
		}
		defer db.free_rows(Mig_Vault_Row, v_rows, context.temp_allocator)
		for row in v_rows {
			efp := row.file_path
			if len(efp) > 0 {
				enc_v, _, e1 := encrypt_col(p.cipher, efp, row.profile_id, "offer_vault_items", "file_path", context.temp_allocator)
				if !db.error_ok(e1) { return e1 }
				efp = enc_v
			}
			ect := row.content
			if len(ect) > 0 {
				enc_v, _, e2 := encrypt_col(p.cipher, ect, row.profile_id, "offer_vault_items", "content", context.temp_allocator)
				if !db.error_ok(e2) { return e2 }
				ect = enc_v
			}
			if _, uerr := db.exec(
				c,
				"UPDATE offer_vault_items SET file_path = ?, content = ?, enc_version = 1 WHERE id = ?",
				db.arg(efp),
				db.arg(ect),
				db.arg(row.id),
			); !db.error_ok(uerr) {
				return uerr
			}
			p.migrated += 1
		}

		t_rows, terr := db.query(
			Mig_Taste_Row,
			c,
			"SELECT profile_id, learned_boosts, learned_penalties FROM profile_taste WHERE enc_version = 0",
			allocator = context.temp_allocator,
		)
		if !db.error_ok(terr) {
			return terr
		}
		defer db.free_rows(Mig_Taste_Row, t_rows, context.temp_allocator)
		for row in t_rows {
			eb := row.learned_boosts
			if len(eb) > 0 {
				enc_v, _, e1 := encrypt_col(p.cipher, eb, row.profile_id, "profile_taste", "learned_boosts", context.temp_allocator)
				if !db.error_ok(e1) { return e1 }
				eb = enc_v
			}
			ep := row.learned_penalties
			if len(ep) > 0 {
				enc_v, _, e2 := encrypt_col(p.cipher, ep, row.profile_id, "profile_taste", "learned_penalties", context.temp_allocator)
				if !db.error_ok(e2) { return e2 }
				ep = enc_v
			}
			if _, uerr := db.exec(
				c,
				"UPDATE profile_taste SET learned_boosts = ?, learned_penalties = ?, enc_version = 1 WHERE profile_id = ?",
				db.arg(eb),
				db.arg(ep),
				db.arg(row.profile_id),
			); !db.error_ok(uerr) {
				return uerr
			}
			p.migrated += 1
		}

		_, has_fts_notes, fts_qerr := db.query_one(int, c, "SELECT 1 FROM roles_fts WHERE notes_text != '' LIMIT 1")
		if !db.error_ok(fts_qerr) {
			return fts_qerr
		}
		if p.migrated > 0 || has_fts_notes {
			p.scrubbed_fts = true
			role_ids, rid_err := db.query(i64, c, "SELECT id FROM roles", allocator = context.temp_allocator)
			if !db.error_ok(rid_err) {
				return rid_err
			}
			for rid in role_ids {
				if ferr := sync_role_fts_locked(c, rid, true); !db.error_ok(ferr) {
					return ferr
				}
			}
			if _, oerr2 := db.exec(c, "INSERT INTO roles_fts(roles_fts) VALUES('optimize')"); !db.error_ok(oerr2) {
				return oerr2
			}
		}
		return {}
	})
	if !db.error_ok(tx_err) {
		return 0, tx_err
	}

	if (ctx.migrated > 0 || ctx.scrubbed_fts) && s.db_path != ":memory:" {
		if verr := db.exec_ddl(s.conn, "VACUUM;"); !db.error_ok(verr) {
			return ctx.migrated, verr
		}
		if cerr := db.exec_ddl(s.conn, "PRAGMA wal_checkpoint(TRUNCATE);"); !db.error_ok(cerr) {
			return ctx.migrated, cerr
		}
		if !sys.ensure_private_file(s.db_path) {
			return ctx.migrated, db.make_error(.IO_Failed, "failed to enforce 0600 permissions after encryption migration")
		}
	}

	return ctx.migrated, {}
}

close_store :: proc(s: ^Store) {
	if s == nil {
		return
	}
	alloc := s.allocator
	if s.conn != nil {
		db.close(s.conn)
		s.conn = nil
	}
	if len(s.db_path) > 0 {
		delete(s.db_path, alloc)
		s.db_path = ""
	}
	s.cipher = nil
	free(s, alloc)
}

@(private="package")
now_iso :: proc() -> string {
	return "now"
}

@(private="file")
Setting_Row :: struct {
	key:   string,
	value: string,
}

@(private="file")
is_forbidden_setting_key :: proc(key: string) -> bool {
	lower := strings.to_lower(strings.trim_space(key), context.temp_allocator)
	norm, _ := strings.replace_all(lower, "-", "_", context.temp_allocator)
	if norm == "op_secret_ref" {
		return false
	}
	if strings.contains(norm, "api_key") ||
		strings.contains(norm, "master_key") ||
		strings.contains(norm, "secret") ||
		strings.contains(norm, "private_key") ||
		strings.contains(norm, "password") ||
		strings.contains(norm, "token") {
		return true
	}
	return false
}

@(private="file")
is_direct_engine_value :: proc(eng: string) -> bool {
	switch strings.trim_space(eng) {
	case "api-anthropic", "api-openai", "api-gemini", "Anthropic", "OpenAI / Local", "Google Gemini":
		return true
	}
	return false
}

@(private="file")
setting_value_looks_like_secret :: proc(val: string) -> bool {
	if len(val) == 0 {
		return false
	}
	red := sec.redact_text(val, nil, context.temp_allocator)
	return red != val
}

@(private="file")
is_thinking_level_setting_key :: proc(key: string) -> bool {
	switch strings.to_lower(strings.trim_space(key), context.temp_allocator) {
	case "ai_thinking_level", "search_thinking_level", "writing_thinking_level":
		return true
	}
	return false
}

@(private="file")
is_valid_thinking_level_setting :: proc(val: string) -> bool {
	t := strings.to_lower(strings.trim_space(val), context.temp_allocator)
	switch t {
	case "", "default", "off", "low", "medium", "high", "xhigh":
		return true
	}
	return false
}

@(private="file")
replace_owned_setting :: proc(dst: ^string, val: string, allocator: mem.Allocator) {
	if len(dst^) > 0 {
		delete(dst^, allocator)
		dst^ = ""
	}
	if len(val) > 0 {
		dst^ = strings.clone(val, allocator)
	}
}

load_settings :: proc(s: ^Store, allocator := context.allocator) -> (model.App_Settings, db.Error) {
	out := model.default_settings(allocator)
	if s == nil || s.conn == nil {
		return out, db.make_error(.Closed, "store is closed")
	}
	rows, err := db.query(Setting_Row, s.conn, "SELECT key, value FROM app_settings", allocator = context.temp_allocator)
	if !db.error_ok(err) {
		return out, err
	}
	defer db.free_rows(Setting_Row, rows, context.temp_allocator)

	saw_provider_mode := false
	for r in rows {
		switch r.key {
		case "theme":
			out.dark_theme = r.value == "dark"
		case "desk_vibe":
			out.desk_vibe = model.desk_vibe_from_label(r.value)
		case "reduced_motion":
			out.reduced_motion = r.value == "1" || r.value == "true"
		case "cap_60hz":
			out.cap_60hz = r.value == "1" || r.value == "true"
		case "active_profile_id":
			if v, ok := strconv.parse_i64(r.value); ok {
				out.active_profile_id = v
			}
		case "open_resume_folder":
			out.open_resume_folder = r.value != "0" && r.value != "false"
		case "quote_collapsed":
			out.quote_collapsed = r.value == "1" || r.value == "true"
		case "vault_mode":
			if len(r.value) > 0 {
				replace_owned_setting(&out.vault_mode, r.value, allocator)
			}
		case "ai_engine":
			if len(r.value) > 0 {
				replace_owned_setting(&out.ai_engine, r.value, allocator)
			}
		case "provider_mode":
			if len(r.value) > 0 {
				replace_owned_setting(&out.provider_mode, r.value, allocator)
				saw_provider_mode = true
			}
		case "ai_model":
			replace_owned_setting(&out.ai_model, r.value, allocator)
		case "ai_thinking_level":
			replace_owned_setting(&out.ai_thinking_level, r.value, allocator)
		case "search_model":
			replace_owned_setting(&out.search_model, r.value, allocator)
		case "search_thinking_level":
			replace_owned_setting(&out.search_thinking_level, r.value, allocator)
		case "writing_model":
			replace_owned_setting(&out.writing_model, r.value, allocator)
		case "writing_thinking_level":
			replace_owned_setting(&out.writing_thinking_level, r.value, allocator)
		case "custom_acp_cmd":
			replace_owned_setting(&out.custom_acp_cmd, r.value, allocator)
		case "custom_base_url":
			replace_owned_setting(&out.custom_base_url, r.value, allocator)
		case "allow_local_endpoint":
			out.allow_local_endpoint = r.value == "1" || r.value == "true"
		case "op_secret_ref":
			replace_owned_setting(&out.op_secret_ref, r.value, allocator)
		case "backup_dir":
			replace_owned_setting(&out.backup_dir, r.value, allocator)
		case "last_backup_at":
			replace_owned_setting(&out.last_backup_at, r.value, allocator)
		case "voice_stt_mode":
			out.voice_stt_mode = model.voice_stt_mode_from_label(r.value)
		case "voice_model_preset":
			out.voice_model_preset = model.voice_model_preset_from_label(r.value)
		case "voice_cloud_opt_in":
			out.voice_cloud_opt_in = r.value == "1" || r.value == "true"
		case "voice_cloud_provider":
			if len(r.value) > 0 {
				replace_owned_setting(&out.voice_cloud_provider, r.value, allocator)
			}
		case "voice_whisper_bin":
			replace_owned_setting(&out.voice_whisper_bin, r.value, allocator)
		}
	}
	if !saw_provider_mode && is_direct_engine_value(out.ai_engine) {
		replace_owned_setting(&out.provider_mode, "direct", allocator)
	}
	return out, {}
}

save_setting :: proc(s: ^Store, key: string, value: string) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	if is_forbidden_setting_key(key) {
		return db.make_error(.Invalid_Arg, "secret values cannot be stored in app_settings")
	}
	if setting_value_looks_like_secret(value) {
		return db.make_error(.Invalid_Arg, "value appears to contain secret credentials")
	}
	if is_thinking_level_setting_key(key) && !is_valid_thinking_level_setting(value) {
		return db.make_error(.Invalid_Arg, "invalid thinking level setting")
	}
	if strings.to_lower(strings.trim_space(key), context.temp_allocator) == "op_secret_ref" {
		trimmed_ref := strings.trim_space(value)
		if len(trimmed_ref) > 0 {
			if _, perr := sec.parse_op_uri(trimmed_ref, context.temp_allocator); perr != .None {
				return db.make_error(.Invalid_Arg, "op_secret_ref must be empty or a valid op://Vault/Item/field URI")
			}
		}
	}
	_, err := db.exec(
		s.conn,
		`INSERT INTO app_settings(key, value, updated_at) VALUES(?, ?, datetime('now'))
		 ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = datetime('now')`,
		db.arg(key),
		db.arg(value),
	)
	return err
}

@(private="file")
Save_Settings_Ctx :: struct {
	settings: model.App_Settings,
}

save_settings :: proc(s: ^Store, settings: model.App_Settings) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	if !is_valid_thinking_level_setting(settings.ai_thinking_level) ||
		!is_valid_thinking_level_setting(settings.search_thinking_level) ||
		!is_valid_thinking_level_setting(settings.writing_thinking_level) {
		return db.make_error(.Invalid_Arg, "invalid thinking level setting")
	}
	ctx := Save_Settings_Ctx{settings = settings}
	return db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Save_Settings_Ctx)u
		pairs := [26][2]string{
			{"theme", "dark" if p.settings.dark_theme else "light"},
			{"desk_vibe", model.desk_vibe_label(p.settings.desk_vibe)},
			{"reduced_motion", "1" if p.settings.reduced_motion else "0"},
			{"cap_60hz", "1" if p.settings.cap_60hz else "0"},
			{"active_profile_id", fmt.tprintf("%d", p.settings.active_profile_id)},
			{"open_resume_folder", "1" if p.settings.open_resume_folder else "0"},
			{"quote_collapsed", "1" if p.settings.quote_collapsed else "0"},
			{"vault_mode", p.settings.vault_mode if len(p.settings.vault_mode) > 0 else "keychain"},
			{"ai_engine", p.settings.ai_engine if len(p.settings.ai_engine) > 0 else "acp-claude"},
			{"provider_mode", p.settings.provider_mode if len(p.settings.provider_mode) > 0 else "acp"},
			{"ai_model", p.settings.ai_model},
			{"ai_thinking_level", strings.to_lower(strings.trim_space(p.settings.ai_thinking_level), context.temp_allocator)},
			{"search_model", p.settings.search_model},
			{"search_thinking_level", strings.to_lower(strings.trim_space(p.settings.search_thinking_level), context.temp_allocator)},
			{"writing_model", p.settings.writing_model},
			{"writing_thinking_level", strings.to_lower(strings.trim_space(p.settings.writing_thinking_level), context.temp_allocator)},
			{"custom_acp_cmd", p.settings.custom_acp_cmd},
			{"custom_base_url", p.settings.custom_base_url},
			{"allow_local_endpoint", "1" if p.settings.allow_local_endpoint else "0"},
			{"backup_dir", p.settings.backup_dir},
			{"last_backup_at", p.settings.last_backup_at},
			{"voice_stt_mode", model.voice_stt_mode_label(p.settings.voice_stt_mode)},
			{"voice_model_preset", model.voice_model_preset_label(p.settings.voice_model_preset)},
			{"voice_cloud_opt_in", "1" if p.settings.voice_cloud_opt_in else "0"},
			{"voice_cloud_provider", p.settings.voice_cloud_provider if len(p.settings.voice_cloud_provider) > 0 else "openai"},
			{"voice_whisper_bin", p.settings.voice_whisper_bin},
		}
		for kv in pairs {
			if setting_value_looks_like_secret(kv[1]) {
				return db.make_error(.Invalid_Arg, "settings value appears to contain secret credentials")
			}
			_, err := db.exec(
				c,
				`INSERT INTO app_settings(key, value, updated_at) VALUES(?, ?, datetime('now'))
				 ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = datetime('now')`,
				db.arg(kv[0]),
				db.arg(kv[1]),
			)
			if !db.error_ok(err) {
				return err
			}
		}
		trimmed_ref := strings.trim_space(p.settings.op_secret_ref)
		if setting_value_looks_like_secret(trimmed_ref) {
			return db.make_error(.Invalid_Arg, "op_secret_ref appears to contain secret credentials")
		}
		ref_ok := len(trimmed_ref) == 0
		if !ref_ok {
			_, perr := sec.parse_op_uri(trimmed_ref, context.temp_allocator)
			ref_ok = perr == .None
		}
		if ref_ok {
			_, rerr := db.exec(
				c,
				`INSERT INTO app_settings(key, value, updated_at) VALUES('op_secret_ref', ?, datetime('now'))
				 ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = datetime('now')`,
				db.arg(trimmed_ref),
			)
			if !db.error_ok(rerr) {
				return rerr
			}
		}
		return {}
	})
}
