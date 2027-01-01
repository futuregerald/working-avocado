package wa_store

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "jatelo:db"
import "../model"
import "../sec"

@(private="file")
make_disc_cipher :: proc(seed_byte: u8) -> sec.Cipher {
	raw: [sec.MASTER_KEY_BYTES]u8
	for i in 0 ..< len(raw) {
		raw[i] = seed_byte + u8(i)
	}
	c: sec.Cipher
	_ = sec.cipher_init_from_key(&c, raw[:])
	return c
}

@(private="file")
free_job_sources :: proc(srcs: []model.Job_Source) {
	for i in 0 ..< len(srcs) {
		model.destroy_job_source(&srcs[i])
	}
	delete(srcs)
}

@(private="file")
free_fb_signals :: proc(sigs: []model.Feedback_Signal) {
	for i in 0 ..< len(sigs) {
		model.destroy_feedback_signal(&sigs[i])
	}
	delete(sigs)
}

@(test)
test_schema_v2_fresh_and_v1_upgrade :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s_fresh, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s_fresh)

	ver, verr := schema_version(s_fresh.conn)
	testing.expect(t, db.error_ok(verr))
	testing.expect_value(t, ver, CURRENT_SCHEMA_VERSION)
	testing.expect_value(t, CURRENT_SCHEMA_VERSION, 7)

	db_path := fmt.tprintf("/tmp/wa-v1-upgrade-%d.db", os.get_pid())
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
		INSERT INTO schema_migrations(version, applied_at) VALUES(1, datetime('now'));
		INSERT INTO profiles(slug, display_name, first_name) VALUES('v1-user', 'V1 User', 'V1');
	`)))
	db.close(raw_conn)

	s_up, uerr := open_store(db_path)
	testing.expect(t, db.error_ok(uerr))
	defer close_store(s_up)

	ver2, verr2 := schema_version(s_up.conn)
	testing.expect(t, db.error_ok(verr2))
	testing.expect_value(t, ver2, CURRENT_SCHEMA_VERSION)

	profs, perr := list_profiles(s_up)
	testing.expect(t, db.error_ok(perr))
	defer {
		for i in 0 ..< len(profs) { model.destroy_profile(&profs[i]) }
		delete(profs)
	}
	testing.expect_value(t, len(profs), 1)
	testing.expect_value(t, profs[0].slug, "v1-user")
}

@(test)
test_job_sources_crud_dedup_and_isolation :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s)

	pid_a, _ := create_profile(s, "Profile A", "Staff Eng")
	pid_b, _ := create_profile(s, "Profile B", "Design Lead")

	id1, inserted1, e1 := upsert_job_source(s, pid_a, model.Job_Source{
		kind            = .Ashby,
		slug_or_url     = "acme-cloud",
		label           = "Acme Cloud",
		enabled         = true,
		auto_discovered = false,
	})
	testing.expect(t, db.error_ok(e1))
	testing.expect(t, inserted1)
	testing.expect(t, id1 > 0)

	id1_dup, inserted_dup, e1_dup := upsert_job_source(s, pid_a, model.Job_Source{
		kind            = .Ashby,
		slug_or_url     = "acme-cloud",
		label           = "Acme Cloud Updated",
		enabled         = true,
		auto_discovered = true,
	})
	testing.expect(t, db.error_ok(e1_dup))
	testing.expect(t, !inserted_dup)
	testing.expect_value(t, id1_dup, id1)

	id2, inserted2, e2 := upsert_job_source(s, pid_a, model.Job_Source{
		kind            = .Greenhouse,
		slug_or_url     = "harbor-labs",
		label           = "Harbor Labs",
		enabled         = true,
		auto_discovered = true,
	})
	testing.expect(t, db.error_ok(e2) && inserted2 && id2 > 0)

	testing.expect(t, db.error_ok(set_job_source_enabled(s, pid_a, id2, false)))
	testing.expect(t, db.error_ok(update_job_source_status(s, pid_a, id1, "temporary timeout")))

	testing.expect_value(t, set_job_source_enabled(s, pid_b, id1, false).kind, db.Error_Kind.Not_Found)
	testing.expect_value(t, delete_job_source(s, pid_b, id1).kind, db.Error_Kind.Not_Found)

	b_srcs, berr := list_job_sources(s, pid_b, false)
	testing.expect(t, db.error_ok(berr))
	testing.expect_value(t, len(b_srcs), 0)

	a_enabled, ae_err := list_job_sources(s, pid_a, true)
	testing.expect(t, db.error_ok(ae_err))
	defer free_job_sources(a_enabled)
	testing.expect_value(t, len(a_enabled), 1)
	testing.expect_value(t, a_enabled[0].id, id1)
	testing.expect_value(t, a_enabled[0].last_error, "temporary timeout")

	a_all, aa_err := list_job_sources(s, pid_a, false)
	testing.expect(t, db.error_ok(aa_err))
	defer free_job_sources(a_all)
	testing.expect_value(t, len(a_all), 2)

	testing.expect(t, db.error_ok(delete_job_source(s, pid_a, id2)))
	a_after, af_err := list_job_sources(s, pid_a, false)
	testing.expect(t, db.error_ok(af_err))
	defer free_job_sources(a_after)
	testing.expect_value(t, len(a_after), 1)
}

@(test)
test_profile_taste_encryption_and_opted_in_learning_canary :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	db_path := fmt.tprintf("/tmp/wa-taste-enc-%d.db", os.get_pid())
	_ = os.remove(db_path)
	_ = os.remove(strings.concatenate({db_path, "-wal"}, context.temp_allocator))
	_ = os.remove(strings.concatenate({db_path, "-shm"}, context.temp_allocator))
	defer {
		_ = os.remove(db_path)
		_ = os.remove(strings.concatenate({db_path, "-wal"}, context.temp_allocator))
		_ = os.remove(strings.concatenate({db_path, "-shm"}, context.temp_allocator))
	}

	cipher := make_disc_cipher(0x33)
	defer sec.cipher_destroy(&cipher)

	s, err := open_store(db_path, nil, context.allocator, &cipher)
	testing.expect(t, db.error_ok(err))

	pid, perr := create_profile(s, "Taste User", "Director Platform")
	testing.expect(t, db.error_ok(perr))
	rid, rerr := create_role(s, pid, model.Role{company = "Acme Cloud", title = "Director Platform", fit_score = 88})
	testing.expect(t, db.error_ok(rerr))

	canary_note := "PRIVATE_CANARY_NOTE_OFF_7701"
	opted_note := "OPTED_IN_LEARNING_NOTE_7702"
	canary_vault := "PRIVATE_CANARY_VAULT_OFF_7703"
	opted_vault := "OPTED_IN_VAULT_SUMMARY_7704"
	vault_secret_path := "/tmp/SECRET_VAULT_FILEPATH_7705.pdf"

	_, e1 := create_note(s, pid, rid, canary_note, false)
	testing.expect(t, db.error_ok(e1))
	nid_on, e2 := create_note(s, pid, rid, opted_note, true)
	testing.expect(t, db.error_ok(e2) && nid_on > 0)

	_, e3 := create_vault_item(s, pid, rid, model.Offer_Vault_Item{
		kind      = .Text,
		title     = "Private Offer Letter",
		content   = canary_vault,
		file_path = vault_secret_path,
	})
	testing.expect(t, db.error_ok(e3))

	vid_on, e4 := create_vault_item(s, pid, rid, model.Offer_Vault_Item{
		kind      = .Text,
		title     = "Shared Equity Notes",
		content   = opted_vault,
		file_path = vault_secret_path,
	})
	testing.expect(t, db.error_ok(e4))
	testing.expect(t, db.error_ok(set_vault_item_ai_learn(s, pid, vid_on, true)))

	file_content_canary := "LOCAL_FILE_PATH_CONTENT_LEAK_7708"
	vid_file_on, e4f := create_vault_item(s, pid, rid, model.Offer_Vault_Item{
		kind      = .File,
		title     = "OfferPDF",
		content   = file_content_canary,
		file_path = vault_secret_path,
	})
	testing.expect(t, db.error_ok(e4f))
	testing.expect(t, db.error_ok(set_vault_item_ai_learn(s, pid, vid_file_on, true)))

	texts, terr := list_opted_in_learning_texts(s, pid)
	testing.expect(t, db.error_ok(terr))
	defer {
		for tx in texts { delete(tx) }
		delete(texts)
	}
	joined := strings.join(texts, "\n", context.temp_allocator)
	testing.expect(t, strings.contains(joined, opted_note))
	testing.expect(t, strings.contains(joined, opted_vault))
	testing.expect(t, !strings.contains(joined, canary_note))
	testing.expect(t, !strings.contains(joined, canary_vault))
	testing.expect(t, !strings.contains(joined, vault_secret_path))
	testing.expect(t, !strings.contains(joined, file_content_canary))

	taste_boost_canary := "CANARY_TASTE_BOOST_TOKEN_7706"
	taste_pen_canary := "CANARY_TASTE_PENALTY_TOKEN_7707"
	testing.expect(t, db.error_ok(upsert_profile_taste(s, pid, model.Profile_Taste{
		profile_id           = pid,
		target_titles        = "Director, VP Engineering",
		target_keywords      = "platform, distributed",
		avoid_keywords       = "crypto",
		preferred_industries = "devtools, cloud",
		avoided_industries   = "gambling",
		preferred_work_mode  = .Remote,
		min_comp_k           = 260,
		learned_boosts       = taste_boost_canary,
		learned_penalties    = taste_pen_canary,
		resume_hash          = "abcdef0123456789",
	})))

	loaded, found, lerr := get_profile_taste(s, pid)
	testing.expect(t, db.error_ok(lerr) && found)
	defer model.destroy_profile_taste(&loaded)
	testing.expect_value(t, loaded.min_comp_k, 260)
	testing.expect_value(t, loaded.learned_boosts, taste_boost_canary)
	testing.expect_value(t, loaded.learned_penalties, taste_pen_canary)
	testing.expect_value(t, loaded.resume_hash, "abcdef0123456789")

	close_store(s)

	raw_bytes, rferr := os.read_entire_file_from_path(db_path, context.temp_allocator)
	testing.expect(t, rferr == nil)
	raw_str := string(raw_bytes)
	testing.expect(t, !strings.contains(raw_str, taste_boost_canary))
	testing.expect(t, !strings.contains(raw_str, taste_pen_canary))
}

@(test)
test_discovery_role_upsert_jd_fts_and_feedback_idempotency :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s)

	pid_a, _ := create_profile(s, "Hunter A", "Eng Director")
	pid_b, _ := create_profile(s, "Hunter B", "Ops Lead")

	id1, is_new1, e1 := upsert_discovered_role(s, pid_a, model.Role{
		company    = "Acme Cloud",
		title      = "Director of Platform",
		apply_url  = "https://jobs.ashbyhq.com/acme-cloud/1001?utm_source=hn&ref=feed",
		fit_score  = 86,
		fit_tier   = .Solid_Fit,
		work_mode  = .Remote,
	})
	testing.expect(t, db.error_ok(e1) && is_new1 && id1 > 0)

	id1_dup, is_new_dup, e1_dup := upsert_discovered_role(s, pid_a, model.Role{
		company    = "Acme Cloud",
		title      = "Director of Platform (Updated)",
		apply_url  = "https://JOBS.ASHBYHQ.COM/acme-cloud/1001/",
		fit_score  = 88,
		fit_tier   = .Solid_Fit,
	})
	testing.expect(t, db.error_ok(e1_dup) && !is_new_dup)
	testing.expect_value(t, id1_dup, id1)

	id2, is_new2, e2 := upsert_discovered_role(s, pid_a, model.Role{
		company   = "NoURL Labs",
		title     = "VP Infrastructure",
		apply_url = "",
		fit_score = 81,
	})
	testing.expect(t, db.error_ok(e2) && is_new2 && id2 > 0)

	id3, is_new3, e3 := upsert_discovered_role(s, pid_a, model.Role{
		company   = "OtherNoURL Co",
		title     = "Head of SRE",
		apply_url = "",
		fit_score = 79,
	})
	testing.expect(t, db.error_ok(e3) && is_new3 && id3 != id2)

	id_b, is_new_b, eb := upsert_discovered_role(s, pid_b, model.Role{
		company   = "Acme Cloud",
		title     = "Director of Platform",
		apply_url = "https://jobs.ashbyhq.com/acme-cloud/1001",
		fit_score = 75,
	})
	testing.expect(t, db.error_ok(eb) && is_new_b && id_b != id1)

	testing.expect(t, db.error_ok(update_role_full_jd(
		s,
		pid_a,
		id1,
		"Own global edge orchestration mandate.",
		"Lead forty engineers across three time zones.",
		"Deep Kubernetes scheduler expertise required.",
		"Base 290k plus equity.",
	)))

	found_resp, s_err := search_roles(s, pid_a, model.Role_Filter{search = "Kubernetes"})
	testing.expect(t, db.error_ok(s_err))
	defer {
		for i in 0 ..< len(found_resp) { model.destroy_role(&found_resp[i]) }
		delete(found_resp)
	}
	testing.expect_value(t, len(found_resp), 1)
	testing.expect_value(t, found_resp[0].id, id1)

	updates := [1]model.Role_Fit_Update{
		{
			role_id      = id1,
			fit_score    = 93,
			fit_tier     = .Solid_Fit,
			why_fits     = "Strong TelemetryMesh leadership match",
			stretch_note = "",
			vibe_source  = "Public engineering blog",
			vibe_text    = "Transparent architecture RFCs",
		},
	}
	testing.expect(t, db.error_ok(update_role_fit_scores(s, pid_a, updates[:])))

	found_why, w_err := search_roles(s, pid_a, model.Role_Filter{search = "TelemetryMesh"})
	testing.expect(t, db.error_ok(w_err))
	defer {
		for i in 0 ..< len(found_why) { model.destroy_role(&found_why[i]) }
		delete(found_why)
	}
	testing.expect_value(t, len(found_why), 1)
	testing.expect_value(t, found_why[0].fit_score, 93)

	testing.expect(t, db.error_ok(set_role_feedback(s, pid_a, id1, .Like, "Great scope")))
	testing.expect(t, db.error_ok(set_role_feedback(s, pid_a, id1, .Pass, "Too much travel")))
	testing.expect(t, db.error_ok(set_role_feedback(s, pid_a, id2, .Like, "Remote first")))
	testing.expect(t, db.error_ok(set_role_feedback(s, pid_a, id2, .None, "")))

	sigs, sig_err := list_feedback_signals(s, pid_a)
	testing.expect(t, db.error_ok(sig_err))
	defer free_fb_signals(sigs)
	testing.expect_value(t, len(sigs), 1)
	testing.expect_value(t, sigs[0].role_id, id1)
	testing.expect_value(t, sigs[0].kind, model.Feedback_Kind.Pass)
	testing.expect_value(t, sigs[0].reason, "Too much travel")

	empty_texts, et_err := list_opted_in_learning_texts(s, pid_b)
	testing.expect(t, db.error_ok(et_err))
	testing.expect(t, empty_texts == nil)
}

@(test)
test_delete_profile_cascades_and_plaintext_taste_migration :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s_plain, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s_plain)

	pid, perr := create_profile(s_plain, "Cascade User", "Staff Eng")
	testing.expect(t, db.error_ok(perr))
	_, _, serr := upsert_job_source(s_plain, pid, model.Job_Source{kind = .Ashby, slug_or_url = "acme-co", label = "Acme", enabled = true})
	testing.expect(t, db.error_ok(serr))
	testing.expect(t, db.error_ok(upsert_profile_taste(s_plain, pid, model.Profile_Taste{
		profile_id        = pid,
		learned_boosts    = "distributed:4",
		learned_penalties = "adtech:3",
	})))

	cipher := make_disc_cipher(0x55)
	defer sec.cipher_destroy(&cipher)
	attach_cipher(s_plain, &cipher)

	migrated, merr := migrate_encrypt_plaintext(s_plain)
	testing.expect(t, db.error_ok(merr) && migrated >= 1)
	has_enc, herr := has_encrypted_rows(s_plain)
	testing.expect(t, db.error_ok(herr) && has_enc)

	loaded, found, lerr := get_profile_taste(s_plain, pid)
	testing.expect(t, db.error_ok(lerr) && found)
	testing.expect_value(t, loaded.learned_boosts, "distributed:4")
	model.destroy_profile_taste(&loaded)

	testing.expect(t, db.error_ok(delete_profile(s_plain, pid)))
	src_cnt, _, sc_err := db.query_one(int, s_plain.conn, "SELECT COUNT(*) FROM job_sources WHERE profile_id = ?", db.arg(pid))
	testing.expect(t, db.error_ok(sc_err))
	testing.expect_value(t, src_cnt, 0)
	taste_cnt, _, tc_err := db.query_one(int, s_plain.conn, "SELECT COUNT(*) FROM profile_taste WHERE profile_id = ?", db.arg(pid))
	testing.expect(t, db.error_ok(tc_err))
	testing.expect_value(t, taste_cnt, 0)
}

@(test)
test_schema_v6_to_v7_upgrade_and_discovery_memory_lifecycle :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	db_path := fmt.tprintf("/tmp/wa-v6-to-v7-%d.db", os.get_pid())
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
			target_role TEXT NOT NULL DEFAULT '',
			target_location TEXT NOT NULL DEFAULT '',
			target_min_comp TEXT NOT NULL DEFAULT '',
			base_cover_letter_path TEXT NOT NULL DEFAULT '',
			enc_version INTEGER NOT NULL DEFAULT 0,
			quote_idx INTEGER NOT NULL DEFAULT 0,
			created_at TEXT NOT NULL DEFAULT '',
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
		INSERT INTO schema_migrations(version, applied_at) VALUES(6, datetime('now'));
		INSERT INTO profiles(slug, display_name, first_name) VALUES('v6-user', 'V6 User', 'V6');
		INSERT INTO job_sources(profile_id, kind, slug_or_url, label) VALUES(1, 'ashby', 'northstar', 'Northstar');
	`)))
	db.close(raw_conn)

	s_up, uerr := open_store(db_path)
	testing.expect(t, db.error_ok(uerr))
	defer close_store(s_up)

	ver, verr := schema_version(s_up.conn)
	testing.expect(t, db.error_ok(verr))
	testing.expect_value(t, ver, 7)

	up_srcs, up_serr := list_job_sources(s_up, 1)
	testing.expect(t, db.error_ok(up_serr) && len(up_srcs) == 1)
	testing.expect_value(t, up_srcs[0].last_posting_count, 0)
	free_job_sources(up_srcs)

	s, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s)

	pid_a, _ := create_profile(s, "Memory User A", "Director")
	pid_b, _ := create_profile(s, "Memory User B", "Principal")

	src_id, _, serr := upsert_job_source(s, pid_a, model.Job_Source{
		kind        = .SmartRecruiters,
		slug_or_url = "northstar-co",
		label       = "Northstar",
		enabled     = true,
	})
	testing.expect(t, db.error_ok(serr) && src_id > 0)

	su_ok := [1]Source_Status_Update{{source_id = src_id, last_error = "", posting_count = 42}}
	_, _, berr1 := apply_hunt_batch(s, pid_a, su_ok[:], nil, nil)
	testing.expect(t, db.error_ok(berr1))

	srcs1, _ := list_job_sources(s, pid_a)
	testing.expect_value(t, srcs1[0].last_posting_count, 42)
	free_job_sources(srcs1)

	su_fail := [1]Source_Status_Update{{source_id = src_id, last_error = "HTTP 503", posting_count = 0}}
	_, _, berr2 := apply_hunt_batch(s, pid_a, su_fail[:], nil, nil)
	testing.expect(t, db.error_ok(berr2))

	srcs2, _ := list_job_sources(s, pid_a)
	testing.expect_value(t, srcs2[0].last_posting_count, 42)
	testing.expect_value(t, srcs2[0].last_error, "HTTP 503")
	free_job_sources(srcs2)

	lid1, lins1, lerr1 := upsert_discovery_lead(s, pid_a, model.Discovery_Lead{
		lead_key            = "hn-apr-2027-100%",
		channel             = "hn",
		source              = "HN Who is Hiring",
		title               = "100% Remote Platform Lead_Org",
		url                 = "https://news.ycombinator.com/item?id=1001&utm_source=feed",
		summary             = "Discussed distributed teams",
		companies_mentioned = "Northstar, Cedar",
	})
	testing.expect(t, db.error_ok(lerr1) && lins1 && lid1 > 0)

	lid2, lins2, lerr2 := upsert_discovery_lead(s, pid_b, model.Discovery_Lead{
		lead_key = "hn-apr-2027-100%",
		channel  = "hn",
		title    = "Other Profile Lead",
	})
	testing.expect(t, db.error_ok(lerr2) && lins2 && lid2 != lid1)

	mid_rej, mins_rej, merr_rej := upsert_discovery_memory(s, pid_a, model.Discovery_Memory_Entry{
		company = "Northstar",
		title   = "Director of Platform",
		url     = "https://jobs.smartrecruiters.com/northstar/12345-director?utm_medium=x",
		status  = .Rejected,
		reason  = "100% onsite_only",
	}, 30)
	testing.expect(t, db.error_ok(merr_rej) && mins_rej && mid_rej > 0)

	mid_closed, mins_closed, merr_closed := upsert_discovery_memory(s, pid_a, model.Discovery_Memory_Entry{
		company = "Cedar Cloud",
		title   = "VP Engineering",
		url     = "https://cedar.pinpointhq.com/postings/999",
		status  = .Closed,
		reason  = "HTTP 404",
	}, 0)
	testing.expect(t, db.error_ok(merr_closed) && mins_closed && mid_closed > 0)

	mid_exp, _, merr_exp := upsert_discovery_memory(s, pid_a, model.Discovery_Memory_Entry{
		company = "Expired Co",
		title   = "Staff Engineer",
		url     = "https://expired.recruitee.com/o/staff-eng",
		status  = .Rejected,
		reason  = "Old rejection",
	}, 1)
	testing.expect(t, db.error_ok(merr_exp) && mid_exp > 0)
	_, _ = db.exec(s.conn, "UPDATE discovery_memory SET recheck_after = datetime('now', '-2 days') WHERE id = ?", db.arg(mid_exp))

	mid_held, _, merr_held := upsert_discovery_memory(s, pid_a, model.Discovery_Memory_Entry{
		company = "Stretch Labs",
		title   = "Head of Infrastructure",
		url     = "https://apply.workable.com/stretch-labs/j/ABC12345",
		status  = .Held_Reach,
		reason  = "Holding until next sprint",
	}, 14)
	testing.expect(t, db.error_ok(merr_held) && mid_held > 0)
	_, _ = db.exec(s.conn, "UPDATE discovery_memory SET recheck_after = datetime('now', '-1 day') WHERE id = ?", db.arg(mid_held))

	_, _, merr_b := upsert_discovery_memory(s, pid_b, model.Discovery_Memory_Entry{
		company = "Northstar",
		title   = "Other Role",
		url     = "https://jobs.smartrecruiters.com/northstar/99999",
		status  = .Rejected,
		reason  = "Profile B rejection",
	}, 30)
	testing.expect(t, db.error_ok(merr_b))

	sup_urls, sup_keys, sup_err := list_active_suppressed_memory(s, pid_a)
	testing.expect(t, db.error_ok(sup_err))
	defer {
		for u in sup_urls { delete(u) }
		delete(sup_urls)
		for k in sup_keys { delete(k) }
		delete(sup_keys)
	}
	joined_urls := strings.join(sup_urls, "\n", context.temp_allocator)
	testing.expect(t, strings.contains(joined_urls, "https://jobs.smartrecruiters.com/northstar/12345-director"))
	testing.expect(t, strings.contains(joined_urls, "https://cedar.pinpointhq.com/postings/999"))
	testing.expect(t, !strings.contains(joined_urls, "expired.recruitee.com"))
	testing.expect(t, !strings.contains(joined_urls, "stretch-labs"))
	testing.expect(t, !strings.contains(joined_urls, "99999"))

	due_held, dh_err := list_due_held_memory(s, pid_a)
	testing.expect(t, db.error_ok(dh_err))
	defer {
		for i in 0 ..< len(due_held) { model.destroy_discovery_memory_entry(&due_held[i]) }
		delete(due_held)
	}
	testing.expect_value(t, len(due_held), 1)
	testing.expect_value(t, due_held[0].company, "Stretch Labs")

	_, _, _ = upsert_job_source(s, pid_a, model.Job_Source{
		kind        = .Careers_URL,
		slug_or_url = "https://careers.example.com/jobs",
		label       = "Example Careers",
		enabled     = true,
	})
	due_careers, dc_err := list_due_careers_sources(s, pid_a, 7)
	testing.expect(t, db.error_ok(dc_err))
	defer free_job_sources(due_careers)
	testing.expect_value(t, len(due_careers), 1)
	testing.expect_value(t, due_careers[0].slug_or_url, "https://careers.example.com/jobs")

	_, _ = create_role(s, pid_a, model.Role{company = "Northstar", title = "Tracked 100% Role"})

	res_pct, sp_err := search_discovery_memory(s, pid_a, "100%")
	testing.expect(t, db.error_ok(sp_err))
	defer destroy_discovery_memory_search_result(&res_pct)
	testing.expect_value(t, len(res_pct.leads), 1)
	testing.expect_value(t, len(res_pct.memory_roles), 1)
	testing.expect_value(t, len(res_pct.tracked_roles), 1)

	res_wild, sw_err := search_discovery_memory(s, pid_a, "%")
	testing.expect(t, db.error_ok(sw_err))
	defer destroy_discovery_memory_search_result(&res_wild)
	testing.expect_value(t, len(res_wild.memory_roles), 1)
	testing.expect_value(t, res_wild.memory_roles[0].company, "Northstar")

	testing.expect(t, db.error_ok(delete_profile(s, pid_a)))
	lead_cnt, _, _ := db.query_one(int, s.conn, "SELECT COUNT(*) FROM discovery_leads WHERE profile_id = ?", db.arg(pid_a))
	mem_cnt, _, _ := db.query_one(int, s.conn, "SELECT COUNT(*) FROM discovery_memory WHERE profile_id = ?", db.arg(pid_a))
	b_mem_cnt, _, _ := db.query_one(int, s.conn, "SELECT COUNT(*) FROM discovery_memory WHERE profile_id = ?", db.arg(pid_b))
	testing.expect_value(t, lead_cnt, 0)
	testing.expect_value(t, mem_cnt, 0)
	testing.expect_value(t, b_mem_cnt, 1)
}
