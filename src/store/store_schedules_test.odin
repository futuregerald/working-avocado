package wa_store

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "jatelo:db"
import "../model"

@(private="file")
free_schedules :: proc(items: []model.Hunt_Schedule) {
	for i in 0 ..< len(items) {
		model.destroy_hunt_schedule(&items[i])
	}
	delete(items)
}

@(private="file")
free_schedule_runs :: proc(items: []model.Schedule_Run) {
	for i in 0 ..< len(items) {
		model.destroy_schedule_run(&items[i])
	}
	delete(items)
}

@(private="file")
free_ai_actions :: proc(items: []model.AI_Action_Log) {
	for i in 0 ..< len(items) {
		model.destroy_ai_action_log(&items[i])
	}
	delete(items)
}

@(test)
test_schema_v4_fresh_and_v3_upgrade :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s_fresh, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s_fresh)

	ver, verr := schema_version(s_fresh.conn)
	testing.expect(t, db.error_ok(verr))
	testing.expect_value(t, ver, CURRENT_SCHEMA_VERSION)

	db_path := fmt.tprintf("/tmp/wa-v3-to-v4-%d.db", os.get_pid())
	_ = os.remove(db_path)
	_ = os.remove(strings.concatenate({db_path, "-wal"}, context.temp_allocator))
	_ = os.remove(strings.concatenate({db_path, "-shm"}, context.temp_allocator))
	defer {
		_ = os.remove(db_path)
		_ = os.remove(strings.concatenate({db_path, "-wal"}, context.temp_allocator))
		_ = os.remove(strings.concatenate({db_path, "-shm"}, context.temp_allocator))
	}

	raw_conn, oerr := db.open(db_path, db.Open_Options{}, context.allocator)
	testing.expect(t, db.error_ok(oerr))
	testing.expect(t, db.error_ok(db.exec_ddl(raw_conn, `
		CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, applied_at TEXT NOT NULL);
		CREATE TABLE profiles (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			slug TEXT UNIQUE NOT NULL,
			display_name TEXT NOT NULL,
			first_name TEXT NOT NULL,
			email TEXT NOT NULL DEFAULT '',
			monogram TEXT NOT NULL DEFAULT 'WA',
			subtitle TEXT NOT NULL DEFAULT '',
			quote_idx INTEGER NOT NULL DEFAULT 0,
			created_at TEXT NOT NULL DEFAULT '',
			updated_at TEXT NOT NULL DEFAULT ''
		);
		CREATE TABLE cover_letters (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			profile_id INTEGER NOT NULL,
			role_id INTEGER UNIQUE NOT NULL,
			body TEXT NOT NULL DEFAULT '',
			saved INTEGER NOT NULL DEFAULT 0,
			enc_version INTEGER NOT NULL DEFAULT 0,
			updated_at TEXT NOT NULL DEFAULT ''
		);
		CREATE TABLE job_sources (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
			kind TEXT NOT NULL DEFAULT 'ashby',
			slug_or_url TEXT NOT NULL,
			label TEXT NOT NULL DEFAULT '',
			enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
			auto_discovered INTEGER NOT NULL DEFAULT 0 CHECK (auto_discovered IN (0, 1)),
			last_checked_at TEXT NOT NULL DEFAULT '',
			last_error TEXT NOT NULL DEFAULT '',
			created_at TEXT NOT NULL DEFAULT '',
			UNIQUE(profile_id, kind, slug_or_url)
		);
		INSERT INTO schema_migrations(version, applied_at) VALUES(3, datetime('now'));
		INSERT INTO profiles(slug, display_name, first_name) VALUES('v3-user', 'V3 User', 'V3');
	`)))
	db.close(raw_conn)

	s_up, uerr := open_store(db_path)
	testing.expect(t, db.error_ok(uerr))
	defer close_store(s_up)

	ver2, verr2 := schema_version(s_up.conn)
	testing.expect(t, db.error_ok(verr2))
	testing.expect_value(t, ver2, CURRENT_SCHEMA_VERSION)

	sid, serr := upsert_schedule(s_up, 1, model.Hunt_Schedule{
		name           = "Morning Hunt",
		cadence        = .Daily,
		interval_hours = 24,
		weekday        = 1,
		run_hour       = 8,
		run_minute     = 30,
		enabled        = true,
		next_run_at    = 1_750_000_000,
	})
	testing.expect(t, db.error_ok(serr))
	testing.expect(t, sid > 0)
}

@(test)
test_schema_v5_fresh_and_v4_upgrade :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s_fresh, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s_fresh)
	ver, verr := schema_version(s_fresh.conn)
	testing.expect(t, db.error_ok(verr))
	testing.expect_value(t, ver, CURRENT_SCHEMA_VERSION)

	db_path := fmt.tprintf("/tmp/wa-v4-to-v5-%d.db", os.get_pid())
	_ = os.remove(db_path)
	_ = os.remove(strings.concatenate({db_path, "-wal"}, context.temp_allocator))
	_ = os.remove(strings.concatenate({db_path, "-shm"}, context.temp_allocator))
	defer {
		_ = os.remove(db_path)
		_ = os.remove(strings.concatenate({db_path, "-wal"}, context.temp_allocator))
		_ = os.remove(strings.concatenate({db_path, "-shm"}, context.temp_allocator))
	}

	raw_conn, oerr := db.open(db_path, db.Open_Options{}, context.allocator)
	testing.expect(t, db.error_ok(oerr))
	testing.expect(t, db.error_ok(db.exec_ddl(raw_conn, `
		CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, applied_at TEXT NOT NULL);
		CREATE TABLE profiles (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			slug TEXT UNIQUE NOT NULL,
			display_name TEXT NOT NULL,
			first_name TEXT NOT NULL,
			email TEXT NOT NULL DEFAULT '',
			monogram TEXT NOT NULL DEFAULT 'WA',
			subtitle TEXT NOT NULL DEFAULT '',
			quote_idx INTEGER NOT NULL DEFAULT 0,
			created_at TEXT NOT NULL DEFAULT '',
			updated_at TEXT NOT NULL DEFAULT ''
		);
		CREATE TABLE roles (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
			slug TEXT NOT NULL DEFAULT '',
			company TEXT NOT NULL,
			title TEXT NOT NULL,
			UNIQUE(id, profile_id)
		);
		CREATE TABLE cover_letters (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			profile_id INTEGER NOT NULL,
			role_id INTEGER UNIQUE NOT NULL,
			body TEXT NOT NULL DEFAULT '',
			saved INTEGER NOT NULL DEFAULT 0,
			enc_version INTEGER NOT NULL DEFAULT 0,
			updated_at TEXT NOT NULL DEFAULT ''
		);
		CREATE TABLE job_sources (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
			kind TEXT NOT NULL DEFAULT 'ashby',
			slug_or_url TEXT NOT NULL,
			label TEXT NOT NULL DEFAULT '',
			enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
			auto_discovered INTEGER NOT NULL DEFAULT 0 CHECK (auto_discovered IN (0, 1)),
			last_checked_at TEXT NOT NULL DEFAULT '',
			last_error TEXT NOT NULL DEFAULT '',
			created_at TEXT NOT NULL DEFAULT '',
			UNIQUE(profile_id, kind, slug_or_url)
		);
		INSERT INTO schema_migrations(version, applied_at) VALUES(4, datetime('now'));
		INSERT INTO profiles(slug, display_name, first_name) VALUES('v4-user', 'V4 User', 'V4');
		INSERT INTO roles(profile_id, company, title) VALUES(1, 'ExistingCo', 'Director');
		INSERT INTO cover_letters(profile_id, role_id, body, saved) VALUES(1, 1, 'Existing body', 1);
	`)))
	db.close(raw_conn)

	s_up, uerr := open_store(db_path)
	testing.expect(t, db.error_ok(uerr))
	defer close_store(s_up)

	ver2, verr2 := schema_version(s_up.conn)
	testing.expect(t, db.error_ok(verr2))
	testing.expect_value(t, ver2, CURRENT_SCHEMA_VERSION)

	cl, found, gerr := get_cover_letter(s_up, 1, 1)
	testing.expect(t, db.error_ok(gerr) && found)
	defer model.destroy_cover_letter(&cl)
	testing.expect_value(t, cl.body, "Existing body")
	testing.expect_value(t, cl.file_path, "")

	testing.expect(t, db.error_ok(update_profile_agent_instructions(s_up, 1, "Remote US only")))
	rid_bl, ins_bl, bl_err := upsert_blocklist_rule(s_up, 1, model.Blocklist_Rule{scope = .Domain, pattern = "*.agency.example.com", enabled = true})
	testing.expect(t, db.error_ok(bl_err) && ins_bl && rid_bl > 0)
}

@(test)
test_schema_v5_to_v6_upgrade :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	db_path := fmt.tprintf("/tmp/wa-v5-to-v6-%d.db", os.get_pid())
	_ = os.remove(db_path)
	_ = os.remove(strings.concatenate({db_path, "-wal"}, context.temp_allocator))
	_ = os.remove(strings.concatenate({db_path, "-shm"}, context.temp_allocator))
	defer {
		_ = os.remove(db_path)
		_ = os.remove(strings.concatenate({db_path, "-wal"}, context.temp_allocator))
		_ = os.remove(strings.concatenate({db_path, "-shm"}, context.temp_allocator))
	}

	raw_conn, oerr := db.open(db_path, db.Open_Options{}, context.allocator)
	testing.expect(t, db.error_ok(oerr))
	testing.expect(t, db.error_ok(db.exec_ddl(raw_conn, `
		CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, applied_at TEXT NOT NULL);
		CREATE TABLE profiles (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			slug TEXT UNIQUE NOT NULL,
			display_name TEXT NOT NULL,
			first_name TEXT NOT NULL,
			email TEXT NOT NULL DEFAULT '',
			monogram TEXT NOT NULL DEFAULT 'WA',
			subtitle TEXT NOT NULL DEFAULT '',
			agent_instructions TEXT NOT NULL DEFAULT '',
			enc_version INTEGER NOT NULL DEFAULT 0,
			quote_idx INTEGER NOT NULL DEFAULT 0,
			created_at TEXT NOT NULL DEFAULT '',
			updated_at TEXT NOT NULL DEFAULT ''
		);
		CREATE TABLE profile_taste (
			profile_id INTEGER PRIMARY KEY REFERENCES profiles(id) ON DELETE CASCADE,
			target_titles TEXT NOT NULL DEFAULT '',
			target_keywords TEXT NOT NULL DEFAULT '',
			avoid_keywords TEXT NOT NULL DEFAULT '',
			preferred_industries TEXT NOT NULL DEFAULT '',
			avoided_industries TEXT NOT NULL DEFAULT '',
			preferred_work_mode TEXT NOT NULL DEFAULT 'Remote',
			min_comp_k INTEGER NOT NULL DEFAULT 0,
			learned_boosts TEXT NOT NULL DEFAULT '',
			learned_penalties TEXT NOT NULL DEFAULT '',
			resume_hash TEXT NOT NULL DEFAULT '',
			enc_version INTEGER NOT NULL DEFAULT 0,
			updated_at TEXT NOT NULL DEFAULT ''
		);
		CREATE TABLE job_sources (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
			kind TEXT NOT NULL DEFAULT 'ashby',
			slug_or_url TEXT NOT NULL,
			label TEXT NOT NULL DEFAULT '',
			enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
			auto_discovered INTEGER NOT NULL DEFAULT 0 CHECK (auto_discovered IN (0, 1)),
			last_checked_at TEXT NOT NULL DEFAULT '',
			last_error TEXT NOT NULL DEFAULT '',
			created_at TEXT NOT NULL DEFAULT '',
			UNIQUE(profile_id, kind, slug_or_url)
		);
		INSERT INTO schema_migrations(version, applied_at) VALUES(5, datetime('now'));
		INSERT INTO profiles(slug, display_name, first_name, agent_instructions) VALUES('v5-user', 'V5 User', 'V5', 'Prefer Rust');
	`)))
	db.close(raw_conn)

	s_up, uerr := open_store(db_path)
	testing.expect(t, db.error_ok(uerr))
	defer close_store(s_up)

	ver, verr := schema_version(s_up.conn)
	testing.expect(t, db.error_ok(verr))
	testing.expect_value(t, ver, CURRENT_SCHEMA_VERSION)

	testing.expect(t, db.error_ok(update_profile_search_prefs(s_up, 1, "Staff Engineer", "Hybrid NYC", "$250k")))
	testing.expect(t, db.error_ok(set_profile_base_cover_letter_path(s_up, 1, "~/Documents/Base.pdf")))

	profs, perr := list_profiles(s_up)
	testing.expect(t, db.error_ok(perr) && len(profs) == 1)
	defer {
		model.destroy_profile(&profs[0])
		delete(profs)
	}
	testing.expect_value(t, profs[0].agent_instructions, "Prefer Rust")
	testing.expect_value(t, profs[0].target_role, "Staff Engineer")
	testing.expect_value(t, profs[0].target_location, "Hybrid NYC")
	testing.expect_value(t, profs[0].target_min_comp, "$250k")
	testing.expect_value(t, profs[0].base_cover_letter_path, "~/Documents/Base.pdf")
}

@(test)
test_schedules_and_ai_action_log_profile_isolation_and_validation :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s)

	pid_a, _ := create_profile(s, "Alpha Profile", "Director")
	pid_b, _ := create_profile(s, "Beta Profile", "Staff")

	_, bad_hr := upsert_schedule(s, pid_a, model.Hunt_Schedule{name = "Bad Hour", cadence = .Daily, interval_hours = 24, run_hour = 24})
	testing.expect(t, !db.error_ok(bad_hr))
	_, bad_min := upsert_schedule(s, pid_a, model.Hunt_Schedule{name = "Bad Min", cadence = .Daily, interval_hours = 24, run_minute = 60})
	testing.expect(t, !db.error_ok(bad_min))
	_, bad_int := upsert_schedule(s, pid_a, model.Hunt_Schedule{name = "Bad Int", cadence = .Interval_Hours, interval_hours = 0})
	testing.expect(t, !db.error_ok(bad_int))
	_, bad_int2 := upsert_schedule(s, pid_a, model.Hunt_Schedule{name = "Bad Int 2", cadence = .Interval_Hours, interval_hours = 500})
	testing.expect(t, !db.error_ok(bad_int2))
	_, bad_tz := upsert_schedule(s, pid_a, model.Hunt_Schedule{name = "Bad TZ", cadence = .Daily, interval_hours = 24, timezone_offset_min = 999})
	testing.expect(t, !db.error_ok(bad_tz))

	sid_a, serr := upsert_schedule(s, pid_a, model.Hunt_Schedule{
		name                = "Daily 8AM",
		cadence             = .Daily,
		interval_hours      = 24,
		weekday             = 1,
		run_hour            = 8,
		run_minute          = 0,
		timezone_offset_min = -300,
		include_stale_audit = true,
		custom_queries      = "Director of Engineering, VP Engineering",
		enabled             = true,
		next_run_at         = 1_750_000_000,
	})
	testing.expect(t, db.error_ok(serr))
	testing.expect(t, sid_a > 0)

	_, b_found, b_gerr := get_schedule(s, pid_b, sid_a)
	testing.expect(t, db.error_ok(b_gerr))
	testing.expect(t, !b_found)

	testing.expect(t, !db.error_ok(set_schedule_enabled(s, pid_b, sid_a, false)))
	testing.expect(t, !db.error_ok(delete_schedule(s, pid_b, sid_a)))

	_, cross_upd_err := upsert_schedule(s, pid_b, model.Hunt_Schedule{
		id             = sid_a,
		name           = "Cross Profile Overwrite",
		cadence        = .Daily,
		interval_hours = 24,
		run_hour       = 9,
		run_minute     = 0,
		enabled        = true,
	})
	testing.expect(t, !db.error_ok(cross_upd_err))

	_, raw_fk_err := db.exec(
		s.conn,
		"INSERT INTO schedule_runs(profile_id, schedule_id, status) VALUES(?, ?, 'ok')",
		db.arg(pid_b),
		db.arg(sid_a),
	)
	testing.expect(t, !db.error_ok(raw_fk_err))

	_, cross_run_err := record_schedule_run(s, pid_b, model.Schedule_Run{
		schedule_id = sid_a,
		started_at  = 1_750_000_010,
		finished_at = 1_750_000_020,
		status      = "ok",
	}, 1_750_086_400)
	testing.expect(t, !db.error_ok(cross_run_err))

	run_id, rerr := record_schedule_run(s, pid_a, model.Schedule_Run{
		schedule_id     = sid_a,
		started_at      = 1_750_000_010,
		finished_at     = 1_750_000_025,
		status          = "ok",
		sources_checked = 4,
		new_roles       = 3,
		new_sources     = 1,
		stale_flagged   = 2,
		summary         = "Found 3 new roles across 4 sources",
	}, 1_750_086_400)
	testing.expect(t, db.error_ok(rerr))
	testing.expect(t, run_id > 0)

	got_a, found_a, gerr_a := get_schedule(s, pid_a, sid_a)
	testing.expect(t, db.error_ok(gerr_a))
	testing.expect(t, found_a)
	defer model.destroy_hunt_schedule(&got_a)
	testing.expect_value(t, got_a.last_run_at, i64(1_750_000_025))
	testing.expect_value(t, got_a.next_run_at, i64(1_750_086_400))
	testing.expect_value(t, got_a.last_status, "ok")

	runs_a, lr_err := list_schedule_runs(s, pid_a, sid_a, 10)
	testing.expect(t, db.error_ok(lr_err))
	defer free_schedule_runs(runs_a)
	testing.expect_value(t, len(runs_a), 1)
	testing.expect_value(t, runs_a[0].new_roles, 3)

	runs_b, lrb_err := list_schedule_runs(s, pid_b, 0, 10)
	testing.expect(t, db.error_ok(lrb_err))
	defer free_schedule_runs(runs_b)
	testing.expect_value(t, len(runs_b), 0)

	aid, aerr := record_ai_action(s, pid_a, model.AI_Action_Log{
		tool_name   = "set_role_stage",
		target_kind = "role",
		target_id   = 42,
		summary     = "Moved Northstar Cloud to Interviewing",
		status      = "ok",
		origin      = "direct",
	})
	testing.expect(t, db.error_ok(aerr))
	testing.expect(t, aid > 0)

	acts_a, la_err := list_ai_actions(s, pid_a, 10)
	testing.expect(t, db.error_ok(la_err))
	defer free_ai_actions(acts_a)
	testing.expect_value(t, len(acts_a), 1)
	testing.expect_value(t, acts_a[0].tool_name, "set_role_stage")

	acts_b, lb_err := list_ai_actions(s, pid_b, 10)
	testing.expect(t, db.error_ok(lb_err))
	defer free_ai_actions(acts_b)
	testing.expect_value(t, len(acts_b), 0)

	testing.expect(t, db.error_ok(delete_profile(s, pid_a)))
	scheds_after, sa_err := list_schedules(s, pid_a)
	testing.expect(t, db.error_ok(sa_err))
	defer free_schedules(scheds_after)
	testing.expect_value(t, len(scheds_after), 0)

	runs_after, ra_err := list_schedule_runs(s, pid_a, 0, 10)
	testing.expect(t, db.error_ok(ra_err))
	defer free_schedule_runs(runs_after)
	testing.expect_value(t, len(runs_after), 0)

	acts_after, aa_err := list_ai_actions(s, pid_a, 10)
	testing.expect(t, db.error_ok(aa_err))
	defer free_ai_actions(acts_after)
	testing.expect_value(t, len(acts_after), 0)
}

@(test)
test_update_role_fields_and_voice_settings_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s)

	pid, _ := create_profile(s, "Fields User", "Director")
	pid_other, _ := create_profile(s, "Other User", "Staff")
	rid, rerr := create_role(s, pid, model.Role{
		company      = "Old Corp",
		title        = "Eng Manager",
		comp_display = "$220k",
		pay_max_k    = 220,
		location     = "Remote US",
		work_mode    = .Remote,
	})
	testing.expect(t, db.error_ok(rerr))

	cross_patch_err := update_role_fields(s, pid_other, rid, model.Role_Field_Patch{
		has_company = true,
		company     = "Hijacked Co",
	})
	testing.expect(t, !db.error_ok(cross_patch_err))

	perr := update_role_fields(s, pid, rid, model.Role_Field_Patch{
		has_company   = true,
		company       = "Brightline Systems",
		has_title     = true,
		title         = "Director of Platform Engineering",
		has_comp      = true,
		comp_display  = "$290k - $320k",
		has_pay_max_k = true,
		pay_max_k     = 320,
		has_apply_url = true,
		apply_url     = "https://boards.greenhouse.io/brightline/jobs/99?utm_source=hn",
	})
	testing.expect(t, db.error_ok(perr))

	found, ferr := search_roles(s, pid, model.Role_Filter{search = "Brightline"})
	testing.expect(t, db.error_ok(ferr))
	defer {
		for i in 0 ..< len(found) { model.destroy_role(&found[i]) }
		delete(found)
	}
	testing.expect_value(t, len(found), 1)
	testing.expect_value(t, found[0].title, "Director of Platform Engineering")
	testing.expect_value(t, found[0].pay_max_k, 320)
	testing.expect_value(t, found[0].apply_url, "https://boards.greenhouse.io/brightline/jobs/99")

	def_st, lerr0 := load_settings(s)
	testing.expect(t, db.error_ok(lerr0))
	defer model.destroy_settings(&def_st)
	testing.expect_value(t, def_st.voice_stt_mode, model.Voice_STT_Mode.Local)
	testing.expect_value(t, def_st.voice_model_preset, model.Voice_Model_Preset.Tiny_En)
	testing.expect_value(t, def_st.voice_cloud_opt_in, false)

	def_st.voice_stt_mode = .Cloud
	def_st.voice_model_preset = .Base_En
	def_st.voice_cloud_opt_in = true
	delete(def_st.voice_cloud_provider)
	def_st.voice_cloud_provider = strings.clone("gemini")
	def_st.voice_whisper_bin = strings.clone("/opt/homebrew/bin/whisper-cli")
	testing.expect(t, db.error_ok(save_settings(s, def_st)))

	reloaded, lerr1 := load_settings(s)
	testing.expect(t, db.error_ok(lerr1))
	defer model.destroy_settings(&reloaded)
	testing.expect_value(t, reloaded.voice_stt_mode, model.Voice_STT_Mode.Cloud)
	testing.expect_value(t, reloaded.voice_model_preset, model.Voice_Model_Preset.Base_En)
	testing.expect_value(t, reloaded.voice_cloud_opt_in, true)
	testing.expect_value(t, reloaded.voice_cloud_provider, "gemini")
	testing.expect_value(t, reloaded.voice_whisper_bin, "/opt/homebrew/bin/whisper-cli")
}
