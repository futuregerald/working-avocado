package wa_ui

import "core:fmt"
import "core:strconv"
import "core:strings"
import cav "jatelo:cavendish"
import "jatelo:db"
import "jatelo:render"
import "jatelo:scene"
import "jatelo:ui"
import "../hunt"
import "../model"
import store "../store"

@(private="file")
on_find_roles_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_open_find_roles_modal(st, 0)
}

@(private="file")
on_queue_add_role_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_open_add_role_modal(st)
}

@(private="file")
on_refresh_quote :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, ok := active_profile(st)
	if !ok {
		return
	}
	quotes := model.morning_quotes_for_profile(prof.slug)
	if len(quotes) == 0 {
		return
	}
	prof.quote_idx = (prof.quote_idx + 1) %% len(quotes)
	if st.db_store != nil {
		_ = store.update_profile_quote_idx(st.db_store, prof.id, prof.quote_idx)
	}
}

@(private="file")
on_toggle_quote_collapse :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.settings.quote_collapsed = !st.settings.quote_collapsed
	app_state_persist_settings(st)
}

@(private="file")
on_search_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.search_query, val, st.allocator)
	app_state_recompute_visible_roles(st)
	app_state_reload_selected_role_details(st)
}

@(private="file")
on_fit_seg_change :: proc(idx: int, user: rawptr) {
	st := cast(^App_State)user
	switch idx {
	case 1:  st.filter.fit = .Solid_Fit
	case 2:  st.filter.fit = .Stretch
	case:    st.filter.fit = .All
	}
	app_state_recompute_visible_roles(st)
	app_state_reload_selected_role_details(st)
}

@(private="file")
on_toggle_filter_popover :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.filter_popover_open = !st.filter_popover_open
	if st.filter_popover_open {
		st.dock_stage_pop_open = false
	}
}

@(private="file")
on_dismiss_filter_popover :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.filter_popover_open = false
}

@(private="file")
on_clear_filters :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.filter.fit = .All
	st.filter.work_mode = .Any
	st.filter.recency = .Any
	st.filter.stage = nil
	set_owned_str(&st.search_query, "", st.allocator)
	st.filter_popover_open = false
	app_state_recompute_visible_roles(st)
	app_state_reload_selected_role_details(st)
}

@(private="file")
on_sort_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	st.filter.sort = model.sort_by_from_label(val)
	app_state_recompute_visible_roles(st)
}

@(private="file")
on_work_mode_select :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	switch val {
	case "Remote": st.filter.work_mode = .Remote
	case "Hybrid": st.filter.work_mode = .Hybrid
	case:          st.filter.work_mode = .Any
	}
	app_state_recompute_visible_roles(st)
	app_state_reload_selected_role_details(st)
}

@(private="file")
on_recency_select :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	switch val {
	case "Last 3 days": st.filter.recency = .Days_3
	case "Last 7 days": st.filter.recency = .Days_7
	case:               st.filter.recency = .Any
	}
	app_state_recompute_visible_roles(st)
	app_state_reload_selected_role_details(st)
}

@(private="file")
Work_Mode_Click_Ctx :: struct {
	st:   ^App_State,
	mode: model.Work_Mode_Filter,
}

@(private="file")
on_pop_work_mode :: proc(user: rawptr) {
	c := cast(^Work_Mode_Click_Ctx)user
	c.st.filter.work_mode = c.mode
	app_state_recompute_visible_roles(c.st)
	app_state_reload_selected_role_details(c.st)
}

@(private="file")
Recency_Click_Ctx :: struct {
	st:  ^App_State,
	rec: model.Recency_Filter,
}

@(private="file")
on_pop_recency :: proc(user: rawptr) {
	c := cast(^Recency_Click_Ctx)user
	c.st.filter.recency = c.rec
	app_state_recompute_visible_roles(c.st)
	app_state_reload_selected_role_details(c.st)
}

@(private="file")
Role_Click_Ctx :: struct {
	st:      ^App_State,
	role_id: i64,
	open_wb: bool,
}

@(private="file")
on_select_role_card :: proc(user: rawptr) {
	c := cast(^Role_Click_Ctx)user
	if c.open_wb {
		app_state_jump_to_role(c.st, c.role_id, .Workbench, c.st.detail_tab)
	} else {
		app_state_select_role(c.st, c.role_id)
	}
}

@(private="file")
Stage_Move_Ctx :: struct {
	st:        ^App_State,
	role_id:   i64,
	new_stage: model.Stage,
}

@(private="file")
move_role_to_stage :: proc(st: ^App_State, role_id: i64, new_stage: model.Stage) {
	prof, ok := active_profile(st)
	if !ok || st.db_store == nil {
		return
	}
	err := store.update_role_stage(st.db_store, prof.id, role_id, new_stage)
	if db.error_ok(err) {
		if new_stage != .Up_Next {
			app_state_clear_apply_checkin_for_role(st, role_id)
		}
		app_state_reload_roles(st)
		show_toast(st, fmt.tprintf("Moved to %s", model.stage_label(new_stage)), "", .Success)
	}
}

@(private="file")
on_board_move_btn :: proc(user: rawptr) {
	c := cast(^Stage_Move_Ctx)user
	move_role_to_stage(c.st, c.role_id, c.new_stage)
}

@(private="file")
on_board_back_to_list :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.view = .Workbench
	app_state_recompute_visible_roles(st)
}

@(private="file")
on_kanban_drop :: proc(item: cav.Drag_Item, target: cav.Drop_Target, pos: cav.Drop_Position, user: rawptr) {
	_ = pos
	st := cast(^App_State)user
	if st == nil {
		return
	}
	role_id, ok_id := strconv.parse_i64(item.id)
	new_stage, ok_st := model.stage_from_label(target.id)
	if !ok_id || !ok_st {
		return
	}
	move_role_to_stage(st, role_id, new_stage)
}

active_extra_filter_count :: proc(f: model.Role_Filter) -> int {
	cnt := 0
	if f.work_mode != .Any {
		cnt += 1
	}
	if f.recency != .Any {
		cnt += 1
	}
	return cnt
}

@(private="package")
stage_pill_tone :: proc(stage: model.Stage) -> cav.Pill_Tone {
	switch stage {
	case .Offer:        return .Yellow
	case .Interviewing: return .Green
	case .Applied:      return .Neutral
	case .Up_Next:      return .Neutral
	}
	return .Neutral
}

@(private="package")
stage_dot_color :: proc(p: cav.Palette, stage: model.Stage) -> render.Color {
	switch stage {
	case .Up_Next:      return p.fg
	case .Applied:      return p.fg_mute
	case .Interviewing: return p.green
	case .Offer:        return p.yellow if p.is_dark else p.ochre
	}
	return p.fg_mute
}

build_queue_column :: proc(st: ^App_State, queue_w: f32) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	ty := th.typography
	r := fc.sctx.renderer

	fnt_bold := cav.resolve_font_bold(r, th.fonts)
	fnt_semi := cav.resolve_font_semibold(r, th.fonts)

	prof, has_prof := active_profile(st)
	first_name := prof.first_name if has_prof else "Friend"
	slug := prof.slug if has_prof else ""
	quotes := model.morning_quotes_for_profile(slug)
	q_idx := clamp(prof.quote_idx if has_prof else 0, 0, max(0, len(quotes) - 1))
	quote_line := quotes[q_idx] if len(quotes) > 0 else "One unhurried conversation beats fifty open tabs."

	quote_unfurl_h: f32 = 64 if queue_w < 340 else 42
	greeting_txt := fmt.tprintf("Good morning, %s", first_name)
	quote_card := scene.col(
		ui.row(
			ui.pressable(
				morning_sprig(16),
				on_click       = ui.call(on_refresh_quote, st),
				st             = ui.Style{padding = f32(2), border_radius = f32(6)},
				hover_style    = ui.Style{background = p.yellow_soft},
				a11y_label     = "Next morning note",
				key            = "quote-sprig-btn",
				burst_on_click = true,
			),
			ui.text(greeting_txt, st = ui.Style{font_size = 12.5, font_id = fnt_bold, color = p.fg}),
			ui.flex_spacer(),
			ui.pressable(
				ui.text("Next", st = ui.Style{font_size = 11.0, font_id = fnt_semi, color = p.fg2}),
				on_click       = ui.call(on_refresh_quote, st),
				st             = ui.Style{padding_x = f32(6), padding_y = f32(2), border_radius = f32(6)},
				hover_style    = ui.Style{background = p.yellow_soft},
				a11y_label     = "Another morning line",
				key            = "quote-refresh-btn",
				burst_on_click = true,
			),
			ui.pressable(
				ui.icon_view(&fc.sctx, .Chevron_Right if st.settings.quote_collapsed else .Chevron_Down, size = 13, color = p.fg2),
				on_click       = ui.call(on_toggle_quote_collapse, st),
				st             = ui.Style{padding_x = f32(5), padding_y = f32(2), border_radius = f32(6)},
				hover_style    = ui.Style{background = p.yellow_soft},
				a11y_label     = "Toggle morning note",
				key            = "quote-collapse-btn",
				burst_on_click = true,
			),
			st = ui.Style{gap = f32(6), align_items = .Center},
		),
		cav.unfurl(
			!st.settings.quote_collapsed,
			quote_unfurl_h,
			ui.text(quote_line, wrap = true, st = ui.Style{font_size = 12.5, color = p.fg2, padding_top = f32(4)}),
			key = "morning-quote-unfurl",
		),
		padding      = scene.pad_xy(12, 9),
		bg           = p.yellow_callout,
		radius       = 12,
		border_width = 1,
		border_color = p.line,
		cross_align  = .Stretch,
	)

	if st.focus_search_pending && st.view == .Workbench && fc != nil && fc.sctx.widgets != nil {
		sid := scene.widget_resolve_id(&fc.sctx, ui.scoped_id("queue-search-input"))
		scene.widget_focus(&fc.sctx, sid)
		st.focus_search_pending = false
	}

	inner_w := max(f32(200), queue_w - 24)
	search_w := max(f32(140), inner_w - 42)
	search_row := ui.row(
		ui.input(
			st.search_query,
			on_change   = ui.String_Binding{on_change = on_search_change, user = st},
			placeholder = "Search roles, companies, or notes...",
			width       = search_w,
			height      = 34,
			key         = "queue-search-input",
			a11y_label  = "Search roles, companies, or notes",
		),
		voice_mic_button(st, .Queue_Search, "queue-voice-btn", compact = true),
		st = ui.Style{gap = f32(8), align_items = .Center},
	)
	search_input := search_row
	if qpill, has_qp := voice_status_pill(st, .Queue_Search); has_qp {
		search_input = ui.col(search_row, qpill, st = ui.Style{gap = f32(6), align_items = .Start})
	}

	fit_opts := [3]cav.Segmented_Tab_Option{
		{label = "All"},
		{label = "Solid Fit"},
		{label = "Stretch"},
	}
	fit_idx := 0
	if st.filter.fit == .Solid_Fit {
		fit_idx = 1
	} else if st.filter.fit == .Stretch {
		fit_idx = 2
	}

	extra_cnt := active_extra_filter_count(st.filter)
	has_extra_filter := extra_cnt > 0
	filter_lbl := fmt.tprintf("Filter (%d)", extra_cnt) if has_extra_filter else "Filter"
	fit_seg_w := max(f32(166), inner_w - (104 if has_extra_filter else 86))
	fit_min_tab_w := max(f32(52), (fit_seg_w - 12) / 3.0)

	controls_row := ui.row(
		cav.segmented_tabs(cav.Segmented_Tabs_Props{
			key       = "queue-fit-seg",
			options   = fit_opts[:],
			active    = fit_idx,
			on_change = ui.Int_Binding{on_change = on_fit_seg_change, user = st},
			height    = 30,
			min_tab_w = fit_min_tab_w,
			max_width = fit_seg_w,
		}),
		ui.flex_spacer(),
		wa_button(cav.Button_Props{
			key      = "queue-filter-btn",
			label    = filter_lbl,
			icon     = .Filter,
			variant  = .Primary if has_extra_filter else .Secondary,
			size     = .Compact,
			on_click = ui.call(on_toggle_filter_popover, st),
		}),
		st = ui.Style{gap = f32(6), align_items = .Center},
	)

	counts := model.compute_stage_counts(st.roles[:])
	enabled_sources := 0
	for s in st.job_sources {
		if s.enabled { enabled_sources += 1 }
	}
	src_word := "source" if enabled_sources == 1 else "sources"
	whisper_txt: string
	if cur_st, has_st := st.filter.stage.?; has_st {
		whisper_txt = fmt.tprintf("%d in %s · %d %s", len(st.visible_role_indices), model.stage_label(cur_st), enabled_sources, src_word)
	} else {
		whisper_txt = fmt.tprintf("%d fresh · %d %s", counts.fresh_up_next, enabled_sources, src_word)
	}

	sort_opts := [5]string{"Best match", "Newest first", "Highest pay", "Company A-Z", "Stage"}
	hunting_now := hunt.runner_status(&st.hunt_runner) == .Hunting
	compact_queue := queue_w < 340
	search_btn_lbl := "Hunting..." if hunting_now else ("Search Roles" if compact_queue else "Search for Roles")
	sort_select_w: f32 = 112 if compact_queue else 128
	discover_sort_row := ui.row(
		wa_button(cav.Button_Props{
			key      = "queue-find-roles-btn",
			label    = search_btn_lbl,
			icon     = .Search,
			variant  = .Secondary,
			size     = .Compact,
			on_click = ui.call(on_find_roles_click, st),
		}),
		ui.flex_spacer(),
		ui.select(
			model.sort_by_label(st.filter.sort),
			sort_opts[:],
			on_change  = ui.String_Binding{on_change = on_sort_change, user = st},
			width      = sort_select_w,
			key        = "queue-sort-select",
			a11y_label = "Sort roles",
		),
		st = ui.Style{gap = f32(6), align_items = .Center},
	)
	whisper_row := ui.row(
		ui.text(whisper_txt, max_width = inner_w, overflow = .Ellipsis, st = ui.Style{font_size = 11.5, color = p.fg_mute}),
		ui.flex_spacer(),
		st = ui.Style{align_items = .Center},
	)

	list_items := make([dynamic]ui.Node, 0, max(1, len(st.visible_role_indices)), context.temp_allocator)
	if len(st.roles) == 0 {
		append(&list_items, cav.empty_state(cav.Empty_State_Props{
			key             = "queue-empty-fresh",
			glyph           = avocado_resting(42),
			title           = "Ready to start your search",
			body            = "Search with Ask Avocado, paste a posting URL, or import an existing tracker.",
			primary_label   = "Search for Roles",
			on_primary      = ui.call(on_find_roles_click, st),
			secondary_label = "Add / Import URL",
			on_secondary    = ui.call(on_queue_add_role_click, st),
		}))
	} else if len(st.visible_role_indices) == 0 {
		append(&list_items, cav.empty_state(cav.Empty_State_Props{
			key           = "queue-empty",
			glyph         = avocado_resting(42),
			title         = "No roles match these filters",
			body          = "Clear your search or filters to view all shortlisted roles on your desk.",
			primary_label = "Show all roles",
			on_primary    = ui.call(on_clear_filters, st),
		}))
	} else {
		for idx in st.visible_role_indices {
			role := st.roles[idx]
			is_sel := role.id == st.selected_role_id
			click_ctx := new(Role_Click_Ctx, context.temp_allocator)
			click_ctx^ = Role_Click_Ctx{st = st, role_id = role.id, open_wb = false}

			head_left := make([dynamic]ui.Node, 0, 2, context.temp_allocator)
			if role.is_stale || role.age_days >= 14 {
				append(&head_left, avocado_stale_counter(15))
			} else if role.age_days <= 2 && role.stage == .Up_Next {
				append(&head_left, avocado_fresh_picked(15))
			} else if role.fit_score >= 80 || role.stage == .Offer {
				append(&head_left, avocado_ripe_mini(15))
			}
			append(&head_left, ui.text(role.company, st = ui.Style{font_size = 12.5, font_id = fnt_bold, color = p.fg2}))

			fit_txt := fmt.tprintf("%d%%", role.fit_score)
			fit_col := p.coral_text if role.fit_tier == .Stretch else p.green_text

			meta_txt := fmt.tprintf("%s · %s · %s · Just found", role.comp_display, role.location, role.age_label) if role.is_new else fmt.tprintf("%s · %s · %s", role.comp_display, role.location, role.age_label)

			badges := make([dynamic]ui.Node, 0, 2, context.temp_allocator)
			if role.stage != .Up_Next {
				append(&badges, cav.pill(cav.Pill_Props{
					label   = model.stage_label(role.stage),
					tone    = stage_pill_tone(role.stage),
					compact = true,
				}))
			}
			if role.fit_tier == .Stretch {
				append(&badges, cav.pill(cav.Pill_Props{label = "Stretch", tone = .Coral, compact = true}))
			} else {
				append(&badges, cav.pill(cav.Pill_Props{label = "Solid Fit", tone = .Green, compact = true}))
			}

			card_key := fmt.tprintf("role-card-%d", role.id)
			card_a11y := fmt.tprintf("%s - %s", role.company, role.title)
			append(&list_items, cav.card(
				cav.Card_Props{
					key         = card_key,
					tier        = .Hairline,
					selected    = is_sel,
					interactive = true,
					on_click    = ui.call(on_select_role_card, click_ctx),
					padding     = 11,
					gap         = 5,
					a11y_label  = card_a11y,
				},
				ui.row(
					scene.row(..head_left[:], spacing = 5, cross_align = .Center),
					ui.flex_spacer(),
					ui.text(fit_txt, st = ui.Style{font_size = 12.0, font_id = fnt_bold, color = fit_col}),
					st = ui.Style{align_items = .Center},
				),
				ui.text(role.title, wrap = true, st = ui.Style{font_size = ty.link_row_title, font_id = fnt_bold, color = p.fg}),
				ui.text(meta_txt, wrap = true, st = ui.Style{font_size = 11.5, color = p.fg_mute}),
				ui.row(..badges[:], st = ui.Style{gap = f32(5), align_items = .Center}),
			))
		}
	}

	top_section := scene.col(
		quote_card,
		search_input,
		controls_row,
		discover_sort_row,
		whisper_row,
		spacing     = 6,
		padding     = [4]f32{10, 12, 8, 12},
		cross_align = .Stretch,
	)

	role_scroll := ui.scroll(
		ui.col(..list_items[:], st = ui.Style{gap = f32(8), padding_x = f32(12), padding_y = f32(8), align_items = .Stretch}),
		key = "queue-role-scroll",
		st  = ui.Style{flex = f32(1)},
	)

	kbd_footer := scene.row(
		ui.text("j/k browse · 1-5 tabs", st = ui.Style{font_size = 11.0, color = p.fg_mute}),
		ui.flex_spacer(),
		ui.text("? shortcuts", st = ui.Style{font_size = 11.0, color = p.fg_mute}),
		padding     = [4]f32{8, 12, 10, 12},
		min_height  = 32,
		bg          = p.bg_subtle,
		cross_align = .Center,
	)

	return ui.row(
		scene.col(
			top_section,
			scene.rect({0, 1}, p.line),
			ui.box(role_scroll, st = ui.Style{flex = f32(1), align_items = .Stretch}),
			scene.rect({0, 1}, p.line),
			kbd_footer,
			width       = queue_w - 1,
			bg          = p.bg,
			cross_align = .Stretch,
		),
		scene.rect({1, 0}, p.line),
		st = ui.Style{width = queue_w, align_items = .Stretch},
	)
}

build_filter_popover :: proc(st: ^App_State) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)

	btn_id := ui.scoped_id("queue-filter-btn") | scene.WIDGET_ID_EXPLICIT_BIT
	anchor := scene.widget_last_rect(&fc.sctx, btn_id)
	if anchor.w <= 0 {
		anchor = ui.Rect{460, 210, 84, 30}
	}

	wm_defs := [3]struct {
		key:   string,
		label: string,
		mode:  model.Work_Mode_Filter,
	}{
		{"pop-wm-any", "Any", .Any},
		{"pop-wm-remote", "Remote", .Remote},
		{"pop-wm-hybrid", "Hybrid", .Hybrid},
	}
	wm_btns := make([dynamic]ui.Node, 0, 3, context.temp_allocator)
	for d in wm_defs {
		ctx := new(Work_Mode_Click_Ctx, context.temp_allocator)
		ctx^ = Work_Mode_Click_Ctx{st = st, mode = d.mode}
		append(&wm_btns, wa_button(cav.Button_Props{
			key      = d.key,
			label    = d.label,
			variant  = .Primary if st.filter.work_mode == d.mode else .Secondary,
			size     = .Compact,
			on_click = ui.call(on_pop_work_mode, ctx),
		}))
	}

	rec_defs := [3]struct {
		key:   string,
		label: string,
		rec:   model.Recency_Filter,
	}{
		{"pop-rec-any", "Any", .Any},
		{"pop-rec-3", "Last 3 days", .Days_3},
		{"pop-rec-7", "Last 7 days", .Days_7},
	}
	rec_btns := make([dynamic]ui.Node, 0, 3, context.temp_allocator)
	for d in rec_defs {
		ctx := new(Recency_Click_Ctx, context.temp_allocator)
		ctx^ = Recency_Click_Ctx{st = st, rec = d.rec}
		append(&rec_btns, wa_button(cav.Button_Props{
			key      = d.key,
			label    = d.label,
			variant  = .Primary if st.filter.recency == d.rec else .Secondary,
			size     = .Compact,
			on_click = ui.call(on_pop_recency, ctx),
		}))
	}

	vis_cnt := len(st.visible_role_indices)
	apply_lbl := fmt.tprintf("Show %d %s", vis_cnt, "role" if vis_cnt == 1 else "roles")

	return cav.popover(
		st.filter_popover_open,
		anchor,
		296,
		ui.col(
			ui.text("WORK MODE", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute}),
			ui.row(..wm_btns[:], st = ui.Style{gap = f32(6)}),
			ui.text("POSTED", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute, padding_top = f32(4)}),
			ui.row(..rec_btns[:], st = ui.Style{gap = f32(6)}),
			scene.rect({0, 1}, p.line),
			ui.row(
				wa_button(cav.Button_Props{
					key      = "queue-filter-clear",
					label    = "Clear",
					variant  = .Ghost,
					size     = .Compact,
					on_click = ui.call(on_clear_filters, st),
				}),
				ui.flex_spacer(),
				wa_button(cav.Button_Props{
					key      = "queue-filter-apply",
					label    = apply_lbl,
					variant  = .Primary,
					size     = .Compact,
					on_click = ui.call(on_dismiss_filter_popover, st),
				}),
				st = ui.Style{align_items = .Center},
			),
			st = ui.Style{gap = f32(8), align_items = .Stretch},
		),
		on_dismiss = ui.call(on_dismiss_filter_popover, st),
		placement  = .Below,
		key        = "queue-filter-popover",
	)
}

build_kanban_board :: proc(st: ^App_State) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	ty := th.typography
	r := fc.sctx.renderer

	fnt_bold := cav.resolve_font_bold(r, th.fonts)
	prof, has_prof := active_profile(st)
	first_name := prof.first_name if has_prof else "Your"

	if st.focus_search_pending && st.view == .Kanban && fc != nil && fc.sctx.widgets != nil {
		sid := scene.widget_resolve_id(&fc.sctx, ui.scoped_id("board-search-input"))
		scene.widget_focus(&fc.sctx, sid)
		st.focus_search_pending = false
	}

	hdr := ui.row(
		ui.col(
			ui.text(fmt.tprintf("%s's Board", first_name), st = ui.Style{font_size = ty.screen_title, font_id = fnt_bold, color = p.fg}),
			ui.text("Drag cards between columns or use the arrows as things move along.", st = ui.Style{font_size = 12.5, color = p.fg_mute}),
			st = ui.Style{gap = f32(2)},
		),
		ui.flex_spacer(),
		wa_button(cav.Button_Props{
			key      = "board-back-btn",
			label    = "Back to List",
			icon     = .List,
			variant  = .Secondary,
			size     = .Compact,
			on_click = ui.call(on_board_back_to_list, st),
		}),
		st = ui.Style{align_items = .Center},
	)

	fit_opts := [3]cav.Segmented_Tab_Option{
		{label = "All"},
		{label = "Solid Fit"},
		{label = "Stretch"},
	}
	fit_idx := 1 if st.filter.fit == .Solid_Fit else (2 if st.filter.fit == .Stretch else 0)
	wm_opts := [3]string{"Any", "Remote", "Hybrid"}
	wm_val := "Remote" if st.filter.work_mode == .Remote else ("Hybrid" if st.filter.work_mode == .Hybrid else "Any")
	rec_opts := [3]string{"Any", "Last 3 days", "Last 7 days"}
	rec_val := "Last 3 days" if st.filter.recency == .Days_3 else ("Last 7 days" if st.filter.recency == .Days_7 else "Any")
	sort_opts := [4]string{"Best match", "Newest first", "Highest pay", "Company A-Z"}

	win_w := fc.window_size.x if fc != nil else f32(1440)
	is_narrow := win_w < 1160

	board_search := ui.input(
		st.search_query,
		on_change   = ui.String_Binding{on_change = on_search_change, user = st},
		placeholder = "Search board...",
		width       = 210,
		height      = 32,
		key         = "board-search-input",
		a11y_label  = "Search board",
	)
	board_fit_seg := cav.segmented_tabs(cav.Segmented_Tabs_Props{
		key       = "board-fit-seg",
		options   = fit_opts[:],
		active    = fit_idx,
		on_change = ui.Int_Binding{on_change = on_fit_seg_change, user = st},
		height    = 32,
		min_tab_w = 56,
	})
	board_wm_sel := ui.select(wm_val, wm_opts[:], on_change = ui.String_Binding{on_change = on_work_mode_select, user = st}, width = 104, key = "board-wm-select", a11y_label = "Filter work mode")
	board_rec_sel := ui.select(rec_val, rec_opts[:], on_change = ui.String_Binding{on_change = on_recency_select, user = st}, width = 122, key = "board-rec-select", a11y_label = "Filter posted date")
	board_sort_sel := ui.select(model.sort_by_label(st.filter.sort), sort_opts[:], on_change = ui.String_Binding{on_change = on_sort_change, user = st}, width = 126, key = "board-sort-select", a11y_label = "Sort board roles")

	toolbar: ui.Node
	if is_narrow {
		toolbar = ui.col(
			ui.row(
				board_search,
				ui.flex_spacer(),
				board_fit_seg,
				st = ui.Style{gap = f32(8), align_items = .Center},
			),
			ui.row(
				board_wm_sel,
				board_rec_sel,
				ui.flex_spacer(),
				board_sort_sel,
				st = ui.Style{gap = f32(8), align_items = .Center},
			),
			st = ui.Style{gap = f32(8), align_items = .Stretch},
		)
	} else {
		toolbar = ui.row(
			board_search,
			board_fit_seg,
			ui.flex_spacer(),
			board_wm_sel,
			board_rec_sel,
			board_sort_sel,
			st = ui.Style{gap = f32(8), align_items = .Center},
		)
	}

	stages := [4]model.Stage{.Up_Next, .Applied, .Interviewing, .Offer}
	stage_dots := [4]render.Color{
		stage_dot_color(p, .Up_Next),
		stage_dot_color(p, .Applied),
		stage_dot_color(p, .Interviewing),
		stage_dot_color(p, .Offer),
	}

	cols := make([dynamic]ui.Node, 0, 4, context.temp_allocator)
	for stg, s_idx in stages {
		col_cards := make([dynamic]ui.Node, 0, len(st.visible_role_indices), context.temp_allocator)
		stg_count := 0
		for idx in st.visible_role_indices {
			role := st.roles[idx]
			if role.stage != stg {
				continue
			}
			stg_count += 1

			id_str := fmt.tprintf("%d", role.id)
			drag_item := cav.Drag_Item{
				id     = id_str,
				kind   = "role-stage",
				label  = role.company,
				badge  = fmt.tprintf("%d%%", role.fit_score),
				accent = stage_dots[s_idx],
			}

			card_key := fmt.tprintf("kcard-%d", role.id)
			drag_key := fmt.tprintf("kdrag-%d", role.id)
			drag_body := cav.card(
				cav.Card_Props{
					key         = card_key,
					tier        = .Hairline,
					selected    = role.id == st.selected_role_id,
					interactive = false,
					padding     = 11,
					gap         = 4,
				},
				ui.row(
					ui.text(role.company, st = ui.Style{font_size = 12.5, font_id = fnt_bold, color = p.fg2}),
					ui.flex_spacer(),
					ui.text(fmt.tprintf("%d%%", role.fit_score), st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.coral_text if role.fit_tier == .Stretch else p.green_text}),
					st = ui.Style{align_items = .Center},
				),
				ui.text(role.title, wrap = true, st = ui.Style{font_size = 13.5, font_id = fnt_bold, color = p.fg}),
				ui.text(fmt.tprintf("%s · %s", role.comp_display, role.age_label), wrap = true, st = ui.Style{font_size = 11.5, color = p.fg_mute}),
			)
			dragged := cav.draggable_zone(&st.drag_state, drag_item, drag_body, drag_key)

			open_ctx := new(Role_Click_Ctx, context.temp_allocator)
			open_ctx^ = Role_Click_Ctx{st = st, role_id = role.id, open_wb = true}

			actions := make([dynamic]ui.Node, 0, 4, context.temp_allocator)
			open_key := fmt.tprintf("board-open-%d", role.id)
			append(&actions, wa_button(cav.Button_Props{
				key      = open_key,
				label    = "Open",
				variant  = .Ghost,
				size     = .Compact,
				on_click = ui.call(on_select_role_card, open_ctx),
			}))
			append(&actions, ui.flex_spacer())
			if s_idx > 0 {
				prev_ctx := new(Stage_Move_Ctx, context.temp_allocator)
				prev_ctx^ = Stage_Move_Ctx{st = st, role_id = role.id, new_stage = stages[s_idx - 1]}
				prev_key := fmt.tprintf("board-move-prev-%d", role.id)
				append(&actions, wa_chevron_left_button(cav.Button_Props{
					key        = prev_key,
					variant    = .Secondary,
					size       = .Compact,
					width      = 30,
					min_width  = 30,
					on_click   = ui.call(on_board_move_btn, prev_ctx),
					a11y_label = fmt.tprintf("Move %s back to %s", role.company, model.stage_label(stages[s_idx - 1])),
				}))
			}
			if s_idx < len(stages) - 1 {
				next_ctx := new(Stage_Move_Ctx, context.temp_allocator)
				next_ctx^ = Stage_Move_Ctx{st = st, role_id = role.id, new_stage = stages[s_idx + 1]}
				next_key := fmt.tprintf("board-move-next-%d", role.id)
				append(&actions, wa_button(cav.Button_Props{
					key        = next_key,
					icon       = .Chevron_Right,
					variant    = .Secondary,
					size       = .Compact,
					width      = 30,
					min_width  = 30,
					on_click   = ui.call(on_board_move_btn, next_ctx),
					a11y_label = fmt.tprintf("Move %s forward to %s", role.company, model.stage_label(stages[s_idx + 1])),
				}))
			}

			append(&col_cards, ui.col(
				dragged,
				ui.row(..actions[:], st = ui.Style{gap = f32(4), align_items = .Center, padding_x = f32(2)}),
				st = ui.Style{gap = f32(4), align_items = .Stretch},
			))
		}

		if stg_count == 0 {
			append(&col_cards, ui.col(
				ui.text("Drop a role here", st = ui.Style{font_size = 12.0, font_id = fnt_bold, color = p.fg2}),
				ui.text("Use ← / → arrows on cards to move between columns.", wrap = true, st = ui.Style{font_size = 11.5, color = p.fg_mute}),
				st = ui.Style{gap = f32(3), padding = f32(10), align_items = .Stretch},
			))
		}

		col_head := ui.row(
			scene.rect({8, 8}, stage_dots[s_idx], radius = 4),
			ui.text(model.stage_label(stg), st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
			ui.flex_spacer(),
			cav.pill(cav.Pill_Props{label = fmt.tprintf("%d", stg_count), tone = .Neutral, compact = true}),
			st = ui.Style{gap = f32(6), align_items = .Center},
		)

		col_children := make([dynamic]ui.Node, 0, 2 + len(col_cards), context.temp_allocator)
		append(&col_children, col_head)
		append(&col_children, scene.rect({0, 1}, p.line))
		for cc in col_cards {
			append(&col_children, cc)
		}

		col_inner := scene.col(
			..col_children[:],
			spacing      = 8,
			padding      = scene.pad(10),
			width        = 256 if is_narrow else 0,
			min_height   = 440,
			bg           = p.bg_subtle,
			radius       = 14,
			border_width = 1,
			border_color = p.line,
			cross_align  = .Stretch,
		)

		drop_tgt := cav.Drop_Target{
			id          = model.stage_label(stg),
			kind        = "role-stage",
			label       = model.stage_label(stg),
			accept_into = true,
		}
		drop_key := fmt.tprintf("board-col-%d", s_idx)
		zoned := cav.drop_target_zone(&st.drag_state, drop_tgt, col_inner, on_kanban_drop, st, drop_key)
		if is_narrow {
			append(&cols, zoned)
		} else {
			append(&cols, ui.box(zoned, st = ui.Style{flex = f32(1), align_items = .Stretch}))
		}
	}

	grid_row := ui.row(..cols[:], st = ui.Style{gap = f32(12), align_items = .Stretch})
	grid_host: ui.Node
	if is_narrow {
		grid_host = ui.scroll(grid_row, horizontal = true, key = "board-h-scroll", st = ui.Style{flex = f32(1)})
	} else {
		grid_host = ui.scroll(grid_row, key = "board-v-scroll", st = ui.Style{flex = f32(1)})
	}

	return ui.col(
		hdr,
		toolbar,
		ui.box(grid_host, st = ui.Style{flex = f32(1), align_items = .Stretch}),
		st = ui.Style{flex = f32(1), gap = f32(12), padding = f32(18), background = p.bg, align_items = .Stretch},
	)
}
