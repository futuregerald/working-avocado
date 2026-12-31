package wa_ui

import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import jatelo "jatelo:."
import cav "jatelo:cavendish"
import "jatelo:db"
import jnet "jatelo:net"
import "jatelo:ui"
import "../ai"
import "../hunt"
import "../model"
import "../sec"
import store "../store"
import "../sys"
import "../voice"

@(private="file")
@(thread_local)
tl_p5_state: ^App_State

@(private="file")
p5_test_view :: proc() -> ui.Node {
	return workbench_view(tl_p5_state)
}

@(private="file")
p5_pub_dns :: proc(user: rawptr, host: string, allocator: mem.Allocator) -> ([]net.Address, bool) {
	_ = user
	_ = host
	out := make([]net.Address, 1, allocator)
	out[0] = net.IP4_Address{93, 184, 216, 34}
	return out, true
}

@(private="file")
P5_Scripted_HTTP :: struct {
	resps: []string,
}

@(private="file")
p5_http_handler :: proc(req: jnet.Request, attempt: int, user: rawptr, allocator: mem.Allocator) -> jnet.Response {
	_ = req
	sh := cast(^P5_Scripted_HTTP)user
	idx := clamp(attempt - 1, 0, len(sh.resps) - 1)
	body := sh.resps[idx]
	b := make([]u8, len(body), allocator)
	copy(b, transmute([]u8)body)
	return jnet.Response{status_code = 200, body = b, allocator = allocator}
}

@(private="file")
step_until_p5_idle :: proc(ta: ^jatelo.Test_App, st: ^App_State, max_iters := 160) {
	for _ in 0 ..< max_iters {
		jatelo.test_app_advance_ms(ta, 16)
		if st.ai_active_purpose == .None && !st.ask_busy && !st.voice_transcribing && hunt.runner_status(&st.hunt_runner) == .Idle {
			jatelo.test_app_advance_ms(ta, 16)
			return
		}
		time.sleep(5 * time.Millisecond)
	}
}

@(test)
test_phase5_e2e_voice_to_ai_schedule_and_stage_mutation :: proc(t: ^testing.T) {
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
	fake_key := strings.concatenate({"sk-", "ant-", "phase5-e2e-key-0123456789"}, context.temp_allocator)
	_ = sec_store.set(sec_store.user, sec.SERVICE_NAME, "api-key-anthropic", fake_key)

	samples := make([]i16, 3200, context.temp_allocator)
	for i in 0 ..< len(samples) {
		samples[i] = 10000 if (i % 2 == 0) else -10000
	}
	mock_audio: sys.Mock_Audio_Capture
	sys.mock_audio_capture_init(&mock_audio, samples)
	defer sys.mock_audio_capture_destroy(&mock_audio)

	mock_stt := voice.Mock_STT_Engine{
		transcript = "Schedule a daily hunt at 8:00 and move Northstar Cloud to Interviewing",
	}

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	resps := [2]string{
		`{"id":"m1","content":[` +
			`{"type":"tool_use","id":"tu_1","name":"configure_schedule","input":{"action":"create","name":"Daily Morning Hunt","cadence":"daily","run_hour":8,"run_minute":0}},` +
			`{"type":"tool_use","id":"tu_2","name":"set_role_stage","input":{"company":"Northstar Cloud","stage":"Interviewing"}}` +
			`],"stop_reason":"tool_use"}`,
		`{"id":"m2","content":[{"type":"text","text":"All set: created Daily 08:00 schedule and moved Northstar Cloud to Interviewing."}],"stop_reason":"end_turn"}`,
	}
	sh := P5_Scripted_HTTP{resps = resps[:]}
	jnet.mock_on_handler(&mt, .Post, "https://api.anthropic.com/v1/messages", p5_http_handler, &sh)

	st: App_State
	app_state_init(
		&st,
		s,
		sys.mock_platform_ops(&mock_plat),
		false,
		context.allocator,
		sec_store,
		jnet.mock_transport_as_transport(&mt),
		nil,
		{},
		sys.mock_audio_capture_as_ops(&mock_audio),
		voice.mock_stt_engine_as_engine(&mock_stt),
	)
	defer app_state_destroy(&st)
	st.ai_session.dns_resolver = p5_pub_dns
	set_owned_str(&st.settings.provider_mode, "direct", st.allocator)
	set_owned_str(&st.settings.ai_engine, "Anthropic", st.allocator)

	tl_p5_state = &st
	defer tl_p5_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = p5_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	testing.expect(t, jatelo.test_app_click(&ta, "hdr-ask-btn"))
	for _ in 0 ..< 14 { jatelo.test_app_advance_ms(&ta, 16) }
	testing.expect(t, st.ask_drawer_open)

	testing.expect(t, jatelo.test_app_click(&ta, "ask-voice-btn"))
	jatelo.test_app_advance_ms(&ta, 16)
	testing.expect(t, st.voice_listening)

	testing.expect(t, jatelo.test_app_click(&ta, "ask-voice-btn"))
	step_until_p5_idle(&ta, &st)
	testing.expect_value(t, st.ask_prompt_draft, "Schedule a daily hunt at 8:00 and move Northstar Cloud to Interviewing")

	testing.expect(t, jatelo.test_app_click(&ta, "ask-send-btn"))
	step_until_p5_idle(&ta, &st)

	prof, _ := active_profile(&st)
	testing.expect_value(t, len(st.schedules), 1)
	testing.expect_value(t, st.schedules[0].run_hour, 8)
	testing.expect_value(t, st.schedules[0].run_minute, 0)
	testing.expect_value(t, st.schedules[0].cadence, model.Schedule_Cadence.Daily)

	moved_northstar := false
	for r in st.roles {
		if strings.contains(r.company, "Northstar Cloud") {
			testing.expect_value(t, r.stage, model.Stage.Interviewing)
			moved_northstar = true
		}
	}
	testing.expect(t, moved_northstar)
	testing.expect(t, len(st.ask_action_pills) >= 2)

	db_logs, lerr := store.list_ai_actions(s, prof.id, 10)
	testing.expect(t, db.error_ok(lerr))
	defer {
		for i in 0 ..< len(db_logs) { model.destroy_ai_action_log(&db_logs[i]) }
		delete(db_logs)
	}
	testing.expect(t, len(db_logs) >= 2)
}

@(test)
test_phase5_acp_mcp_bridge_e2e :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mock_bin := os.get_env("WA_MOCK_ACP_BIN", context.temp_allocator)
	if len(mock_bin) == 0 {
		return
	}

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	argv := [1]string{mock_bin}
	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false, context.allocator, {}, {}, argv[:])
	defer app_state_destroy(&st)
	set_owned_str(&st.settings.provider_mode, "acp", st.allocator)
	set_owned_str(&st.settings.ai_engine, "acp-claude", st.allocator)

	tl_p5_state = &st
	defer tl_p5_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = p5_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	st.ask_drawer_open = true
	for _ in 0 ..< 10 { jatelo.test_app_advance_ms(&ta, 16) }

	app_state_send_ask_prompt(&st, "PERSIST_PROBE TURN1_WORKSPACE_CTX first turn")
	step_until_p5_idle(&ta, &st)

	testing.expect(t, st.mcp_ipc.running)
	testing.expect(t, len(st.acp_discovered_options.models) >= 2)
	testing.expect(t, len(st.acp_discovered_options.thinking_levels) >= 4)
	testing.expect(t, len(st.ask_messages) >= 2)
	reply1 := st.ask_messages[len(st.ask_messages) - 1].content
	testing.expectf(t, strings.contains(reply1, "turn=1") && strings.contains(reply1, "mcp=true"), "reply1=%s", reply1)

	app_state_send_ask_prompt(&st, "PERSIST_PROBE second turn")
	step_until_p5_idle(&ta, &st)
	reply2 := st.ask_messages[len(st.ask_messages) - 1].content
	testing.expectf(t, strings.contains(reply2, "turn=2") && strings.contains(reply2, "has_ctx=false"), "reply2=%s", reply2)

	pid_idx1 := strings.index(reply1, "pid=")
	pid_end1 := strings.index(reply1, " turn=")
	pid_idx2 := strings.index(reply2, "pid=")
	pid_end2 := strings.index(reply2, " turn=")
	testing.expect(t, pid_idx1 >= 0 && pid_end1 > pid_idx1 && pid_idx2 >= 0 && pid_end2 > pid_idx2)
	pid1 := reply1[pid_idx1:pid_end1]
	pid2 := reply2[pid_idx2:pid_end2]
	testing.expect_value(t, pid1, pid2)

	app_state_send_ask_prompt(&st, "SLOW_STREAM keep turn active for live IPC")
	jatelo.test_app_advance_ms(&ta, 16)
	testing.expect(t, st.ask_busy)

	bad_req := ai.mcp_encode_ipc_request("wrong-token", "list_roles", "{}", context.temp_allocator)
	bad_raw, bad_ok := sys.ipc_client_call(st.mcp_ipc.address, bad_req, 5000, nil, context.temp_allocator)
	testing.expect(t, bad_ok)
	bad_resp, bad_dec := ai.mcp_decode_ipc_response(bad_raw, context.temp_allocator)
	testing.expect(t, bad_dec && (!bad_resp.ok || bad_resp.is_error))

	IPC_Call_Ctx :: struct {
		addr:  string,
		line:  string,
		alloc: mem.Allocator,
		reply: string,
		ok:    bool,
	}
	run_ipc_while_stepping :: proc(ta: ^jatelo.Test_App, addr: string, line: string) -> (string, bool) {
		c := IPC_Call_Ctx{addr = addr, line = line, alloc = context.allocator}
		th := thread.create(proc(t: ^thread.Thread) {
			cc := cast(^IPC_Call_Ctx)t.data
			cc.reply, cc.ok = sys.ipc_client_call(cc.addr, cc.line, 10_000, nil, cc.alloc)
		})
		th.data = &c
		thread.start(th)
		for _ in 0 ..< 150 {
			jatelo.test_app_advance_ms(ta, 16)
			if thread.is_done(th) {
				break
			}
			time.sleep(5 * time.Millisecond)
		}
		thread.join(th)
		thread.destroy(th)
		return c.reply, c.ok
	}

	move_req := ai.mcp_encode_ipc_request(st.mcp_ipc.token, "set_role_stage", `{"company":"Northstar Cloud","stage":"Interviewing"}`, context.temp_allocator)
	move_raw, move_ok := run_ipc_while_stepping(&ta, st.mcp_ipc.address, move_req)
	defer if len(move_raw) > 0 { delete(move_raw) }
	testing.expect(t, move_ok)
	move_resp, move_dec := ai.mcp_decode_ipc_response(move_raw, context.temp_allocator)
	testing.expectf(t, move_dec && move_resp.ok && !move_resp.is_error, "move_raw=%s", move_raw)

	create_req := ai.mcp_encode_ipc_request(st.mcp_ipc.token, "create_role", `{"company":"LiveStream Labs","title":"VP Engineering"}`, context.temp_allocator)
	create_raw, create_ok := run_ipc_while_stepping(&ta, st.mcp_ipc.address, create_req)
	defer if len(create_raw) > 0 { delete(create_raw) }
	testing.expect(t, create_ok)
	create_resp, create_dec := ai.mcp_decode_ipc_response(create_raw, context.temp_allocator)
	testing.expectf(t, create_dec && create_resp.ok && !create_resp.is_error, "create_raw=%s", create_raw)
	jatelo.test_app_advance_ms(&ta, 16)
	testing.expect_value(t, st.ask_roles_saved_this_turn, 1)

	sync.mutex_lock(&st.mcp_turn.mu)
	st.mcp_turn.saw_untrusted_web = true
	sync.mutex_unlock(&st.mcp_turn.mu)
	taint_req := ai.mcp_encode_ipc_request(st.mcp_ipc.token, "update_resume_text", `{"body_text":"blocked after web"}`, context.temp_allocator)
	taint_raw, taint_ok := run_ipc_while_stepping(&ta, st.mcp_ipc.address, taint_req)
	defer if len(taint_raw) > 0 { delete(taint_raw) }
	testing.expect(t, taint_ok)
	taint_resp, taint_dec := ai.mcp_decode_ipc_response(taint_raw, context.temp_allocator)
	testing.expect(t, taint_dec && taint_resp.is_error)

	app_state_cancel_ai(&st)
	step_until_p5_idle(&ta, &st)

	moved := false
	for r in st.roles {
		if strings.contains(r.company, "Northstar Cloud") {
			testing.expect_value(t, r.stage, model.Stage.Interviewing)
			moved = true
		}
	}
	testing.expect(t, moved)

	prof, _ := active_profile(&st)
	logs, lerr := store.list_ai_actions(s, prof.id, 10)
	testing.expect(t, db.error_ok(lerr))
	defer {
		for i in 0 ..< len(logs) { model.destroy_ai_action_log(&logs[i]) }
		delete(logs)
	}
	saw_acp := false
	for lg in logs {
		if lg.tool_name == "set_role_stage" && lg.origin == "acp" {
			saw_acp = true
		}
	}
	testing.expect(t, saw_acp)

	app_state_clear_ask_chat(&st)
	app_state_send_ask_prompt(&st, "PERSIST_PROBE after clear")
	step_until_p5_idle(&ta, &st)
	reply3 := st.ask_messages[len(st.ask_messages) - 1].content
	testing.expectf(t, strings.contains(reply3, "turn=1"), "expected reset turn=1 after clear, got %s", reply3)
	pid_idx3 := strings.index(reply3, "pid=")
	pid_end3 := strings.index(reply3, " turn=")
	testing.expect(t, pid_idx3 >= 0 && pid_end3 > pid_idx3)
	testing.expect(t, reply3[pid_idx3:pid_end3] != pid1)
}

@(test)
test_phase5_voice_queue_search_and_notes_and_settings :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	samples := make([]i16, 2400, context.temp_allocator)
	for i in 0 ..< len(samples) {
		samples[i] = 9000 if (i % 2 == 0) else -9000
	}
	mock_audio: sys.Mock_Audio_Capture
	sys.mock_audio_capture_init(&mock_audio, samples)
	defer sys.mock_audio_capture_destroy(&mock_audio)

	mock_stt := voice.Mock_STT_Engine{transcript = "Northstar"}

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
		{},
		sys.mock_audio_capture_as_ops(&mock_audio),
		voice.mock_stt_engine_as_engine(&mock_stt),
	)
	defer app_state_destroy(&st)

	tl_p5_state = &st
	defer tl_p5_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = p5_test_view,
	}, viewport = {1024, 720}))
	defer jatelo.test_app_destroy(&ta)

	jatelo.test_app_advance_ms(&ta, 16)
	testing.expect(t, jatelo.test_app_click(&ta, "queue-voice-btn"))
	jatelo.test_app_advance_ms(&ta, 16)
	testing.expect(t, st.voice_listening)

	testing.expect(t, jatelo.test_app_click(&ta, "queue-voice-btn"))
	step_until_p5_idle(&ta, &st)
	testing.expect_value(t, st.search_query, "Northstar")
	testing.expect(t, len(st.visible_role_indices) >= 1)

	set_owned_str(&st.search_query, "", st.allocator)
	app_state_recompute_visible_roles(&st)

	st.detail_tab = .Notes
	mock_stt.transcript = "Strong platform engineering culture"
	jatelo.test_app_advance_ms(&ta, 16)
	testing.expect(t, jatelo.test_app_click(&ta, "notes-voice-btn"))
	jatelo.test_app_advance_ms(&ta, 16)
	testing.expect(t, st.voice_listening)
	testing.expect(t, jatelo.test_app_click(&ta, "notes-voice-btn"))
	step_until_p5_idle(&ta, &st)
	testing.expect_value(t, st.new_note_draft, "Strong platform engineering culture")

	st.ask_drawer_open = true
	for _ in 0 ..< 12 { jatelo.test_app_advance_ms(&ta, 16) }
	app_state_toggle_voice(&st, .Ask_Composer)
	testing.expect(t, st.voice_listening)
	jatelo.test_app_press_key(&ta, .Escape)
	jatelo.test_app_advance_ms(&ta, 16)
	testing.expect(t, !st.voice_listening)
	testing.expect(t, st.ask_drawer_open)

	st.settings.voice_cloud_opt_in = true
	st.settings.voice_stt_mode = .Cloud
	app_state_persist_settings(&st)
	reloaded, rerr := store.load_settings(s, context.allocator)
	testing.expect(t, db.error_ok(rerr))
	defer model.destroy_settings(&reloaded)
	testing.expect_value(t, reloaded.voice_cloud_opt_in, true)
	testing.expect_value(t, reloaded.voice_stt_mode, model.Voice_STT_Mode.Cloud)
}

@(test)
test_phase5_in_app_schedule_catchup_and_ui_run_now :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	tmp_dir := fmt.tprintf("/tmp/wa-p5-sched-%d", os.get_pid())
	_ = os.remove_all(tmp_dir)
	_ = os.make_directory_all(tmp_dir)
	db_path := fmt.tprintf("%s/wa.db", tmp_dir)
	defer {
		_ = os.remove_all(tmp_dir)
	}

	s, err := store.open_store(db_path)
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	profs, _ := store.list_profiles(s, context.allocator)
	defer {
		for i in 0 ..< len(profs) { model.destroy_profile(&profs[i]) }
		delete(profs)
	}
	pid := profs[0].id
	_, _, _ = store.upsert_job_source(s, pid, model.Job_Source{
		kind        = .Ashby,
		slug_or_url = "cedar",
		label       = "Cedar",
		enabled     = true,
	})
	now_ts := time.to_unix_seconds(time.now())
	sid, serr := store.upsert_schedule(s, pid, model.Hunt_Schedule{
		name           = "Overdue Catchup",
		cadence        = .Daily,
		interval_hours = 24,
		run_hour       = 8,
		run_minute     = 0,
		enabled        = true,
		next_run_at    = now_ts - 120,
	})
	testing.expect(t, db.error_ok(serr))

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)
	ashby_body := `{"jobs":[{"title":"VP Infrastructure","location":"Remote US","isRemote":true,"jobUrl":"https://jobs.ashbyhq.com/cedar/vp-infra","descriptionHtml":"<p>Lead cloud platform.</p>"}]}`
	jnet.mock_on(&mt, .Get, "https://api.ashbyhq.com/posting-api/job-board/cedar?includeCompensation=true", 200, ashby_body)

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false, context.allocator, {}, jnet.mock_transport_as_transport(&mt))
	defer app_state_destroy(&st)
	st.ai_session.dns_resolver = p5_pub_dns
	st.view = .Trends

	tl_p5_state = &st
	defer tl_p5_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = p5_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	step_until_p5_idle(&ta, &st)

	testing.expect(t, len(st.schedule_runs) >= 1)
	testing.expect(t, st.schedules[0].next_run_at > now_ts)
	testing.expect(t, strings.contains(st.toast_title, "Scheduled hunt found"))
	testing.expect(t, app_state_export_schedule_for_device(&st, sid))
}

@(test)
test_schedule_idle_wake_deadline_and_backoff :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	now_unix := i64(1_700_000_000)
	now_ns := i64(50_000_000_000)

	w0, d0 := next_schedule_wake_ns(nil, now_unix, now_ns)
	testing.expect(t, w0 == 0 && !d0)

	disabled_only := [2]model.Hunt_Schedule{
		{id = 1, enabled = false, next_run_at = now_unix + 30},
		{id = 2, enabled = true, next_run_at = 0},
	}
	w1, d1 := next_schedule_wake_ns(disabled_only[:], now_unix, now_ns)
	testing.expect(t, w1 == 0 && !d1)

	mixed := [3]model.Hunt_Schedule{
		{id = 1, enabled = false, next_run_at = now_unix + 10},
		{id = 2, enabled = true, next_run_at = now_unix + 180},
		{id = 3, enabled = true, next_run_at = now_unix + 45},
	}
	w2, d2 := next_schedule_wake_ns(mixed[:], now_unix, now_ns)
	testing.expect(t, !d2 && w2 == now_ns + 45 * 1_000_000_000)

	far_future := [1]model.Hunt_Schedule{
		{id = 1, enabled = true, next_run_at = now_unix + 10_000},
	}
	w3, d3 := next_schedule_wake_ns(far_future[:], now_unix, now_ns)
	testing.expect(t, !d3 && w3 == now_ns + 3600 * 1_000_000_000)

	due_sched := [1]model.Hunt_Schedule{
		{id = 1, enabled = true, next_run_at = now_unix - 5},
	}
	w4, d4 := next_schedule_wake_ns(due_sched[:], now_unix, now_ns)
	testing.expect(t, d4 && w4 == now_ns)

	overflow_sched := [1]model.Hunt_Schedule{
		{id = 1, enabled = true, next_run_at = max(i64)},
	}
	w5, d5 := next_schedule_wake_ns(overflow_sched[:], -1000, now_ns)
	testing.expect(t, !d5 && w5 == now_ns + 3600 * 1_000_000_000)

	w6, d6 := next_schedule_wake_ns(far_future[:], now_unix, max(i64) - 1_000_000)
	testing.expect(t, !d6 && w6 == max(i64))

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	profs, _ := store.list_profiles(s, context.allocator)
	defer {
		for i in 0 ..< len(profs) { model.destroy_profile(&profs[i]) }
		delete(profs)
	}
	pid := profs[0].id
	cur_ts := time.to_unix_seconds(time.now())
	_, serr := store.upsert_schedule(s, pid, model.Hunt_Schedule{
		name           = "Future Wake",
		cadence        = .Daily,
		interval_hours = 24,
		run_hour       = 8,
		run_minute     = 0,
		enabled        = true,
		next_run_at    = cur_ts + 45,
	})
	testing.expect(t, db.error_ok(serr))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false)
	defer app_state_destroy(&st)
	st.settings.reduced_motion = true
	st.view = .Trends

	tl_p5_state = &st
	defer tl_p5_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = p5_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	ta.bundle.anim.reduced_motion = true
	jatelo.test_app_step_frame(&ta)
	dl_future := ta.ws_store.next_frame_deadline_ns
	testing.expect(t, dl_future != 1)
	testing.expect(t, dl_future >= ta.now_ns + 40_000_000_000 && dl_future <= ta.now_ns + 46_000_000_000)

	st.schedules[0].enabled = false
	jatelo.test_app_step_frame(&ta)
	testing.expect_value(t, ta.ws_store.next_frame_deadline_ns, i64(0))

	st.schedules[0].enabled = true
	st.schedules[0].id = 999_999
	st.schedules[0].next_run_at = cur_ts - 60
	jatelo.test_app_step_frame(&ta)
	testing.expect_value(t, ta.ws_store.next_frame_deadline_ns, ta.now_ns + 15_000_000_000)

	jatelo.test_app_advance_ms(&ta, 5000)
	testing.expect_value(t, ta.ws_store.next_frame_deadline_ns, st.last_schedule_tick_ns + 15_000_000_000)
}

@(private="file")
op_stub_runner :: proc(user: rawptr, op_uri: string, timeout_ms: i32, allocator: mem.Allocator) -> (string, int, sec.Sec_Error) {
	_ = user
	_ = op_uri
	_ = timeout_ms
	return strings.concatenate({"sk-", "ant-", "SHOULD_NEVER_GO_TO_OPENAI"}, allocator), 0, .None
}

@(test)
test_phase5_cloud_stt_blocks_cross_provider_1password_key_leak :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	mock_sec: sec.Mock_Secret_Store
	sec.mock_secret_store_init(&mock_sec)
	defer sec.mock_secret_store_destroy(&mock_sec)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false, context.allocator, sec.mock_secret_store_as_store(&mock_sec))
	defer app_state_destroy(&st)

	st.op_runner = op_stub_runner
	set_owned_str(&st.settings.vault_mode, "1password", st.allocator)
	set_owned_str(&st.settings.provider_mode, "direct", st.allocator)
	set_owned_str(&st.settings.ai_engine, "Anthropic", st.allocator)
	set_owned_str(&st.settings.op_secret_ref, "op://Private/Anthropic/api_key", st.allocator)
	st.settings.voice_cloud_opt_in = true
	st.settings.voice_stt_mode = .Cloud
	set_owned_str(&st.settings.voice_cloud_provider, "openai", st.allocator)

	key_mismatch := resolve_voice_cloud_api_key(&st, context.allocator)
	defer if len(key_mismatch) > 0 { delete(key_mismatch) }
	testing.expect_value(t, key_mismatch, "")

	set_owned_str(&st.settings.ai_engine, "OpenAI / Local", st.allocator)
	key_match := resolve_voice_cloud_api_key(&st, context.allocator)
	defer if len(key_match) > 0 { delete(key_match) }
	testing.expect(t, len(key_match) > 0)
}
