package wa_store

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "jatelo:db"
import "jatelo:reactive"
import "../model"
import "../sys"

Store :: struct {
	conn:      ^db.DB,
	db_path:   string,
	allocator: mem.Allocator,
}

open_store :: proc(
	db_path: string,
	rt: ^reactive.Runtime = nil,
	allocator := context.allocator,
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
		allocator = allocator,
	}
	return s, {}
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
				if len(out.vault_mode) > 0 {
					delete(out.vault_mode, allocator)
				}
				out.vault_mode = strings.clone(r.value, allocator)
			}
		case "ai_engine":
			if len(r.value) > 0 {
				if len(out.ai_engine) > 0 {
					delete(out.ai_engine, allocator)
				}
				out.ai_engine = strings.clone(r.value, allocator)
			}
		}
	}
	return out, {}
}

save_setting :: proc(s: ^Store, key: string, value: string) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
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
		pairs := [7][2]string{
			{"theme", "dark" if p.settings.dark_theme else "light"},
			{"reduced_motion", "1" if p.settings.reduced_motion else "0"},
			{"active_profile_id", fmt.tprintf("%d", p.settings.active_profile_id)},
			{"open_resume_folder", "1" if p.settings.open_resume_folder else "0"},
			{"quote_collapsed", "1" if p.settings.quote_collapsed else "0"},
			{"vault_mode", p.settings.vault_mode if len(p.settings.vault_mode) > 0 else "keychain"},
			{"ai_engine", p.settings.ai_engine if len(p.settings.ai_engine) > 0 else "acp-claude"},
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
