package wa_store

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "jatelo:db"
import "../model"
import "../sec"

@(private="file")
make_sync_cipher :: proc(seed_byte: u8) -> sec.Cipher {
	raw: [sec.MASTER_KEY_BYTES]u8
	for i in 0 ..< len(raw) {
		raw[i] = seed_byte + u8(i)
	}
	c: sec.Cipher
	_ = sec.cipher_init_from_key(&c, raw[:])
	return c
}

@(test)
test_schema_v2_to_v3_upgrade_preserves_data :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	db_path := fmt.tprintf("/tmp/wa-v2-to-v3-%d.db", os.get_pid())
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
			comp_display TEXT NOT NULL DEFAULT '',
			pay_max_k INTEGER NOT NULL DEFAULT 0,
			location TEXT NOT NULL DEFAULT '',
			work_mode TEXT NOT NULL DEFAULT 'Remote',
			fit_score INTEGER NOT NULL DEFAULT 80,
			fit_tier TEXT NOT NULL DEFAULT 'Solid Fit',
			age_label TEXT NOT NULL DEFAULT 'Today',
			age_days INTEGER NOT NULL DEFAULT 0,
			stage TEXT NOT NULL DEFAULT 'Up Next',
			stage_note TEXT NOT NULL DEFAULT '',
			source TEXT NOT NULL DEFAULT '',
			org_note TEXT NOT NULL DEFAULT '',
			apply_url TEXT NOT NULL DEFAULT '',
			why_fits TEXT NOT NULL DEFAULT '',
			vibe_source TEXT NOT NULL DEFAULT '',
			vibe_text TEXT NOT NULL DEFAULT '',
			stretch_note TEXT NOT NULL DEFAULT '',
			full_jd_mandate TEXT NOT NULL DEFAULT '',
			full_jd_responsibilities TEXT NOT NULL DEFAULT '',
			full_jd_requirements TEXT NOT NULL DEFAULT '',
			full_jd_benefits TEXT NOT NULL DEFAULT '',
			feedback TEXT NOT NULL DEFAULT '',
			is_new INTEGER NOT NULL DEFAULT 0,
			sort_order INTEGER NOT NULL DEFAULT 0,
			created_at TEXT NOT NULL DEFAULT '',
			updated_at TEXT NOT NULL DEFAULT '',
			UNIQUE(id, profile_id)
		);
		CREATE TABLE prep_items (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			profile_id INTEGER NOT NULL,
			role_id INTEGER NOT NULL,
			kind TEXT NOT NULL DEFAULT 'question',
			prompt TEXT NOT NULL,
			hint TEXT NOT NULL DEFAULT '',
			user_notes TEXT NOT NULL DEFAULT '',
			done INTEGER NOT NULL DEFAULT 0,
			sort_order INTEGER NOT NULL DEFAULT 0,
			FOREIGN KEY (role_id, profile_id) REFERENCES roles(id, profile_id) ON DELETE CASCADE
		);
		CREATE TABLE cover_letters (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			profile_id INTEGER NOT NULL,
			role_id INTEGER UNIQUE NOT NULL,
			body TEXT NOT NULL DEFAULT '',
			saved INTEGER NOT NULL DEFAULT 0,
			enc_version INTEGER NOT NULL DEFAULT 0,
			updated_at TEXT NOT NULL DEFAULT '',
			FOREIGN KEY (role_id, profile_id) REFERENCES roles(id, profile_id) ON DELETE CASCADE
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
		INSERT INTO schema_migrations(version, applied_at) VALUES(2, datetime('now'));
		INSERT INTO profiles(slug, display_name, first_name) VALUES('v2-user', 'V2 User', 'V2');
		INSERT INTO roles(profile_id, company, title) VALUES(1, 'Legacy Co', 'Director Eng');
		INSERT INTO prep_items(profile_id, role_id, kind, prompt) VALUES(1, 1, 'question', 'Tell me about scaling?');
		INSERT INTO job_sources(profile_id, kind, slug_or_url, label) VALUES(1, 'ashby', 'legacy-co', 'Legacy Co');
	`)))
	db.close(raw_conn)

	s, uerr := open_store(db_path)
	testing.expect(t, db.error_ok(uerr))
	defer close_store(s)

	ver, verr := schema_version(s.conn)
	testing.expect(t, db.error_ok(verr))
	testing.expect_value(t, ver, CURRENT_SCHEMA_VERSION)

	roles, rerr := list_roles(s, 1)
	testing.expect(t, db.error_ok(rerr))
	defer {
		for i in 0 ..< len(roles) { model.destroy_role(&roles[i]) }
		delete(roles)
	}
	testing.expect_value(t, len(roles), 1)
	testing.expect_value(t, roles[0].company, "Legacy Co")
	testing.expect_value(t, roles[0].is_stale, false)
	testing.expect_value(t, roles[0].is_archived, false)

	preps, perr := list_prep_items(s, 1, roles[0].id)
	testing.expect(t, db.error_ok(perr))
	defer {
		for i in 0 ..< len(preps) { model.destroy_prep_item(&preps[i]) }
		delete(preps)
	}
	testing.expect_value(t, len(preps), 1)
	testing.expect_value(t, preps[0].source, "")
}

@(test)
test_stale_link_archive_preserves_notes_and_offers :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s)

	pid, _ := create_profile(s, "Audit User", "Director")
	rid1, _ := create_role(s, pid, model.Role{company = "Closed Co", title = "Director", fit_score = 90, stage = .Offer})
	rid2, _ := create_role(s, pid, model.Role{company = "Closed Two", title = "VP Eng", fit_score = 85})
	rid3, _ := create_role(s, pid, model.Role{company = "Active Co", title = "Staff Eng", fit_score = 88})

	_, nerr := create_note(s, pid, rid1, "Important interview note kept after archive", false)
	testing.expect(t, db.error_ok(nerr))
	testing.expect(t, db.error_ok(upsert_offer(s, pid, rid1, model.Offer_Details{base_salary = 300000})))
	testing.expect(t, db.error_ok(upsert_cover_letter(s, pid, rid1, "Saved cover letter", true)))

	updates := [3]model.Stale_Audit_Update{
		{role_id = rid1, is_stale = true, stale_reason = "HTTP 404 Not Found"},
		{role_id = rid2, is_stale = true, stale_reason = "Posting closed"},
		{role_id = rid3, is_stale = false, stale_reason = ""},
	}
	testing.expect(t, db.error_ok(update_roles_stale_status(s, pid, updates[:])))

	archived, aerr := archive_stale_roles(s, pid)
	testing.expect(t, db.error_ok(aerr))
	testing.expect_value(t, archived, 2)

	active_roles, lerr := list_roles(s, pid)
	testing.expect(t, db.error_ok(lerr))
	defer {
		for i in 0 ..< len(active_roles) { model.destroy_role(&active_roles[i]) }
		delete(active_roles)
	}
	testing.expect_value(t, len(active_roles), 1)
	testing.expect_value(t, active_roles[0].id, rid3)

	all_roles, alerr := list_roles(s, pid, context.allocator, true)
	testing.expect(t, db.error_ok(alerr))
	defer {
		for i in 0 ..< len(all_roles) { model.destroy_role(&all_roles[i]) }
		delete(all_roles)
	}
	testing.expect_value(t, len(all_roles), 3)

	counts := model.compute_stage_counts(all_roles)
	testing.expect_value(t, counts.total, 1)
	testing.expect_value(t, counts.offer, 0)

	offers, oerr := list_offer_summaries(s, pid)
	testing.expect(t, db.error_ok(oerr))
	testing.expect_value(t, len(offers), 0)

	cl_ids, clerr := list_cover_letter_role_ids(s, pid)
	testing.expect(t, db.error_ok(clerr))
	testing.expect_value(t, len(cl_ids), 0)

	notes, gnerr := list_notes(s, pid, rid1)
	testing.expect(t, db.error_ok(gnerr))
	defer {
		for i in 0 ..< len(notes) { model.destroy_role_note(&notes[i]) }
		delete(notes)
	}
	testing.expect_value(t, len(notes), 1)
	testing.expect_value(t, notes[0].body, "Important interview note kept after archive")

	off, found_off, goerr := get_offer(s, pid, rid1)
	testing.expect(t, db.error_ok(goerr) && found_off)
	defer model.destroy_offer_details(&off)
	testing.expect_value(t, off.base_salary, i64(300000))
}

@(test)
test_upsert_generated_prep_items_preserves_done_and_notes :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s)

	pid, _ := create_profile(s, "Prep User", "Director")
	rid, _ := create_role(s, pid, model.Role{company = "Acme", title = "Director"})

	id1, cerr := create_prep_item(s, pid, rid, model.Prep_Item{
		kind       = .Question,
		prompt     = "How do you handle incidents?",
		hint       = "Original hint",
		user_notes = "My prepared answer",
		source     = "JD Analysis",
		done       = true,
		sort_order = 0,
	})
	testing.expect(t, db.error_ok(cerr) && id1 > 0)

	gen := [2]model.Prep_Item{
		{kind = .Question, prompt = "  how do you handle incidents? ", hint = "New hint", source = "HN Discussion"},
		{kind = .Question, prompt = "Design a sandbox scheduler.", hint = "Isolation and cold start", source = "Company Careers"},
	}
	inserted, uerr := upsert_generated_prep_items(s, pid, rid, gen[:])
	testing.expect(t, db.error_ok(uerr))
	testing.expect_value(t, inserted, 1)

	items, lerr := list_prep_items(s, pid, rid)
	testing.expect(t, db.error_ok(lerr))
	defer {
		for i in 0 ..< len(items) { model.destroy_prep_item(&items[i]) }
		delete(items)
	}
	testing.expect_value(t, len(items), 2)
	testing.expect_value(t, items[0].done, true)
	testing.expect_value(t, items[0].user_notes, "My prepared answer")
	testing.expect_value(t, items[1].source, "Company Careers")
}

@(test)
test_workspace_snapshot_export_import_encrypted_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	c1 := make_sync_cipher(0x11)
	defer sec.cipher_destroy(&c1)
	c2 := make_sync_cipher(0x22)
	defer sec.cipher_destroy(&c2)

	s1, e1 := open_store(":memory:", nil, context.allocator, &c1)
	testing.expect(t, db.error_ok(e1))
	defer close_store(s1)

	pid1, _ := create_profile(s1, "Source User", "Director", "src@example.com", "src-user", "/docs/res.pdf", "Go Kubernetes Postgres")
	pid_other, _ := create_profile(s1, "Other User", "Designer")
	_, _ = create_role(s1, pid_other, model.Role{company = "Isolation Co", title = "Lead Designer"})

	rid, _ := create_role(s1, pid1, model.Role{
		company      = "Northstar",
		title        = "Director Platform",
		apply_url    = "https://jobs.ashbyhq.com/northstar/1",
		fit_score    = 94,
		is_stale     = true,
		stale_reason = "HTTP 410 Gone",
		is_archived  = true,
	})
	_, _ = create_note(s1, pid1, rid, "First older note", true)
	_, _ = create_note(s1, pid1, rid, "Second newer note", false)
	enc_sec_fp, sec_ver, _ := encrypt_col(&c1, "/docs/alt.pdf", pid1, "resumes", "file_path", context.temp_allocator)
	enc_sec_bt, _, _ := encrypt_col(&c1, "Secondary resume text", pid1, "resumes", "body_text", context.temp_allocator)
	_, _ = db.exec(
		s1.conn,
		`INSERT INTO resumes(profile_id, label, mode, file_path, body_text, is_primary, enc_version, updated_at)
		 VALUES(?, 'Secondary Resume', 'paste', ?, ?, 0, ?, datetime('now'))`,
		db.arg(pid1),
		db.arg(enc_sec_fp),
		db.arg(enc_sec_bt),
		db.arg(sec_ver),
	)
	testing.expect(t, db.error_ok(upsert_cover_letter(s1, pid1, rid, "Dear Northstar team", true)))
	testing.expect(t, db.error_ok(upsert_offer(s1, pid1, rid, model.Offer_Details{base_salary = 310000, notes = "Strong equity"})))
	vid, _ := create_vault_item(s1, pid1, rid, model.Offer_Vault_Item{kind = .Text, title = "Offer Email", content = "Details 310k"})
	testing.expect(t, db.error_ok(set_vault_item_ai_learn(s1, pid1, vid, true)))
	_, _ = create_prep_item(s1, pid1, rid, model.Prep_Item{kind = .Question, prompt = "Q1", hint = "H1", source = "HN Discussion", done = true})
	_, _, _ = upsert_job_source(s1, pid1, model.Job_Source{kind = .Ashby, slug_or_url = "northstar", label = "Northstar", enabled = true})
	testing.expect(t, db.error_ok(upsert_profile_taste(s1, pid1, model.Profile_Taste{
		profile_id     = pid1,
		target_titles  = "Director",
		learned_boosts = "platform:5",
	})))

	snap, serr := export_profile_snapshot(s1, pid1)
	testing.expect(t, db.error_ok(serr))
	defer model.destroy_workspace_snapshot(&snap)
	testing.expect_value(t, snap.schema_version, CURRENT_SCHEMA_VERSION)
	testing.expect_value(t, len(snap.roles), 1)
	testing.expect_value(t, snap.roles[0].role.company, "Northstar")
	testing.expect_value(t, snap.roles[0].role.is_archived, true)

	s2, e2 := open_store(":memory:", nil, context.allocator, &c2)
	testing.expect(t, db.error_ok(e2))
	defer close_store(s2)

	pid2, _ := create_profile(s2, "Target User", "Director")
	imp_cnt, skip_cnt, ierr := import_profile_snapshot(s2, pid2, snap, preserve_ai_learn = false)
	testing.expect(t, db.error_ok(ierr))
	testing.expect_value(t, imp_cnt, 1)
	testing.expect_value(t, skip_cnt, 0)

	imp_dup, skip_dup, ierr2 := import_profile_snapshot(s2, pid2, snap, preserve_ai_learn = false)
	testing.expect(t, db.error_ok(ierr2))
	testing.expect_value(t, imp_dup, 0)
	testing.expect_value(t, skip_dup, 1)

	r2, r2err := list_roles(s2, pid2, context.allocator, true)
	testing.expect(t, db.error_ok(r2err))
	defer {
		for i in 0 ..< len(r2) { model.destroy_role(&r2[i]) }
		delete(r2)
	}
	testing.expect_value(t, len(r2), 1)
	testing.expect_value(t, r2[0].stale_reason, "HTTP 410 Gone")
	testing.expect_value(t, r2[0].is_archived, true)

	n2, n2err := list_notes(s2, pid2, r2[0].id)
	testing.expect(t, db.error_ok(n2err))
	defer {
		for i in 0 ..< len(n2) { model.destroy_role_note(&n2[i]) }
		delete(n2)
	}
	testing.expect_value(t, len(n2), 2)
	testing.expect_value(t, n2[0].body, "Second newer note")
	testing.expect_value(t, n2[1].body, "First older note")
	for note in n2 {
		testing.expect_value(t, note.ai_learn, false)
	}

	res2, res2_err := list_resumes(s2, pid2)
	testing.expect(t, db.error_ok(res2_err))
	defer {
		for i in 0 ..< len(res2) { model.destroy_resume_record(&res2[i]) }
		delete(res2)
	}
	testing.expect_value(t, len(res2), 2)

	v2, v2err := list_vault_items(s2, pid2, r2[0].id)
	testing.expect(t, db.error_ok(v2err))
	defer {
		for i in 0 ..< len(v2) { model.destroy_offer_vault_item(&v2[i]) }
		delete(v2)
	}
	testing.expect_value(t, len(v2), 1)
	testing.expect_value(t, v2[0].ai_learn, false)

	pid3, _ := create_profile(s2, "Backup Restore User", "Director")
	imp3, _, ierr3 := import_profile_snapshot(s2, pid3, snap, preserve_ai_learn = true)
	testing.expect(t, db.error_ok(ierr3))
	testing.expect_value(t, imp3, 1)
	r3, _ := list_roles(s2, pid3, context.allocator, true)
	defer {
		for i in 0 ..< len(r3) { model.destroy_role(&r3[i]) }
		delete(r3)
	}
	v3, _ := list_vault_items(s2, pid3, r3[0].id)
	defer {
		for i in 0 ..< len(v3) { model.destroy_offer_vault_item(&v3[i]) }
		delete(v3)
	}
	testing.expect_value(t, len(v3), 1)
	testing.expect_value(t, v3[0].ai_learn, true)
}

@(test)
test_import_csv_roles_batch_dedup_and_ai_learn_false :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s)

	pid, _ := create_profile(s, "CSV User", "Director")
	batch := [3]model.CSV_Role_Import{
		{
			role = model.Role{
				company   = "Acme Corp",
				title     = "Director of Platform",
				apply_url = "https://jobs.ashbyhq.com/acme/1?utm_source=sheet",
				fit_score = 92,
			},
			note_body = "Recruiter mentioned strong remote culture",
		},
		{
			role = model.Role{
				company   = "Acme Corp",
				title     = "Director of Platform",
				apply_url = "https://jobs.ashbyhq.com/acme/1/",
				fit_score = 92,
			},
			note_body = "Duplicate URL should skip",
		},
		{
			role = model.Role{
				company   = "acme corp",
				title     = "director of platform",
				apply_url = "",
				fit_score = 90,
			},
			note_body = "Duplicate company+title should skip",
		},
	}

	imported, skipped, berr := import_csv_roles_batch(s, pid, batch[:])
	testing.expect(t, db.error_ok(berr))
	testing.expect_value(t, imported, 1)
	testing.expect_value(t, skipped, 2)

	bad_imp, bad_skip, bad_err := import_csv_roles_batch(s, 999999, nil)
	testing.expect_value(t, bad_err.kind, db.Error_Kind.Not_Found)
	testing.expect_value(t, bad_imp, 0)
	testing.expect_value(t, bad_skip, 0)

	roles, _ := list_roles(s, pid)
	defer {
		for i in 0 ..< len(roles) { model.destroy_role(&roles[i]) }
		delete(roles)
	}
	testing.expect_value(t, len(roles), 1)

	notes, _ := list_notes(s, pid, roles[0].id)
	defer {
		for i in 0 ..< len(notes) { model.destroy_role_note(&notes[i]) }
		delete(notes)
	}
	testing.expect_value(t, len(notes), 1)
	testing.expect_value(t, notes[0].ai_learn, false)
	testing.expect_value(t, notes[0].body, "Recruiter mentioned strong remote culture")
}

@(test)
test_backup_settings_persist_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s)

	st := model.default_settings(context.temp_allocator)
	st.backup_dir = "/tmp/avocado-backups"
	st.last_backup_at = "2026-12-29T10:30:00Z"
	testing.expect(t, db.error_ok(save_settings(s, st)))

	loaded, lerr := load_settings(s)
	testing.expect(t, db.error_ok(lerr))
	defer model.destroy_settings(&loaded)
	testing.expect_value(t, loaded.backup_dir, "/tmp/avocado-backups")
	testing.expect_value(t, loaded.last_backup_at, "2026-12-29T10:30:00Z")
}

@(test)
test_v7_snapshot_discovery_memory_roundtrip_preserves_timestamps_and_profile_binding :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s1, e1 := open_store(":memory:")
	testing.expect(t, db.error_ok(e1))
	defer close_store(s1)

	pid1, _ := create_profile(s1, "Export User", "Director")
	_, _, lerr := upsert_discovery_lead(s1, pid1, model.Discovery_Lead{
		lead_key            = "web-lead-1",
		channel             = "web",
		source              = "Open Web",
		title               = "Engineering Blog Hiring",
		url                 = "https://blog.example.com/hiring?utm_source=x",
		summary             = "Remote platform roles",
		companies_mentioned = "Example Co",
	})
	testing.expect(t, db.error_ok(lerr))
	_, _ = db.exec(s1.conn, "UPDATE discovery_leads SET checked_at = '2027-01-01 09:00:00' WHERE profile_id = ?", db.arg(pid1))

	_, _, merr := upsert_discovery_memory(s1, pid1, model.Discovery_Memory_Entry{
		company = "Example Co",
		title   = "Director Platform",
		url     = "https://example.pinpointhq.com/postings/42",
		status  = .Held_Reach,
		reason  = "Stretch match",
	}, 14)
	testing.expect(t, db.error_ok(merr))
	_, _ = db.exec(
		s1.conn,
		"UPDATE discovery_memory SET recheck_after = '2027-01-15 10:00:00', evaluated_at = '2027-01-01 10:00:00', created_at = '2027-01-01 08:00:00' WHERE profile_id = ?",
		db.arg(pid1),
	)

	snap, serr := export_profile_snapshot(s1, pid1)
	testing.expect(t, db.error_ok(serr))
	defer model.destroy_workspace_snapshot(&snap)
	testing.expect_value(t, snap.schema_version, 7)
	testing.expect_value(t, len(snap.discovery_leads), 1)
	testing.expect_value(t, len(snap.discovery_memory), 1)
	testing.expect_value(t, snap.discovery_leads[0].checked_at, "2027-01-01 09:00:00")
	testing.expect_value(t, snap.discovery_memory[0].recheck_after, "2027-01-15 10:00:00")

	s2, e2 := open_store(":memory:")
	testing.expect(t, db.error_ok(e2))
	defer close_store(s2)

	_, _ = create_profile(s2, "First Profile", "Other")
	pid2, _ := create_profile(s2, "Import Target", "Director")
	_, _, ierr := import_profile_snapshot(s2, pid2, snap)
	testing.expect(t, db.error_ok(ierr))

	res2, rerr2 := search_discovery_memory(s2, pid2, "Example")
	testing.expect(t, db.error_ok(rerr2))
	defer destroy_discovery_memory_search_result(&res2)
	testing.expect_value(t, len(res2.leads), 1)
	testing.expect_value(t, res2.leads[0].profile_id, pid2)
	testing.expect_value(t, res2.leads[0].checked_at, "2027-01-01 09:00:00")
	testing.expect_value(t, len(res2.memory_roles), 1)
	testing.expect_value(t, res2.memory_roles[0].profile_id, pid2)
	testing.expect_value(t, res2.memory_roles[0].recheck_after, "2027-01-15 10:00:00")
	testing.expect_value(t, res2.memory_roles[0].evaluated_at, "2027-01-01 10:00:00")
	testing.expect_value(t, res2.memory_roles[0].created_at, "2027-01-01 08:00:00")

	res_other, _ := search_discovery_memory(s2, 1, "Example")
	defer destroy_discovery_memory_search_result(&res_other)
	testing.expect_value(t, len(res_other.leads), 0)
	testing.expect_value(t, len(res_other.memory_roles), 0)
}
