package wa_ui

import "core:fmt"
import cav "jatelo:cavendish"
import "jatelo:scene"
import "jatelo:ui"
import "../hunt"

@(private="file")
on_desk_search_stop_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	if st.ask_busy && st.ask_is_job_search {
		app_state_cancel_ai(st)
	}
	if hunt.runner_status(&st.hunt_runner) == .Hunting {
		hunt.runner_cancel(&st.hunt_runner)
		st.hunt_streamed_saved_count = 0
		set_owned_str(&st.hunt_active_target_label, "", st.allocator)
	}
}

@(private="file")
build_desk_search_banner :: proc(st: ^App_State, avail_w: f32) -> (ui.Node, bool) {
	ai_searching := st.ask_busy && st.ask_is_job_search
	native_searching := hunt.runner_status(&st.hunt_runner) == .Hunting
	if !ai_searching && !native_searching {
		return ui.box(), false
	}
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	fnt_bold := cav.resolve_font_bold(fc.sctx.renderer, th.fonts)

	target := st.ask_search_target_label if ai_searching else st.hunt_active_target_label
	if len(target) == 0 {
		target = "matching roles"
	}
	saved_cnt := st.ask_roles_saved_this_turn if ai_searching else st.hunt_streamed_saved_count
	role_word := "role" if saved_cnt == 1 else "roles"
	banner_txt := fmt.tprintf(`Searching for "%s" · %d %s saved`, target, saved_cnt, role_word)
	txt_max_w := max(f32(100), avail_w - 200)

	return scene.row(
		cav.pill(cav.Pill_Props{label = "Live Search", tone = .Yellow, compact = true}),
		ui.text(banner_txt, max_width = txt_max_w, overflow = .Ellipsis, st = ui.Style{font_size = 12.0, font_id = fnt_bold, color = p.fg}),
		ui.flex_spacer(),
		wa_button(cav.Button_Props{
			key      = "desk-search-stop-btn",
			label    = "Stop",
			icon     = .Close,
			variant  = .Danger,
			size     = .Compact,
			on_click = ui.call(on_desk_search_stop_click, st),
		}),
		spacing      = 8,
		padding      = scene.pad_xy(14, 8),
		bg           = p.yellow_callout,
		border_width = 1,
		border_color = p.ochre,
		cross_align  = .Center,
	), true
}

@(private="file")
build_workbench_inner :: proc(st: ^App_State) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette

	process_pending_file_pick(st)
	app_state_poll_ai(st, fc)
	app_state_poll_hunt(st, fc)
	app_state_tick_schedules(st, fc)
	app_state_poll_voice(st, fc)

	clear(&st.prev_text_area_ids)
	for tid in st.curr_text_area_ids {
		append(&st.prev_text_area_ids, tid)
	}
	clear(&st.curr_text_area_ids)

	if st.toast_visible && fc != nil && fc.sctx.now_ns > 0 {
		if st.toast_until_ns == 0 && st.toast_duration_ns > 0 {
			st.toast_until_ns = fc.sctx.now_ns + st.toast_duration_ns
		}
		if st.toast_until_ns > 0 && fc.sctx.now_ns >= st.toast_until_ns {
			st.toast_visible = false
			st.toast_until_ns = 0
			st.toast_duration_ns = 0
			app_state_clear_undo(st)
		} else if fc.sctx.widgets != nil && st.toast_until_ns > 0 {
			scene.widget_request_frame_at(&fc.sctx, st.toast_until_ns)
		}
	}

	handle_global_key(st, fc)

	win_w := fc.window_size.x if (fc != nil && fc.window_size.x > 0) else f32(1440)
	is_compact := win_w < 1160
	rail_w: f32 = 192 if is_compact else 226
	queue_w: f32 = 304 if is_compact else 374
	drawer_w := (ask_drawer_panel_width(win_w) + 2) if st.ask_drawer_open else f32(0)
	avail_w := max(f32(320), win_w - rail_w - drawer_w)

	top_hdr := build_top_header(st)

	main_body: ui.Node
	if len(st.profiles) == 0 {
		main_body = build_onboarding_view(st)
	} else {
		left_rail := build_left_rail(st, rail_w)
		stage_pane: ui.Node
		switch st.view {
		case .Workbench:
			if len(st.roles) == 0 {
				stage_pane = build_get_started_workspace(st, avail_w)
			} else if st.ask_drawer_open && avail_w < 680 {
				stage_pane = ui.box(
					build_detail_sheet(st, avail_w),
					st = ui.Style{width = avail_w, flex = f32(1), background = p.bg, align_items = .Stretch},
				)
			} else {
				eff_queue_w := min(queue_w, avail_w * 0.38) if st.ask_drawer_open else queue_w
				detail_w := max(f32(320), avail_w - eff_queue_w)
				stage_pane = ui.row(
					build_queue_column(st, eff_queue_w),
					build_detail_sheet(st, detail_w),
					st = ui.Style{flex = f32(1), background = p.bg, align_items = .Stretch},
				)
			}
			if banner, has_banner := build_desk_search_banner(st, avail_w); has_banner {
				stage_pane = ui.col(
					banner,
					stage_pane,
					st = ui.Style{flex = f32(1), background = p.bg, align_items = .Stretch},
				)
			}
		case .Kanban:
			stage_pane = build_kanban_board(st)
		case .Resumes:
			stage_pane = build_resumes_view(st, avail_w)
		case .Offers:
			stage_pane = build_offers_view(st)
		case .Trends:
			stage_pane = build_trends_view(st)
		case .Home:
			stage_pane = build_get_started_workspace(st, avail_w)
			if banner, has_banner := build_desk_search_banner(st, avail_w); has_banner {
				stage_pane = ui.col(
					banner,
					stage_pane,
					st = ui.Style{flex = f32(1), background = p.bg, align_items = .Stretch},
				)
			}
		}
		if st.ask_drawer_open {
			ask_drawer_node := build_ask_drawer(st)
			stage_pane = ui.row(
				ui.box(stage_pane, st = ui.Style{width = avail_w, align_items = .Stretch}),
				ask_drawer_node,
				st = ui.Style{flex = f32(1), background = p.bg, align_items = .Stretch},
			)
		} else {
			st.ask_drawer_anim_p = 0
		}
		main_body = ui.row(
			left_rail,
			stage_pane,
			st = ui.Style{flex = f32(1), background = p.bg, align_items = .Stretch},
		)
	}

	toast_node: ui.Node
	if st.toast_visible && st.undo.active {
		toast_node = build_action_toast(st, fc)
	} else {
		toast_id := ui.scoped_id("wa-toast") | scene.WIDGET_ID_EXPLICIT_BIT
		toast_node = ui.toast_animated(
			&fc.sctx,
			fc.anim,
			st.toast_visible,
			st.toast_title,
			st.toast_body,
			st.toast_kind,
			.Bottom_Right,
			76,
			toast_id,
		)
	}

	sync_embedded_webview(st, fc)

	return ui.col(
		top_hdr,
		main_body,
		build_filter_popover(st),
		build_dock_stage_popover(st),
		build_add_role_modal(st),
		build_find_roles_modal(st),
		build_settings_modal(st),
		build_shortcuts_modal(st),
		build_command_palette(st),
		cav.drag_feedback_overlay(&st.drag_state),
		toast_node,
		st = ui.Style{flex = f32(1), background = p.bg, align_items = .Stretch},
	)
}

workbench_view :: proc(st: ^App_State) -> ui.Node {
	th := resolve_app_theme(st.settings.dark_theme, st.settings.desk_vibe)
	return cav.theme_scope_data(th, st, build_workbench_inner)
}
