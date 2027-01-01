package wa_store

import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"
import "jatelo:db"
import "../model"
import "../sys"

@(private="file")
free_profiles :: proc(ps: []model.Profile) {
	for i in 0 ..< len(ps) {
		model.destroy_profile(&ps[i])
	}
	delete(ps)
}

@(private="file")
free_roles :: proc(rs: []model.Role) {
	for i in 0 ..< len(rs) {
		model.destroy_role(&rs[i])
	}
	delete(rs)
}

@(private="file")
free_notes :: proc(ns: []model.Role_Note) {
	for i in 0 ..< len(ns) {
		model.destroy_role_note(&ns[i])
	}
	delete(ns)
}

@(private="file")
free_vault :: proc(vs: []model.Offer_Vault_Item) {
	for i in 0 ..< len(vs) {
		model.destroy_offer_vault_item(&vs[i])
	}
	delete(vs)
}

@(private="file")
free_prep :: proc(ps: []model.Prep_Item) {
	for i in 0 ..< len(ps) {
		model.destroy_prep_item(&ps[i])
	}
	delete(ps)
}

@(private="file")
free_resumes :: proc(rs: []model.Resume_Record) {
	for i in 0 ..< len(rs) {
		model.destroy_resume_record(&rs[i])
	}
	delete(rs)
}

@(test)
test_migration_idempotency_and_private_permissions :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	dir := fmt.tprintf("/tmp/wa-store-perm-%d", time.now()._nsec)
	path := fmt.tprintf("%s/avocado.db", dir)
	defer {
		_ = os.remove(fmt.tprintf("%s-wal", path))
		_ = os.remove(fmt.tprintf("%s-shm", path))
		_ = os.remove(path)
		_ = os.remove(dir)
	}

	s, err := open_store(path)
	testing.expect(t, db.error_ok(err))
	defer close_store(s)

	testing.expect(t, sys.path_has_private_perms(dir, true))
	testing.expect(t, sys.path_has_private_perms(path, false))

	v1, verr1 := schema_version(s.conn)
	testing.expect(t, db.error_ok(verr1))
	testing.expect_value(t, v1, CURRENT_SCHEMA_VERSION)

	testing.expect(t, db.error_ok(migrate_schema(s.conn)))
	v2, verr2 := schema_version(s.conn)
	testing.expect(t, db.error_ok(verr2))
	testing.expect_value(t, v2, CURRENT_SCHEMA_VERSION)
}

@(test)
test_multi_profile_isolation_and_delete_fts_cleanup :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s)

	pid_a, ea := create_profile(s, "Profile Alpha", "Eng Director")
	testing.expect(t, db.error_ok(ea))
	pid_b, eb := create_profile(s, "Profile Beta", "Exec Assistant")
	testing.expect(t, db.error_ok(eb))

	rid_a, era := create_role(s, pid_a, model.Role{
		company  = "Northstar Cloud",
		title    = "Director Runtime",
		fit_score = 94,
		fit_tier = .Solid_Fit,
		stage    = .Up_Next,
	})
	testing.expect(t, db.error_ok(era))

	rid_b, erb := create_role(s, pid_b, model.Role{
		company  = "Linden Studio",
		title    = "Executive Assistant",
		fit_score = 95,
		fit_tier = .Solid_Fit,
		stage    = .Up_Next,
	})
	testing.expect(t, db.error_ok(erb))

	_, enb := create_note(s, pid_b, rid_b, "UniqueBetaKeyword private note")
	testing.expect(t, db.error_ok(enb))

	roles_a, lra := list_roles(s, pid_a)
	testing.expect(t, db.error_ok(lra))
	defer free_roles(roles_a)
	testing.expect_value(t, len(roles_a), 1)
	testing.expect_value(t, roles_a[0].id, rid_a)

	cross_search, cse := search_roles(s, pid_a, model.Role_Filter{search = "UniqueBetaKeyword"})
	testing.expect(t, db.error_ok(cse))
	testing.expect_value(t, len(cross_search), 0)

	cross_notes, cne := list_notes(s, pid_a, rid_b)
	testing.expect(t, db.error_ok(cne))
	testing.expect_value(t, len(cross_notes), 0)

	stage_err := update_role_stage(s, pid_a, rid_b, .Applied)
	testing.expect_value(t, stage_err.kind, db.Error_Kind.Not_Found)

	offer_err := upsert_offer(s, pid_a, rid_b, model.Offer_Details{base_salary = 100000})
	testing.expect_value(t, offer_err.kind, db.Error_Kind.Not_Found)

	letter_err := upsert_cover_letter(s, pid_a, rid_b, "hijack", true)
	testing.expect_value(t, letter_err.kind, db.Error_Kind.Not_Found)

	_, note_err := create_note(s, pid_a, rid_b, "cross profile note")
	testing.expect_value(t, note_err.kind, db.Error_Kind.Not_Found)

	_, vault_err := create_vault_item(s, pid_a, rid_b, model.Offer_Vault_Item{title = "Sneaky", content = "x"})
	testing.expect_value(t, vault_err.kind, db.Error_Kind.Not_Found)

	testing.expect(t, db.error_ok(delete_profile(s, pid_b)))
	fts_count, _, ferr := db.query_one(int, s.conn, "SELECT COUNT(*) FROM roles_fts WHERE rowid = ?", db.arg(rid_b))
	testing.expect(t, db.error_ok(ferr))
	testing.expect_value(t, fts_count, 0)
}

@(test)
test_fts5_search_and_special_queries :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s)

	testing.expect(t, db.error_ok(seed_demo_profiles(s)))
	profiles, perr := list_profiles(s)
	testing.expect(t, db.error_ok(perr))
	defer free_profiles(profiles)
	devon_id := profiles[0].id

	r1, e1 := search_roles(s, devon_id, model.Role_Filter{search = "North"})
	testing.expect(t, db.error_ok(e1))
	defer free_roles(r1)
	testing.expect_value(t, len(r1), 2)
	testing.expect_value(t, r1[0].company, "Northstar Cloud")

	r2, e2 := search_roles(s, devon_id, model.Role_Filter{search = "scheduler"})
	testing.expect(t, db.error_ok(e2))
	defer free_roles(r2)
	testing.expect_value(t, len(r2), 1)
	testing.expect_value(t, r2[0].company, "Northstar Cloud")

	bad_queries := [4]string{`"`, "---", "C++", "C++ OR DROP TABLE roles"}
	for q in bad_queries {
		res, qe := search_roles(s, devon_id, model.Role_Filter{search = q})
		testing.expect(t, db.error_ok(qe))
		if len(res) > 0 {
			free_roles(res)
		}
	}
}

@(test)
test_privacy_defaults_and_full_crud_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	dir := fmt.tprintf("/tmp/wa-store-crud-%d", time.now()._nsec)
	path := fmt.tprintf("%s/crud.db", dir)
	defer {
		_ = os.remove(fmt.tprintf("%s-wal", path))
		_ = os.remove(fmt.tprintf("%s-shm", path))
		_ = os.remove(path)
		_ = os.remove(dir)
	}

	note_id: i64
	vault_id: i64
	devon_id: i64
	vela_id: i64

	{
		s, err := open_store(path)
		testing.expect(t, db.error_ok(err))
		defer close_store(s)

		testing.expect(t, db.error_ok(seed_demo_profiles(s)))
		testing.expect(t, db.error_ok(seed_demo_profiles(s)))

		profiles, perr := list_profiles(s)
		testing.expect(t, db.error_ok(perr))
		defer free_profiles(profiles)
		testing.expect_value(t, len(profiles), 2)
		devon_id = profiles[0].id

		roles, rerr := list_roles(s, devon_id)
		testing.expect(t, db.error_ok(rerr))
		defer free_roles(roles)
		testing.expect_value(t, len(roles), 6)

		for r in roles {
			if r.slug == "vela" {
				vela_id = r.id
			}
			rnotes, nerr := list_notes(s, devon_id, r.id)
			testing.expect(t, db.error_ok(nerr))
			for n in rnotes {
				testing.expect(t, !n.ai_learn)
			}
			free_notes(rnotes)

			rvault, verr := list_vault_items(s, devon_id, r.id)
			testing.expect(t, db.error_ok(verr))
			for v in rvault {
				testing.expect(t, !v.ai_learn)
			}
			free_vault(rvault)
		}
		testing.expect(t, vela_id > 0)

		nid, cnerr := create_note(s, devon_id, vela_id, "Fresh private thought")
		testing.expect(t, db.error_ok(cnerr))
		note_id = nid
		testing.expect(t, db.error_ok(update_note_body(s, devon_id, note_id, "Updated private thought")))

		notes_check, _ := list_notes(s, devon_id, vela_id)
		for n in notes_check {
			if n.id == note_id {
				testing.expect(t, !n.ai_learn)
				testing.expect_value(t, n.body, "Updated private thought")
			}
		}
		free_notes(notes_check)

		testing.expect(t, db.error_ok(set_note_ai_learn(s, devon_id, note_id, true)))

		vid, cverr := create_vault_item(s, devon_id, vela_id, model.Offer_Vault_Item{
			kind     = .Text,
			title    = "Equity FAQ",
			category = "Equity breakdown",
			meta     = "Pasted text",
			content  = "10-year exercise window confirmed",
			ai_learn = true,
		})
		testing.expect(t, db.error_ok(cverr))
		vault_id = vid

		vault_check, _ := list_vault_items(s, devon_id, vela_id)
		for v in vault_check {
			if v.id == vault_id {
				testing.expect(t, !v.ai_learn)
			}
		}
		free_vault(vault_check)
		testing.expect(t, db.error_ok(set_vault_item_ai_learn(s, devon_id, vault_id, true)))

		testing.expect(t, db.error_ok(upsert_offer(s, devon_id, vela_id, model.Offer_Details{
			base_salary  = 305000,
			annual_bonus = 35000,
			sign_on      = 25000,
			equity       = "0.20%",
			deadline     = "Monday, May 18",
			benefits     = "Full health",
			notes        = "Negotiated up",
		})))

		testing.expect(t, db.error_ok(upsert_cover_letter(s, devon_id, vela_id, "Tailored draft", true)))
		testing.expect(t, db.error_ok(upsert_primary_resume(s, devon_id, .Paste, "~/Documents/New.pdf", "Pasted resume text")))
		testing.expect(t, db.error_ok(set_role_feedback(s, devon_id, vela_id, .Like, "Strong platform fit")))

		preps, _ := list_prep_items(s, devon_id, vela_id)
		testing.expect(t, len(preps) > 0)
		testing.expect(t, db.error_ok(update_prep_notes(s, devon_id, preps[0].id, "Great example ready")))
		testing.expect(t, db.error_ok(toggle_prep_done(s, devon_id, preps[len(preps) - 1].id, true)))
		free_prep(preps)

		def_st, dserr := load_settings(s)
		testing.expect(t, db.error_ok(dserr))
		testing.expect(t, !def_st.cap_60hz)
		testing.expect_value(t, def_st.desk_vibe, model.Desk_Vibe.Sunshine)
		model.destroy_settings(&def_st)

		st := model.App_Settings{
			dark_theme         = true,
			desk_vibe          = .Quiet_Linen,
			reduced_motion     = true,
			cap_60hz           = true,
			active_profile_id  = devon_id,
			open_resume_folder = false,
			quote_collapsed    = true,
			vault_mode         = "1password",
			ai_engine          = "api-anthropic",
		}
		testing.expect(t, db.error_ok(save_settings(s, st)))
	}

	{
		s2, err2 := open_store(path)
		testing.expect(t, db.error_ok(err2))
		defer close_store(s2)

		notes2, _ := list_notes(s2, devon_id, vela_id)
		defer free_notes(notes2)
		found_n := false
		for n in notes2 {
			if n.id == note_id {
				found_n = true
				testing.expect(t, n.ai_learn)
			}
		}
		testing.expect(t, found_n)

		vault2, _ := list_vault_items(s2, devon_id, vela_id)
		defer free_vault(vault2)
		found_v := false
		for v in vault2 {
			if v.id == vault_id {
				found_v = true
				testing.expect(t, v.ai_learn)
			}
		}
		testing.expect(t, found_v)

		off, has_off, oerr := get_offer(s2, devon_id, vela_id)
		testing.expect(t, db.error_ok(oerr) && has_off)
		defer model.destroy_offer_details(&off)
		testing.expect_value(t, off.base_salary, i64(305000))
		testing.expect_value(t, off.sign_on, i64(25000))

		cl, has_cl, cerr := get_cover_letter(s2, devon_id, vela_id)
		testing.expect(t, db.error_ok(cerr) && has_cl)
		defer model.destroy_cover_letter(&cl)
		testing.expect_value(t, cl.body, "Tailored draft")
		testing.expect(t, cl.saved)

		res, has_res, rerr := get_primary_resume(s2, devon_id)
		testing.expect(t, db.error_ok(rerr) && has_res)
		defer model.destroy_resume_record(&res)
		testing.expect_value(t, res.mode, model.Resume_Mode.Paste)
		testing.expect_value(t, res.body_text, "Pasted resume text")

		all_res, arerr := list_resumes(s2, devon_id)
		testing.expect(t, db.error_ok(arerr))
		defer free_resumes(all_res)
		testing.expect_value(t, len(all_res), 1)

		st2, serr := load_settings(s2)
		testing.expect(t, db.error_ok(serr))
		defer model.destroy_settings(&st2)
		testing.expect(t, st2.dark_theme)
		testing.expect_value(t, st2.desk_vibe, model.Desk_Vibe.Quiet_Linen)
		testing.expect(t, st2.reduced_motion)

		testing.expect(t, db.error_ok(save_setting(s2, "desk_vibe", "unknown_vibe_value")))
		st3, serr3 := load_settings(s2)
		testing.expect(t, db.error_ok(serr3))
		testing.expect_value(t, st3.desk_vibe, model.Desk_Vibe.Sunshine)
		model.destroy_settings(&st3)
		testing.expect(t, st2.cap_60hz)
		testing.expect_value(t, st2.active_profile_id, devon_id)
		testing.expect(t, !st2.open_resume_folder)
		testing.expect(t, st2.quote_collapsed)
		testing.expect_value(t, st2.vault_mode, "1password")
		testing.expect_value(t, st2.ai_engine, "api-anthropic")

		testing.expect(t, db.error_ok(delete_note(s2, devon_id, note_id)))
		testing.expect(t, db.error_ok(delete_vault_item(s2, devon_id, vault_id)))

		cl_ids, cl_err := list_cover_letter_role_ids(s2, devon_id)
		testing.expect(t, db.error_ok(cl_err))
		defer delete(cl_ids)
		testing.expect(t, len(cl_ids) >= 1)

		sums, sum_err := list_offer_summaries(s2, devon_id)
		testing.expect(t, db.error_ok(sum_err))
		defer {
			for i in 0 ..< len(sums) {
				model.destroy_offer_summary(&sums[i])
			}
			delete(sums)
		}
		testing.expect_value(t, len(sums), 1)
		testing.expect_value(t, sums[0].role_id, vela_id)
		testing.expect_value(t, sums[0].base_salary, i64(305000))
		testing.expect_value(t, sums[0].vault_total, 2)
		testing.expect_value(t, sums[0].vault_shared, 0)
	}
}

@(test)
test_v6_profile_search_prefs_taste_sync_and_snapshot_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer close_store(s)

	pid, perr := create_profile(s, "Taylor Morgan", "VP Eng")
	testing.expect(t, db.error_ok(perr))

	testing.expect(t, db.error_ok(update_profile_search_prefs(s, pid, "Director of Engineering", "Remote (US East)", "$260k+")))
	testing.expect(t, db.error_ok(set_profile_base_cover_letter_path(s, pid, "~/Documents/BaseCoverLetter.pdf")))

	profs, lerr := list_profiles(s)
	testing.expect(t, db.error_ok(lerr) && len(profs) == 1)
	testing.expect_value(t, profs[0].target_role, "Director of Engineering")
	testing.expect_value(t, profs[0].target_location, "Remote (US East)")
	testing.expect_value(t, profs[0].target_min_comp, "$260k+")
	testing.expect_value(t, profs[0].base_cover_letter_path, "~/Documents/BaseCoverLetter.pdf")
	model.destroy_profile(&profs[0])
	delete(profs)

	taste, has_taste, terr := get_profile_taste(s, pid)
	testing.expect(t, db.error_ok(terr) && has_taste)
	defer model.destroy_profile_taste(&taste)
	testing.expect_value(t, taste.target_titles, "Director of Engineering")
	testing.expect_value(t, taste.preferred_work_mode, model.Work_Mode.Remote)
	testing.expect_value(t, taste.min_comp_k, 260)

	snap, serr := export_profile_snapshot(s, pid)
	testing.expect(t, db.error_ok(serr))
	defer model.destroy_workspace_snapshot(&snap)
	testing.expect_value(t, snap.schema_version, 6)
	testing.expect_value(t, snap.profile.target_role, "Director of Engineering")
	testing.expect_value(t, snap.profile.target_location, "Remote (US East)")
	testing.expect_value(t, snap.profile.target_min_comp, "$260k+")
	testing.expect_value(t, snap.profile.base_cover_letter_path, "~/Documents/BaseCoverLetter.pdf")

	pid2, p2err := create_profile(s, "Import Dest", "")
	testing.expect(t, db.error_ok(p2err))
	_, _, ierr := import_profile_snapshot(s, pid2, snap)
	testing.expect(t, db.error_ok(ierr))

	profs2, lerr2 := list_profiles(s)
	testing.expect(t, db.error_ok(lerr2) && len(profs2) == 2)
	defer {
		for i in 0 ..< len(profs2) { model.destroy_profile(&profs2[i]) }
		delete(profs2)
	}
	testing.expect_value(t, profs2[1].target_role, "Director of Engineering")
	testing.expect_value(t, profs2[1].target_location, "Remote (US East)")
	testing.expect_value(t, profs2[1].target_min_comp, "$260k+")
	testing.expect_value(t, profs2[1].base_cover_letter_path, "~/Documents/BaseCoverLetter.pdf")
}
