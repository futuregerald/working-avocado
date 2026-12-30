package wa_ui

import cav "jatelo:cavendish"
import "jatelo:scene"
import "jatelo:ui"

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

	if st.toast_visible && fc != nil && fc.sctx.now_ns > 0 && fc.sctx.now_ns >= st.toast_until_ns {
		st.toast_visible = false
	}

	handle_global_key(st, fc)

	win_w := fc.window_size.x if (fc != nil && fc.window_size.x > 0) else f32(1440)
	is_compact := win_w < 1160
	rail_w: f32 = 192 if is_compact else 226
	queue_w: f32 = 304 if is_compact else 374
	detail_w := max(f32(420), win_w - rail_w - queue_w)

	top_hdr := build_top_header(st)

	main_body: ui.Node
	if len(st.profiles) == 0 {
		main_body = build_onboarding_view(st)
	} else {
		left_rail := build_left_rail(st, rail_w)
		stage_pane: ui.Node
		switch st.view {
		case .Workbench:
			stage_pane = ui.row(
				build_queue_column(st, queue_w),
				build_detail_sheet(st, detail_w),
				st = ui.Style{flex = f32(1), background = p.bg, align_items = .Stretch},
			)
		case .Kanban:
			stage_pane = build_kanban_board(st)
		case .Resumes:
			stage_pane = build_resumes_view(st)
		case .Offers:
			stage_pane = build_offers_view(st)
		case .Trends:
			stage_pane = build_trends_view(st)
		}
		main_body = ui.row(
			left_rail,
			stage_pane,
			st = ui.Style{flex = f32(1), background = p.bg, align_items = .Stretch},
		)
	}

	toast_id := ui.scoped_id("wa-toast") | scene.WIDGET_ID_EXPLICIT_BIT
	toast_node := ui.toast_animated(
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

	ask_drawer_node := build_ask_drawer(st)
	sync_embedded_webview(st, fc)

	return ui.col(
		top_hdr,
		main_body,
		build_filter_popover(st),
		build_dock_stage_popover(st),
		ask_drawer_node,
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
	th := cav.theme_resolve(st.settings.dark_theme)
	return cav.theme_scope_data(th, st, build_workbench_inner)
}
