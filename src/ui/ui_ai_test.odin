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
import "jatelo:scene"
import "jatelo:ui"
import "../ai"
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
		body = `{"content":[{"type":"text","text":"Northstar Cloud aligns well with your platform leadership."}]}`,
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
		body = strings.concatenate({`{"content":[{"type":"text","text":"`, letter_canary, `"}]}`}, context.temp_allocator),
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
