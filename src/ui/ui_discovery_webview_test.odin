package wa_ui

import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import jatelo "jatelo:."
import cav "jatelo:cavendish"
import "jatelo:db"
import jnet "jatelo:net"
import "jatelo:platform"
import "jatelo:ui"
import "../hunt"
import "../model"
import "../sec"
import store "../store"
import "../sys"

@(private="file")
@(thread_local)
tl_disc_state: ^App_State

@(private="file")
disc_test_view :: proc() -> ui.Node {
	return workbench_view(tl_disc_state)
}

@(private="file")
disc_pub_dns :: proc(user: rawptr, host: string, allocator: mem.Allocator) -> ([]net.Address, bool) {
	_ = user
	_ = host
	out := make([]net.Address, 1, allocator)
	out[0] = net.IP4_Address{93, 184, 216, 34}
	return out, true
}

@(private="file")
step_frames :: proc(ta: ^jatelo.Test_App, n: int) {
	for _ in 0 ..< n {
		jatelo.test_app_advance_ms(ta, 16)
	}
}

@(private="file")
step_until_hunt_idle :: proc(ta: ^jatelo.Test_App, st: ^App_State, max_iters := 120) {
	for _ in 0 ..< max_iters {
		jatelo.test_app_advance_ms(ta, 16)
		if hunt.runner_status(&st.hunt_runner) == .Idle {
			step_frames(ta, 3)
			return
		}
		time.sleep(5 * time.Millisecond)
	}
}

@(private="file")
step_until_ai_done :: proc(ta: ^jatelo.Test_App, st: ^App_State, max_iters := 120) {
	for _ in 0 ..< max_iters {
		jatelo.test_app_advance_ms(ta, 16)
		if st.ai_active_purpose == .None && !st.ask_busy {
			step_frames(ta, 2)
			return
		}
		time.sleep(5 * time.Millisecond)
	}
}

@(private="file")
click_disc_seg :: proc(ta: ^jatelo.Test_App, key: string, idx: int, total: int) -> bool {
	id, ok := jatelo.test_app_find_by_key(ta, key)
	if !ok {
		return false
	}
	rect, rok := jatelo.test_app_rect_for_id(ta, id)
	if !rok || total <= 0 {
		return false
	}
	slot_w := rect.w / f32(total)
	cx := rect.x + slot_w * (f32(idx) + 0.5)
	cy := rect.y + rect.h * 0.5
	jatelo.test_app_click_pos(ta, {cx, cy})
	return true
}

@(test)
test_find_roles_and_refresh_jd_end_to_end :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(
		&mt,
		.Get,
		"https://api.ashbyhq.com/posting-api/job-board/northstar-cloud?includeCompensation=true",
		200,
		`{"jobs":[{"title":"VP Cloud Runtime","location":"Remote (US)","isRemote":true,"jobUrl":"https://jobs.ashbyhq.com/northstar-cloud/vp-runtime?utm_source=hn","descriptionHtml":"<p>Own global scheduler and cloud platform.</p>","compensation":{"compensationTierSummary":"$310K - $360K"}}]}`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://boards-api.greenhouse.io/v1/boards/vela-systems/jobs?content=true",
		200,
		`{"jobs":[]}`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://hn.algolia.com/api/v1/search_by_date?query=who%20is%20hiring%20remote&tags=(comment,story)&hitsPerPage=30",
		200,
		`{"hits":[{"objectID":"77","comment_text":"Birch Cloud | Director Platform | Remote | $295k | https://jobs.lever.co/birch-cloud/role-1"}]}`,
	)

	st: App_State
	app_state_init(
		&st,
		s,
		sys.mock_platform_ops(&mock_plat),
		false,
		context.allocator,
		{},
		jnet.mock_transport_as_transport(&mt),
	)
	defer app_state_destroy(&st)
	st.ai_session.dns_resolver = disc_pub_dns

	initial_count := len(st.roles)
	sel_r, has_r := selected_role(&st)
	testing.expect(t, has_r)
	jnet.mock_on(
		&mt,
		.Get,
		sel_r.apply_url,
		200,
		`<html><head><title>Refreshed Role</title></head><body><h1>Refreshed Role</h1><p>Updated QuantumScheduler mandate.</p><h2>Responsibilities</h2><ul><li>Own multi-region failover</li></ul><h2>Requirements</h2><ul><li>Distributed consensus</li></ul><h2>Benefits</h2><p>Comprehensive health and equity.</p></body></html>`,
	)

	tl_disc_state = &st
	defer tl_disc_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = disc_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	step_frames(&ta, 3)
	testing.expect(t, jatelo.test_app_click(&ta, "queue-find-roles-btn"))
	step_frames(&ta, 3)
	testing.expect(t, st.find_roles_modal_open)
	testing.expect(t, jatelo.test_app_click(&ta, "find-roles-run-sources-btn"))
	step_until_hunt_idle(&ta, &st)
	step_frames(&ta, 20)

	testing.expectf(t, len(st.roles) >= initial_count + 2, "roles=%d initial=%d toast=%q body=%q", len(st.roles), initial_count, st.toast_title, st.toast_body)
	testing.expectf(t, strings.contains(st.toast_title, "Found"), "toast=%q body=%q", st.toast_title, st.toast_body)

	prof, _ := active_profile(&st)
	srcs, serr := store.list_job_sources(s, prof.id, false)
	testing.expect(t, db.error_ok(serr))
	defer {
		for i in 0 ..< len(srcs) { model.destroy_job_source(&srcs[i]) }
		delete(srcs)
	}
	found_lever := false
	for src in srcs {
		if src.kind == .Lever && src.slug_or_url == "birch-cloud" && src.auto_discovered {
			found_lever = true
		}
	}
	testing.expect(t, found_lever)

	testing.expect(t, click_disc_seg(&ta, "overview-mode-seg", 1, 3))
	step_frames(&ta, 3)
	testing.expect_value(t, st.overview_sub, Overview_Sub_View.Full_JD)
	testing.expect(t, jatelo.test_app_click(&ta, "jd-refresh-btn"))
	step_until_hunt_idle(&ta, &st)

	found_fts, ferr := store.search_roles(s, prof.id, model.Role_Filter{search = "QuantumScheduler"})
	testing.expect(t, db.error_ok(ferr))
	defer {
		for i in 0 ..< len(found_fts) { model.destroy_role(&found_fts[i]) }
		delete(found_fts)
	}
	sel_after, _ := selected_role(&st)
	testing.expectf(t, len(found_fts) == 1, "found=%d toast=%q body=%q url=%q mandate=%q", len(found_fts), st.toast_title, st.toast_body, sel_after.apply_url, sel_after.full_jd_mandate)
}

@(test)
test_embedded_webview_lifecycle_clipping_and_overlay_hiding :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	mv: sys.Mock_WebView
	sys.mock_webview_init(&mv)
	defer sys.mock_webview_destroy(&mv)

	st: App_State
	app_state_init(
		&st,
		s,
		sys.mock_platform_ops(&mock_plat),
		false,
		context.allocator,
		{},
		{},
		nil,
		sys.mock_webview_ops(&mv),
	)
	defer app_state_destroy(&st)
	testing.expect(t, app_state_attach_window(&st, platform.Window_Handle{}))

	tl_disc_state = &st
	defer tl_disc_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = disc_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	step_frames(&ta, 3)
	testing.expect(t, !mv.visible)

	testing.expect(t, click_disc_seg(&ta, "overview-mode-seg", 2, 3))
	step_frames(&ta, 5)
	testing.expect_value(t, st.overview_sub, Overview_Sub_View.In_App_Browser)
	testing.expect(t, mv.visible)
	testing.expect(t, mv.last_rect.w >= 80 && mv.last_rect.h >= 80)
	testing.expect(t, mv.last_rect.y + mv.last_rect.h <= f32(900 - 60))
	testing.expect(t, len(mv.navigated_urls) >= 1)
	jatelo.test_app_expect_text(t, &ta, "System AutoFill works here")

	testing.expect(t, jatelo.test_app_click(&ta, "browser-reload-btn"))
	step_frames(&ta, 2)
	testing.expect_value(t, mv.reload_count, 1)

	st.ask_drawer_open = true
	step_frames(&ta, 3)
	testing.expect(t, !mv.visible)

	st.ask_drawer_open = false
	for _ in 0 ..< 25 {
		jatelo.test_app_advance_ms(&ta, 20)
	}
	testing.expect(t, mv.visible)

	st.settings_modal_open = true
	step_frames(&ta, 3)
	testing.expect(t, !mv.visible)
	st.settings_modal_open = false
	step_frames(&ta, 3)
	testing.expect(t, mv.visible)

	st.palette_open = true
	step_frames(&ta, 3)
	testing.expect(t, !mv.visible)
	st.palette_open = false
	step_frames(&ta, 3)
	testing.expect(t, mv.visible)

	show_toast(&st, "Notice", "Temporary toast", .Info)
	step_frames(&ta, 2)
	testing.expect(t, !mv.visible)
	st.toast_visible = false
	step_frames(&ta, 3)
	testing.expect(t, mv.visible)

	st.detail_tab = .Notes
	step_frames(&ta, 3)
	testing.expect(t, !mv.visible)

	st.detail_tab = .Overview
	st.overview_sub = .In_App_Browser
	step_frames(&ta, 4)
	testing.expect(t, mv.visible)

	other_prof_id := st.profiles[1].id
	app_state_select_profile(&st, other_prof_id)
	step_frames(&ta, 3)
	testing.expect(t, !mv.visible)
	testing.expect_value(t, st.overview_sub, Overview_Sub_View.Summary)
	testing.expect_value(t, st.webview_last_url, "")
	testing.expect_value(t, st.webview_state.current_url, "")

	st.overview_sub = .In_App_Browser
	if cur_r, ok_r := selected_role(&st); ok_r {
		set_owned_str(&cur_r.apply_url, "http://insecure.example.com/job", st.allocator)
	}
	step_frames(&ta, 3)
	testing.expect(t, !mv.visible)
}

@(test)
test_feedback_resume_diff_and_ai_learn_revocation_canary :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false)
	defer app_state_destroy(&st)

	prof, _ := active_profile(&st)
	role, _ := selected_role(&st)
	orig_hash := strings.clone(st.profile_taste.resume_hash, context.temp_allocator)

	nid, nerr := store.create_note(s, prof.id, role.id, "ZebraCanaryToken9944 loves distributed telemetry", false)
	testing.expect(t, db.error_ok(nerr))
	app_state_reload_selected_role_details(&st)
	app_state_recompute_taste_and_rescore(&st)
	testing.expect(t, !strings.contains(st.profile_taste.learned_boosts, "zebracanarytoken9944"))

	testing.expect(t, db.error_ok(store.set_note_ai_learn(s, prof.id, nid, true)))
	app_state_recompute_taste_and_rescore(&st)
	testing.expect(t, strings.contains(st.profile_taste.learned_boosts, "zebracanarytoken9944"))

	testing.expect(t, db.error_ok(store.set_note_ai_learn(s, prof.id, nid, false)))
	app_state_recompute_taste_and_rescore(&st)
	testing.expect(t, !strings.contains(st.profile_taste.learned_boosts, "zebracanarytoken9944"))

	set_owned_str(&st.resume_paste_draft, "Principal Quantum Compiler Lead specializing in deterministic runtime schedulers.", st.allocator)
	testing.expect(t, db.error_ok(store.upsert_primary_resume(s, prof.id, .Paste, st.primary_resume.file_path, st.resume_paste_draft)))
	app_state_recompute_taste_and_rescore(&st, true)
	testing.expect(t, st.profile_taste.resume_hash != orig_hash)

	tmp_resume := fmt.tprintf("/tmp/wa-test-resume-secretpath9988-%d.txt", os.get_pid())
	_ = os.write_entire_file(tmp_resume, transmute([]u8)string("Staff Rust Kernel Engineer distributed storage"))
	defer _ = os.remove(tmp_resume)
	hash_before_file := strings.clone(st.profile_taste.resume_hash, context.temp_allocator)
	sys.file_pick_arm(&st.file_pick, .Resume, prof.id, 0)
	sys.file_pick_deliver(&st.file_pick, tmp_resume, true)
	process_pending_file_pick(&st)
	testing.expect(t, st.profile_taste.resume_hash != hash_before_file)
	testing.expect(t, strings.contains(st.toast_title, "re-scored"))
	for r in st.roles {
		testing.expect(t, !strings.contains(strings.to_lower(r.why_fits, context.temp_allocator), "secretpath9988"))
	}
}

@(private="file")
Ask_Tool_Script :: struct {
	calls: int,
}

@(private="file")
ask_tool_http_handler :: proc(req: jnet.Request, attempt: int, user: rawptr, allocator: mem.Allocator) -> jnet.Response {
	_ = req
	st := cast(^Ask_Tool_Script)user
	st.calls += 1
	body_str := ""
	if attempt == 1 {
		body_str = `{"id":"m1","content":[{"type":"tool_use","id":"tu_1","name":"search_ats_board","input":{"kind":"ashby","slug":"acme-cloud"}}]}`
	} else {
		body_str = `{"id":"m2","content":[{"type":"text","text":"Acme Cloud has a matching Director of Platform opening."}]}`
	}
	b := make([]u8, len(body_str), allocator)
	copy(b, transmute([]u8)body_str)
	return jnet.Response{status_code = 200, body = b, allocator = allocator}
}

@(test)
test_ask_avocado_executes_native_discovery_tool_call :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	mock_sec: sec.Mock_Secret_Store
	sec.mock_secret_store_init(&mock_sec)
	defer sec.mock_secret_store_destroy(&mock_sec)
	sec_store := sec.mock_secret_store_as_store(&mock_sec)
	fake_key := strings.concatenate({"sk-", "ant-", "ui-tool-test-1234567890"}, context.temp_allocator)
	testing.expect_value(t, sec_store.set(sec_store.user, sec.SERVICE_NAME, "api-key-anthropic", fake_key), sec.Sec_Error.None)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	script := Ask_Tool_Script{}
	jnet.mock_on_handler(&mt, .Post, "https://api.anthropic.com/v1/messages", ask_tool_http_handler, &script)
	jnet.mock_on(
		&mt,
		.Get,
		"https://api.ashbyhq.com/posting-api/job-board/acme-cloud?includeCompensation=true",
		200,
		`{"jobs":[{"title":"Director of Platform","location":"Remote","isRemote":true,"jobUrl":"https://jobs.ashbyhq.com/acme-cloud/1"}]}`,
	)

	st: App_State
	app_state_init(
		&st,
		s,
		sys.mock_platform_ops(&mock_plat),
		false,
		context.allocator,
		sec_store,
		jnet.mock_transport_as_transport(&mt),
	)
	defer app_state_destroy(&st)
	st.ai_session.dns_resolver = disc_pub_dns

	set_owned_str(&st.settings.provider_mode, "direct", st.allocator)
	set_owned_str(&st.settings.ai_engine, "Anthropic", st.allocator)
	st.ask_drawer_open = true

	tl_disc_state = &st
	defer tl_disc_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = disc_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	app_state_send_ask_prompt(&st, "Search acme-cloud on Ashby for platform roles.")
	step_until_ai_done(&ta, &st)

	testing.expect_value(t, script.calls, 2)
	testing.expect_value(t, len(st.ask_messages), 2)
	testing.expect(t, strings.contains(st.ask_messages[1].content, "Acme Cloud"))
}

@(test)
test_browser_mark_applied_guard_and_autofill_banner_visibility :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false)
	defer app_state_destroy(&st)
	tl_disc_state = &st
	defer tl_disc_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = disc_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	st.overview_sub = .In_App_Browser
	step_frames(&ta, 3)
	testing.expect(t, !jatelo.test_app_has_text(&ta, "System AutoFill works here"))
	jatelo.test_app_expect_text(t, &ta, "In-app browser isn't available here")

	st.webview_state.available = true
	step_frames(&ta, 3)
	jatelo.test_app_expect_text(t, &ta, "System AutoFill works here")

	up_next_id: i64 = 0
	interviewing_id: i64 = 0
	for r in st.roles {
		if r.stage == .Up_Next && up_next_id == 0 {
			up_next_id = r.id
		}
		if r.stage == .Interviewing && interviewing_id == 0 {
			interviewing_id = r.id
		}
	}
	testing.expect(t, up_next_id > 0)
	testing.expect(t, interviewing_id > 0)

	app_state_select_role(&st, interviewing_id)
	st.overview_sub = .In_App_Browser
	step_frames(&ta, 3)
	testing.expect(t, !jatelo.test_app_has_text(&ta, "Mark Applied"))
	on_mark_applied(&st)
	step_frames(&ta, 2)
	int_role, ok_int := selected_role(&st)
	testing.expect(t, ok_int)
	testing.expect_value(t, int_role.stage, model.Stage.Interviewing)

	app_state_select_role(&st, up_next_id)
	st.overview_sub = .In_App_Browser
	step_frames(&ta, 3)
	jatelo.test_app_expect_text(t, &ta, "Mark Applied")
	testing.expect(t, jatelo.test_app_click(&ta, "browser-mark-applied-btn"))
	step_frames(&ta, 3)
	applied_role, ok_app := selected_role(&st)
	testing.expect(t, ok_app)
	testing.expect_value(t, applied_role.stage, model.Stage.Applied)
	testing.expect(t, !jatelo.test_app_has_text(&ta, "Mark Applied"))

	st.overview_sub = .Full_JD
	step_frames(&ta, 2)
	jatelo.test_app_expect_text(t, &ta, "Saved offline & searchable")
	jatelo.test_app_expect_text(t, &ta, "Refresh description")
	jatelo.test_app_expect_text(t, &ta, "Open original posting")

	if cur_r, ok_r := selected_role(&st); ok_r {
		set_owned_str(&cur_r.full_jd_mandate, "", st.allocator)
		set_owned_str(&cur_r.full_jd_responsibilities, "", st.allocator)
		set_owned_str(&cur_r.full_jd_requirements, "", st.allocator)
	}
	step_frames(&ta, 2)
	testing.expect(t, !jatelo.test_app_has_text(&ta, "Saved offline & searchable"))
	jatelo.test_app_expect_text(t, &ta, "Not saved yet")
}

@(test)
test_first_run_empty_state_and_getting_started_ctas :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	_, perr := store.create_profile(s, "Devon Park", "Engineering Director")
	testing.expect(t, db.error_ok(perr))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false)
	defer app_state_destroy(&st)

	tl_disc_state = &st
	defer tl_disc_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = disc_test_view,
	}, viewport = {1024, 720}))
	defer jatelo.test_app_destroy(&ta)

	step_frames(&ta, 3)
	testing.expect(t, !jatelo.test_app_has_text(&ta, "No roles match these filters"))
	jatelo.test_app_expect_text(t, &ta, "Search for Roles")
	jatelo.test_app_expect_text(t, &ta, "Add / Import URL")
	jatelo.test_app_expect_text(t, &ta, "Attach Resume")
	jatelo.test_app_expect_text(t, &ta, "Import CSV / XLSX")
	jatelo.test_app_expect_text(t, &ta, "Import JSON")

	testing.expect(t, jatelo.test_app_click(&ta, "hdr-add-role-btn"))
	step_frames(&ta, 2)
	testing.expect(t, st.add_role_modal_open)

	st.add_role_modal_open = false
	step_frames(&ta, 2)

	prof, _ := active_profile(&st)
	_, _ = store.create_role(s, prof.id, model.Role{company = "Northstar", title = "Director", fit_score = 92, fit_tier = .Solid_Fit})
	app_state_reload_roles(&st)
	st.filter.fit = .Stretch
	app_state_recompute_visible_roles(&st)
	step_frames(&ta, 3)
	jatelo.test_app_expect_text(t, &ta, "No roles match these filters")
	jatelo.test_app_expect_text(t, &ta, "Show all roles")
}

@(test)
test_find_roles_agent_first_and_unconfigured_fallback :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	_, _ = store.create_profile(s, "Devon Park", "Engineering Director")

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false)
	defer app_state_destroy(&st)
	set_owned_str(&st.settings.provider_mode, "direct", st.allocator)
	set_owned_str(&st.settings.ai_engine, "Anthropic", st.allocator)

	tl_disc_state = &st
	defer tl_disc_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = disc_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	step_frames(&ta, 3)
	testing.expect(t, jatelo.test_app_click(&ta, "empty-search-roles-btn"))
	step_frames(&ta, 3)
	testing.expect(t, st.find_roles_modal_open)

	testing.expect(t, jatelo.test_app_click(&ta, "find-roles-agent-search-btn"))
	step_frames(&ta, 3)
	testing.expect(t, len(st.find_roles_ai_notice) > 0)
	jatelo.test_app_expect_text(t, &ta, "Connect AI in Settings")

	testing.expect(t, jatelo.test_app_click(&ta, "find-roles-open-settings-btn"))
	step_frames(&ta, 2)
	testing.expect(t, st.settings_modal_open)
	testing.expect(t, !st.find_roles_modal_open)
}

@(test)
test_separate_resume_and_cover_letter_file_attachments :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false)
	defer app_state_destroy(&st)

	orig_resume_path := strings.clone(st.primary_resume.file_path, context.temp_allocator)
	st.detail_tab = .Resume_Letter

	tl_disc_state = &st
	defer tl_disc_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = disc_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	sys.mock_platform_set_next_pick(&mock_plat, "/tmp/Devon_Cover_Letter.pdf")
	step_frames(&ta, 3)
	testing.expect(t, jatelo.test_app_click(&ta, "letter-pick-file-btn"))
	step_frames(&ta, 3)

	testing.expect_value(t, st.primary_resume.file_path, orig_resume_path)
	testing.expect(t, st.has_cover_letter)
	testing.expect_value(t, st.cover_letter.file_path, "/tmp/Devon_Cover_Letter.pdf")
	testing.expect(t, st.cover_letter_role_ids[st.selected_role_id])

	testing.expect(t, jatelo.test_app_click(&ta, "letter-reveal-file-btn"))
	step_frames(&ta, 2)
	testing.expect(t, len(mock_plat.revealed_paths) >= 1)
	testing.expect_value(t, mock_plat.revealed_paths[len(mock_plat.revealed_paths) - 1], "/tmp/Devon_Cover_Letter.pdf")

	testing.expect(t, jatelo.test_app_click(&ta, "letter-remove-file-btn"))
	step_frames(&ta, 3)
	testing.expect_value(t, st.cover_letter.file_path, "")
}

@(test)
test_add_role_url_import_and_spreadsheet_import_ui_and_tools :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	_, _ = store.create_profile(s, "Devon Park", "Engineering Director")

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(
		&mt,
		.Get,
		"https://boards-api.greenhouse.io/v1/boards/cedar-cloud/jobs/8899?content=true&pay_transparency=true",
		200,
		`{"title":"Director of Cloud","absolute_url":"https://boards.greenhouse.io/cedar-cloud/jobs/8899","location":{"name":"Remote US"},"content":"<p>Lead cloud platform ($310k - $350k).</p>"}`,
	)

	st: App_State
	app_state_init(
		&st,
		s,
		sys.mock_platform_ops(&mock_plat),
		false,
		context.allocator,
		{},
		jnet.mock_transport_as_transport(&mt),
	)
	defer app_state_destroy(&st)
	st.ai_session.dns_resolver = disc_pub_dns

	tl_disc_state = &st
	defer tl_disc_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = disc_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	step_frames(&ta, 3)
	testing.expect(t, jatelo.test_app_click(&ta, "hdr-add-role-btn"))
	step_frames(&ta, 2)
	set_owned_str(&st.add_role_url_draft, "https://boards.greenhouse.io/cedar-cloud/jobs/8899", st.allocator)
	step_frames(&ta, 2)
	testing.expect(t, jatelo.test_app_click(&ta, "add-role-fetch-btn"))
	step_until_hunt_idle(&ta, &st)

	testing.expect_value(t, st.add_role_title_draft, "Director of Cloud")
	testing.expect(t, jatelo.test_app_click(&ta, "add-role-save-btn"))
	step_frames(&ta, 3)
	testing.expect(t, !st.add_role_modal_open)
	testing.expect_value(t, len(st.roles), 1)
	testing.expect_value(t, st.roles[0].title, "Director of Cloud")

	tsv_path := fmt.tprintf("/tmp/wa-ui-ss-%d.tsv", time.now()._nsec)
	defer _ = os.remove(tsv_path)
	tsv_body := "Employer\tRole\tComp\tURL\nWillow Labs\tVP Engineering\t$330k\thttps://jobs.ashbyhq.com/willow/1\n"
	testing.expect(t, os.write_entire_file(tsv_path, transmute([]u8)tsv_body) == nil)
	testing.expect(t, app_state_import_spreadsheet_from_path(&st, tsv_path))
	testing.expect_value(t, len(st.roles), 2)
}

@(test)
test_blocklist_and_agent_instructions_ui_and_tool :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	_, _ = store.create_profile(s, "Devon Park", "Engineering Director")

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false)
	defer app_state_destroy(&st)

	testing.expect(t, app_state_add_blocklist_rule(&st, .Company, "*Staffing*", "Skip agencies"))
	testing.expect_value(t, len(st.blocklist_rules), 1)

	set_owned_str(&st.agent_instructions_draft, "Remote preferred, climate or healthcare orgs", st.allocator)
	testing.expect(t, app_state_save_agent_instructions(&st))
	prof, _ := active_profile(&st)
	testing.expect_value(t, prof.agent_instructions, "Remote preferred, climate or healthcare orgs")

	set_owned_str(&st.add_role_company_draft, "Apex Staffing Inc", st.allocator)
	set_owned_str(&st.add_role_title_draft, "Director of Engineering", st.allocator)
	testing.expect(t, !app_state_save_add_role_modal(&st))
	testing.expect_value(t, len(st.roles), 0)
}

@(test)
test_wave2_discovery_modals_7ats_layout_and_url_import_feedback :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	_, _ = store.create_profile(s, "Devon Park", "Engineering Director")

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(
		&mt,
		.Get,
		"https://acme-pp.pinpointhq.com/postings.json",
		200,
		`{"data":[{"id":"p1","title":"Suppressed Role","url":"https://acme-pp.pinpointhq.com/postings/p1","workplace_type":"remote"},{"id":"p2","title":"Open Director","url":"https://acme-pp.pinpointhq.com/postings/p2","workplace_type":"remote"}]}`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://gate.example.com/jobs/cap",
		403,
		`<html><head><title>Just a moment...</title></head><body><div class="cf-turnstile">Verify you are human</div></body></html>`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://spa.example.com/jobs/js",
		200,
		`<html><head><title>Careers</title></head><body><noscript>Please enable JavaScript to view this page.</noscript><div id="root"></div></body></html>`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://gone.example.com/jobs/old",
		404,
		`<html><body><h1>404 Not Found</h1></body></html>`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://hybrid.example.com/jobs/ok",
		200,
		`<html><head><script type="application/ld+json">{"@type":"JobPosting","title":"Staff Platform Lead","hiringOrganization":{"name":"Cedarline"},"jobLocationType":"TELECOMMUTE","description":"<p>Own systems. Must be in office 3 days per week in Austin.</p>"}</script></head><body><h1>Staff Platform Lead</h1></body></html>`,
	)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false, context.allocator, {}, jnet.mock_transport_as_transport(&mt))
	defer app_state_destroy(&st)
	st.ai_session.dns_resolver = disc_pub_dns
	prof, _ := active_profile(&st)

	_, _, _ = store.upsert_job_source(s, prof.id, model.Job_Source{kind = .SmartRecruiters, slug_or_url = "acme-sr", label = "Acme SR", enabled = true})
	_, _, _ = store.upsert_job_source(s, prof.id, model.Job_Source{kind = .Workable, slug_or_url = "acme-wk", label = "Acme WK", enabled = true})
	_, _, _ = store.upsert_job_source(s, prof.id, model.Job_Source{kind = .Recruitee, slug_or_url = "acme-rc", label = "Acme RC", enabled = true})
	_, _, _ = store.upsert_job_source(s, prof.id, model.Job_Source{kind = .Pinpoint, slug_or_url = "acme-pp", label = "Acme PP", enabled = true})
	_, _, _ = store.upsert_discovery_memory(s, prof.id, model.Discovery_Memory_Entry{
		company = "Acme Pp",
		title   = "Suppressed Role",
		url     = "https://acme-pp.pinpointhq.com/postings/p1",
		status  = .Rejected,
		reason  = "Already reviewed",
	}, 30)
	app_state_reload_roles(&st)

	st.find_roles_channel_idx = 7
	set_owned_str(&st.find_roles_target_draft, "bad.slug", st.allocator)
	testing.expect(t, !app_state_run_adhoc_native_search(&st))

	set_owned_str(&st.find_roles_target_draft, "acme-pp", st.allocator)
	st.find_roles_save_source = true
	testing.expect(t, app_state_run_adhoc_native_search(&st))

	tl_disc_state = &st
	defer tl_disc_state = nil

	viewports := [2][2]f32{{1440, 900}, {1024, 720}}
	for dark in ([2]bool{false, true}) {
		st.settings.dark_theme = dark
		for vp in viewports {
			ta: jatelo.Test_App
			testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
				title  = "Working Avocado",
				tokens = cav.tokens_dark() if dark else cav.tokens_light(),
				view   = disc_test_view,
			}, viewport = vp))

			if !dark && vp.x == 1440 {
				step_until_hunt_idle(&ta, &st)
				testing.expect_value(t, len(st.roles), 1)
				testing.expect_value(t, st.roles[0].title, "Open Director")
				found_pp_cnt := false
				for js in st.job_sources {
					if js.kind == .Pinpoint && js.slug_or_url == "acme-pp" && js.last_posting_count == 2 {
						found_pp_cnt = true
					}
				}
				testing.expect(t, found_pp_cnt)
			}

			st.find_roles_modal_open = true
			st.find_roles_tab_idx = 0
			st.find_roles_channel_idx = 4
			step_frames(&ta, 3)
			jatelo.test_app_expect_text(t, &ta, "AI-Guided Search")
			testing.expect(t, !jatelo.test_app_has_text(&ta, "AI-Guided Multi-Channel Search"))
			jatelo.test_app_expect_text(t, &ta, "SmartRecruiters")
			if card_id, cok := jatelo.test_app_find_by_key(&ta, "find-roles-native-card"); cok {
				if card_r, crok := jatelo.test_app_rect_for_id(&ta, card_id); crok {
					if btn_id, bok := jatelo.test_app_find_by_key(&ta, "find-roles-native-search-btn"); bok {
						if btn_r, brok := jatelo.test_app_rect_for_id(&ta, btn_id); brok {
							testing.expectf(t, btn_r.x + btn_r.w <= card_r.x + card_r.w + 1, "tab0 native search overflow: btn_right=%.1f card_right=%.1f", btn_r.x + btn_r.w, card_r.x + card_r.w)
						}
					}
				}
			}

			st.find_roles_tab_idx = 2
			st.find_src_kind_idx = 3
			step_frames(&ta, 3)
			jatelo.test_app_expect_text(t, &ta, "SmartRecruiters")
			jatelo.test_app_expect_text(t, &ta, "Workable")
			jatelo.test_app_expect_text(t, &ta, "Recruitee")
			jatelo.test_app_expect_text(t, &ta, "Pinpoint")
			if card_id, cok := jatelo.test_app_find_by_key(&ta, "find-sources-add-card"); cok {
				if card_r, crok := jatelo.test_app_rect_for_id(&ta, card_id); crok {
					if add_id, aok := jatelo.test_app_find_by_key(&ta, "find-src-add-btn"); aok {
						if add_r, arok := jatelo.test_app_rect_for_id(&ta, add_id); arok {
							testing.expectf(t, add_r.x + add_r.w <= card_r.x + card_r.w + 1, "tab2 add source overflow: add_right=%.1f card_right=%.1f", add_r.x + add_r.w, card_r.x + card_r.w)
						}
					}
				}
			}
			st.find_roles_modal_open = false

			st.add_role_modal_open = true
			if !dark && vp.x == 1440 {
				set_owned_str(&st.add_role_company_draft, "Keep Manual Co", st.allocator)
				set_owned_str(&st.add_role_title_draft, "Keep Manual Title", st.allocator)

				set_owned_str(&st.add_role_url_draft, "https://gate.example.com/jobs/cap", st.allocator)
				testing.expect(t, app_state_start_url_import(&st, st.add_role_url_draft))
				step_until_hunt_idle(&ta, &st)
				testing.expect(t, st.add_role_fetch_error)
				testing.expect(t, strings.contains(st.add_role_fetch_status, "verification gate"))
				testing.expect_value(t, st.add_role_company_draft, "Keep Manual Co")
				testing.expect_value(t, st.add_role_title_draft, "Keep Manual Title")

				set_owned_str(&st.add_role_url_draft, "https://spa.example.com/jobs/js", st.allocator)
				testing.expect(t, app_state_start_url_import(&st, st.add_role_url_draft))
				step_until_hunt_idle(&ta, &st)
				testing.expect(t, st.add_role_fetch_error)
				testing.expect(t, strings.contains(st.add_role_fetch_status, "browser"))
				testing.expect_value(t, st.add_role_company_draft, "Keep Manual Co")

				set_owned_str(&st.add_role_url_draft, "https://gone.example.com/jobs/old", st.allocator)
				testing.expect(t, app_state_start_url_import(&st, st.add_role_url_draft))
				step_until_hunt_idle(&ta, &st)
				testing.expect(t, st.add_role_fetch_error)
				testing.expect_value(t, st.add_role_fetch_status, "This posting appears closed; confirm on the company site or enter details manually.")
				testing.expect_value(t, st.add_role_company_draft, "Keep Manual Co")

				set_owned_str(&st.add_role_url_draft, "https://hybrid.example.com/jobs/ok", st.allocator)
				testing.expect(t, app_state_start_url_import(&st, st.add_role_url_draft))
				step_until_hunt_idle(&ta, &st)
				testing.expect(t, !st.add_role_fetch_error)
				testing.expect_value(t, st.add_role_company_draft, "Cedarline")
				testing.expect_value(t, st.add_role_title_draft, "Staff Platform Lead")
				testing.expect(t, strings.contains(st.add_role_fetch_status, "Prefilled from URL — check work-mode wording ("))
				testing.expect(t, strings.contains(st.add_role_fetch_status, "days per week in"))
			} else {
				step_frames(&ta, 3)
			}
			if scroll_id, sok := jatelo.test_app_find_by_key(&ta, "add-role-modal-scroll"); sok {
				if scroll_r, srok := jatelo.test_app_rect_for_id(&ta, scroll_id); srok {
					if f_id, fok := jatelo.test_app_find_by_key(&ta, "add-role-fetch-btn"); fok {
						if f_r, frok := jatelo.test_app_rect_for_id(&ta, f_id); frok {
							testing.expectf(t, f_r.x + f_r.w <= scroll_r.x + scroll_r.w + 1, "add role fetch overflow: btn_right=%.1f scroll_right=%.1f", f_r.x + f_r.w, scroll_r.x + scroll_r.w)
						}
					}
				}
			}
			st.add_role_modal_open = false
			jatelo.test_app_destroy(&ta)
		}
	}
}

@(test)
test_editor_pass_status_colors_placeholders_and_validation_copy :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	for dark in ([2]bool{false, true}) {
		for vibe in ([2]model.Desk_Vibe{.Sunshine, .Quiet_Linen}) {
			p := resolve_app_palette(dark, vibe)
			testing.expect_value(t, add_role_fetch_status_color(p, true, false, "Fetching posting details..."), p.fg2)
			testing.expect_value(t, add_role_fetch_status_color(p, false, true, "This posting appears closed; confirm on the company site or enter details manually."), p.coral_text)
			testing.expect_value(t, add_role_fetch_status_color(p, false, false, "Prefilled from URL — check work-mode wording (3 days per week in office)."), p.ochre)
			testing.expect_value(t, add_role_fetch_status_color(p, false, false, "Prefilled from URL. Review fields and click Save Role."), p.green_text)
		}
	}

	testing.expect_value(t, job_source_input_placeholder(.HN_Algolia), "e.g. remote staff")
	testing.expect_value(t, job_source_input_placeholder(.Ashby), "Board name, e.g. acme")
	testing.expect_value(t, job_source_input_placeholder(.Greenhouse), "Board name, e.g. acme")
	testing.expect_value(t, job_source_input_placeholder(.Lever), "Board name, e.g. acme")
	testing.expect_value(t, job_source_input_placeholder(.SmartRecruiters), "Board name, e.g. acme")
	testing.expect_value(t, job_source_input_placeholder(.Workable), "Board name, e.g. acme")
	testing.expect_value(t, job_source_input_placeholder(.Recruitee), "Subdomain, e.g. acme")
	testing.expect_value(t, job_source_input_placeholder(.Pinpoint), "Subdomain, e.g. acme")
	testing.expect_value(t, job_source_input_placeholder(.Careers_URL), "https://company.com/careers")
	testing.expect_value(t, job_source_input_placeholder(.RSS_Blog), "https://company.com/feed.xml")

	sub_msg, sub_ok := validate_job_source_input(.Pinpoint, "bad.slug")
	testing.expect(t, !sub_ok)
	testing.expect_value(t, sub_msg, "Enter just the company subdomain (letters, numbers, hyphens — e.g. acme)")

	ats_msg, ats_ok := validate_job_source_input(.Ashby, "bad/slug")
	testing.expect(t, !ats_ok)
	testing.expect_value(t, ats_msg, "Enter just the board name (letters, numbers, hyphens — e.g. acme)")
}
