package wa_ui

import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import jatelo "jatelo:."
import cav "jatelo:cavendish"
import "jatelo:db"
import jnet "jatelo:net"
import "jatelo:scene"
import "jatelo:ui"
import "../ai"
import "../model"
import "../sec"
import store "../store"
import "../sys"

@(private="file")
@(thread_local)
tl_ai_state: ^App_State

@(private="file")
ai_test_view :: proc() -> ui.Node {
	return workbench_view(tl_ai_state)
}

@(private="file")
ai_pub_dns :: proc(user: rawptr, host: string, allocator: mem.Allocator) -> ([]net.Address, bool) {
	_ = user
	_ = host
	out := make([]net.Address, 1, allocator)
	out[0] = net.IP4_Address{104, 18, 7, 192}
	return out, true
}

@(private="file")
step_until_ai_idle :: proc(ta: ^jatelo.Test_App, st: ^App_State, max_iters := 120) {
	for _ in 0 ..< max_iters {
		jatelo.test_app_advance_ms(ta, 16)
		if st.ai_active_purpose == .None && !st.ask_busy && !st.letter_generating && !st.settings_conn_testing {
			jatelo.test_app_advance_ms(ta, 16)
			return
		}
		time.sleep(5 * time.Millisecond)
	}
}

@(private="package")
scroll_key_into_view :: proc(ta: ^jatelo.Test_App, key: string) {
	for _ in 0 ..< 32 {
		id, ok := jatelo.test_app_find_by_key(ta, key)
		if ok {
			rect, rok := jatelo.test_app_rect_for_id(ta, id)
			if rok && rect.h > 0 {
				if rect.y >= 240 && rect.y + rect.h <= 640 {
					return
				}
				dy := f32(-3) if rect.y + rect.h > 640 else f32(3)
				jatelo.test_app_scroll(ta, {720, 450}, {0, dy})
				jatelo.test_app_advance_ms(ta, 16)
				continue
			}
		}
		jatelo.test_app_scroll(ta, {720, 450}, {0, -3})
		jatelo.test_app_advance_ms(ta, 16)
	}
}

@(private="file")
click_seg_idx :: proc(ta: ^jatelo.Test_App, key: string, idx: int, total: int) -> bool {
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
test_ask_avocado_drawer_stream_privacy_and_profile_isolation :: proc(t: ^testing.T) {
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

	fake_key := strings.concatenate({"sk-", "ant-", "ui-test-key-1234567890ab"}, context.temp_allocator)
	testing.expect_value(t, sec_store.set(sec_store.user, sec.SERVICE_NAME, "api-key-anthropic", fake_key), sec.Sec_Error.None)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)
	jnet.mock_on(
		&mt,
		.Post,
		"https://api.anthropic.com/v1/messages",
		status_code = 200,
		body = `{"content":[{"type":"text","text":"Northstar Cloud aligns well with your platform leadership."}],"usage":{"input_tokens":120,"cache_creation_input_tokens":800,"cache_read_input_tokens":1400,"output_tokens":64}}`,
	)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false, context.allocator, sec_store, jnet.mock_transport_as_transport(&mt))
	defer app_state_destroy(&st)
	st.ai_session.dns_resolver = ai_pub_dns
	set_owned_str(&st.settings.provider_mode, "direct", st.allocator)
	set_owned_str(&st.settings.ai_engine, "Anthropic", st.allocator)

	prof, _ := active_profile(&st)
	role, _ := selected_role(&st)
	private_canary := "PRIVATE_UI_NOTE_DO_NOT_SEND_4411"
	_, nerr := store.create_note(s, prof.id, role.id, private_canary, false)
	testing.expect(t, db.error_ok(nerr))
	app_state_reload_selected_role_details(&st)

	tl_ai_state = &st
	defer tl_ai_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = ai_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	testing.expect(t, jatelo.test_app_click(&ta, "hdr-ask-btn"))
	for _ in 0 ..< 12 { jatelo.test_app_advance_ms(&ta, 16) }
	testing.expect(t, st.ask_drawer_open)
	jatelo.test_app_expect_text(t, &ta, "Only opted-in notes & vault items shared")

	_, has_clear_empty := jatelo.test_app_find_by_key(&ta, "ask-clear-btn")
	testing.expect(t, !has_clear_empty)

	if close_id, cok := jatelo.test_app_find_by_key(&ta, "ask-close-btn"); cok {
		if close_rect, rok := jatelo.test_app_rect_for_id(&ta, close_id); rok {
			testing.expect(t, close_rect.y >= 62)
		}
	}

	_ = jatelo.test_app_click(&ta, "ask-send-btn")
	jatelo.test_app_advance_ms(&ta, 16)
	testing.expect_value(t, len(st.ask_messages), 0)

	set_owned_str(&st.ask_prompt_draft, "Summarize fit and risks", st.allocator)
	jatelo.test_app_step_frame(&ta)
	testing.expect(t, jatelo.test_app_click(&ta, "ask-send-btn"))
	step_until_ai_idle(&ta, &st)

	testing.expect_value(t, len(st.ask_messages), 2)
	jatelo.test_app_expect_text(t, &ta, "Northstar Cloud aligns well with your platform leadership.")

	testing.expect(t, len(mt.captured) >= 1)
	req_body := string(mt.captured[len(mt.captured) - 1].body)
	testing.expect(t, !strings.contains(req_body, private_canary))
	testing.expect(t, strings.contains(req_body, `"cache_control":{"type":"ephemeral"}`))
	testing.expect(t, strings.count(req_body, `"cache_control":{"type":"ephemeral"}`) <= 4)
	_, has_beta := jnet.mock_last_captured_header(&mt, "anthropic-beta", context.temp_allocator)
	testing.expect(t, !has_beta)
	testing.expect_value(t, st.ai_last_usage.input_tokens, 2320)
	testing.expect_value(t, st.ai_last_usage.cache_creation_input_tokens, 800)
	testing.expect_value(t, st.ai_last_usage.cache_read_input_tokens, 1400)
	testing.expect_value(t, st.ai_last_usage.output_tokens, 64)
	testing.expect_value(t, st.ai_last_usage.total_tokens, 2384)

	testing.expect(t, len(st.profiles) >= 2)
	app_state_select_profile(&st, st.profiles[1].id)
	testing.expect_value(t, len(st.ask_messages), 0)

	app_state_select_profile(&st, st.profiles[0].id)
	set_owned_str(&st.ask_prompt_draft, "Quick follow-up", st.allocator)
	jatelo.test_app_step_frame(&ta)
	testing.expect(t, jatelo.test_app_click(&ta, "ask-send-btn"))
	step_until_ai_idle(&ta, &st)
	testing.expect_value(t, len(st.ask_messages), 2)

	clear_id, has_clear_id := jatelo.test_app_find_by_key(&ta, "ask-clear-btn")
	testing.expect(t, has_clear_id)
	testing.expect(t, jatelo.test_app_click(&ta, "ask-clear-btn"))
	jatelo.test_app_advance_ms(&ta, 16)
	jatelo.test_app_step_frame(&ta)
	testing.expect_value(t, len(st.ask_messages), 0)
	testing.expect_value(t, st.ai_last_usage.total_tokens, 0)
	clear_still_visible := false
	for n in scene.a11y_cur_nodes(&ta.bundle.a11y) {
		if n.id == clear_id {
			clear_still_visible = true
		}
	}
	testing.expect(t, !clear_still_visible)

	testing.expect(t, jatelo.test_app_click(&ta, "ask-prompt-input"))
	jatelo.test_app_advance_ms(&ta, 16)
	jatelo.test_app_press_key(&ta, .Escape)
	for _ in 0 ..< 14 { jatelo.test_app_advance_ms(&ta, 16) }
	testing.expect(t, !st.ask_drawer_open)

	prev_role := st.selected_role_id
	jatelo.test_app_press_key(&ta, .J)
	jatelo.test_app_advance_ms(&ta, 16)
	testing.expect(t, st.selected_role_id != prev_role)
}

@(test)
test_cover_letter_ai_draft_encrypts_to_sqlite_and_copies :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	db_path := fmt.tprintf("/tmp/wa-ui-cl-enc-%d.db", os.get_pid())
	_ = os.remove(db_path)
	_ = os.remove(strings.concatenate({db_path, "-wal"}, context.temp_allocator))
	_ = os.remove(strings.concatenate({db_path, "-shm"}, context.temp_allocator))
	defer {
		_ = os.remove(db_path)
		_ = os.remove(strings.concatenate({db_path, "-wal"}, context.temp_allocator))
		_ = os.remove(strings.concatenate({db_path, "-shm"}, context.temp_allocator))
	}

	raw_key: [sec.MASTER_KEY_BYTES]u8
	for i in 0 ..< len(raw_key) { raw_key[i] = u8(0x55 + i) }
	cipher: sec.Cipher
	testing.expect_value(t, sec.cipher_init_from_key(&cipher, raw_key[:]), sec.Sec_Error.None)
	defer sec.cipher_destroy(&cipher)

	s, err := store.open_store(db_path, nil, context.allocator, &cipher)
	testing.expect(t, db.error_ok(err))
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	mock_sec: sec.Mock_Secret_Store
	sec.mock_secret_store_init(&mock_sec)
	defer sec.mock_secret_store_destroy(&mock_sec)
	sec_store := sec.mock_secret_store_as_store(&mock_sec)

	fake_key := strings.concatenate({"sk-", "ant-", "letter-key-1234567890abcd"}, context.temp_allocator)
	testing.expect_value(t, sec_store.set(sec_store.user, sec.SERVICE_NAME, "api-key-anthropic", fake_key), sec.Sec_Error.None)

	letter_canary := "TAILORED_LETTER_CANARY_9876_CONFIDENTIAL_PROSE"
	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)
	jnet.mock_on(
		&mt,
		.Post,
		"https://api.anthropic.com/v1/messages",
		status_code = 200,
		body = strings.concatenate({`{"content":[{"type":"text","text":"`, letter_canary, `"}],"usage":{"input_tokens":80,"cache_creation_input_tokens":0,"cache_read_input_tokens":1100,"output_tokens":150}}`}, context.temp_allocator),
	)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false, context.allocator, sec_store, jnet.mock_transport_as_transport(&mt))
	st.ai_session.dns_resolver = ai_pub_dns
	set_owned_str(&st.settings.provider_mode, "direct", st.allocator)
	set_owned_str(&st.settings.ai_engine, "Anthropic", st.allocator)

	tl_ai_state = &st
	defer tl_ai_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = ai_test_view,
	}, viewport = {1440, 900}))

	jatelo.test_app_press_key(&ta, .N2)
	for _ in 0 ..< 6 { jatelo.test_app_advance_ms(&ta, 16) }
	testing.expect_value(t, st.detail_tab, Detail_Tab.Resume_Letter)
	jatelo.test_app_expect_text(t, &ta, "Save Letter")

	testing.expect(t, jatelo.test_app_click(&ta, "letter-draft-btn"))
	step_until_ai_idle(&ta, &st)

	testing.expect_value(t, st.cover_letter_draft, letter_canary)
	testing.expect_value(t, ta.clipboard, letter_canary)
	testing.expect_value(t, st.ai_last_usage.input_tokens, 1180)
	testing.expect_value(t, st.ai_last_usage.cache_read_input_tokens, 1100)
	testing.expect_value(t, st.ai_last_usage.output_tokens, 150)
	testing.expect_value(t, st.ai_last_usage.total_tokens, 1330)
	testing.expect(t, len(mt.captured) >= 1)
	cl_req_body := string(mt.captured[len(mt.captured) - 1].body)
	testing.expect(t, strings.contains(cl_req_body, `"cache_control":{"type":"ephemeral"}`))
	_, has_cl_beta := jnet.mock_last_captured_header(&mt, "anthropic-beta", context.temp_allocator)
	testing.expect(t, !has_cl_beta)

	jatelo.test_app_destroy(&ta)
	app_state_destroy(&st)
	store.close_store(s)

	raw_bytes, rerr := os.read_entire_file_from_path(db_path, context.temp_allocator)
	testing.expect(t, rerr == nil)
	testing.expect(t, !strings.contains(string(raw_bytes), letter_canary))
}

@(test)
test_private_local_settings_keychain_op_loopback_and_health_check :: proc(t: ^testing.T) {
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

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)
	jnet.mock_on(
		&mt,
		.Get,
		"https://api.anthropic.com/v1/models",
		status_code = 200,
		body = `{"data":[]}`,
	)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false, context.allocator, sec_store, jnet.mock_transport_as_transport(&mt))
	defer app_state_destroy(&st)
	st.ai_session.dns_resolver = ai_pub_dns

	tl_ai_state = &st
	defer tl_ai_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = ai_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	testing.expect(t, jatelo.test_app_click(&ta, "rail-settings-btn"))
	for _ in 0 ..< 10 { jatelo.test_app_advance_ms(&ta, 16) }
	testing.expect(t, st.settings_modal_open)

	scroll_key_into_view(&ta, "settings-provider-mode-seg")
	testing.expect(t, click_seg_idx(&ta, "settings-provider-mode-seg", 1, 2))
	for _ in 0 ..< 6 { jatelo.test_app_advance_ms(&ta, 16) }
	testing.expect_value(t, st.settings.provider_mode, "direct")
	testing.expect_value(t, app_state_active_provider(&st), ai.Provider_Kind.Direct_Anthropic)

	scroll_key_into_view(&ta, "settings-save-key-btn")
	secret_key := strings.concatenate({"sk-", "ant-", "settings-test-key-55667788"}, context.temp_allocator)
	set_owned_str(&st.settings_api_key_draft, secret_key, st.allocator)
	jatelo.test_app_step_frame(&ta)
	testing.expect(t, jatelo.test_app_click(&ta, "settings-save-key-btn"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta, 16) }

	testing.expect(t, st.settings_has_saved_key)
	testing.expect_value(t, len(st.settings_api_key_draft), 0)

	stored_k, kerr := sec_store.get(sec_store.user, sec.SERVICE_NAME, "api-key-anthropic", context.temp_allocator)
	testing.expect_value(t, kerr, sec.Sec_Error.None)
	testing.expect_value(t, stored_k, secret_key)

	vals, verr := db.query(string, s.conn, "SELECT value FROM app_settings", allocator = context.temp_allocator)
	testing.expect(t, db.error_ok(verr))
	for v in vals {
		testing.expect(t, !strings.contains(v, secret_key))
	}

	scroll_key_into_view(&ta, "settings-test-conn-btn")
	testing.expect(t, jatelo.test_app_click(&ta, "settings-test-conn-btn"))
	step_until_ai_idle(&ta, &st)
	conn_ok, has_conn := st.settings_conn_ok.?
	testing.expect(t, has_conn && conn_ok)

	scroll_key_into_view(&ta, "settings-under-the-hood-hdr")
	testing.expect(t, jatelo.test_app_click(&ta, "settings-under-the-hood-hdr"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta, 16) }
	scroll_key_into_view(&ta, "settings-vault-seg")
	testing.expect(t, click_seg_idx(&ta, "settings-vault-seg", 1, 2))
	for _ in 0 ..< 6 { jatelo.test_app_advance_ms(&ta, 16) }
	testing.expect_value(t, st.settings.vault_mode, "1password")

	pasted_bad_secret := strings.concatenate({"sk-", "ant-", "accidental-paste-into-op-ref"}, context.temp_allocator)
	set_owned_str(&st.settings.op_secret_ref, pasted_bad_secret, st.allocator)
	app_state_persist_settings(&st)
	loaded_bad, lb_err := store.load_settings(s, context.temp_allocator)
	testing.expect(t, db.error_ok(lb_err))
	testing.expect(t, !strings.contains(loaded_bad.op_secret_ref, pasted_bad_secret))

	set_owned_str(&st.settings.op_secret_ref, "op://Private/Anthropic/credential", st.allocator)
	app_state_persist_settings(&st)
	loaded_s, lerr := store.load_settings(s, context.temp_allocator)
	testing.expect(t, db.error_ok(lerr))
	testing.expect_value(t, loaded_s.op_secret_ref, "op://Private/Anthropic/credential")

	set_owned_str(&st.settings.ai_engine, "OpenAI / Local", st.allocator)
	set_owned_str(&st.settings.vault_mode, "keychain", st.allocator)
	set_owned_str(&st.settings.custom_base_url, "https://api.openai.com/v1", st.allocator)
	st.settings.allow_local_endpoint = true
	_, e_pub_nokey, _ := app_state_resolve_ai_config(&st, context.temp_allocator)
	testing.expect_value(t, e_pub_nokey, sec.Sec_Error.Not_Found)

	set_owned_str(&st.settings.custom_base_url, "http://127.0.0.1:11434/v1", st.allocator)
	st.settings.allow_local_endpoint = false
	_, e_blocked, _ := app_state_resolve_ai_config(&st, context.temp_allocator)
	testing.expect(t, e_blocked != .None)

	st.settings.allow_local_endpoint = true
	cfg_local, e_ok, _ := app_state_resolve_ai_config(&st, context.temp_allocator)
	testing.expect_value(t, e_ok, sec.Sec_Error.None)
	ai.destroy_inference_config(&cfg_local, context.temp_allocator)
}

@(test)
test_ask_drawer_markdown_rendering_streaming_and_safe_links :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	norm_bt := normalize_streaming_markdown("Intro\n```odin\nfmt.println(1)", context.temp_allocator)
	testing.expect(t, strings.has_suffix(norm_bt, "\n```"))

	norm_tilde := normalize_streaming_markdown("Intro\n~~~\nline one", context.temp_allocator)
	testing.expect(t, strings.has_suffix(norm_tilde, "\n~~~"))

	norm_closed := normalize_streaming_markdown("```odin\nx := 1\n```", context.temp_allocator)
	testing.expect_value(t, norm_closed, "```odin\nx := 1\n```")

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
	st.ask_drawer_open = true

	append(&st.ask_messages, ai.Chat_Message{
		role    = .User,
		content = strings.clone("Compare my options", st.allocator),
	})
	append(&st.ask_messages, ai.Chat_Message{
		role    = .Assistant,
		content = strings.clone("## Top Matches\n\n- **Northstar Cloud** uses `Odin` and [Career Page](https://example.com/job)\n\n| Role | Fit |\n|---|---|\n| Director | 92% |\n\n```sh\necho ready\n```", st.allocator),
	})
	set_owned_str(&st.ask_streaming_reply, "Streaming preview:\n```json\n{\"status\":\"ok\"}", st.allocator)
	st.ask_busy = true

	tl_ai_state = &st
	defer tl_ai_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = ai_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	for _ in 0 ..< 10 { jatelo.test_app_advance_ms(&ta, 16) }
	jatelo.test_app_expect_text(t, &ta, "Top Matches")
	jatelo.test_app_expect_text(t, &ta, "Northstar Cloud")
	jatelo.test_app_expect_text(t, &ta, "Director")

	st.settings.dark_theme = true
	jatelo.test_app_advance_ms(&ta, 16)
	jatelo.test_app_expect_text(t, &ta, "Top Matches")

	on_ask_md_link("javascript:alert(1)", &st)
	testing.expect_value(t, len(mock_plat.opened_urls), 0)
	on_ask_md_link("https://example.com/job", &st)
	testing.expect_value(t, len(mock_plat.opened_urls), 1)
	testing.expect_value(t, mock_plat.opened_urls[0], "https://example.com/job")
}

@(test)
test_per_activity_model_and_thinking_routing_ui :: proc(t: ^testing.T) {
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
	set_owned_str(&st.settings.provider_mode, "acp", st.allocator)
	set_owned_str(&st.settings.ai_engine, "Antigravity (ACP)", st.allocator)
	set_owned_str(&st.settings.ai_model, "gemini-helium", st.allocator)
	set_owned_str(&st.settings.ai_thinking_level, "medium", st.allocator)
	set_owned_str(&st.settings.search_model, "gemini-4-neon-high", st.allocator)
	set_owned_str(&st.settings.search_thinking_level, "xhigh", st.allocator)
	set_owned_str(&st.settings.writing_model, "", st.allocator)
	set_owned_str(&st.settings.writing_thinking_level, "high", st.allocator)
	app_state_persist_settings(&st)

	cfg_chat, e1, _ := app_state_resolve_ai_config_for_activity(&st, .Chat, context.temp_allocator)
	testing.expect_value(t, e1, sec.Sec_Error.None)
	testing.expect_value(t, cfg_chat.model, "gemini-helium")
	testing.expect_value(t, cfg_chat.thinking_level, "medium")
	ai.destroy_inference_config(&cfg_chat, context.temp_allocator)

	cfg_search, e2, _ := app_state_resolve_ai_config_for_activity(&st, .Job_Search, context.temp_allocator)
	testing.expect_value(t, e2, sec.Sec_Error.None)
	testing.expect_value(t, cfg_search.model, "gemini-4-neon-high")
	testing.expect_value(t, cfg_search.thinking_level, "xhigh")
	ai.destroy_inference_config(&cfg_search, context.temp_allocator)

	cfg_write, e3, _ := app_state_resolve_ai_config_for_activity(&st, .Cover_Letter, context.temp_allocator)
	testing.expect_value(t, e3, sec.Sec_Error.None)
	testing.expect_value(t, cfg_write.model, "gemini-helium")
	testing.expect_value(t, cfg_write.thinking_level, "high")
	ai.destroy_inference_config(&cfg_write, context.temp_allocator)

	set_owned_str(&st.settings.search_model, "bad model; rm -rf", st.allocator)
	_, e_bad_m, _ := app_state_resolve_ai_config_for_activity(&st, .Job_Search, context.temp_allocator)
	testing.expect(t, e_bad_m != .None)
	set_owned_str(&st.settings.search_model, "gemini-4-neon-high", st.allocator)

	set_owned_str(&st.settings.search_thinking_level, "turbo_invalid", st.allocator)
	_, e_bad_t, _ := app_state_resolve_ai_config_for_activity(&st, .Job_Search, context.temp_allocator)
	testing.expect(t, e_bad_t != .None)
	set_owned_str(&st.settings.search_thinking_level, "xhigh", st.allocator)

	tl_ai_state = &st
	defer tl_ai_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = ai_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	st.ask_drawer_open = true
	for _ in 0 ..< 10 { jatelo.test_app_advance_ms(&ta, 16) }
	_, has_ask_model := jatelo.test_app_find_by_key(&ta, "ask-model-select")
	_, has_ask_think := jatelo.test_app_find_by_key(&ta, "ask-thinking-select")
	testing.expect(t, has_ask_model && has_ask_think)

	st.ask_drawer_open = false
	app_state_open_find_roles_modal(&st, 0)
	for _ in 0 ..< 8 { jatelo.test_app_advance_ms(&ta, 16) }
	_, has_search_model := jatelo.test_app_find_by_key(&ta, "find-search-model-select")
	_, has_search_think := jatelo.test_app_find_by_key(&ta, "find-search-thinking-select")
	testing.expect(t, has_search_model && has_search_think)

	st.find_roles_modal_open = false
	st.settings_modal_open = true
	for _ in 0 ..< 8 { jatelo.test_app_advance_ms(&ta, 16) }
	scroll_key_into_view(&ta, "settings-chat-model-select")
	_, has_s_chat := jatelo.test_app_find_by_key(&ta, "settings-chat-model-select")
	_, has_s_search := jatelo.test_app_find_by_key(&ta, "settings-search-model-select")
	_, has_s_write := jatelo.test_app_find_by_key(&ta, "settings-writing-model-select")
	testing.expect(t, has_s_chat && has_s_search && has_s_write)
}

@(test)
test_get_started_unified_target_role_base_docs_and_no_clipping_with_ask_open :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	_, perr := store.create_profile(s, "Devon Park", "Engineering Leader")
	testing.expect(t, db.error_ok(perr))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false)
	defer app_state_destroy(&st)

	tl_ai_state = &st
	defer tl_ai_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = ai_test_view,
	}, viewport = {1024, 720}))
	defer jatelo.test_app_destroy(&ta)

	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta, 16) }

	_, has_old_queue_empty := jatelo.test_app_find_by_key(&ta, "queue-empty-fresh")
	testing.expect(t, !has_old_queue_empty)

	_, has_ver := jatelo.test_app_find_by_key(&ta, "rail-version-label")
	testing.expect(t, has_ver)

	set_owned_str(&st.gs_target_role_draft, "VP of Engineering", st.allocator)
	set_owned_str(&st.gs_target_location_draft, "Remote (US East)", st.allocator)
	set_owned_str(&st.gs_target_min_comp_draft, "$280k+", st.allocator)
	jatelo.test_app_step_frame(&ta)
	testing.expect(t, jatelo.test_app_click(&ta, "gs-save-target-btn"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta, 16) }
	prof, _ := active_profile(&st)
	testing.expect_value(t, prof.target_role, "VP of Engineering")
	testing.expect_value(t, prof.target_location, "Remote (US East)")
	testing.expect_value(t, prof.target_min_comp, "$280k+")
	db_taste, has_db_t, t_err := store.get_profile_taste(s, prof.id, context.temp_allocator)
	testing.expect(t, db.error_ok(t_err) && has_db_t)
	testing.expect_value(t, db_taste.target_titles, "VP of Engineering")
	testing.expect_value(t, db_taste.min_comp_k, 280)
	testing.expect_value(t, db_taste.preferred_work_mode, model.Work_Mode.Remote)

	sys.mock_platform_set_next_pick(&mock_plat, "/tmp/Base_Cover_Letter.pdf")
	testing.expect(t, jatelo.test_app_click(&ta, "gs-attach-base-cl-btn"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta, 16) }
	testing.expect_value(t, prof.base_cover_letter_path, "/tmp/Base_Cover_Letter.pdf")

	st.ask_drawer_open = true
	for _ in 0 ..< 14 { jatelo.test_app_advance_ms(&ta, 16) }
	drawer_left_x := f32(1024 - 362)
	check_keys := [4]string{"gs-step-1", "gs-step-2", "gs-step-3", "gs-save-target-btn"}
	for k in check_keys {
		if id, ok := jatelo.test_app_find_by_key(&ta, k); ok {
			if rect, rok := jatelo.test_app_rect_for_id(&ta, id); rok && rect.w > 0 {
				testing.expectf(t, rect.x + rect.w <= drawer_left_x + 4, "widget %s clipped under Ask drawer: right=%.1f > %.1f", k, rect.x + rect.w, drawer_left_x)
			}
		}
	}

	st.ask_drawer_open = false
	for _ in 0 ..< 14 { jatelo.test_app_advance_ms(&ta, 16) }
	set_owned_str(&st.find_roles_query_draft, "", st.allocator)
	app_state_open_find_roles_modal(&st, 0)
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta, 16) }
	testing.expect_value(t, st.find_roles_query_draft, "VP of Engineering")
	st.find_roles_modal_open = false

	st.view = .Resumes
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta, 16) }
	jatelo.test_app_expect_text(t, &ta, "Base Cover Letter")
	_, has_base_cl_pick := jatelo.test_app_find_by_key(&ta, "base-cl-pick-btn")
	testing.expect(t, has_base_cl_pick)
}

@(test)
test_ask_live_activity_timer_and_stop_button :: proc(t: ^testing.T) {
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
	st.settings.reduced_motion = true

	tl_ai_state = &st
	defer tl_ai_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = ai_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	ta.bundle.anim.reduced_motion = true
	st.ask_drawer_open = true
	st.ai_active_purpose = .Ask_Chat
	st.ask_busy = true
	st.ask_is_job_search = true
	set_owned_str(&st.ask_search_target_label, "Director of Engineering", st.allocator)
	st.ask_started_ns = ta.now_ns
	set_owned_str(&st.ask_phase_text, "Searching Ashby boards...", st.allocator)
	set_owned_str(&st.ask_thought_preview, "Checking remote leadership openings", st.allocator)
	st.ask_roles_saved_this_turn = 2

	jatelo.test_app_advance_ms(&ta, 3200)
	jatelo.test_app_expect_text(t, &ta, "Searching Ashby boards...")
	jatelo.test_app_expect_text(t, &ta, "2 roles saved")
	jatelo.test_app_expect_text(t, &ta, "3s")
	jatelo.test_app_expect_text(t, &ta, "Stop")

	dl_busy := ta.ws_store.next_frame_deadline_ns
	testing.expect(t, dl_busy > ta.now_ns && dl_busy <= ta.now_ns + 600_000_000)

	testing.expect(t, jatelo.test_app_click(&ta, "ask-thought-toggle-btn"))
	jatelo.test_app_advance_ms(&ta, 16)
	testing.expect(t, st.ask_thought_expanded)
	jatelo.test_app_expect_text(t, &ta, "Checking remote leadership openings")

	testing.expect(t, jatelo.test_app_click(&ta, "ask-cancel-btn"))
	jatelo.test_app_advance_ms(&ta, 16)
	testing.expect(t, !st.ask_busy)
	testing.expect_value(t, st.ai_active_purpose, AI_Run_Purpose.None)
	jatelo.test_app_step_frame(&ta)
	testing.expect_value(t, ta.ws_store.next_frame_deadline_ns, i64(0))
}

@(test)
test_editor_pass_fixes_a_through_g :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s_empty, err_e := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err_e))
	defer store.close_store(s_empty)
	_, perr_e := store.create_profile(s_empty, "Devon Park", "Product Designer · Remote · $160k+")
	testing.expect(t, db.error_ok(perr_e))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	st_empty: App_State
	app_state_init(&st_empty, s_empty, sys.mock_platform_ops(&mock_plat), false)
	defer app_state_destroy(&st_empty)
	testing.expect_value(t, st_empty.gs_target_role_draft, "Product Designer")

	tl_ai_state = &st_empty
	defer tl_ai_state = nil

	ta_empty: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta_empty, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = ai_test_view,
	}, viewport = {1024, 720}))
	defer jatelo.test_app_destroy(&ta_empty)

	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta_empty, 16) }
	jatelo.test_app_expect_text(t, &ta_empty, "Not set")
	testing.expect(t, !jatelo.test_app_has_text(&ta_empty, "e.g. Remote (US East)"))
	testing.expect(t, !jatelo.test_app_has_text(&ta_empty, "e.g. $260k+"))

	st_empty.ask_drawer_open = true
	for _ in 0 ..< 10 { jatelo.test_app_advance_ms(&ta_empty, 16) }
	jatelo.test_app_expect_text(t, &ta_empty, "Model")
	jatelo.test_app_expect_text(t, &ta_empty, "Thinking")
	_, has_onboard_chip := jatelo.test_app_find_by_key(&ta_empty, "ask-chip-onboard-prefs")
	testing.expect(t, has_onboard_chip)
	jatelo.test_app_expect_text(t, &ta_empty, "Set my target role & search prefs")
	jatelo.test_app_expect_text(t, &ta_empty, "Search for matching roles now")
	jatelo.test_app_expect_text(t, &ta_empty, "Import a job tracker spreadsheet")
	jatelo.test_app_expect_text(t, &ta_empty, "Schedule a daily hunt")

	jatelo.test_app_click_pos(&ta_empty, {320, 320})
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta_empty, 16) }
	testing.expect(t, st_empty.ask_drawer_open)

	s_full, err_f := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err_f))
	defer store.close_store(s_full)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s_full)))

	st_full: App_State
	app_state_init(&st_full, s_full, sys.mock_platform_ops(&mock_plat), false)
	defer app_state_destroy(&st_full)
	tl_ai_state = &st_full

	ta_full: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta_full, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = ai_test_view,
	}, viewport = {1024, 720}))
	defer jatelo.test_app_destroy(&ta_full)

	st_full.ask_drawer_open = true
	for _ in 0 ..< 14 { jatelo.test_app_advance_ms(&ta_full, 16) }

	drawer_left := f32(1024 - 362)
	tabs_id, tok := jatelo.test_app_find_by_key(&ta_full, "detail-tabs")
	testing.expect(t, tok)
	if tok {
		if tr, rok := jatelo.test_app_rect_for_id(&ta_full, tabs_id); rok {
			testing.expectf(t, tr.x + tr.w <= drawer_left + 1, "detail-tabs clipped: right=%.1f > %.1f", tr.x + tr.w, drawer_left)
		}
	}
	stage_id, sok := jatelo.test_app_find_by_key(&ta_full, "dock-stage-btn")
	testing.expect(t, sok)
	if sok {
		if sr, rok := jatelo.test_app_rect_for_id(&ta_full, stage_id); rok {
			testing.expectf(t, sr.x + sr.w <= drawer_left + 1, "dock-stage-btn clipped: right=%.1f > %.1f", sr.x + sr.w, drawer_left)
		}
	}

	jatelo.test_app_click_pos(&ta_full, {300, 300})
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta_full, 16) }
	testing.expect(t, st_full.ask_drawer_open)
	testing.expect(t, jatelo.test_app_click(&ta_full, "ask-close-btn"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta_full, 16) }
	testing.expect(t, !st_full.ask_drawer_open)

	st_full.settings_modal_open = true
	for _ in 0 ..< 6 { jatelo.test_app_advance_ms(&ta_full, 16) }
	scroll_key_into_view(&ta_full, "settings-chat-model-select")
	jatelo.test_app_expect_text(t, &ta_full, "Model")
	jatelo.test_app_expect_text(t, &ta_full, "Thinking")
	_, has_dup_csv := jatelo.test_app_find_by_key(&ta_full, "settings-import-csv-btn")
	testing.expect(t, !has_dup_csv)
	testing.expect(t, !jatelo.test_app_has_text(&ta_full, "ProMotion"))
}

@(private="file")
Gated_Search_Transport :: struct {
	release: bool,
}

@(private="file")
gated_search_send :: proc(user: rawptr, req: jnet.Request, cancel: ^bool, allocator: mem.Allocator) -> jnet.Response {
	_ = req
	g := cast(^Gated_Search_Transport)user
	for _ in 0 ..< 400 {
		if sync.atomic_load(&g.release) || (cancel != nil && sync.atomic_load(cancel)) {
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	return jnet.Response{
		status_code = 200,
		body        = transmute([]u8)strings.clone(`{"content":[{"type":"text","text":"Starting targeted search for Staff Systems Engineer roles."}]}`, allocator),
	}
}

@(test)
test_get_started_one_click_search_and_options :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	_, perr := store.create_profile(s, "Devon Park", "Engineering Leader")
	testing.expect(t, db.error_ok(perr))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	mock_sec: sec.Mock_Secret_Store
	sec.mock_secret_store_init(&mock_sec)
	defer sec.mock_secret_store_destroy(&mock_sec)
	sec_store := sec.mock_secret_store_as_store(&mock_sec)

	gated: Gated_Search_Transport
	defer sync.atomic_store(&gated.release, true)
	gated_transport := jnet.Transport{
		user = &gated,
		send = gated_search_send,
	}

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false, context.allocator, sec_store, gated_transport)
	defer app_state_destroy(&st)
	st.settings.reduced_motion = true
	st.ai_session.dns_resolver = ai_pub_dns
	set_owned_str(&st.settings.provider_mode, "direct", st.allocator)
	set_owned_str(&st.settings.ai_engine, "Anthropic", st.allocator)

	tl_ai_state = &st
	defer tl_ai_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = ai_test_view,
	}, viewport = {1024, 720}))
	defer jatelo.test_app_destroy(&ta)
	ta.bundle.anim.reduced_motion = true

	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta, 16) }

	testing.expect(t, jatelo.test_app_click(&ta, "empty-search-roles-btn"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta, 16) }
	testing.expect(t, st.find_roles_modal_open)
	testing.expect(t, !st.ask_drawer_open)
	st.find_roles_modal_open = false
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta, 16) }

	set_owned_str(&st.gs_target_role_draft, "Staff Systems Engineer", st.allocator)
	testing.expect(t, app_state_save_target_role(&st))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta, 16) }

	testing.expect(t, jatelo.test_app_click(&ta, "empty-search-roles-btn"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta, 16) }
	testing.expect(t, st.find_roles_modal_open)
	testing.expect(t, !st.ask_drawer_open)
	testing.expect(t, len(st.find_roles_ai_notice) > 0)
	st.find_roles_modal_open = false
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta, 16) }

	fake_key := strings.concatenate({"sk-", "ant-", "gs-search-test-key-123456"}, context.temp_allocator)
	testing.expect_value(t, sec_store.set(sec_store.user, sec.SERVICE_NAME, "api-key-anthropic", fake_key), sec.Sec_Error.None)
	app_state_refresh_saved_key_status(&st)

	testing.expect(t, jatelo.test_app_click(&ta, "empty-search-roles-btn"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta, 16) }
	testing.expect(t, st.ask_drawer_open)
	testing.expect(t, !st.find_roles_modal_open)
	testing.expect(t, st.ask_is_job_search)
	testing.expect_value(t, st.ask_search_target_label, "Staff Systems Engineer")

	sync.atomic_store(&gated.release, true)
	step_until_ai_idle(&ta, &st)
	testing.expect(t, len(st.ask_messages) >= 2)

	drawer_left := f32(1024 - 362)
	btn_keys := [5]string{
		"empty-search-roles-btn",
		"empty-search-options-btn",
		"empty-add-url-btn",
		"empty-import-spreadsheet-btn",
		"empty-import-json-btn",
	}
	for k in btn_keys {
		if id, ok := jatelo.test_app_find_by_key(&ta, k); ok {
			if rect, rok := jatelo.test_app_rect_for_id(&ta, id); rok && rect.w > 0 {
				testing.expectf(t, rect.x + rect.w <= drawer_left + 4, "step 3 button %s clipped under Ask drawer: right=%.1f > %.1f", k, rect.x + rect.w, drawer_left)
			}
		}
	}

	st.ask_drawer_open = false
	for _ in 0 ..< 14 { jatelo.test_app_advance_ms(&ta, 16) }
	testing.expect(t, jatelo.test_app_click(&ta, "empty-search-options-btn"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta, 16) }
	testing.expect(t, st.find_roles_modal_open)
	testing.expect(t, !st.ask_drawer_open)
}

@(test)
test_home_nav_item_and_persistent_home_screen :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	s_empty, err_e := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err_e))
	defer store.close_store(s_empty)
	_, perr_e := store.create_profile(s_empty, "Devon Park", "Engineering Leader")
	testing.expect(t, db.error_ok(perr_e))

	st_empty: App_State
	app_state_init(&st_empty, s_empty, sys.mock_platform_ops(&mock_plat), false)
	defer app_state_destroy(&st_empty)
	st_empty.settings.reduced_motion = true

	tl_ai_state = &st_empty
	defer tl_ai_state = nil

	ta_empty: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta_empty, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = ai_test_view,
	}, viewport = {1280, 800}))
	defer jatelo.test_app_destroy(&ta_empty)
	ta_empty.bundle.anim.reduced_motion = true

	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta_empty, 16) }
	jatelo.test_app_expect_text(t, &ta_empty, "Home")
	jatelo.test_app_expect_text(t, &ta_empty, "GET STARTED")

	testing.expect(t, jatelo.test_app_click(&ta_empty, "rail-nav-resumes"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta_empty, 16) }
	testing.expect_value(t, st_empty.view, Workspace_View.Resumes)

	testing.expect(t, jatelo.test_app_click(&ta_empty, "nav-home"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta_empty, 16) }
	testing.expect_value(t, st_empty.view, Workspace_View.Home)
	jatelo.test_app_expect_text(t, &ta_empty, "Save Target Role")
	jatelo.test_app_expect_text(t, &ta_empty, "Upload Base Documents")
	jatelo.test_app_expect_text(t, &ta_empty, "Search for Roles")
	testing.expect(t, !jatelo.test_app_has_text(&ta_empty, "Your Active Pipeline"))

	testing.expect(t, jatelo.test_app_click(&ta_empty, "rail-nav-offers"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta_empty, 16) }
	testing.expect_value(t, st_empty.view, Workspace_View.Offers)

	testing.expect(t, jatelo.test_app_click(&ta_empty, "nav-home"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta_empty, 16) }
	testing.expect_value(t, st_empty.view, Workspace_View.Home)

	s_full, err_f := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err_f))
	defer store.close_store(s_full)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s_full)))

	st_full: App_State
	app_state_init(&st_full, s_full, sys.mock_platform_ops(&mock_plat), false)
	defer app_state_destroy(&st_full)
	st_full.settings.reduced_motion = true
	testing.expect_value(t, st_full.view, Workspace_View.Workbench)

	tl_ai_state = &st_full

	ta_full: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta_full, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = ai_test_view,
	}, viewport = {1280, 800}))
	defer jatelo.test_app_destroy(&ta_full)
	ta_full.bundle.anim.reduced_motion = true

	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta_full, 16) }

	testing.expect(t, jatelo.test_app_click(&ta_full, "nav-home"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta_full, 16) }
	testing.expect_value(t, st_full.view, Workspace_View.Home)
	jatelo.test_app_expect_text(t, &ta_full, "Your job search desk")
	jatelo.test_app_expect_text(t, &ta_full, "Your Active Pipeline")
	jatelo.test_app_expect_text(t, &ta_full, "Save Target Role")
	jatelo.test_app_expect_text(t, &ta_full, "Upload Base Documents")
	jatelo.test_app_expect_text(t, &ta_full, "Search for Roles")
	jatelo.test_app_expect_text(t, &ta_full, "Open Today's Picks (")

	testing.expect(t, jatelo.test_app_click(&ta_full, "home-open-picks-btn"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta_full, 16) }
	testing.expect_value(t, st_full.view, Workspace_View.Workbench)
	testing.expect(t, st_full.filter.stage == nil)

	testing.expect(t, jatelo.test_app_click(&ta_full, "rail-nav-resumes"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta_full, 16) }
	testing.expect_value(t, st_full.view, Workspace_View.Resumes)

	testing.expect(t, jatelo.test_app_click(&ta_full, "nav-home"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta_full, 16) }
	testing.expect_value(t, st_full.view, Workspace_View.Home)

	testing.expect(t, jatelo.test_app_click(&ta_full, "rail-nav-offers"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta_full, 16) }
	testing.expect_value(t, st_full.view, Workspace_View.Offers)

	testing.expect(t, jatelo.test_app_click(&ta_full, "wa-wordmark"))
	for _ in 0 ..< 4 { jatelo.test_app_advance_ms(&ta_full, 16) }
	testing.expect_value(t, st_full.view, Workspace_View.Home)

	res_set, p_set := execute_app_tool_sync(&st_full, ai.Tool_Call{
		id             = "ui-home-1",
		name           = "update_ui_state",
		arguments_json = `{"view":"workbench"}`,
	}, context.allocator)
	defer ai.destroy_tool_result(&res_set)
	defer if len(p_set) > 0 { delete(p_set) }
	testing.expect(t, !res_set.is_error)
	testing.expect_value(t, st_full.view, Workspace_View.Workbench)

	res_home, p_home := execute_app_tool_sync(&st_full, ai.Tool_Call{
		id             = "ui-home-2",
		name           = "update_ui_state",
		arguments_json = `{"view":"home"}`,
	}, context.allocator)
	defer ai.destroy_tool_result(&res_home)
	defer if len(p_home) > 0 { delete(p_home) }
	testing.expect(t, !res_home.is_error)
	testing.expect_value(t, st_full.view, Workspace_View.Home)

	res_get, p_get := execute_app_tool_sync(&st_full, ai.Tool_Call{
		id             = "ui-home-3",
		name           = "get_app_state",
		arguments_json = `{}`,
	}, context.allocator)
	defer ai.destroy_tool_result(&res_get)
	defer if len(p_get) > 0 { delete(p_get) }
	testing.expect(t, !res_get.is_error)
	testing.expect(t, strings.contains(res_get.content, `"view":"home"`))
}
