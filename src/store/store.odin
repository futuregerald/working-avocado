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
	profile_id: i64,
	table: string,
	column: string,
	allocator := context.allocator,
) -> (string, db.Error) {
	if len(stored) == 0 {
		return "", {}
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
Migrate_Enc_Ctx :: struct {
	cipher:   ^sec.Cipher,
	migrated: int,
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
			if len(efp) > 0 && !sec.is_encrypted_value(efp) {
				enc_v, _, e1 := encrypt_col(p.cipher, efp, row.profile_id, "resumes", "file_path", context.temp_allocator)
				if !db.error_ok(e1) { return e1 }
				efp = enc_v
			}
			ebt := row.body_text
			if len(ebt) > 0 && !sec.is_encrypted_value(ebt) {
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
			"SELECT id, profile_id, body FROM cover_letters WHERE enc_version = 0",
			allocator = context.temp_allocator,
		)
		if !db.error_ok(cerr) {
			return cerr
		}
		defer db.free_rows(Mig_Letter_Row, cl_rows, context.temp_allocator)
		for row in cl_rows {
			eb := row.body
			if len(eb) > 0 && !sec.is_encrypted_value(eb) {
				enc_v, _, e1 := encrypt_col(p.cipher, eb, row.profile_id, "cover_letters", "body", context.temp_allocator)
				if !db.error_ok(e1) { return e1 }
				eb = enc_v
			}
			if _, uerr := db.exec(
				c,
				"UPDATE cover_letters SET body = ?, enc_version = 1 WHERE id = ?",
				db.arg(eb),
				db.arg(row.id),
			); !db.error_ok(uerr) {
				return uerr
			}
			p.migrated += 1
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
			if len(eb) > 0 && !sec.is_encrypted_value(eb) {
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
			if len(en) > 0 && !sec.is_encrypted_value(en) {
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
			if len(efp) > 0 && !sec.is_encrypted_value(efp) {
				enc_v, _, e1 := encrypt_col(p.cipher, efp, row.profile_id, "offer_vault_items", "file_path", context.temp_allocator)
				if !db.error_ok(e1) { return e1 }
				efp = enc_v
			}
			ect := row.content
			if len(ect) > 0 && !sec.is_encrypted_value(ect) {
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

		if p.migrated > 0 {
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
		return ctx.migrated, tx_err
	}

	if ctx.migrated > 0 && s.db_path != ":memory:" {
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
	if lower == "op_secret_ref" {
		return false
	}
	switch lower {
	case "api_key", "anthropic_api_key", "openai_api_key", "gemini_api_key", "master_key", "secret", "password", "token":
		return true
	}
	if strings.contains(lower, "api_key") ||
		strings.contains(lower, "master_key") ||
		strings.contains(lower, "secret_key") ||
		strings.contains(lower, "private_key") ||
		strings.contains(lower, "password") ||
		strings.contains(lower, "access_token") {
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

	for r in rows {
		switch r.key {
		case "theme":
			out.dark_theme = r.value == "dark"
		case "reduced_motion":
			out.reduced_motion = r.value == "1" || r.value == "true"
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
			}
		case "ai_model":
			replace_owned_setting(&out.ai_model, r.value, allocator)
		case "custom_acp_cmd":
			replace_owned_setting(&out.custom_acp_cmd, r.value, allocator)
		case "custom_base_url":
			replace_owned_setting(&out.custom_base_url, r.value, allocator)
		case "allow_local_endpoint":
			out.allow_local_endpoint = r.value == "1" || r.value == "true"
		case "op_secret_ref":
			replace_owned_setting(&out.op_secret_ref, r.value, allocator)
		}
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
	ctx := Save_Settings_Ctx{settings = settings}
	return db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Save_Settings_Ctx)u
		pairs := [13][2]string{
			{"theme", "dark" if p.settings.dark_theme else "light"},
			{"reduced_motion", "1" if p.settings.reduced_motion else "0"},
			{"active_profile_id", fmt.tprintf("%d", p.settings.active_profile_id)},
			{"open_resume_folder", "1" if p.settings.open_resume_folder else "0"},
			{"quote_collapsed", "1" if p.settings.quote_collapsed else "0"},
			{"vault_mode", p.settings.vault_mode if len(p.settings.vault_mode) > 0 else "keychain"},
			{"ai_engine", p.settings.ai_engine if len(p.settings.ai_engine) > 0 else "acp-claude"},
			{"provider_mode", p.settings.provider_mode if len(p.settings.provider_mode) > 0 else "acp"},
			{"ai_model", p.settings.ai_model},
			{"custom_acp_cmd", p.settings.custom_acp_cmd},
			{"custom_base_url", p.settings.custom_base_url},
			{"allow_local_endpoint", "1" if p.settings.allow_local_endpoint else "0"},
			{"op_secret_ref", p.settings.op_secret_ref},
		}
		for kv in pairs {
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
		return {}
	})
}
