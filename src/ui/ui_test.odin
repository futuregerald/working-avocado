package wa_ui

import "core:fmt"
import "core:testing"
import jatelo "jatelo:."
import "jatelo:anim"
import cav "jatelo:cavendish"
import "jatelo:db"
import "jatelo:scene"
import "jatelo:ui"
import "../model"
import store "../store"
import "../sys"

@(private="file")
@(thread_local)
tl_test_state: ^App_State

@(private="file")
test_workbench_view :: proc() -> ui.Node {
	return workbench_view(tl_test_state)
}

@(private="file")
advance_frames :: proc(ta: ^jatelo.Test_App, count := 12) {
	for _ in 0 ..< count {
		jatelo.test_app_advance_ms(ta, 16)
	}
}

@(private="file")
click_segment_index :: proc(ta: ^jatelo.Test_App, key: string, idx: int, total: int) -> bool {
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
test_onboarding_and_hidden_single_profile_switcher :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)

	mock: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock)
	defer sys.mock_platform_destroy(&mock)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock), false)
	defer app_state_destroy(&st)
	tl_test_state = &st
	defer tl_test_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = test_workbench_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	jatelo.test_app_expect_text(t, &ta, "Set up your job-search desk")

	testing.expect(t, jatelo.test_app_click(&ta, "onboard-name-input"))
	jatelo.test_app_type_text(&ta, "Jordan Rivera")
	testing.expect(t, jatelo.test_app_click(&ta, "onboard-create-btn"))
	advance_frames(&ta, 4)

	testing.expect_value(t, len(st.profiles), 1)
	testing.expect_value(t, st.profiles[0].display_name, "Jordan Rivera")

	_, has_switcher_1 := jatelo.test_app_find_by_key(&ta, "rail-profile-seg")
	testing.expect(t, !has_switcher_1)

	testing.expect(t, jatelo.test_app_click(&ta, "rail-settings-btn"))
	advance_frames(&ta, 8)
	testing.expect(t, st.settings_modal_open)

	scroll_key_into_view(&ta, "settings-prof-name")
	testing.expect(t, jatelo.test_app_click(&ta, "settings-prof-name"))
	jatelo.test_app_type_text(&ta, "Taylor Chen")
	scroll_key_into_view(&ta, "settings-add-profile-btn")
	testing.expect(t, jatelo.test_app_click(&ta, "settings-add-profile-btn"))
	advance_frames(&ta, 6)
	testing.expect_value(t, len(st.profiles), 2)

	jatelo.test_app_press_key(&ta, .Escape)
	advance_frames(&ta, 14)
	testing.expect(t, !st.settings_modal_open)

	_, has_switcher_2 := jatelo.test_app_find_by_key(&ta, "rail-profile-seg")
	testing.expect(t, has_switcher_2)

	testing.expect_value(t, st.active_profile_idx, 1)
	testing.expect(t, click_segment_index(&ta, "rail-profile-seg", 0, 2))
	advance_frames(&ta, 4)
	testing.expect_value(t, st.active_profile_idx, 0)
}

@(test)
test_list_board_tabs_filters_and_stage_move :: proc(t: ^testing.T) {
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
	tl_test_state = &st
	defer tl_test_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = test_workbench_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	jatelo.test_app_expect_text(t, &ta, "Working Avocado")
	jatelo.test_app_expect_text(t, &ta, "Good morning, Devon")
	jatelo.test_app_expect_text(t, &ta, "Northstar Cloud")
	testing.expect_value(t, len(st.visible_role_indices), 6)

	init_q := st.profiles[0].quote_idx
	testing.expect(t, jatelo.test_app_click(&ta, "quote-refresh-btn"))
	testing.expect(t, st.profiles[0].quote_idx != init_q)

	testing.expect(t, jatelo.test_app_click(&ta, "quote-collapse-btn"))
	testing.expect(t, st.settings.quote_collapsed)

	testing.expect(t, click_segment_index(&ta, "queue-fit-seg", 2, 3))
	advance_frames(&ta, 4)
	testing.expect_value(t, st.filter.fit, model.Fit_Filter.Stretch)
	testing.expect_value(t, len(st.visible_role_indices), 1)
	jatelo.test_app_expect_text(t, &ta, "Solstice Data")

	testing.expect(t, click_segment_index(&ta, "queue-fit-seg", 0, 3))
	advance_frames(&ta, 4)
	testing.expect_value(t, len(st.visible_role_indices), 6)

	testing.expect(t, jatelo.test_app_click(&ta, "queue-filter-btn"))
	advance_frames(&ta, 6)
	testing.expect(t, st.filter_popover_open)
	testing.expect(t, jatelo.test_app_click(&ta, "pop-wm-hybrid"))
	advance_frames(&ta, 4)
	testing.expect_value(t, len(st.visible_role_indices), 1)
	testing.expect(t, jatelo.test_app_click(&ta, "queue-filter-clear"))
	advance_frames(&ta, 6)
	testing.expect_value(t, len(st.visible_role_indices), 6)

	testing.expect(t, click_segment_index(&ta, "hdr-view-seg", 1, 2))
	advance_frames(&ta, 4)
	testing.expect_value(t, st.view, Workspace_View.Kanban)
	jatelo.test_app_expect_text(t, &ta, "Devon's Board")

	first_up_next_id: i64 = 0
	for r in st.roles {
		if r.stage == .Up_Next {
			first_up_next_id = r.id
			break
		}
	}
	testing.expect(t, first_up_next_id > 0)
	move_key := fmt.tprintf("board-move-next-%d", first_up_next_id)
	testing.expect(t, jatelo.test_app_click(&ta, move_key))
	advance_frames(&ta, 4)

	moved_stage := model.Stage.Up_Next
	for r in st.roles {
		if r.id == first_up_next_id {
			moved_stage = r.stage
			break
		}
	}
	testing.expect_value(t, moved_stage, model.Stage.Applied)

	testing.expect(t, jatelo.test_app_click(&ta, "board-back-btn"))
	advance_frames(&ta, 4)
	testing.expect_value(t, st.view, Workspace_View.Workbench)
}

@(test)
test_detail_tabs_resume_notes_and_offer_vault_privacy_defaults :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock)
	defer sys.mock_platform_destroy(&mock)
	sys.mock_platform_set_next_pick(&mock, "/tmp/updated_resume.pdf")

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock), false)
	defer app_state_destroy(&st)
	tl_test_state = &st
	defer tl_test_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = test_workbench_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	testing.expect(t, click_segment_index(&ta, "overview-mode-seg", 1, 3))
	advance_frames(&ta, 3)
	testing.expect_value(t, st.overview_sub, Overview_Sub_View.Full_JD)
	jatelo.test_app_expect_text(t, &ta, "Saved offline & searchable")

	testing.expect(t, click_segment_index(&ta, "overview-mode-seg", 2, 3))
	advance_frames(&ta, 3)
	testing.expect_value(t, st.overview_sub, Overview_Sub_View.In_App_Browser)
	jatelo.test_app_expect_text(t, &ta, "In-app browser isn't available here")

	testing.expect(t, click_segment_index(&ta, "overview-mode-seg", 0, 3))
	advance_frames(&ta, 3)
	testing.expect(t, jatelo.test_app_click(&ta, "fb-like-btn"))
	advance_frames(&ta, 3)
	r_sel, _ := selected_role(&st)
	testing.expect_value(t, r_sel.feedback, model.Feedback_Kind.Like)

	jatelo.test_app_press_key(&ta, .N2)
	advance_frames(&ta, 4)
	testing.expect_value(t, st.detail_tab, Detail_Tab.Resume_Letter)

	testing.expect(t, jatelo.test_app_click(&ta, "resume-pick-btn"))
	advance_frames(&ta, 4)
	testing.expect_value(t, st.primary_resume.file_path, "/tmp/updated_resume.pdf")

	testing.expect(t, jatelo.test_app_click(&ta, "letter-copy-btn"))
	testing.expect(t, len(ta.clipboard) > 20)

	jatelo.test_app_press_key(&ta, .N3)
	advance_frames(&ta, 4)
	testing.expect_value(t, st.detail_tab, Detail_Tab.Prep)
	first_imp_id: i64 = 0
	for it in st.prep_items {
		if it.kind == .Improvement {
			first_imp_id = it.id
			break
		}
	}
	testing.expect(t, first_imp_id > 0)
	testing.expect(t, jatelo.test_app_click(&ta, fmt.tprintf("prep-chk-%d", first_imp_id)))
	advance_frames(&ta, 3)
	imp_checked := false
	for it in st.prep_items {
		if it.id == first_imp_id {
			imp_checked = it.done
		}
	}
	testing.expect(t, imp_checked)

	jatelo.test_app_press_key(&ta, .N4)
	advance_frames(&ta, 4)
	testing.expect_value(t, st.detail_tab, Detail_Tab.Notes)
	testing.expect(t, !st.new_note_ai_learn)

	prev_note_count := len(st.notes)
	set_owned_str(&st.new_note_draft, "Ask about Q3 reliability roadmap", st.allocator)
	jatelo.test_app_step_frame(&ta)
	testing.expect(t, jatelo.test_app_click(&ta, "save-note-btn"))
	advance_frames(&ta, 4)
	testing.expect_value(t, len(st.notes), prev_note_count + 1)
	new_note := st.notes[0]
	testing.expect(t, !new_note.ai_learn)

	testing.expect(t, jatelo.test_app_click(&ta, fmt.tprintf("note-ai-sw-%d", new_note.id)))
	advance_frames(&ta, 4)
	testing.expect(t, st.notes[0].ai_learn)

	vela_id: i64 = 0
	for r in st.roles {
		if r.slug == "vela" {
			vela_id = r.id
			break
		}
	}
	testing.expect(t, vela_id > 0)
	app_state_select_role(&st, vela_id)
	st.detail_tab = .Offer
	advance_frames(&ta, 4)

	testing.expect(t, st.has_offer)
	for v in st.vault_items {
		testing.expect(t, !v.ai_learn)
	}

	prev_vault := len(st.vault_items)
	sys.mock_platform_set_next_pick(&mock, "/tmp/vela_equity_grant.pdf")
	testing.expect(t, jatelo.test_app_click(&ta, "vault-attach-btn"))
	advance_frames(&ta, 4)
	testing.expect_value(t, len(st.vault_items), prev_vault + 1)
	testing.expect(t, !st.vault_items[0].ai_learn)

	first_vault_id := st.vault_items[0].id
	testing.expect(t, jatelo.test_app_click(&ta, fmt.tprintf("vault-ai-sw-%d", first_vault_id)))
	advance_frames(&ta, 4)
	testing.expect(t, st.vault_items[0].ai_learn)
}

@(test)
test_stage_aware_dock_apply_and_open_resume_folder :: proc(t: ^testing.T) {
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
	tl_test_state = &st
	defer tl_test_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = test_workbench_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	testing.expect(t, st.settings.open_resume_folder)
	testing.expect(t, jatelo.test_app_click(&ta, "dock-primary-btn"))
	advance_frames(&ta, 3)
	testing.expect_value(t, len(mock.opened_urls), 1)
	testing.expect_value(t, len(mock.revealed_paths), 1)

	testing.expect(t, jatelo.test_app_click(&ta, "dock-resume-folder-chk"))
	advance_frames(&ta, 3)
	testing.expect(t, !st.settings.open_resume_folder)

	testing.expect(t, jatelo.test_app_click(&ta, "dock-primary-btn"))
	advance_frames(&ta, 3)
	testing.expect_value(t, len(mock.opened_urls), 2)
	testing.expect_value(t, len(mock.revealed_paths), 1)

	vela_id: i64 = 0
	for r in st.roles {
		if r.slug == "vela" {
			vela_id = r.id
			break
		}
	}
	app_state_select_role(&st, vela_id)
	st.detail_tab = .Overview
	advance_frames(&ta, 4)

	testing.expect(t, jatelo.test_app_click(&ta, "dock-primary-btn"))
	advance_frames(&ta, 3)
	testing.expect_value(t, st.detail_tab, Detail_Tab.Offer)
}

@(test)
test_keyboard_navigation_overlays_theme_and_reduced_motion :: proc(t: ^testing.T) {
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
	tl_test_state = &st
	defer tl_test_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = test_workbench_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	first_id := st.selected_role_id
	jatelo.test_app_press_key(&ta, .J)
	testing.expect(t, st.selected_role_id != first_id)

	jatelo.test_app_press_key(&ta, .K)
	testing.expect_value(t, st.selected_role_id, first_id)

	jatelo.test_app_press_key(&ta, .N4)
	testing.expect_value(t, st.detail_tab, Detail_Tab.Notes)
	jatelo.test_app_press_key(&ta, .N1)
	testing.expect_value(t, st.detail_tab, Detail_Tab.Overview)

	jatelo.test_app_press_key(&ta, .B)
	testing.expect_value(t, st.view, Workspace_View.Kanban)
	jatelo.test_app_press_key(&ta, .L)
	testing.expect_value(t, st.view, Workspace_View.Workbench)

	jatelo.test_app_press_key(&ta, .K, {.Ctrl})
	advance_frames(&ta, 4)
	testing.expect(t, st.palette_open)
	jatelo.test_app_press_key(&ta, .Escape)
	advance_frames(&ta, 12)
	testing.expect(t, !st.palette_open)

	jatelo.test_app_press_key(&ta, .Slash, {.Shift})
	advance_frames(&ta, 4)
	testing.expect(t, st.shortcuts_modal_open)
	jatelo.test_app_press_key(&ta, .Escape)
	advance_frames(&ta, 12)
	testing.expect(t, !st.shortcuts_modal_open)

	jatelo.test_app_press_key(&ta, .Slash)
	advance_frames(&ta, 2)
	sel_before_input := st.selected_role_id
	jatelo.test_app_press_key(&ta, .J)
	jatelo.test_app_press_key(&ta, .N5)
	testing.expect_value(t, st.selected_role_id, sel_before_input)
	testing.expect_value(t, st.detail_tab, Detail_Tab.Overview)
	jatelo.test_app_press_key(&ta, .Escape)

	jatelo.test_app_press_key(&ta, .N4)
	advance_frames(&ta, 3)
	testing.expect_value(t, st.detail_tab, Detail_Tab.Notes)
	ta_id, ta_ok := jatelo.test_app_find_by_key(&ta, "new-note-input")
	testing.expect(t, ta_ok)
	jatelo.test_app_focus(&ta, ta_id)
	advance_frames(&ta, 2)
	sel_before_ta := st.selected_role_id
	jatelo.test_app_press_key(&ta, .J)
	jatelo.test_app_press_key(&ta, .N1)
	jatelo.test_app_press_key(&ta, .O)
	testing.expect_value(t, st.selected_role_id, sel_before_ta)
	testing.expect_value(t, st.detail_tab, Detail_Tab.Notes)
	jatelo.test_app_press_key(&ta, .Escape)

	testing.expect(t, jatelo.test_app_click(&ta, "rail-settings-btn"))
	advance_frames(&ta, 8)
	scroll_key_into_view(&ta, "settings-theme-seg")
	testing.expect(t, click_segment_index(&ta, "settings-theme-seg", 1, 2))
	scroll_key_into_view(&ta, "settings-reduced-sw")
	testing.expect(t, jatelo.test_app_click(&ta, "settings-reduced-sw"))
	scroll_key_into_view(&ta, "settings-under-the-hood-hdr")
	testing.expect(t, jatelo.test_app_click(&ta, "settings-under-the-hood-hdr"))
	advance_frames(&ta, 4)
	scroll_key_into_view(&ta, "settings-cap-60hz-sw")
	testing.expect_value(t, jatelo.test_app_max_fps(&ta), 0)
	testing.expect(t, jatelo.test_app_click(&ta, "settings-cap-60hz-sw"))
	advance_frames(&ta, 14)

	testing.expect(t, st.settings.dark_theme)
	testing.expect(t, st.settings.reduced_motion)
	testing.expect(t, st.settings.cap_60hz)
	testing.expect_value(t, jatelo.test_app_max_fps(&ta), 60)
	testing.expect_value(t, anim.manager_active_burst_count(&ta.bundle.anim), 0)

	loaded_on, lerr_on := store.load_settings(s)
	testing.expect(t, db.error_ok(lerr_on))
	testing.expect(t, loaded_on.cap_60hz)
	model.destroy_settings(&loaded_on)

	scroll_key_into_view(&ta, "settings-cap-60hz-sw")
	testing.expect(t, jatelo.test_app_click(&ta, "settings-cap-60hz-sw"))
	advance_frames(&ta, 4)
	testing.expect(t, !st.settings.cap_60hz)
	testing.expect_value(t, jatelo.test_app_max_fps(&ta), 0)

	testing.expect(t, jatelo.test_app_click(&ta, "settings-close-btn"))
	advance_frames(&ta, 4)
	testing.expect_value(t, anim.manager_active_burst_count(&ta.bundle.anim), 0)

	loaded, lerr := store.load_settings(s)
	testing.expect(t, db.error_ok(lerr))
	defer model.destroy_settings(&loaded)
	testing.expect(t, loaded.dark_theme)
	testing.expect(t, loaded.reduced_motion)
	testing.expect(t, !loaded.cap_60hz)
	_ = scene.WIDGET_ID_EXPLICIT_BIT
}

@(test)
test_review_regressions_stage_reload_draft_isolation_select_and_parse :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	testing.expect_value(t, parse_i64_loose("295000.00"), i64(295000))
	testing.expect_value(t, parse_i64_loose("$310,500.99"), i64(310500))
	testing.expect_value(t, parse_i64_loose("-500"), i64(0))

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
	tl_test_state = &st
	defer tl_test_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = test_workbench_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	testing.expect(t, !st.has_offer)
	testing.expect(t, jatelo.test_app_click(&ta, "rail-stage-offer"))
	advance_frames(&ta, 4)
	r_now, rok := selected_role(&st)
	testing.expect(t, rok && r_now.slug == "vela")
	testing.expect(t, st.has_offer)
	testing.expect_value(t, len(st.notes), 2)

	set_owned_str(&st.new_note_draft, "Profile A secret unsaved note", st.allocator)
	st.new_note_ai_learn = true
	st.vault_paste_open = true
	set_owned_str(&st.vault_title_draft, "Confidential Comp", st.allocator)
	set_owned_str(&st.vault_body_draft, "Private numbers", st.allocator)

	testing.expect(t, click_segment_index(&ta, "rail-profile-seg", 1, 2))
	advance_frames(&ta, 4)
	testing.expect_value(t, st.active_profile_idx, 1)
	testing.expect_value(t, st.new_note_draft, "")
	testing.expect(t, !st.new_note_ai_learn)
	testing.expect(t, !st.vault_paste_open)
	testing.expect_value(t, st.vault_title_draft, "")
	testing.expect_value(t, st.vault_body_draft, "")

	testing.expect(t, jatelo.test_app_click(&ta, "rail-nav-resumes"))
	advance_frames(&ta, 4)
	testing.expect_value(t, st.view, Workspace_View.Resumes)
	jatelo.test_app_expect_text(t, &ta, "Your Resume")

	testing.expect(t, jatelo.test_app_click(&ta, "rail-nav-offers"))
	advance_frames(&ta, 4)
	testing.expect_value(t, st.view, Workspace_View.Offers)
	testing.expect_value(t, len(st.offer_summaries), 1)
	jatelo.test_app_expect_text(t, &ta, "Cairn Health")

	testing.expect(t, jatelo.test_app_click(&ta, "rail-nav-picks"))
	advance_frames(&ta, 4)
	testing.expect_value(t, st.view, Workspace_View.Workbench)

	testing.expect(t, jatelo.test_app_click(&ta, "queue-sort-select"))
	advance_frames(&ta, 2)
	sel_before := st.selected_role_id
	jatelo.test_app_press_key(&ta, .J)
	jatelo.test_app_press_key(&ta, .B)
	testing.expect_value(t, st.selected_role_id, sel_before)
	testing.expect_value(t, st.view, Workspace_View.Workbench)
	jatelo.test_app_press_key(&ta, .Escape)
}
