package wa_store

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "jatelo:db"
import "../model"
import "../sec"

@(private="file")
make_test_cipher :: proc(seed_byte: u8) -> sec.Cipher {
	raw: [sec.MASTER_KEY_BYTES]u8
	for i in 0 ..< len(raw) {
		raw[i] = seed_byte + u8(i)
	}
	c: sec.Cipher
	_ = sec.cipher_init_from_key(&c, raw[:])
	return c
}

@(private="file")
cleanup_db_files :: proc(path: string) {
	_ = os.remove(path)
	_ = os.remove(strings.concatenate({path, "-wal"}, context.temp_allocator))
	_ = os.remove(strings.concatenate({path, "-shm"}, context.temp_allocator))
}

@(private="file")
assert_file_has_no_canary :: proc(t: ^testing.T, path: string, canaries: []string) {
	paths := [3]string{
		path,
		strings.concatenate({path, "-wal"}, context.temp_allocator),
		strings.concatenate({path, "-shm"}, context.temp_allocator),
	}
	for p in paths {
		if !os.exists(p) {
			continue
		}
		data, err := os.read_entire_file_from_path(p, context.temp_allocator)
		if err != nil {
			continue
		}
		raw := string(data)
		for canary in canaries {
			testing.expectf(t, !strings.contains(raw, canary), "canary %q leaked into raw file %s", canary, p)
		}
	}
}

@(test)
test_encrypted_store_roundtrip_and_zero_raw_disk_leakage :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	db_path := fmt.tprintf("/tmp/wa-crypto-test-%d.db", os.get_pid())
	cleanup_db_files(db_path)
	defer cleanup_db_files(db_path)

	cipher := make_test_cipher(0x11)
	defer sec.cipher_destroy(&cipher)

	s, err := open_store(db_path, nil, context.allocator, &cipher)
	testing.expect(t, db.error_ok(err))
	testing.expect(t, is_encrypted(s))

	testing.expect(t, db.error_ok(seed_demo_profiles(s)))

	can_resume_path := "/tmp/canary_resume_path_9101.pdf"
	can_resume_body := "CANARY_RESUME_BODY_SECRET_9102"
	can_letter_body := "CANARY_COVER_LETTER_SECRET_9103"
	can_note_body := "CANARY_ROLE_NOTE_SECRET_9104"
	can_offer_notes := "CANARY_OFFER_NOTES_SECRET_9105"
	can_vault_path := "/tmp/canary_offer_pdf_9106.pdf"
	can_vault_body := "CANARY_VAULT_CONTENT_SECRET_9107"

	pid, perr := create_profile(s, "Alex Mercer", "Staff Engineer", "alex@example.com", "alex-enc", can_resume_path, can_resume_body, .Paste)
	testing.expect(t, db.error_ok(perr))

	rid, rerr := create_role(s, pid, model.Role{
		slug     = "enc-role",
		company  = "CanaryCorp",
		title    = "Principal Engineer",
		fit_score = 92,
	})
	testing.expect(t, db.error_ok(rerr))

	nid, nerr := create_note(s, pid, rid, can_note_body, false)
	testing.expect(t, db.error_ok(nerr))
	can_note_updated := "CANARY_UPDATED_ROLE_NOTE_SECRET_9108"
	testing.expect(t, db.error_ok(update_note_body(s, pid, nid, can_note_updated)))
	can_resume_updated_fp := "/tmp/canary_resume_updated_9109.pdf"
	can_resume_updated_bt := "CANARY_RESUME_UPDATED_SECRET_9110"
	testing.expect(t, db.error_ok(upsert_primary_resume(s, pid, .Paste, can_resume_updated_fp, can_resume_updated_bt)))
	testing.expect(t, db.error_ok(upsert_cover_letter(s, pid, rid, can_letter_body, true)))
	testing.expect(t, db.error_ok(upsert_offer(s, pid, rid, model.Offer_Details{
		base_salary = 300000,
		notes       = can_offer_notes,
	})))
	_, verr := create_vault_item(s, pid, rid, model.Offer_Vault_Item{
		kind      = .File,
		title     = "Offer Packet",
		file_path = can_vault_path,
		content   = can_vault_body,
	})
	testing.expect(t, db.error_ok(verr))

	res, has_res, grerr := get_primary_resume(s, pid, context.allocator)
	testing.expect(t, db.error_ok(grerr) && has_res)
	testing.expect_value(t, res.file_path, can_resume_updated_fp)
	testing.expect_value(t, res.body_text, can_resume_updated_bt)
	model.destroy_resume_record(&res)

	cl, has_cl, gclerr := get_cover_letter(s, pid, rid, context.allocator)
	testing.expect(t, db.error_ok(gclerr) && has_cl)
	testing.expect_value(t, cl.body, can_letter_body)
	model.destroy_cover_letter(&cl)

	notes, gnerr := list_notes(s, pid, rid, context.allocator)
	testing.expect(t, db.error_ok(gnerr) && len(notes) == 1)
	testing.expect_value(t, notes[0].body, can_note_updated)
	model.destroy_role_note(&notes[0])
	delete(notes)

	fts_note_cnt, _, fts_cerr := db.query_one(int, s.conn, "SELECT COUNT(*) FROM roles_fts WHERE notes_text != ''")
	testing.expect(t, db.error_ok(fts_cerr))
	testing.expect_value(t, fts_note_cnt, 0)

	off, has_off, goerr := get_offer(s, pid, rid, context.allocator)
	testing.expect(t, db.error_ok(goerr) && has_off)
	testing.expect_value(t, off.notes, can_offer_notes)
	model.destroy_offer_details(&off)

	vitems, gverr := list_vault_items(s, pid, rid, context.allocator)
	testing.expect(t, db.error_ok(gverr) && len(vitems) == 1)
	testing.expect_value(t, vitems[0].file_path, can_vault_path)
	testing.expect_value(t, vitems[0].content, can_vault_body)
	model.destroy_offer_vault_item(&vitems[0])
	delete(vitems)

	close_store(s)

	canaries := [?]string{
		can_resume_path,
		can_resume_body,
		can_resume_updated_fp,
		can_resume_updated_bt,
		can_letter_body,
		can_note_body,
		can_note_updated,
		can_offer_notes,
		can_vault_path,
		can_vault_body,
	}
	assert_file_has_no_canary(t, db_path, canaries[:])
}

@(test)
test_legacy_plaintext_migration_and_tamper_detection :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	db_path := fmt.tprintf("/tmp/wa-legacy-mig-%d.db", os.get_pid())
	cleanup_db_files(db_path)
	defer cleanup_db_files(db_path)

	legacy_note := "LEGACY_PLAINTEXT_NOTE_CANARY_5512"
	legacy_letter := "LEGACY_PLAINTEXT_LETTER_CANARY_5513"
	legacy_resume_fp := "/tmp/legacy_resume_canary_5517.pdf"
	legacy_resume := "LEGACY_PLAINTEXT_RESUME_CANARY_5514"
	legacy_offer := "LEGACY_PLAINTEXT_OFFER_CANARY_5515"
	legacy_vault_fp := "/tmp/legacy_vault_canary_5518.pdf"
	legacy_vault := "LEGACY_PLAINTEXT_VAULT_CANARY_5516"

	s_plain, err0 := open_store(db_path)
	testing.expect(t, db.error_ok(err0))
	testing.expect(t, !is_encrypted(s_plain))

	pid, perr := create_profile(s_plain, "Legacy User", "Eng", "legacy@example.com", "legacy-u", legacy_resume_fp, legacy_resume, .Paste)
	testing.expect(t, db.error_ok(perr))
	rid, rerr := create_role(s_plain, pid, model.Role{slug = "r1", company = "OldCo", title = "EM", fit_score = 88})
	testing.expect(t, db.error_ok(rerr))
	_, nerr := create_note(s_plain, pid, rid, legacy_note, false)
	testing.expect(t, db.error_ok(nerr))
	testing.expect(t, db.error_ok(upsert_cover_letter(s_plain, pid, rid, legacy_letter, true)))
	testing.expect(t, db.error_ok(upsert_offer(s_plain, pid, rid, model.Offer_Details{base_salary = 250000, notes = legacy_offer})))
	_, verr := create_vault_item(s_plain, pid, rid, model.Offer_Vault_Item{kind = .File, title = "Offer", file_path = legacy_vault_fp, content = legacy_vault})
	testing.expect(t, db.error_ok(verr))
	close_store(s_plain)

	cipher := make_test_cipher(0x42)
	defer sec.cipher_destroy(&cipher)

	s_enc, err1 := open_store(db_path, nil, context.allocator, &cipher)
	testing.expect(t, db.error_ok(err1))

	notes_pre, np_err := list_notes(s_enc, pid, rid, context.allocator)
	testing.expect(t, db.error_ok(np_err) && len(notes_pre) == 1)
	testing.expect_value(t, notes_pre[0].body, legacy_note)
	model.destroy_role_note(&notes_pre[0])
	delete(notes_pre)

	migrated, merr := migrate_encrypt_plaintext(s_enc)
	testing.expect(t, db.error_ok(merr))
	testing.expect(t, migrated >= 5)

	canaries := [?]string{legacy_note, legacy_letter, legacy_resume_fp, legacy_resume, legacy_offer, legacy_vault_fp, legacy_vault}
	assert_file_has_no_canary(t, db_path, canaries[:])

	fts_post, _, fts_err := db.query_one(int, s_enc.conn, "SELECT COUNT(*) FROM roles_fts WHERE notes_text != ''")
	testing.expect(t, db.error_ok(fts_err))
	testing.expect_value(t, fts_post, 0)

	notes_post, npo_err := list_notes(s_enc, pid, rid, context.allocator)
	testing.expect(t, db.error_ok(npo_err) && len(notes_post) == 1)
	testing.expect_value(t, notes_post[0].body, legacy_note)
	model.destroy_role_note(&notes_post[0])
	delete(notes_post)

	res_post, has_rp, rp_err := get_primary_resume(s_enc, pid, context.allocator)
	testing.expect(t, db.error_ok(rp_err) && has_rp)
	testing.expect_value(t, res_post.file_path, legacy_resume_fp)
	testing.expect_value(t, res_post.body_text, legacy_resume)
	model.destroy_resume_record(&res_post)

	cl_post, has_clp, clp_err := get_cover_letter(s_enc, pid, rid, context.allocator)
	testing.expect(t, db.error_ok(clp_err) && has_clp)
	testing.expect_value(t, cl_post.body, legacy_letter)
	model.destroy_cover_letter(&cl_post)

	off_post, has_op, op_err := get_offer(s_enc, pid, rid, context.allocator)
	testing.expect(t, db.error_ok(op_err) && has_op)
	testing.expect_value(t, off_post.notes, legacy_offer)
	model.destroy_offer_details(&off_post)

	v_post, vp_err := list_vault_items(s_enc, pid, rid, context.allocator)
	testing.expect(t, db.error_ok(vp_err) && len(v_post) == 1)
	testing.expect_value(t, v_post[0].file_path, legacy_vault_fp)
	testing.expect_value(t, v_post[0].content, legacy_vault)
	model.destroy_offer_vault_item(&v_post[0])
	delete(v_post)

	has_enc, he_err := has_encrypted_rows(s_enc)
	testing.expect(t, db.error_ok(he_err) && has_enc)

	nid2, n2err := create_note(s_enc, pid, rid, "valid second note", false)
	testing.expect(t, db.error_ok(n2err))
	_, t_err := db.exec(s_enc.conn, "UPDATE role_notes SET body = 'downgraded plaintext' WHERE id = ?", db.arg(nid2))
	testing.expect(t, db.error_ok(t_err))
	bad_mid_notes, mid_err := list_notes(s_enc, pid, rid, context.allocator)
	testing.expect(t, !db.error_ok(mid_err))
	testing.expect_value(t, len(bad_mid_notes), 0)

	_, del_n2 := db.exec(s_enc.conn, "DELETE FROM role_notes WHERE id = ?", db.arg(nid2))
	testing.expect(t, db.error_ok(del_n2))

	vid2, v2err := create_vault_item(s_enc, pid, rid, model.Offer_Vault_Item{kind = .Text, title = "Second", content = "valid vault 2"})
	testing.expect(t, db.error_ok(v2err))
	_, vt_err := db.exec(s_enc.conn, "UPDATE offer_vault_items SET content = 'downgraded vault' WHERE id = ?", db.arg(vid2))
	testing.expect(t, db.error_ok(vt_err))
	bad_mid_vault, vmid_err := list_vault_items(s_enc, pid, rid, context.allocator)
	testing.expect(t, !db.error_ok(vmid_err))
	testing.expect_value(t, len(bad_mid_vault), 0)

	close_store(s_enc)

	assert_file_has_no_canary(t, db_path, canaries[:])

	wrong_cipher := make_test_cipher(0x99)
	defer sec.cipher_destroy(&wrong_cipher)
	s_wrong, err2 := open_store(db_path, nil, context.allocator, &wrong_cipher)
	testing.expect(t, db.error_ok(err2))
	defer close_store(s_wrong)

	bad_notes, bad_err := list_notes(s_wrong, pid, rid, context.allocator)
	testing.expect(t, !db.error_ok(bad_err))
	testing.expect_value(t, len(bad_notes), 0)

	bad_resumes, rbad_err := list_resumes(s_wrong, pid, context.allocator)
	testing.expect(t, !db.error_ok(rbad_err))
	testing.expect_value(t, len(bad_resumes), 0)
}

@(test)
test_settings_rejects_secret_keys_and_persists_ai_prefs :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s)

	bad_keys := [?]string{
		"api_key",
		"anthropic_api_key",
		"openai_api_key",
		"gemini_api_key",
		"master_key",
		"secret",
		"api-key-anthropic",
		"db-master-key-v1",
		"auth_token",
	}
	for bk in bad_keys {
		serr := save_setting(s, bk, "should-not-persist")
		testing.expectf(t, !db.error_ok(serr), "expected save_setting to reject key %q", bk)
	}

	fake_tok := strings.concatenate({"sk-", "ant-", "pasted-secret-1234567890"}, context.temp_allocator)
	testing.expect(t, !db.error_ok(save_setting(s, "op_secret_ref", fake_tok)))
	testing.expect(t, !db.error_ok(save_setting(s, "op_secret_ref", "not-an-op-uri")))
	testing.expect(t, !db.error_ok(save_setting(s, "ai_model", fake_tok)))

	testing.expect(t, db.error_ok(save_setting(s, "ai_engine", "api-anthropic")))
	legacy_loaded, ll_err := load_settings(s, context.allocator)
	testing.expect(t, db.error_ok(ll_err))
	testing.expect_value(t, legacy_loaded.provider_mode, "direct")
	model.destroy_settings(&legacy_loaded)

	st := model.default_settings(context.allocator)
	defer model.destroy_settings(&st)
	delete(st.provider_mode)
	st.provider_mode = strings.clone("direct")
	delete(st.ai_engine)
	st.ai_engine = strings.clone("OpenAI / Local")
	st.ai_model = strings.clone("gpt-4o-mini")
	st.custom_acp_cmd = strings.clone("my-acp --stdio")
	st.custom_base_url = strings.clone("http://127.0.0.1:11434/v1")
	st.allow_local_endpoint = true
	st.op_secret_ref = strings.clone("op://Private/OpenAI/credential")

	testing.expect(t, db.error_ok(save_settings(s, st)))

	loaded, lerr := load_settings(s, context.allocator)
	testing.expect(t, db.error_ok(lerr))
	defer model.destroy_settings(&loaded)

	testing.expect_value(t, loaded.provider_mode, "direct")
	testing.expect_value(t, loaded.ai_engine, "OpenAI / Local")
	testing.expect_value(t, loaded.ai_model, "gpt-4o-mini")
	testing.expect_value(t, loaded.custom_acp_cmd, "my-acp --stdio")
	testing.expect_value(t, loaded.custom_base_url, "http://127.0.0.1:11434/v1")
	testing.expect_value(t, loaded.allow_local_endpoint, true)
	testing.expect_value(t, loaded.op_secret_ref, "op://Private/OpenAI/credential")
}

@(test)
test_cover_letter_file_attachment_crypto_and_isolation :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	db_path := fmt.tprintf("/tmp/wa-cl-file-test-%d.db", os.get_pid())
	cleanup_db_files(db_path)
	defer cleanup_db_files(db_path)

	cipher := make_test_cipher(0x63)
	defer sec.cipher_destroy(&cipher)

	s, err := open_store(db_path, nil, context.allocator, &cipher)
	testing.expect(t, db.error_ok(err))

	pid_a, _ := create_profile(s, "Alice", "Director")
	pid_b, _ := create_profile(s, "Bob", "Staff")
	rid_a, _ := create_role(s, pid_a, model.Role{company = "Northstar", title = "Director Eng", fit_score = 92})

	cl_path := "/tmp/canary_cover_letter_file_7788.pdf"
	cl_body := "CANARY_CL_BODY_7789"
	instr := "CANARY_AGENT_INSTRUCTIONS_7790"

	testing.expect(t, db.error_ok(set_cover_letter_file_path(s, pid_a, rid_a, "")))
	testing.expect(t, !db.error_ok(set_cover_letter_file_path(s, pid_b, rid_a, cl_path)))
	testing.expect(t, db.error_ok(set_cover_letter_file_path(s, pid_a, rid_a, cl_path)))

	ids1, iderr1 := list_cover_letter_role_ids(s, pid_a)
	testing.expect(t, db.error_ok(iderr1))
	defer delete(ids1)
	testing.expect_value(t, len(ids1), 1)

	testing.expect(t, db.error_ok(upsert_cover_letter(s, pid_a, rid_a, cl_body, true)))
	cl1, found1, gerr1 := get_cover_letter(s, pid_a, rid_a)
	testing.expect(t, db.error_ok(gerr1) && found1)
	testing.expect_value(t, cl1.body, cl_body)
	testing.expect_value(t, cl1.file_path, cl_path)
	testing.expect_value(t, cl1.saved, true)
	model.destroy_cover_letter(&cl1)

	testing.expect(t, db.error_ok(set_cover_letter_file_path(s, pid_a, rid_a, "")))
	cl2, found2, gerr2 := get_cover_letter(s, pid_a, rid_a)
	testing.expect(t, db.error_ok(gerr2) && found2)
	testing.expect_value(t, cl2.body, cl_body)
	testing.expect_value(t, cl2.file_path, "")
	model.destroy_cover_letter(&cl2)

	testing.expect(t, db.error_ok(set_cover_letter_file_path(s, pid_a, rid_a, cl_path)))
	testing.expect(t, db.error_ok(update_profile_agent_instructions(s, pid_a, instr)))

	profs, perr := list_profiles(s)
	testing.expect(t, db.error_ok(perr))
	defer {
		for i in 0 ..< len(profs) { model.destroy_profile(&profs[i]) }
		delete(profs)
	}
	testing.expect_value(t, profs[0].agent_instructions, instr)
	testing.expect_value(t, profs[1].agent_instructions, "")

	close_store(s)
	canaries := [3]string{cl_path, cl_body, instr}
	assert_file_has_no_canary(t, db_path, canaries[:])
}

@(test)
test_blocklist_and_agent_instructions_crud_and_isolation :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s)

	pid_a, _ := create_profile(s, "Profile A", "Director")
	pid_b, _ := create_profile(s, "Profile B", "Staff")

	r1, ins1, e1 := upsert_blocklist_rule(s, pid_a, model.Blocklist_Rule{
		scope   = .Domain,
		pattern = "*.staffing.com",
		note    = "No agencies",
		enabled = true,
	})
	testing.expect(t, db.error_ok(e1) && ins1 && r1 > 0)

	r2, ins2, e2 := upsert_blocklist_rule(s, pid_a, model.Blocklist_Rule{
		scope   = .Company,
		pattern = "*Recruiting*",
		enabled = true,
	})
	testing.expect(t, db.error_ok(e2) && ins2 && r2 > 0)

	testing.expect(t, !db.error_ok(set_blocklist_rule_enabled(s, pid_b, r1, false)))
	testing.expect(t, !db.error_ok(delete_blocklist_rule(s, pid_b, r1)))

	b_rules, berr := list_blocklist_rules(s, pid_b)
	testing.expect(t, db.error_ok(berr))
	testing.expect_value(t, len(b_rules), 0)

	incoming := [2]model.Role{
		{company = "AgencyCo", title = "Director", apply_url = "https://jobs.staffing.com/1"},
		{company = "GoodCo", title = "Director", apply_url = "https://jobs.goodco.example.com/1"},
	}
	new_cnt, _, herr := apply_hunt_batch(s, pid_a, nil, nil, incoming[:])
	testing.expect(t, db.error_ok(herr))
	testing.expect_value(t, new_cnt, 1)

	csv_in := [2]model.CSV_Role_Import{
		{role = model.Role{company = "Apex Recruiting", title = "VP Eng"}},
		{role = model.Role{company = "CleanCo", title = "VP Eng"}},
	}
	imp, dup_s, blk_s, cerr := import_csv_roles_batch_detailed(s, pid_a, csv_in[:])
	testing.expect(t, db.error_ok(cerr))
	testing.expect_value(t, imp, 1)
	testing.expect_value(t, dup_s, 0)
	testing.expect_value(t, blk_s, 1)

	testing.expect(t, db.error_ok(set_blocklist_rule_enabled(s, pid_a, r2, false)))
	enabled_a, eaerr := list_blocklist_rules(s, pid_a, true)
	testing.expect(t, db.error_ok(eaerr))
	defer {
		for i in 0 ..< len(enabled_a) { model.destroy_blocklist_rule(&enabled_a[i]) }
		delete(enabled_a)
	}
	testing.expect_value(t, len(enabled_a), 1)
	testing.expect(t, db.error_ok(delete_blocklist_rule(s, pid_a, r1)))

	too_long := strings.repeat("a", 9000, context.temp_allocator)
	testing.expect(t, !db.error_ok(update_profile_agent_instructions(s, pid_a, too_long)))
}

@(test)
test_v5_plaintext_migration_and_encrypted_profile_creation :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	db_path := "/tmp/wa-v5-mig-test.db"
	_ = os.remove(db_path)
	_ = os.remove(fmt.tprintf("%s-wal", db_path))
	_ = os.remove(fmt.tprintf("%s-shm", db_path))
	defer {
		_ = os.remove(db_path)
		_ = os.remove(fmt.tprintf("%s-wal", db_path))
		_ = os.remove(fmt.tprintf("%s-shm", db_path))
	}

	s_plain, err0 := open_store(db_path)
	testing.expect(t, db.error_ok(err0))
	pid, perr := create_profile(s_plain, "Legacy User", "Director")
	testing.expect(t, db.error_ok(perr))
	rid, rerr := create_role(s_plain, pid, model.Role{company = "Acme", title = "Director", apply_url = "https://jobs.example.com/acme?utm_source=x"})
	testing.expect(t, db.error_ok(rerr))

	legacy_cl_path := "/tmp/LEGACY_CL_PATH_CANARY_901.pdf"
	legacy_instr := "LEGACY_AGENT_INSTRUCTIONS_CANARY_902"
	testing.expect(t, db.error_ok(upsert_cover_letter(s_plain, pid, rid, "Plain body", true)))
	testing.expect(t, db.error_ok(set_cover_letter_file_path(s_plain, pid, rid, legacy_cl_path)))
	testing.expect(t, db.error_ok(update_profile_agent_instructions(s_plain, pid, legacy_instr)))
	close_store(s_plain)

	cipher := make_test_cipher(0x5A)
	defer sec.cipher_destroy(&cipher)
	s_enc, err1 := open_store(db_path, nil, context.allocator, &cipher)
	testing.expect(t, db.error_ok(err1))
	mig_cnt, mig_err := migrate_encrypt_plaintext(s_enc)
	testing.expect(t, db.error_ok(mig_err) && mig_cnt >= 2)

	cl, cl_found, cl_err := get_cover_letter(s_enc, pid, rid)
	testing.expect(t, db.error_ok(cl_err) && cl_found)
	testing.expect_value(t, cl.file_path, legacy_cl_path)
	model.destroy_cover_letter(&cl)

	profs, lerr := list_profiles(s_enc)
	testing.expect(t, db.error_ok(lerr) && len(profs) == 1)
	testing.expect_value(t, profs[0].agent_instructions, legacy_instr)
	model.destroy_profile(&profs[0])
	delete(profs)

	pid_new, pn_err := create_profile(s_enc, "Encrypted New User", "VP")
	testing.expect(t, db.error_ok(pn_err))
	ev, ev_ok, ev_err := db.query_one(int, s_enc.conn, "SELECT enc_version FROM profiles WHERE id = ?", db.arg(pid_new))
	testing.expect(t, db.error_ok(ev_err) && ev_ok && ev == 1)

	dup_id, dup_ok, dup_err := find_duplicate_role_id(s_enc, pid, "Other", "Other", "https://jobs.example.com/acme")
	testing.expect(t, db.error_ok(dup_err) && dup_ok && dup_id == rid)

	close_store(s_enc)
	canaries := [2]string{legacy_cl_path, legacy_instr}
	assert_file_has_no_canary(t, db_path, canaries[:])
}

@(test)
test_v6_dual_column_profile_aead_migration_and_settings_guards :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	db_path := fmt.tprintf("/tmp/wa-v6-aead-%d.db", os.get_pid())
	cleanup_db_files(db_path)
	defer cleanup_db_files(db_path)

	s_plain, err0 := open_store(db_path)
	testing.expect(t, db.error_ok(err0))
	ver, verr := schema_version(s_plain.conn)
	testing.expect(t, db.error_ok(verr))
	testing.expect_value(t, ver, CURRENT_SCHEMA_VERSION)

	pid, perr := create_profile(s_plain, "Jordan Lee", "Director")
	testing.expect(t, db.error_ok(perr))
	can_instr := "CANARY_V6_INSTRUCTIONS_8801"
	can_base_cl := "/tmp/CANARY_V6_BASE_CL_8802.pdf"
	testing.expect(t, db.error_ok(update_profile_agent_instructions(s_plain, pid, can_instr)))
	testing.expect(t, db.error_ok(set_profile_base_cover_letter_path(s_plain, pid, can_base_cl)))
	close_store(s_plain)

	cipher := make_test_cipher(0x7C)
	defer sec.cipher_destroy(&cipher)
	s_enc, err1 := open_store(db_path, nil, context.allocator, &cipher)
	testing.expect(t, db.error_ok(err1))

	mig_cnt, mig_err := migrate_encrypt_plaintext(s_enc)
	testing.expect(t, db.error_ok(mig_err) && mig_cnt >= 1)

	has_enc, herr := has_encrypted_rows(s_enc)
	testing.expect(t, db.error_ok(herr) && has_enc)

	can_instr2 := "CANARY_V6_INSTRUCTIONS_UPDATED_8803"
	testing.expect(t, db.error_ok(update_profile_agent_instructions(s_enc, pid, can_instr2)))

	profs1, lerr1 := list_profiles(s_enc)
	testing.expect(t, db.error_ok(lerr1) && len(profs1) == 1)
	testing.expect_value(t, profs1[0].agent_instructions, can_instr2)
	testing.expect_value(t, profs1[0].base_cover_letter_path, can_base_cl)
	model.destroy_profile(&profs1[0])
	delete(profs1)

	can_base_cl2 := "/tmp/CANARY_V6_BASE_CL_UPDATED_8804.pdf"
	testing.expect(t, db.error_ok(set_profile_base_cover_letter_path(s_enc, pid, can_base_cl2)))

	profs2, lerr2 := list_profiles(s_enc)
	testing.expect(t, db.error_ok(lerr2) && len(profs2) == 1)
	testing.expect_value(t, profs2[0].agent_instructions, can_instr2)
	testing.expect_value(t, profs2[0].base_cover_letter_path, can_base_cl2)
	model.destroy_profile(&profs2[0])
	delete(profs2)

	testing.expect(t, !db.error_ok(save_setting(s_enc, "ai_thinking_level", "ultra")))
	testing.expect(t, !db.error_ok(save_setting(s_enc, "search_thinking_level", "extreme")))
	testing.expect(t, !db.error_ok(save_setting(s_enc, "writing_thinking_level", "invalid")))
	testing.expect(t, db.error_ok(save_setting(s_enc, "ai_thinking_level", "xhigh")))

	bad_st := model.default_settings(context.allocator)
	defer model.destroy_settings(&bad_st)
	bad_st.search_thinking_level = strings.clone("bogus")
	testing.expect(t, !db.error_ok(save_settings(s_enc, bad_st)))

	secret_st := model.default_settings(context.allocator)
	defer model.destroy_settings(&secret_st)
	secret_st.writing_model = strings.concatenate({"sk-", "ant-", "api03-secret-1234567890123456"}, context.allocator)
	testing.expect(t, !db.error_ok(save_settings(s_enc, secret_st)))

	good_st := model.default_settings(context.allocator)
	defer model.destroy_settings(&good_st)
	good_st.ai_model = strings.clone("gemini-4-neon-high")
	good_st.ai_thinking_level = strings.clone("medium")
	good_st.search_model = strings.clone("gemini-helium-xhigh")
	good_st.search_thinking_level = strings.clone("high")
	good_st.writing_model = strings.clone("claude-sonnet-4-5")
	good_st.writing_thinking_level = strings.clone("xhigh")
	testing.expect(t, db.error_ok(save_settings(s_enc, good_st)))

	loaded, load_err := load_settings(s_enc)
	testing.expect(t, db.error_ok(load_err))
	defer model.destroy_settings(&loaded)
	testing.expect_value(t, loaded.ai_thinking_level, "medium")
	testing.expect_value(t, loaded.search_model, "gemini-helium-xhigh")
	testing.expect_value(t, loaded.search_thinking_level, "high")
	testing.expect_value(t, loaded.writing_model, "claude-sonnet-4-5")
	testing.expect_value(t, loaded.writing_thinking_level, "xhigh")

	close_store(s_enc)
	canaries := [4]string{can_instr, can_base_cl, can_instr2, can_base_cl2}
	assert_file_has_no_canary(t, db_path, canaries[:])
}
