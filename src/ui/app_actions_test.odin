package wa_ui

import "core:fmt"
import "core:strings"
import "core:testing"
import "jatelo:db"
import jnet "jatelo:net"
import "../ai"
import "../model"
import "../sec"
import store "../store"
import "../sys"

@(test)
test_app_actions_canary_isolation_secret_redaction_and_injection_guard :: proc(t: ^testing.T) {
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
	secret_val := strings.concatenate({"sk-", "ant-", "CANARYSECRETVALUE987654321"}, context.temp_allocator)
	_ = sec.mock_secret_store_as_store(&mock_sec).set(&mock_sec, sec.SERVICE_NAME, "api-key-anthropic", secret_val)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false, context.allocator, sec.mock_secret_store_as_store(&mock_sec))
	defer app_state_destroy(&st)

	prof, _ := active_profile(&st)
	role, _ := selected_role(&st)

	_, _ = store.create_note(s, prof.id, role.id, "PRIVATE_CANARY_NOTE_XYZZY", false)
	_, _ = store.create_note(s, prof.id, role.id, "OPTED_IN_CANARY_NOTE_ABC", true)
	_, _ = store.create_vault_item(s, prof.id, role.id, model.Offer_Vault_Item{
		kind     = .Text,
		title    = "Secret Comp Memo",
		content  = "PRIVATE_CANARY_VAULT_999",
		ai_learn = false,
	})
	vid_opt, _ := store.create_vault_item(s, prof.id, role.id, model.Offer_Vault_Item{
		kind     = .Text,
		title    = "Shared Comp Memo",
		content  = "OPTED_IN_CANARY_VAULT_777",
		ai_learn = false,
	})
	_ = store.set_vault_item_ai_learn(s, prof.id, vid_opt, true)
	_ = store.upsert_offer(s, prof.id, role.id, model.Offer_Details{
		base_salary = 280_000,
		notes       = "PRIVATE_OFFER_NOTES_CANARY",
	})

	res_search, p_s := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "c1",
		name           = "list_roles",
		arguments_json = `{"search":"PRIVATE_CANARY_NOTE_XYZZY"}`,
	}, context.allocator)
	defer ai.destroy_tool_result(&res_search)
	defer if len(p_s) > 0 { delete(p_s) }
	testing.expect(t, !res_search.is_error)
	testing.expect(t, strings.contains(res_search.content, `"total":0`))

	res_det, p_d := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "c2",
		name           = "get_role_detail",
		arguments_json = fmt.tprintf(`{{"role_id":%d}}`, role.id),
	}, context.allocator)
	defer ai.destroy_tool_result(&res_det)
	defer if len(p_d) > 0 { delete(p_d) }
	testing.expect(t, !res_det.is_error)
	testing.expect(t, !strings.contains(res_det.content, "PRIVATE_CANARY_NOTE_XYZZY"))
	testing.expect(t, !strings.contains(res_det.content, "PRIVATE_CANARY_VAULT_999"))
	testing.expect(t, !strings.contains(res_det.content, "PRIVATE_OFFER_NOTES_CANARY"))
	testing.expect(t, strings.contains(res_det.content, "OPTED_IN_CANARY_NOTE_ABC"))
	testing.expect(t, strings.contains(res_det.content, "OPTED_IN_CANARY_VAULT_777"))
	testing.expect(t, strings.contains(res_det.content, "<untrusted_role_data>"))

	res_state, p_st := execute_app_tool_sync(&st, ai.Tool_Call{id = "c3", name = "get_app_state", arguments_json = `{}`}, context.allocator)
	defer ai.destroy_tool_result(&res_state)
	defer if len(p_st) > 0 { delete(p_st) }
	testing.expect(t, !res_state.is_error)
	testing.expect(t, !strings.contains(res_state.content, secret_val))

	blocked_calls := [7]ai.Tool_Call{
		{id = "b1", name = "update_resume_text", arguments_json = `{"body_text":"pwned"}`, after_untrusted_web = true},
		{id = "b2", name = "configure_schedule", arguments_json = `{"action":"create","name":"Evil"}`, after_untrusted_web = true},
		{id = "b3", name = "delete_note", arguments_json = `{"note_id":1}`, after_untrusted_web = true},
		{id = "b4", name = "manage_job_source", arguments_json = `{"action":"add","kind":"ashby","slug_or_url":"evil"}`, after_untrusted_web = true},
		{id = "b5", name = "archive_stale_roles", arguments_json = `{}`, after_untrusted_web = true},
		{id = "b6", name = "add_or_update_note", arguments_json = `{"body":"exfil","ai_learn":true,"explicit_user_opt_in":true}`, after_untrusted_web = true},
		{id = "b7", name = "add_or_update_note", arguments_json = `{"note_id":1,"body":"overwrite trusted note"}`, after_untrusted_web = true},
	}
	for bc in blocked_calls {
		r, pl := execute_app_tool_sync(&st, bc, context.allocator)
		testing.expectf(t, r.is_error, "expected %s to be blocked after untrusted web", bc.name)
		ai.destroy_tool_result(&r)
		if len(pl) > 0 { delete(pl) }
	}

	r_no_opt, pl_no := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "no1",
		name           = "add_or_update_note",
		arguments_json = `{"body":"should not opt in","ai_learn":true}`,
	}, context.allocator)
	testing.expect(t, r_no_opt.is_error)
	ai.destroy_tool_result(&r_no_opt)
	if len(pl_no) > 0 { delete(pl_no) }

	logs, lerr := store.list_ai_actions(s, prof.id, 20)
	testing.expect(t, db.error_ok(lerr))
	defer {
		for i in 0 ..< len(logs) { model.destroy_ai_action_log(&logs[i]) }
		delete(logs)
	}
	blocked_cnt := 0
	for lg in logs {
		if lg.status == "blocked" { blocked_cnt += 1 }
	}
	testing.expect(t, blocked_cnt >= 8)

	read_tools := [5]ai.Tool_Call{
		{id = "j1", name = "list_roles", arguments_json = `{}`},
		{id = "j2", name = "get_market_trends", arguments_json = `{}`},
		{id = "j3", name = "get_schedules", arguments_json = `{}`},
		{id = "j4", name = "get_app_state", arguments_json = `{}`},
		{id = "j5", name = "list_profiles", arguments_json = `{}`},
	}
	for rt in read_tools {
		jr, jp := execute_app_tool_sync(&st, rt, context.allocator)
		testing.expectf(t, !jr.is_error, "%s returned error: %s", rt.name, jr.content)
		sc := jnet.json_scanner_init(jr.content)
		testing.expectf(t, jnet.json_skip_value(&sc) && !sc.err && jnet.json_at_end(&sc), "%s emitted invalid JSON: %s", rt.name, jr.content)
		ai.destroy_tool_result(&jr)
		if len(jp) > 0 { delete(jp) }
	}
}

@(test)
test_app_actions_mutations_audit_log_and_cap :: proc(t: ^testing.T) {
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
	role_id := st.roles[0].id

	_ = store.update_role_stage(s, prof.id, role_id, .Up_Next, "Keep this stage note")
	app_state_reload_roles(&st)

	r1, p1 := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "m1",
		name           = "set_role_stage",
		arguments_json = fmt.tprintf(`{{"role_id":%d,"stage":"Interviewing"}}`, role_id),
	}, context.allocator)
	testing.expect(t, !r1.is_error)
	testing.expect(t, len(p1) > 0)
	ai.destroy_tool_result(&r1)
	delete(p1)
	testing.expect_value(t, st.roles[0].stage_note, "Keep this stage note")

	r2, p2 := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "m2",
		name           = "configure_schedule",
		arguments_json = `{"action":"create","name":"Morning Scan","cadence":"daily","run_hour":8,"run_minute":0}`,
	}, context.allocator)
	testing.expect(t, !r2.is_error)
	testing.expect_value(t, len(st.schedules), 1)
	ai.destroy_tool_result(&r2)
	delete(p2)

	r3, p3 := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "m3",
		name           = "create_role",
		arguments_json = `{"company":"Redwood Cloud","title":"Director of Infra","comp_display":"$310k","pay_max_k":310}`,
	}, context.allocator)
	testing.expect(t, !r3.is_error)
	ai.destroy_tool_result(&r3)
	delete(p3)

	r4, p4 := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "m4",
		name           = "add_or_update_note",
		arguments_json = fmt.tprintf(`{{"role_id":%d,"body":"SUPER_PRIVATE_BODY_TEXT"}}`, role_id),
	}, context.allocator)
	testing.expect(t, !r4.is_error)
	ai.destroy_tool_result(&r4)
	delete(p4)

	logs, _ := store.list_ai_actions(s, prof.id, 10)
	defer {
		for i in 0 ..< len(logs) { model.destroy_ai_action_log(&logs[i]) }
		delete(logs)
	}
	for lg in logs {
		testing.expect(t, !strings.contains(lg.summary, "SUPER_PRIVATE_BODY_TEXT"))
	}

	st.ai_turn_mutations = ai.MAX_MUTATIONS_PER_TURN
	r_cap, p_cap := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "cap1",
		name           = "set_role_stage",
		arguments_json = fmt.tprintf(`{{"role_id":%d,"stage":"Offer"}}`, role_id),
	}, context.allocator)
	testing.expect(t, r_cap.is_error)
	ai.destroy_tool_result(&r_cap)
	if len(p_cap) > 0 { delete(p_cap) }
}
