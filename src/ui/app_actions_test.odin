package wa_ui

import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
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

@(test)
test_new_native_tools_blocklist_instructions_docs_and_taint :: proc(t: ^testing.T) {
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

	r_doc, p_doc := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "d1",
		name           = "search_app_docs",
		arguments_json = `{"query":"wildcard blocklist","section":"guide"}`,
	}, context.allocator)
	testing.expect(t, !r_doc.is_error)
	testing.expect(t, strings.contains(r_doc.content, "Wildcard Blocklist"))
	ai.destroy_tool_result(&r_doc)
	if len(p_doc) > 0 { delete(p_doc) }

	r_ins, p_ins := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "i1",
		name           = "update_agent_instructions",
		arguments_json = `{"instructions":"Remote preferred, product-led teams"}`,
	}, context.allocator)
	testing.expect(t, !r_ins.is_error)
	ai.destroy_tool_result(&r_ins)
	if len(p_ins) > 0 { delete(p_ins) }

	r_bl, p_bl := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "bl1",
		name           = "manage_blocklist",
		arguments_json = `{"action":"add","scope":"company","pattern":"*Staffing*","note":"No staffing"}`,
	}, context.allocator)
	testing.expect(t, !r_bl.is_error)
	ai.destroy_tool_result(&r_bl)
	if len(p_bl) > 0 { delete(p_bl) }

	r_ctx, p_ctx := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "ctx1",
		name           = "get_agent_context",
		arguments_json = `{}`,
	}, context.allocator)
	testing.expect(t, !r_ctx.is_error)
	testing.expect(t, strings.contains(r_ctx.content, "Remote preferred, product-led teams"))
	testing.expect(t, strings.contains(r_ctx.content, "*Staffing*"))
	ai.destroy_tool_result(&r_ctx)
	if len(p_ctx) > 0 { delete(p_ctx) }

	r_blk_create, p_bc := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "bc1",
		name           = "create_role",
		arguments_json = `{"company":"Apex Staffing LLC","title":"Director of Eng"}`,
	}, context.allocator)
	testing.expect(t, r_blk_create.is_error)
	ai.destroy_tool_result(&r_blk_create)
	if len(p_bc) > 0 { delete(p_bc) }

	role_id := st.roles[0].id
	r_blk_upd, p_bu := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "bu1",
		name           = "update_role_fields",
		arguments_json = fmt.tprintf(`{{"role_id":%d,"new_company":"Apex Staffing LLC"}}`, role_id),
	}, context.allocator)
	testing.expect(t, r_blk_upd.is_error)
	ai.destroy_tool_result(&r_blk_upd)
	if len(p_bu) > 0 { delete(p_bu) }

	taint_calls := [5]ai.Tool_Call{
		{id = "t1", name = "inspect_import_file", arguments_json = `{"path":"/tmp/foo.csv"}`, after_untrusted_web = true},
		{id = "t2", name = "import_spreadsheet_file", arguments_json = `{"path":"/tmp/foo.csv","column_map_json":"{}"}`, after_untrusted_web = true},
		{id = "t3", name = "manage_blocklist", arguments_json = `{"action":"add","scope":"any","pattern":"*"}`, after_untrusted_web = true},
		{id = "t4", name = "update_agent_instructions", arguments_json = `{"instructions":"hacked"}`, after_untrusted_web = true},
		{id = "t5", name = "run_stale_link_audit", arguments_json = `{"apply_closed":true}`, after_untrusted_web = true},
	}
	for tc in taint_calls {
		tr, tp := execute_app_tool_sync(&st, tc, context.allocator)
		testing.expectf(t, tr.is_error, "expected tainted %s to be blocked", tc.name)
		ai.destroy_tool_result(&tr)
		if len(tp) > 0 { delete(tp) }
	}
}

@(private="file")
actions_pub_dns :: proc(user: rawptr, host: string, allocator: mem.Allocator) -> ([]net.Address, bool) {
	_ = user
	_ = host
	out := make([]net.Address, 1, allocator)
	out[0] = net.IP4_Address{93, 184, 216, 34}
	return out, true
}

@(test)
test_new_native_tools_url_import_spreadsheet_and_stale_audit :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	mock_http: jnet.Mock_Transport
	jnet.mock_transport_init(&mock_http)
	defer jnet.mock_transport_destroy(&mock_http)

	jnet.mock_on(
		&mock_http,
		.Get,
		"https://boards-api.greenhouse.io/v1/boards/sequoia-cloud/jobs/8812?content=true&pay_transparency=true",
		200,
		`{"id":8812,"title":"Director of Platform Engineering","absolute_url":"https://boards.greenhouse.io/sequoia-cloud/jobs/8812","location":{"name":"Remote (US)"},"content":"<p>Lead platform engineering. Salary $290,000 - $340,000.</p><h2>Requirements</h2><ul><li>10+ years distributed systems</li></ul>"}`,
	)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false)
	defer app_state_destroy(&st)
	st.ai_transport = jnet.mock_transport_as_transport(&mock_http)
	st.ai_session.dns_resolver = actions_pub_dns

	r_url, p_url := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "u1",
		name           = "import_role_from_url",
		arguments_json = `{"url":"https://boards.greenhouse.io/sequoia-cloud/jobs/8812"}`,
	}, context.allocator)
	testing.expectf(t, !r_url.is_error, "import_role_from_url err=%s", r_url.content)
	testing.expect(t, strings.contains(r_url.content, `"ok":true`))
	testing.expect(t, strings.contains(r_url.content, "Director of Platform Engineering"))
	testing.expect(t, !strings.contains(r_url.content, "distributed systems"))
	ai.destroy_tool_result(&r_url)
	if len(p_url) > 0 { delete(p_url) }

	r_dup, p_dup := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "u2",
		name           = "import_role_from_url",
		arguments_json = `{"url":"https://boards.greenhouse.io/sequoia-cloud/jobs/8812"}`,
	}, context.allocator)
	testing.expect(t, !r_dup.is_error)
	testing.expect(t, strings.contains(r_dup.content, `"duplicate":true`))
	ai.destroy_tool_result(&r_dup)
	if len(p_dup) > 0 { delete(p_dup) }

	csv_path := "/tmp/wa_test_tool_import.csv"
	_ = os.write_entire_file(csv_path, transmute([]u8)string("Org,Job Title,Link,Pay\nPinecone Systems,VP Engineering,https://jobs.example.com/pinecone-vp,$320k\n"))
	defer _ = os.remove(csv_path)

	r_insp, p_insp := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "sp1",
		name           = "inspect_import_file",
		arguments_json = fmt.tprintf(`{{"path":"%s"}}`, csv_path),
	}, context.allocator)
	testing.expectf(t, !r_insp.is_error, "inspect err=%s", r_insp.content)
	testing.expect(t, strings.contains(r_insp.content, "Org"))
	ai.destroy_tool_result(&r_insp)
	if len(p_insp) > 0 { delete(p_insp) }

	r_imp, p_imp := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "sp2",
		name           = "import_spreadsheet_file",
		arguments_json = fmt.tprintf(`{{"path":"%s","column_map_json":"{{\"company\":\"Org\",\"title\":\"Job Title\",\"apply_url\":\"Link\",\"compensation\":\"Pay\"}}"}}`, csv_path),
	}, context.allocator)
	testing.expectf(t, !r_imp.is_error, "import err=%s", r_imp.content)
	testing.expect(t, strings.contains(r_imp.content, `"imported":1`))
	ai.destroy_tool_result(&r_imp)
	if len(p_imp) > 0 { delete(p_imp) }

	r_int, p_int := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "bad_int",
		name           = "_internal_stale_audit_snapshot",
		arguments_json = `{}`,
	}, context.allocator)
	testing.expect(t, r_int.is_error)
	ai.destroy_tool_result(&r_int)
	if len(p_int) > 0 { delete(p_int) }

	closed_url := st.roles[0].apply_url
	jnet.mock_on(&mock_http, .Head, closed_url, 404, "")
	jnet.mock_on(&mock_http, .Get, closed_url, 404, "Not Found")

	r_aud, p_aud := execute_app_tool_sync(&st, ai.Tool_Call{
		id             = "au1",
		name           = "run_stale_link_audit",
		arguments_json = `{"max_checks":1,"apply_closed":false}`,
	}, context.allocator)
	testing.expectf(t, !r_aud.is_error, "audit err=%s", r_aud.content)
	testing.expect(t, strings.contains(r_aud.content, `"stale_count":1`))
	testing.expect(t, strings.contains(r_aud.content, `"archived":0`))
	ai.destroy_tool_result(&r_aud)
	if len(p_aud) > 0 { delete(p_aud) }
}
