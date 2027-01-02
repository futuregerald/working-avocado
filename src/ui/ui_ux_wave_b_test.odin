package wa_ui

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import jatelo "jatelo:."
import "jatelo:db"
import "jatelo:ui"
import "../ai"
import "../model"
import "../sec"
import store "../store"
import wa_sync "../sync"
import "../sys"

@(private="file")
@(thread_local)
tl_wave_b_state: ^App_State

@(private="file")
wave_b_test_view :: proc() -> ui.Node {
	return workbench_view(tl_wave_b_state)
}

@(private="file")
wave_b_advance :: proc(ta: ^jatelo.Test_App, frames := 4) {
	for _ in 0 ..< frames {
		jatelo.test_app_advance_ms(ta, 16)
	}
}

@(test)
test_undo_toast_all_seven_deletes :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock)
	defer sys.mock_platform_destroy(&mock)

	ms: sec.Mock_Secret_Store
	sec.mock_secret_store_init(&ms)
	defer sec.mock_secret_store_destroy(&ms)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock), false, context.allocator, sec.mock_secret_store_as_store(&ms))
	defer app_state_destroy(&st)
	st.settings.reduced_motion = true
	tl_wave_b_state = &st
	defer tl_wave_b_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = resolve_app_tokens(false, .Sunshine),
		view   = wave_b_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)
	ta.bundle.anim.reduced_motion = true

	prof, pok := active_profile(&st)
	testing.expect(t, pok)
	role, rok := selected_role(&st)
	testing.expect(t, rok)

	nid, nerr := store.create_note(s, prof.id, role.id, "Undoable canary note body", true)
	testing.expect(t, db.error_ok(nerr))
	app_state_reload_selected_role_details(&st)
	st.detail_tab = .Notes
	wave_b_advance(&ta)

	testing.expect(t, jatelo.test_app_click(&ta, fmt.tprintf("note-del-%d", nid)))
	wave_b_advance(&ta)
	testing.expect(t, st.undo.active && st.undo.kind == .Note)
	testing.expect(t, jatelo.test_app_click(&ta, "toast-undo-btn"))
	wave_b_advance(&ta)
	found_note := false
	for n in st.notes {
		if n.body == "Undoable canary note body" && n.ai_learn {
			found_note = true
			break
		}
	}
	testing.expect(t, found_note)

	testing.expect(t, db.error_ok(store.upsert_offer(s, prof.id, role.id, model.Offer_Details{base_salary = 280000})))
	vid, vok, _ := app_state_add_offer_vault_item(&st, prof.id, role.id, model.Offer_Vault_Item{
		kind     = .Text,
		title    = "Undoable Vault Memo",
		category = "Equity",
		meta     = "Pasted excerpt · 3 words",
		content  = "Vesting schedule details",
		ai_learn = false,
	})
	testing.expect(t, vok)
	testing.expect(t, db.error_ok(store.set_vault_item_ai_learn(s, prof.id, vid, true)))
	app_state_reload_roles(&st)
	st.detail_tab = .Offer
	wave_b_advance(&ta)

	testing.expect(t, jatelo.test_app_click(&ta, fmt.tprintf("vault-del-%d", vid)))
	wave_b_advance(&ta)
	testing.expect(t, st.undo.active && st.undo.kind == .Vault_Item)
	testing.expect(t, jatelo.test_app_click(&ta, "toast-undo-btn"))
	wave_b_advance(&ta)
	found_vault := false
	for v in st.vault_items {
		if v.title == "Undoable Vault Memo" && v.ai_learn && v.content == "Vesting schedule details" {
			found_vault = true
			break
		}
	}
	testing.expect(t, found_vault)

	testing.expect(t, db.error_ok(store.set_cover_letter_file_path(s, prof.id, role.id, "/tmp/role-letter.pdf")))
	app_state_reload_selected_role_details(&st)
	st.detail_tab = .Resume_Letter
	wave_b_advance(&ta)
	testing.expect(t, jatelo.test_app_click(&ta, "letter-remove-file-btn"))
	wave_b_advance(&ta)
	testing.expect(t, st.undo.active && st.undo.kind == .Cover_Letter_File)
	testing.expect_value(t, st.cover_letter.file_path, "")
	testing.expect(t, jatelo.test_app_click(&ta, "toast-undo-btn"))
	wave_b_advance(&ta)
	testing.expect_value(t, st.cover_letter.file_path, "/tmp/role-letter.pdf")

	testing.expect(t, db.error_ok(store.set_profile_base_cover_letter_path(s, prof.id, "/tmp/base-letter.pdf")))
	set_owned_str(&prof.base_cover_letter_path, "/tmp/base-letter.pdf", st.allocator)
	app_state_clear_base_cover_letter(&st)
	wave_b_advance(&ta)
	testing.expect(t, st.undo.active && st.undo.kind == .Base_Cover_Letter)
	testing.expect(t, jatelo.test_app_click(&ta, "toast-undo-btn"))
	wave_b_advance(&ta)
	prof2, _ := active_profile(&st)
	testing.expect_value(t, prof2.base_cover_letter_path, "/tmp/base-letter.pdf")

	bl_id, _, bl_err := store.upsert_blocklist_rule(s, prof.id, model.Blocklist_Rule{scope = .Company, pattern = "*StaffingCo*", enabled = true})
	testing.expect(t, db.error_ok(bl_err))
	testing.expect(t, db.error_ok(store.set_blocklist_rule_enabled(s, prof.id, bl_id, false)))
	app_state_reload_roles(&st)
	testing.expect(t, app_state_delete_blocklist_rule(&st, bl_id))
	wave_b_advance(&ta)
	testing.expect(t, st.undo.active && st.undo.kind == .Blocklist_Rule)
	testing.expect(t, jatelo.test_app_click(&ta, "toast-undo-btn"))
	wave_b_advance(&ta)
	found_bl := false
	for br in st.blocklist_rules {
		if br.pattern == "*StaffingCo*" && !br.enabled {
			found_bl = true
			break
		}
	}
	testing.expect(t, found_bl)

	src_id, _, src_err := store.upsert_job_source(s, prof.id, model.Job_Source{kind = .Ashby, slug_or_url = "undo-board", label = "Undo Board", enabled = true})
	testing.expect(t, db.error_ok(src_err))
	testing.expect(t, db.error_ok(store.set_job_source_enabled(s, prof.id, src_id, false)))
	app_state_reload_roles(&st)
	app_state_open_find_roles_modal(&st, 2)
	wave_b_advance(&ta)
	testing.expect(t, jatelo.test_app_click(&ta, fmt.tprintf("find-src-del-%d", src_id)))
	wave_b_advance(&ta)
	testing.expect(t, st.find_roles_modal_open)
	testing.expect(t, st.undo.active && st.undo.kind == .Job_Source)
	testing.expect(t, jatelo.test_app_click(&ta, "toast-undo-btn"))
	wave_b_advance(&ta)
	testing.expect(t, st.find_roles_modal_open)
	st.find_roles_modal_open = false
	wave_b_advance(&ta)
	found_src := false
	for js in st.job_sources {
		if js.slug_or_url == "undo-board" && !js.enabled {
			found_src = true
			break
		}
	}
	testing.expect(t, found_src)

	sc_id, sc_err := store.upsert_schedule(s, prof.id, model.Hunt_Schedule{
		name                = "Undoable Hunt",
		cadence             = .Weekdays,
		run_hour            = 8,
		run_minute          = 30,
		timezone_offset_min = -240,
		enabled             = true,
		next_run_at         = 1800000000,
	})
	testing.expect(t, db.error_ok(sc_err))
	app_state_reload_schedules(&st)
	st.view = .Trends
	wave_b_advance(&ta)
	testing.expect(t, jatelo.test_app_click(&ta, fmt.tprintf("sched-del-%d", sc_id)))
	wave_b_advance(&ta)
	testing.expect(t, st.undo.active && st.undo.kind == .Schedule)
	testing.expect(t, jatelo.test_app_click(&ta, "toast-undo-btn"))
	wave_b_advance(&ta)
	found_sc := false
	for sc in st.schedules {
		if sc.name == "Undoable Hunt" && sc.timezone_offset_min == -240 {
			found_sc = true
			break
		}
	}
	testing.expect(t, found_sc)

	set_owned_str(&st.settings.provider_mode, "direct", st.allocator)
	set_owned_str(&st.settings.ai_engine, "OpenAI", st.allocator)
	acct := ai.provider_keychain_account(app_state_active_provider(&st))
	testing.expect_value(t, st.secrets.set(st.secrets.user, sec.SERVICE_NAME, acct, "sk-test-undo-key-999"), sec.Sec_Error.None)
	app_state_refresh_saved_key_status(&st)
	testing.expect(t, st.settings_has_saved_key)

	st.settings_modal_open = true
	wave_b_advance(&ta)
	ok_clr, _ := app_state_clear_api_key(&st)
	testing.expect(t, ok_clr)
	wave_b_advance(&ta)
	testing.expect(t, st.settings_modal_open)
	testing.expect(t, st.undo.active && st.undo.kind == .API_Key)
	testing.expect(t, !st.settings_has_saved_key)
	testing.expect(t, jatelo.test_app_click(&ta, "toast-undo-btn"))
	wave_b_advance(&ta)
	testing.expect(t, st.settings_modal_open)
	testing.expect(t, st.settings_has_saved_key)
	testing.expect(t, !st.undo.active)
	testing.expect_value(t, len(st.undo.api_key_secret), 0)
	got_key, gerr := st.secrets.get(st.secrets.user, sec.SERVICE_NAME, acct, context.temp_allocator)
	testing.expect_value(t, gerr, sec.Sec_Error.None)
	testing.expect_value(t, got_key, "sk-test-undo-key-999")
	close_settings_modal(&st)
	wave_b_advance(&ta)

	orig_del := st.secrets.del
	st.secrets.del = proc(user: rawptr, service: string, account: string) -> sec.Sec_Error {
		_ = user; _ = service; _ = account
		return .Access_Denied
	}
	ok_fail, _ := app_state_clear_api_key(&st)
	st.secrets.del = orig_del
	testing.expect(t, !ok_fail)
	testing.expect(t, !st.undo.active)
	testing.expect_value(t, len(st.undo.api_key_secret), 0)
	testing.expect(t, st.settings_has_saved_key)

	ok_clr2, _ := app_state_clear_api_key(&st)
	testing.expect(t, ok_clr2)
	wave_b_advance(&ta, 2)
	testing.expect(t, st.undo.active)
	jatelo.test_app_advance_ms(&ta, 6_200)
	wave_b_advance(&ta, 2)
	testing.expect(t, !st.toast_visible)
	testing.expect(t, !st.undo.active)
	testing.expect_value(t, len(st.undo.api_key_secret), 0)

	testing.expect_value(t, st.secrets.set(st.secrets.user, sec.SERVICE_NAME, acct, "sk-test-close-wipe"), sec.Sec_Error.None)
	ok_clr3, _ := app_state_clear_api_key(&st)
	testing.expect(t, ok_clr3 && st.undo.active)
	close_settings_modal(&st)
	testing.expect(t, !st.undo.active)
	testing.expect_value(t, len(st.undo.api_key_secret), 0)

	testing.expect_value(t, st.secrets.set(st.secrets.user, sec.SERVICE_NAME, acct, "sk-test-prof-wipe"), sec.Sec_Error.None)
	ok_clr4, _ := app_state_clear_api_key(&st)
	testing.expect(t, ok_clr4 && st.undo.active)
	if len(st.profiles) >= 2 {
		app_state_select_profile(&st, st.profiles[1].id)
		testing.expect(t, !st.undo.active)
		testing.expect_value(t, len(st.undo.api_key_secret), 0)
	}
}

@(test)
test_backup_restore_preview_confirm_and_cancel :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	tmp_dir := fmt.tprintf("/tmp/wa-wave-b-restore-%d", os.get_pid())
	_ = os.make_directory(tmp_dir)
	defer {
		if entries, rerr := os.read_all_directory_by_path(tmp_dir, context.temp_allocator); rerr == nil {
			for fi in entries {
				_ = os.remove(fi.fullpath)
			}
		}
		_ = os.remove(tmp_dir)
	}

	ms: sec.Mock_Secret_Store
	sec.mock_secret_store_init(&ms)
	defer sec.mock_secret_store_destroy(&ms)
	sec_store := sec.mock_secret_store_as_store(&ms)

	s_src, err_src := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err_src))
	defer store.close_store(s_src)
	pid_src, perr := store.create_profile(s_src, "Backup Owner", "Staff Eng")
	testing.expect(t, db.error_ok(perr))
	rid1, _ := store.create_role(s_src, pid_src, model.Role{company = "ExistingCo", title = "Director", apply_url = "https://example.com/exist"})
	_, _ = store.create_role(s_src, pid_src, model.Role{company = "FreshCo", title = "VP Eng", apply_url = "https://example.com/fresh"})
	_, _ = store.create_note(s_src, pid_src, rid1, "Backup note", true)

	snap_src, serr := store.export_profile_snapshot(s_src, pid_src, context.allocator)
	testing.expect(t, db.error_ok(serr))
	defer model.destroy_workspace_snapshot(&snap_src, context.allocator)

	master_c: sec.Cipher
	testing.expect_value(t, sec.cipher_init_or_create(&master_c, sec_store), sec.Sec_Error.None)
	defer sec.cipher_destroy(&master_c)

	kc_path, kc_err, kc_ok := wa_sync.write_encrypted_backup_to_folder(tmp_dir, "kc-test", "20270101", snap_src, &master_c, "", context.allocator)
	defer if len(kc_path) > 0 { delete(kc_path) }
	defer if len(kc_err) > 0 { delete(kc_err) }
	testing.expect(t, kc_ok)

	pass_path, pass_err, pass_ok := wa_sync.write_encrypted_backup_to_folder(tmp_dir, "pass-test", "20270101", snap_src, nil, "correct-horse-battery", context.allocator)
	defer if len(pass_path) > 0 { delete(pass_path) }
	defer if len(pass_err) > 0 { delete(pass_err) }
	testing.expect(t, pass_ok)

	s_dst, err_dst := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err_dst))
	defer store.close_store(s_dst)
	pid_dst, _ := store.create_profile(s_dst, "Target Owner", "Staff Eng")
	_, _ = store.create_role(s_dst, pid_dst, model.Role{company = "ExistingCo", title = "Director", apply_url = "https://example.com/exist"})

	mock: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock)
	defer sys.mock_platform_destroy(&mock)

	st: App_State
	app_state_init(&st, s_dst, sys.mock_platform_ops(&mock), false, context.allocator, sec_store)
	defer app_state_destroy(&st)
	st.settings.reduced_motion = true
	tl_wave_b_state = &st
	defer tl_wave_b_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = resolve_app_tokens(false, .Sunshine),
		view   = wave_b_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)
	ta.bundle.anim.reduced_motion = true

	testing.expect(t, !store.is_encrypted(s_dst))
	testing.expect(t, app_state_stage_restore_preview(&st, kc_path))
	testing.expect(t, !store.is_encrypted(s_dst))
	testing.expect(t, st.pending_restore_preview.active)
	testing.expect_value(t, st.pending_restore_preview.roles_to_add, 1)
	testing.expect_value(t, st.pending_restore_preview.roles_existing, 1)
	testing.expect_value(t, len(st.roles), 1)

	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "Ready to restore backup")
	jatelo.test_app_expect_text(t, &ta, "Adds 1 new role · Keeps 1 existing role")

	app_state_cancel_staged_restore(&st)
	testing.expect(t, !st.pending_restore_preview.active)
	testing.expect_value(t, len(st.roles), 1)

	st.settings_under_hood_open = false
	testing.expect(t, !app_state_stage_restore_preview(&st, pass_path))
	testing.expect_value(t, st.pending_restore_backup_path, pass_path)
	wave_b_advance(&ta)
	_, has_inline_pass := jatelo.test_app_find_by_key(&ta, "settings-backup-pass-input")
	testing.expect(t, has_inline_pass)

	set_owned_str(&st.settings_backup_passphrase_draft, "wrong-passphrase", st.allocator)
	testing.expect(t, !app_state_stage_restore_preview(&st, pass_path))
	testing.expect(t, !st.pending_restore_preview.active)
	testing.expect_value(t, st.pending_restore_backup_path, pass_path)
	testing.expect_value(t, len(st.settings_backup_passphrase_draft), 0)

	set_owned_str(&st.settings_backup_passphrase_draft, "correct-horse-battery", st.allocator)
	testing.expect(t, app_state_stage_restore_preview(&st, pass_path))
	testing.expect(t, st.pending_restore_preview.active)
	testing.expect_value(t, st.pending_restore_preview.roles_to_add, 1)
	testing.expect_value(t, st.pending_restore_preview.roles_existing, 1)

	testing.expect(t, app_state_confirm_staged_restore(&st))
	testing.expect(t, !st.pending_restore_preview.active)
	testing.expect_value(t, len(st.roles), 2)
}

@(test)
test_schedule_local_presets_and_stepper :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock)
	defer sys.mock_platform_destroy(&mock)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock), false)
	defer app_state_destroy(&st)
	st.settings.reduced_motion = true
	st.sched_tz_offset_min = -240
	set_owned_str(&st.sched_tz_label, "EDT", st.allocator)
	st.view = .Trends
	tl_wave_b_state = &st
	defer tl_wave_b_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = resolve_app_tokens(false, .Sunshine),
		view   = wave_b_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)
	ta.bundle.anim.reduced_motion = true

	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "Local time (EDT)")
	jatelo.test_app_expect_text(t, &ta, "Next run:")

	testing.expect(t, jatelo.test_app_click(&ta, "sched-preset-daily"))
	wave_b_advance(&ta)
	testing.expect_value(t, st.sched_cadence_draft, model.Schedule_Cadence.Daily)
	testing.expect_value(t, st.sched_hour_draft, 9)
	testing.expect_value(t, st.sched_minute_draft, 0)

	testing.expect(t, jatelo.test_app_click(&ta, "sched-preset-6h"))
	wave_b_advance(&ta)
	testing.expect_value(t, st.sched_cadence_draft, model.Schedule_Cadence.Interval_Hours)
	testing.expect_value(t, st.sched_interval_draft, 6)

	testing.expect(t, jatelo.test_app_click(&ta, "sched-preset-weekdays"))
	wave_b_advance(&ta)
	testing.expect_value(t, st.sched_cadence_draft, model.Schedule_Cadence.Weekdays)
	testing.expect_value(t, st.sched_hour_draft, 8)
	testing.expect_value(t, st.sched_minute_draft, 30)

	st.sched_hour_draft = 0
	st.sched_minute_draft = 0
	wave_b_advance(&ta)
	testing.expect(t, jatelo.test_app_click(&ta, "sched-hour-dec"))
	wave_b_advance(&ta)
	testing.expect_value(t, st.sched_hour_draft, 23)

	testing.expect(t, jatelo.test_app_click(&ta, "sched-min-dec"))
	wave_b_advance(&ta)
	testing.expect_value(t, st.sched_minute_draft, 45)

	testing.expect(t, jatelo.test_app_click(&ta, "sched-create-btn"))
	wave_b_advance(&ta)
	testing.expect(t, len(st.schedules) >= 1)
	saved := st.schedules[len(st.schedules) - 1]
	testing.expect_value(t, saved.timezone_offset_min, -240)
	testing.expect(t, saved.next_run_at > 0)
	jatelo.test_app_expect_text(t, &ta, "11:45 PM EDT")
}

@(test)
test_onboarding_progress_home_collapse_and_readiness :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	pid, perr := store.create_profile(s, "Alex Kim", "")
	testing.expect(t, db.error_ok(perr))

	mock: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock)
	defer sys.mock_platform_destroy(&mock)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock), false)
	defer app_state_destroy(&st)
	st.settings.reduced_motion = true
	st.view = .Home
	tl_wave_b_state = &st
	defer tl_wave_b_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = resolve_app_tokens(false, .Sunshine),
		view   = wave_b_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)
	ta.bundle.anim.reduced_motion = true

	c0, tot0, ns0 := compute_onboarding_progress(&st)
	testing.expect_value(t, c0, 1)
	testing.expect_value(t, tot0, 4)
	testing.expect_value(t, ns0, 1)

	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "1 of 4 ready — Local desk created")

	testing.expect(t, jatelo.test_app_click(&ta, "gs-chip-remote"))
	testing.expect(t, jatelo.test_app_click(&ta, "gs-chip-260k"))
	wave_b_advance(&ta)
	testing.expect_value(t, st.gs_target_location_draft, "Remote")
	testing.expect_value(t, st.gs_target_min_comp_draft, "$260k+")

	set_owned_str(&st.gs_target_role_draft, "Engineering Director", st.allocator)
	testing.expect(t, app_state_save_target_role(&st))
	c1, _, ns1 := compute_onboarding_progress(&st)
	testing.expect_value(t, c1, 2)
	testing.expect_value(t, ns1, 2)

	testing.expect(t, db.error_ok(store.upsert_primary_resume(s, pid, .Paste, "", "Distributed systems leadership")))
	rid, rerr := store.create_role(s, pid, model.Role{
		company         = "RibbonCo",
		title           = "Director of Platform",
		full_jd_mandate = "Own core platform",
		stage           = .Up_Next,
	})
	testing.expect(t, db.error_ok(rerr))
	app_state_reload_roles(&st)
	app_state_select_role(&st, rid)

	c2, _, ns2 := compute_onboarding_progress(&st)
	testing.expect_value(t, c2, 4)
	testing.expect_value(t, ns2, 0)

	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "4 of 4 ready")
	jatelo.test_app_expect_text(t, &ta, "Desk setup ready")
	jatelo.test_app_expect_text(t, &ta, "Edit desk setup")
	testing.expect(t, !jatelo.test_app_has_text(&ta, "4 of 4 ready — Local desk created"))

	testing.expect(t, jatelo.test_app_click(&ta, "home-setup-expand-btn"))
	wave_b_advance(&ta)
	testing.expect(t, st.home_setup_expanded)
	jatelo.test_app_expect_text(t, &ta, "Hide desk setup")
	jatelo.test_app_expect_text(t, &ta, "Save Target Role")

	role, rok := selected_role(&st)
	testing.expect(t, rok)
	ready := compute_role_readiness(&st, role)
	testing.expect(t, ready[0])
	testing.expect(t, ready[1])
	testing.expect(t, !ready[2])
	testing.expect(t, !ready[3])
	testing.expect(t, !ready[4])
}

@(test)
test_empty_states_and_smart_default_chips :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	_, perr := store.create_profile(s, "Sam Lee", "")
	testing.expect(t, db.error_ok(perr))

	mock: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock)
	defer sys.mock_platform_destroy(&mock)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock), false)
	defer app_state_destroy(&st)
	st.settings.reduced_motion = true
	tl_wave_b_state = &st
	defer tl_wave_b_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = resolve_app_tokens(false, .Sunshine),
		view   = wave_b_test_view,
	}, viewport = {1440, 1400}))
	defer jatelo.test_app_destroy(&ta)
	ta.bundle.anim.reduced_motion = true

	st.view = .Offers
	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "Browse roles")

	st.view = .Resumes
	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "Add your first role")

	st.view = .Kanban
	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "Use ← / → arrows on cards")

	st.view = .Trends
	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "All checked postings look active")

	app_state_open_add_role_modal(&st)
	wave_b_advance(&ta)
	testing.expect(t, !app_state_save_add_role_modal(&st))
	testing.expect(t, st.add_role_modal_open)
	testing.expect(t, len(st.add_role_company_err) > 0)
	testing.expect(t, len(st.add_role_title_err) > 0)
	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "Company name is required")
	jatelo.test_app_expect_text(t, &ta, "Role title is required")
	app_state_close_add_role_modal(&st)

	app_state_open_find_roles_modal(&st, 1)
	wave_b_advance(&ta)
	testing.expect(t, jatelo.test_app_click(&ta, "blocklist-chip-staffing"))
	wave_b_advance(&ta)
	testing.expect_value(t, st.blocklist_pattern_draft, "*staffing*")
	st.find_roles_modal_open = false

	prof, _ := active_profile(&st)
	rid, _ := store.create_role(s, prof.id, model.Role{company = "FilterCo", title = "Staff Eng", work_mode = .Remote, stage = .Up_Next})
	_ = store.upsert_offer(s, prof.id, rid, model.Offer_Details{base_salary = 240000})
	app_state_reload_roles(&st)
	app_state_select_role(&st, rid)
	st.view = .Workbench
	st.filter_popover_open = true
	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "Show 1 role")
	st.filter_popover_open = false

	st.detail_tab = .Prep
	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "No interview questions yet")

	st.detail_tab = .Offer
	st.vault_paste_open = true
	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "No offer documents stored yet")
	testing.expect(t, jatelo.test_app_click(&ta, "vault-cat-chip-equity"))
	wave_b_advance(&ta)
	testing.expect_value(t, st.vault_category_draft, "Equity")
}

@(test)
test_offer_cutting_board_and_unit_parity :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	pid, _ := store.create_profile(s, "Offer Owner", "")
	testing.expect(t, db.error_ok(store.update_profile_search_prefs(s, pid, "Director", "Remote", "$260k+")))

	r1, _ := store.create_role(s, pid, model.Role{company = "AlphaCloud", title = "Director", work_mode = .Remote, stage = .Offer, fit_score = 92})
	r2, _ := store.create_role(s, pid, model.Role{company = "BetaSystems", title = "VP Eng", work_mode = .Hybrid, stage = .Offer, fit_score = 88})
	r3, _ := store.create_role(s, pid, model.Role{company = "GammaData", title = "Principal Eng", work_mode = .Remote, stage = .Offer, fit_score = 85})
	r4, _ := store.create_role(s, pid, model.Role{company = "DeltaInfra", title = "Head of Platform", work_mode = .Onsite, stage = .Offer, fit_score = 84})
	testing.expect(t, db.error_ok(store.upsert_offer(s, pid, r1, model.Offer_Details{
		base_salary  = 250_000,
		annual_bonus = 30_000,
		sign_on      = 25_000,
		equity       = "$400k",
		benefits     = "Unlimited PTO",
	})))
	testing.expect(t, db.error_ok(store.upsert_offer(s, pid, r2, model.Offer_Details{
		base_salary  = 210_000,
		annual_bonus = 20_000,
		sign_on      = 10_000,
		equity       = "Cash-focused",
		benefits     = "4 weeks PTO",
	})))
	testing.expect(t, db.error_ok(store.upsert_offer(s, pid, r3, model.Offer_Details{
		base_salary  = 230_000,
		annual_bonus = 15_000,
		sign_on      = 0,
		equity       = "",
		benefits     = "3 weeks PTO",
	})))
	testing.expect(t, db.error_ok(store.upsert_offer(s, pid, r4, model.Offer_Details{
		base_salary  = 240_000,
		annual_bonus = 20_000,
		sign_on      = 15_000,
		equity       = "0.18% (~$110k/yr est.)",
		benefits     = "4 weeks PTO",
	})))

	mock: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock)
	defer sys.mock_platform_destroy(&mock)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock), false)
	defer app_state_destroy(&st)
	st.settings.reduced_motion = true
	app_state_select_role(&st, r1)
	st.view = .Workbench
	st.detail_tab = .Offer
	tl_wave_b_state = &st
	defer tl_wave_b_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = resolve_app_tokens(false, .Sunshine),
		view   = wave_b_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)
	ta.bundle.anim.reduced_motion = true

	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "Base · /yr ($)")
	jatelo.test_app_expect_text(t, &ta, "Bonus · /yr ($)")
	jatelo.test_app_expect_text(t, &ta, "Sign-on · One-time ($)")
	jatelo.test_app_expect_text(t, &ta, "Equity · 4-yr grant")
	jatelo.test_app_expect_text(t, &ta, "Annualized: $100,000/yr (÷4)")

	app_state_select_role(&st, r4)
	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "Annualized: $110,000/yr")
	app_state_select_role(&st, r1)

	st.view = .Offers
	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "Offer Cutting Board")
	jatelo.test_app_expect_text(t, &ta, "AlphaCloud")
	jatelo.test_app_expect_text(t, &ta, "BetaSystems")
	jatelo.test_app_expect_text(t, &ta, "$100,000/yr")
	jatelo.test_app_expect_text(t, &ta, "Unparsed")
	jatelo.test_app_expect_text(t, &ta, "—")
	jatelo.test_app_expect_text(t, &ta, "+$120k vs. target")
	jatelo.test_app_expect_text(t, &ta, "-$30k vs. target")

	ta_narrow: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta_narrow, jatelo.App{
		title  = "Working Avocado",
		tokens = resolve_app_tokens(false, .Sunshine),
		view   = wave_b_test_view,
	}, viewport = {1024, 720}))
	defer jatelo.test_app_destroy(&ta_narrow)
	ta_narrow.bundle.anim.reduced_motion = true
	wave_b_advance(&ta_narrow)
	jatelo.test_app_expect_text(t, &ta_narrow, "Offer Cutting Board")
	hs_id, hs_ok := jatelo.test_app_find_by_key(&ta_narrow, "offer-cutting-board-hscroll")
	testing.expect(t, hs_ok)
	hs_rect, hs_rok := jatelo.test_app_rect_for_id(&ta_narrow, hs_id)
	testing.expect(t, hs_rok && hs_rect.h > 120)
}

@(test)
test_return_from_apply_checkin_and_whimsy :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock)
	defer sys.mock_platform_destroy(&mock)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock), false)
	defer app_state_destroy(&st)
	st.settings.reduced_motion = true
	tl_wave_b_state = &st
	defer tl_wave_b_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = resolve_app_tokens(false, .Sunshine),
		view   = wave_b_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)
	ta.bundle.anim.reduced_motion = true

	up_next_id: i64 = 0
	for r in st.roles {
		if r.stage == .Up_Next {
			up_next_id = r.id
			break
		}
	}
	testing.expect(t, up_next_id > 0)
	app_state_select_role(&st, up_next_id)
	wave_b_advance(&ta)

	jatelo.test_app_expect_text(t, &ta, "Opens employer page · Status stays Up Next until you confirm")
	jatelo.test_app_expect_text(t, &ta, "Always open resume folder")

	testing.expect(t, jatelo.test_app_click(&ta, "dock-primary-btn"))
	wave_b_advance(&ta)
	testing.expect(t, len(mock.opened_urls) >= 1)
	role_after_apply, _ := selected_role(&st)
	testing.expect_value(t, role_after_apply.stage, model.Stage.Up_Next)
	testing.expect_value(t, st.pending_apply_checkin_role_id, up_next_id)
	jatelo.test_app_expect_text(t, &ta, "Still deciding")

	testing.expect(t, jatelo.test_app_click(&ta, "checkin-dismiss-btn"))
	wave_b_advance(&ta)
	testing.expect_value(t, st.pending_apply_checkin_role_id, i64(0))
	role_after_dismiss, _ := selected_role(&st)
	testing.expect_value(t, role_after_dismiss.stage, model.Stage.Up_Next)

	testing.expect(t, jatelo.test_app_click(&ta, "dock-primary-btn"))
	wave_b_advance(&ta)
	testing.expect(t, jatelo.test_app_click(&ta, "checkin-mark-applied-btn"))
	wave_b_advance(&ta)
	testing.expect_value(t, st.pending_apply_checkin_role_id, i64(0))
	role_applied, _ := selected_role(&st)
	testing.expect_value(t, role_applied.stage, model.Stage.Applied)
	testing.expect(t, strings.contains(st.toast_title, "Closing 14 tabs in spirit."))
	jatelo.test_app_expect_text(t, &ta, "SENT")

	prof, _ := active_profile(&st)
	r_bad, _ := store.create_role(s, prof.id, model.Role{company = "NoUrlCo", title = "Staff Eng", apply_url = "javascript:alert(1)", stage = .Up_Next})
	app_state_reload_roles(&st)
	app_state_select_role(&st, r_bad)
	prev_opened := len(mock.opened_urls)
	prev_revealed := len(mock.revealed_paths)
	trigger_primary_dock_action(&st)
	testing.expect_value(t, len(mock.opened_urls), prev_opened)
	testing.expect_value(t, len(mock.revealed_paths), prev_revealed)
	testing.expect_value(t, st.pending_apply_checkin_role_id, i64(0))

	r_ai, _ := store.create_role(s, prof.id, model.Role{company = "AiStageCo", title = "Staff Eng", apply_url = "https://example.com/aistage", stage = .Up_Next, age_days = 16})
	app_state_reload_roles(&st)
	app_state_select_role(&st, r_ai)
	trigger_primary_dock_action(&st)
	testing.expect_value(t, st.pending_apply_checkin_role_id, r_ai)
	res_stg, p_stg := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "checkin-clear-ai",
		name           = "set_role_stage",
		arguments_json = `{"company":"AiStageCo","stage":"Applied"}`,
	}, context.allocator)
	defer ai.destroy_tool_result(&res_stg)
	defer if len(p_stg) > 0 { delete(p_stg) }
	testing.expect(t, !res_stg.is_error)
	testing.expect_value(t, st.pending_apply_checkin_role_id, i64(0))

	st.detail_tab = .Prep
	pid_q, _ := store.create_prep_item(s, prof.id, r_ai, model.Prep_Item{kind = .Question, prompt = "Walk through your architecture", done = false})
	app_state_reload_selected_role_details(&st)
	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "1 left to season")

	testing.expect(t, db.error_ok(store.toggle_prep_done(s, prof.id, pid_q, true)))
	app_state_reload_selected_role_details(&st)
	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "RIPE & READY")

	prof_q, _ := active_profile(&st)
	q_before := prof_q.quote_idx
	testing.expect(t, jatelo.test_app_click(&ta, "quote-sprig-btn"))
	wave_b_advance(&ta)
	prof_q2, _ := active_profile(&st)
	testing.expect_value(t, prof_q2.quote_idx, (q_before + 1) %% 12)

	st.view = .Trends
	wave_b_advance(&ta)
	jatelo.test_app_expect_text(t, &ta, "sitting on the counter for 14+ days")
}
