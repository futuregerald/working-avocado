package wa_ui

import "core:fmt"
import "core:testing"
import jatelo "jatelo:."
import cav "jatelo:cavendish"
import "jatelo:db"
import "jatelo:render"
import "jatelo:scene"
import "jatelo:ui"
import "../model"
import store "../store"
import "../sys"

@(private="file")
@(thread_local)
tl_wave_a_state: ^App_State

@(private="file")
wave_a_test_view :: proc() -> ui.Node {
	return workbench_view(tl_wave_a_state)
}

@(private="file")
wave_a_advance :: proc(ta: ^jatelo.Test_App, frames := 6) {
	for _ in 0 ..< frames {
		jatelo.test_app_advance_ms(ta, 16)
	}
}

@(private="file")
wave_a_find_a11y_label :: proc(ta: ^jatelo.Test_App, key: string) -> (string, bool) {
	rid, ok := jatelo.test_app_find_by_key(ta, key)
	if !ok || ta == nil || ta.bundle == nil {
		return "", false
	}
	for n in scene.a11y_cur_nodes(&ta.bundle.a11y) {
		if n.id == rid || n.id == (rid | scene.WIDGET_ID_EXPLICIT_BIT) {
			return n.label, true
		}
	}
	return "", false
}

@(private="file")
wave_a_click_seg :: proc(ta: ^jatelo.Test_App, key: string, idx: int, total: int) -> bool {
	if total <= 0 || idx < 0 || idx >= total {
		return false
	}
	id, ok := jatelo.test_app_find_by_key(ta, key)
	if !ok {
		return false
	}
	rect, rok := jatelo.test_app_rect_for_id(ta, id)
	if !rok || rect.w <= 0 || rect.h <= 0 {
		return false
	}
	x := rect.x + rect.w * (f32(idx) + 0.5) / f32(total)
	y := rect.y + rect.h * 0.5
	jatelo.test_app_click_pos(ta, {x, y})
	return true
}

@(test)
test_sunshine_theme_tokens_and_contrast :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	vibes := [2]model.Desk_Vibe{.Sunshine, .Quiet_Linen}
	modes := [2]bool{false, true}

	for v in vibes {
		for dark in modes {
			p := resolve_app_palette(dark, v)
			testing.expect(t, contrast_ratio_wcag(p.header_fg, p.header_bg) >= 4.5)
			testing.expect(t, contrast_ratio_wcag(p.fg, p.bg) >= 4.5)
			testing.expect(t, contrast_ratio_wcag(p.fg2, p.bg) >= 4.5)
			testing.expect(t, contrast_ratio_wcag(p.fg_mute, p.bg) >= 4.5)
			testing.expect(t, contrast_ratio_wcag(p.fg_mute, p.yellow_soft) >= 4.5)
			testing.expect(t, contrast_ratio_wcag(p.green_text, p.green_tint) >= 4.5)
			testing.expect(t, contrast_ratio_wcag(p.coral_text, p.coral_tint) >= 4.5)
			testing.expect(t, contrast_ratio_wcag(cav.danger_fg_of(p), p.coral) >= 4.5)
			testing.expect(t, contrast_ratio_wcag(p.ochre, p.bg_subtle) >= 4.5)

			dis_bg := p.bg_muted if dark else p.bg_subtle
			testing.expect(t, contrast_ratio_wcag(disabled_fg_color(dark), dis_bg) >= 4.5)

			ctrl_bg := p.bg_muted if dark else p.surface
			testing.expect(t, contrast_ratio_wcag(control_border_color(dark), ctrl_bg) >= 3.0)
			testing.expect(t, contrast_ratio_wcag(p.green, p.green_tint) >= 3.0)
			testing.expect(t, contrast_ratio_wcag(p.coral, p.coral_tint) >= 3.0)
		}
	}

	sun_l := resolve_app_palette(false, .Sunshine)
	testing.expect_value(t, sun_l.header_bg, render.rgb(0xFFE01B))
	testing.expect_value(t, sun_l.bg, render.rgb(0xFFFDF2))
	testing.expect_value(t, sun_l.yellow_soft, render.rgb(0xFFF5B8))

	sun_d := resolve_app_palette(true, .Sunshine)
	testing.expect_value(t, sun_d.danger_fg, render.rgb(0x141414))

	ql_l := resolve_app_palette(false, .Quiet_Linen)
	testing.expect_value(t, ql_l.header_bg, render.rgb(0xFFFFFF))

	av_l := avocado_colors_for(false)
	av_d := avocado_colors_for(true)
	testing.expect_value(t, av_l.flesh, render.rgb(0xFFF8D6))
	testing.expect_value(t, av_d.flesh, render.rgb(0xFFF8D6))
	testing.expect_value(t, av_l.rind, render.rgb(0x007D30))

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)

	loaded0, lerr0 := store.load_settings(s)
	testing.expect(t, db.error_ok(lerr0))
	testing.expect_value(t, loaded0.desk_vibe, model.Desk_Vibe.Sunshine)
	model.destroy_settings(&loaded0)

	st_save := model.default_settings()
	defer model.destroy_settings(&st_save)
	st_save.desk_vibe = .Quiet_Linen
	testing.expect(t, db.error_ok(store.save_settings(s, st_save)))

	loaded1, lerr1 := store.load_settings(s)
	testing.expect(t, db.error_ok(lerr1))
	testing.expect_value(t, loaded1.desk_vibe, model.Desk_Vibe.Quiet_Linen)
	model.destroy_settings(&loaded1)

	testing.expect(t, db.error_ok(store.save_setting(s, "desk_vibe", "bogus-vibe")))
	loaded2, lerr2 := store.load_settings(s)
	testing.expect(t, db.error_ok(lerr2))
	testing.expect_value(t, loaded2.desk_vibe, model.Desk_Vibe.Sunshine)
	model.destroy_settings(&loaded2)
}

@(test)
test_voice_pill_and_mic_contrast :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	l_bg, l_fg, _ := voice_status_pill_colors(false)
	t_bg, t_fg, _ := voice_status_pill_colors(true)
	testing.expect(t, contrast_ratio_wcag(l_fg, l_bg) >= 5.2)
	testing.expect(t, contrast_ratio_wcag(t_fg, t_bg) >= 16.0)

	for dark in ([2]bool{false, true}) {
		for v in ([2]model.Desk_Vibe{.Sunshine, .Quiet_Linen}) {
			p := resolve_app_palette(dark, v)
			active_ink := render.rgb(0x141414) if dark else render.rgb(0xFFFFFF)
			testing.expect(t, contrast_ratio_wcag(active_ink, p.coral) >= 4.8)
			inact_bg := p.bg_muted if dark else p.surface
			testing.expect(t, contrast_ratio_wcag(control_border_color(dark), inact_bg) >= 3.3)
		}
	}

	testing.expect_value(t, format_voice_timer(7_400, 60_000, context.temp_allocator), "0:07 / 1:00")
	testing.expect_value(t, format_voice_timer(60_000, 60_000, context.temp_allocator), "1:00 / 1:00")
	testing.expect_value(t, format_voice_timer(-500, 60_000, context.temp_allocator), "0:00 / 1:00")
	testing.expect_value(t, format_voice_timer(90_000, 60_000, context.temp_allocator), "1:00 / 1:00")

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
	tl_wave_a_state = &st
	defer tl_wave_a_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = resolve_app_tokens(false, .Sunshine),
		view   = wave_a_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	st.voice_target = .Queue_Search
	st.voice_listening = true
	st.voice_elapsed_ms = 7_400
	wave_a_advance(&ta, 3)
	jatelo.test_app_expect_text(t, &ta, "Listening 0:07 / 1:00 · Esc")

	st.voice_listening = false
	st.voice_transcribing = true
	wave_a_advance(&ta, 3)
	jatelo.test_app_expect_text(t, &ta, "Transcribing locally...")

	jatelo.test_app_press_key(&ta, .Escape)
	wave_a_advance(&ta, 3)
	testing.expect(t, !st.voice_listening && !st.voice_transcribing)
}

@(test)
test_p0_craft_bugs_and_a11y_labels :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	testing.expect_value(t, active_extra_filter_count(model.Role_Filter{}), 0)
	testing.expect_value(t, active_extra_filter_count(model.Role_Filter{work_mode = .Remote}), 1)
	testing.expect_value(t, active_extra_filter_count(model.Role_Filter{work_mode = .Remote, recency = .Days_7}), 2)

	testing.expect_value(t, word_count_label("hello world from avocado", context.temp_allocator), "Pasted excerpt · 4 words")
	testing.expect_value(t, word_count_label("solo", context.temp_allocator), "Pasted excerpt · 1 word")

	testing.expect_value(t, friendly_run_status("ok"), "Completed")
	testing.expect_value(t, friendly_run_status("error"), "Failed")
	testing.expect_value(t, friendly_run_status("cancelled"), "Cancelled")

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
	tl_wave_a_state = &st
	defer tl_wave_a_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = resolve_app_tokens(false, .Sunshine),
		view   = wave_a_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	st.filter.work_mode = .Remote
	wave_a_advance(&ta, 2)
	jatelo.test_app_expect_text(t, &ta, "Filter (1)")
	st.filter.recency = .Days_7
	wave_a_advance(&ta, 2)
	jatelo.test_app_expect_text(t, &ta, "Filter (2)")
	st.filter.work_mode = .Any
	st.filter.recency = .Any

	st.ask_drawer_open = true
	st.ask_busy = true
	wave_a_advance(&ta, 4)
	_, has_cancel := jatelo.test_app_find_by_key(&ta, "ask-cancel-btn")
	_, has_dup_stop := jatelo.test_app_find_by_key(&ta, "ask-activity-stop-btn")
	testing.expect(t, has_cancel)
	testing.expect(t, !has_dup_stop)

	ask_set_lbl, ask_set_ok := wave_a_find_a11y_label(&ta, "ask-settings-btn")
	ask_cls_lbl, ask_cls_ok := wave_a_find_a11y_label(&ta, "ask-close-btn")
	ask_inp_lbl, ask_inp_ok := wave_a_find_a11y_label(&ta, "ask-prompt-input")
	testing.expect(t, ask_set_ok && len(ask_set_lbl) > 0)
	testing.expect(t, ask_cls_ok && len(ask_cls_lbl) > 0)
	testing.expect(t, ask_inp_ok && len(ask_inp_lbl) > 0)
	st.ask_busy = false
	st.ask_drawer_open = false

	if prof, pok := active_profile(&st); pok {
		set_owned_str(&prof.email, "", st.allocator)
	}
	st.detail_tab = .Overview
	st.overview_sub = .In_App_Browser
	wave_a_advance(&ta, 3)
	testing.expect(t, !jatelo.test_app_has_text(&ta, "saved-on-device@example.com"))

	st.detail_tab = .Offer
	wave_a_advance(&ta, 3)
	if !st.has_offer {
		for i in 0 ..< len(st.roles) {
			if st.roles[i].stage == .Offer {
				app_state_select_role(&st, st.roles[i].id)
				break
			}
		}
		wave_a_advance(&ta, 3)
	}
	base_lbl, base_ok := wave_a_find_a11y_label(&ta, "offer-base-input")
	testing.expect(t, base_ok && len(base_lbl) > 0)

	st.view = .Trends
	wave_a_advance(&ta, 3)
	jatelo.test_app_expect_text(t, &ta, "SOLID FIT / STRETCH")
	sn_lbl, sn_ok := wave_a_find_a11y_label(&ta, "sched-name-input")
	testing.expect(t, sn_ok && len(sn_lbl) > 0)

	st.view = .Kanban
	wave_a_advance(&ta, 3)
	bwm_lbl, bwm_ok := wave_a_find_a11y_label(&ta, "board-wm-select")
	testing.expect(t, bwm_ok && len(bwm_lbl) > 0)
	applied_role_id: i64 = 0
	for r in st.roles {
		if r.stage == .Applied {
			applied_role_id = r.id
			break
		}
	}
	if applied_role_id > 0 {
		prev_key := fmt.tprintf("board-move-prev-%d", applied_role_id)
		prev_lbl, prev_ok := wave_a_find_a11y_label(&ta, prev_key)
		testing.expect(t, prev_ok && len(prev_lbl) > 0)
		testing.expect(t, jatelo.test_app_click(&ta, prev_key))
		wave_a_advance(&ta, 3)
	}

	st.view = .Home
	wave_a_advance(&ta, 3)
	gs_lbl, gs_ok := wave_a_find_a11y_label(&ta, "gs-target-role-input")
	testing.expect(t, gs_ok && len(gs_lbl) > 0)
}

@(test)
test_kitchen_counter_settings_disclosure_and_jargon_scrub :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	presets := [12]string{
		"gemini-4-neon-high",
		"gemini-4-neon-xhigh",
		"gemini-helium-xhigh",
		"gemini-helium-high",
		"claude-sonnet-4-5",
		"claude-opus-4-5",
		"claude-haiku-4-5",
		"gpt-4.1",
		"o4-mini",
		"o3",
		"gemini-2.5-pro",
		"gemini-2.5-flash",
	}
	for id in presets {
		lbl := friendly_model_label(id)
		testing.expect(t, len(lbl) > 0 && lbl != id)
		testing.expect_value(t, canonical_model_id(lbl), id)
	}
	testing.expect_value(t, friendly_model_label("my-custom-local-llm"), "my-custom-local-llm")
	testing.expect_value(t, canonical_model_id("my-custom-local-llm"), "my-custom-local-llm")
	testing.expect_value(t, friendly_model_label(""), "Default")
	testing.expect_value(t, canonical_model_id("Default"), "")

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
	tl_wave_a_state = &st
	defer tl_wave_a_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = resolve_app_tokens(false, .Sunshine),
		view   = wave_a_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	testing.expect(t, jatelo.test_app_click(&ta, "rail-settings-btn"))
	wave_a_advance(&ta, 8)
	testing.expect(t, st.settings_modal_open)
	testing.expect(t, !st.settings_under_hood_open)
	testing.expect_value(t, st.settings.desk_vibe, model.Desk_Vibe.Sunshine)

	jatelo.test_app_expect_text(t, &ta, "Sunshine Desk")
	jatelo.test_app_expect_text(t, &ta, "Offline on this device")

	_, has_60hz_before := jatelo.test_app_find_by_key(&ta, "settings-cap-60hz-sw")
	_, has_vault_before := jatelo.test_app_find_by_key(&ta, "settings-vault-seg")
	testing.expect(t, !has_60hz_before)
	testing.expect(t, !has_vault_before)

	scroll_key_into_view(&ta, "settings-vibe-seg")
	testing.expect(t, wave_a_click_seg(&ta, "settings-vibe-seg", 1, 2))
	wave_a_advance(&ta, 4)
	testing.expect_value(t, st.settings.desk_vibe, model.Desk_Vibe.Quiet_Linen)

	loaded, lerr := store.load_settings(s)
	testing.expect(t, db.error_ok(lerr))
	testing.expect_value(t, loaded.desk_vibe, model.Desk_Vibe.Quiet_Linen)
	model.destroy_settings(&loaded)

	scroll_key_into_view(&ta, "settings-under-the-hood-hdr")
	testing.expect(t, jatelo.test_app_click(&ta, "settings-under-the-hood-hdr"))
	wave_a_advance(&ta, 4)
	testing.expect(t, st.settings_under_hood_open)

	_, has_60hz_after := jatelo.test_app_find_by_key(&ta, "settings-cap-60hz-sw")
	_, has_vault_after := jatelo.test_app_find_by_key(&ta, "settings-vault-seg")
	testing.expect(t, has_60hz_after)
	testing.expect(t, has_vault_after)

	st.settings_modal_open = false
	app_state_open_find_roles_modal(&st, 0)
	wave_a_advance(&ta, 6)
	jatelo.test_app_expect_text(t, &ta, "Hacker News")
	jatelo.test_app_expect_text(t, &ta, "Direct Search")
	testing.expect(t, !jatelo.test_app_has_text(&ta, "HN Algolia"))
}
