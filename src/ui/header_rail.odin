package wa_ui

import "core:fmt"
import cav "jatelo:cavendish"
import "jatelo:render"
import "jatelo:scene"
import "jatelo:ui"
import "../model"
import "../sys"

@(private="file")
on_open_palette :: proc(user: rawptr) {
	st := cast(^App_State)user
	close_settings_modal(st)
	st.add_role_modal_open = false
	st.find_roles_modal_open = false
	st.palette_open = true
	st.palette_query = {}
}

@(private="file")
on_open_add_role :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_open_add_role_modal(st)
}

@(private="file")
on_toggle_ask_drawer :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.ask_drawer_open = !st.ask_drawer_open
	if st.ask_drawer_open {
		close_settings_modal(st)
		st.shortcuts_modal_open = false
		st.add_role_modal_open = false
		st.find_roles_modal_open = false
		st.palette_open = false
		st.filter_popover_open = false
		st.dock_stage_pop_open = false
	}
}

@(private="file")
on_open_settings :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.settings_modal_open = true
	st.ask_drawer_open = false
	st.shortcuts_modal_open = false
	st.add_role_modal_open = false
	st.find_roles_modal_open = false
	st.palette_open = false
	set_owned_str(&st.settings_backup_dir_draft, st.settings.backup_dir, st.allocator)
	app_state_refresh_saved_key_status(st)
}

@(private="file")
on_open_shortcuts :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.shortcuts_modal_open = true
	st.ask_drawer_open = false
	st.add_role_modal_open = false
	st.find_roles_modal_open = false
	close_settings_modal(st)
	st.palette_open = false
}

@(private="file")
on_wordmark_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.view = .Home
}

@(private="file")
on_header_view_seg :: proc(idx: int, user: rawptr) {
	st := cast(^App_State)user
	st.view = .Kanban if idx == 1 else .Workbench
	app_state_recompute_visible_roles(st)
}

@(private="file")
on_profile_seg_change :: proc(idx: int, user: rawptr) {
	st := cast(^App_State)user
	if idx >= 0 && idx < len(st.profiles) {
		app_state_select_profile(st, st.profiles[idx].id)
	}
}

@(private="file")
Nav_Click_Ctx :: struct {
	st:   ^App_State,
	view: Workspace_View,
}

@(private="file")
on_rail_nav_click :: proc(user: rawptr) {
	c := cast(^Nav_Click_Ctx)user
	c.st.view = c.view
	if c.view == .Workbench {
		c.st.filter.stage = nil
	}
	app_state_recompute_visible_roles(c.st)
}

@(private="file")
Stage_Click_Ctx :: struct {
	st:    ^App_State,
	stage: model.Stage,
}

@(private="file")
on_rail_stage_click :: proc(user: rawptr) {
	c := cast(^Stage_Click_Ctx)user
	c.st.view = .Workbench
	if cur, has := c.st.filter.stage.?; has && cur == c.stage {
		c.st.filter.stage = nil
	} else {
		c.st.filter.stage = c.stage
	}
	app_state_recompute_visible_roles(c.st)
}

build_top_header :: proc(st: ^App_State) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	ty := th.typography
	r := fc.sctx.renderer

	fnt_semi := cav.resolve_font_semibold(r, th.fonts)
	fnt_bold := cav.resolve_font_bold(r, th.fonts)

	win_w := fc.window_size.x if (fc != nil && fc.window_size.x > 0) else f32(1440)
	is_compact_hdr := win_w < 1160
	search_w: f32 = 200 if is_compact_hdr else 280
	search_lbl := "Jump or search..." if is_compact_hdr else "Jump to role, action, or shortcut..."

	search_bg := p.bg if p.is_dark else render.rgb(0xFFFFFF)
	search_bdr := p.border if p.is_dark else p.ink
	chip_bg := p.bg_muted if p.is_dark else p.bg_subtle
	chip_bdr := p.border if p.is_dark else p.line
	search_face := ui.pressable(
		ui.icon_view(&fc.sctx, .Search, size = 14, color = p.fg_mute),
		ui.text(search_lbl, st = ui.Style{font_size = ty.compact_button_label, color = p.fg_mute, font_id = fnt_semi}),
		ui.flex_spacer(),
		scene.row(
			scene.text(sys.shortcut_mod_k(), size = 11.0, color = p.fg2, font = fnt_bold),
			padding      = scene.pad_xy(6, 2),
			bg           = chip_bg,
			radius       = 5,
			border_width = 1,
			border_color = chip_bdr,
			cross_align  = .Center,
		),
		on_click       = ui.call(on_open_palette, st),
		direction      = .Row,
		st             = ui.Style{
			width         = search_w,
			height        = f32(32),
			padding_x     = f32(10),
			gap           = f32(8),
			align_items   = .Center,
			background    = search_bg,
			border_radius = f32(9),
			border_width  = f32(1.5),
			border_color  = search_bdr,
		},
		hover_style    = ui.Style{background = p.bg_subtle},
		a11y_role      = .Button,
		a11y_label     = "Quick Jump Command Palette",
		key            = "hdr-cmd-trigger",
		burst_on_click = true,
	)
	search_trigger := scene.col(
		search_face,
		scene.spacer(3),
		width        = search_w,
		bg           = p.lip,
		radius       = 9,
		border_width = 1 if p.is_dark else 0,
		border_color = p.border if p.is_dark else render.Color{},
		cross_align  = .Stretch,
	)

	view_opts := [2]cav.Segmented_Tab_Option{
		{label = "List"},
		{label = "Board"},
	}
	view_idx := 1 if st.view == .Kanban else 0

	trailing_controls := make([dynamic]ui.Node, 0, 3, context.temp_allocator)
	append(&trailing_controls, wa_button(cav.Button_Props{
		key       = "hdr-add-role-btn",
		label     = "Add Role",
		icon      = .Plus,
		variant   = .Secondary,
		size      = .Compact,
		on_header = true,
		on_click  = ui.call(on_open_add_role, st),
	}))
	append(&trailing_controls, cav.segmented_tabs(cav.Segmented_Tabs_Props{
		key       = "hdr-view-seg",
		options   = view_opts[:],
		active    = view_idx,
		on_change = ui.Int_Binding{on_change = on_header_view_seg, user = st},
		height    = 32,
		min_tab_w = 56,
		on_header = true,
	}))
	append(&trailing_controls, wa_button(cav.Button_Props{
		key       = "hdr-ask-btn",
		label     = "Ask Avocado",
		icon      = .Sparkles,
		variant   = .Ink,
		size      = .Compact,
		on_header = true,
		on_click  = ui.call(on_toggle_ask_drawer, st),
	}))
	trailing_group := [1]ui.Node{
		ui.row(..trailing_controls[:], st = ui.Style{gap = f32(10), align_items = .Center}),
	}

	return cav.header(cav.Header_Props{
		key      = "wa-header",
		brand    = cav.wordmark(cav.Wordmark_Props{
			leading_mark  = avocado_emblem(26),
			title         = "Working Avocado",
			sticker_label = "DESK",
			on_click      = ui.call(on_wordmark_click, st),
			key           = "wa-wordmark",
		}),
		search   = search_trigger if len(st.profiles) > 0 else nil,
		trailing = trailing_group[:] if len(st.profiles) > 0 else nil,
	})
}

@(private="file")
rail_row_item :: proc(
	key: string,
	label: string,
	count: int,
	active: bool,
	dot_color: render.Color,
	has_dot: bool,
	icon: ui.Icon_Kind,
	on_click: ui.Handler,
) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	ty := th.typography
	r := fc.sctx.renderer

	fnt_lbl := cav.resolve_font_bold(r, th.fonts) if active else cav.resolve_font_semibold(r, th.fonts)
	fnt_cnt := cav.resolve_font_bold(r, th.fonts)

	row_bg := p.yellow_soft if active else render.Color{}
	row_bdr := (p.yellow if p.is_dark else p.ink) if active else render.Color{}
	row_bw: f32 = 1.0 if active else 0.0

	left_items := make([dynamic]ui.Node, 0, 2, context.temp_allocator)
	if has_dot {
		append(&left_items, scene.rect({8, 8}, dot_color, radius = 4))
	} else if icon != .None {
		append(&left_items, ui.icon_view(&fc.sctx, icon, size = 14, color = p.fg if active else p.fg2))
	}
	append(&left_items, ui.text(label, st = ui.Style{font_size = ty.compact_button_label, font_id = fnt_lbl, color = p.fg if active else p.fg2}))

	row_children := make([dynamic]ui.Node, 0, 3, context.temp_allocator)
	append(&row_children, scene.row(..left_items[:], spacing = 8, cross_align = .Center))
	append(&row_children, ui.flex_spacer())
	if count >= 0 {
		cnt_txt := fmt.tprintf("%d", count)
		badge := scene.row(
			scene.text(cnt_txt, size = 11.0, color = p.fg if active else p.fg_mute, font = fnt_cnt),
			padding      = scene.pad_xy(6, 1),
			bg           = p.surface if active else p.bg_muted,
			radius       = 999,
			border_width = 1,
			border_color = p.line,
			cross_align  = .Center,
		)
		append(&row_children, badge)
	}

	return ui.pressable(
		..row_children[:],
		on_click       = on_click,
		direction      = .Row,
		st             = ui.Style{
			padding_x     = f32(10),
			padding_y     = f32(7),
			border_radius = f32(9),
			background    = row_bg,
			border_width  = row_bw,
			border_color  = row_bdr,
			align_items   = .Center,
		},
		hover_style    = ui.Style{background = p.yellow_soft if active else p.bg_muted},
		a11y_role      = .Button,
		a11y_label     = label,
		a11y_selected  = active,
		key            = key,
		burst_on_click = true,
	)
}

build_left_rail :: proc(st: ^App_State, rail_w: f32) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	ty := th.typography
	r := fc.sctx.renderer

	fnt_bold := cav.resolve_font_bold(r, th.fonts)
	fnt_semi := cav.resolve_font_semibold(r, th.fonts)
	counts := model.compute_stage_counts(st.roles[:])

	parts := make([dynamic]ui.Node, 0, 16, context.temp_allocator)

	if len(st.profiles) >= 2 {
		prof, _ := active_profile(st)
		seg_opts := make([]cav.Segmented_Tab_Option, len(st.profiles), context.temp_allocator)
		for pr, i in st.profiles {
			seg_opts[i] = cav.Segmented_Tab_Option{label = pr.first_name}
		}
		mono_badge := scene.row(
			scene.text(prof.monogram, size = 11.5, color = cav.sticker_fg(p), font = fnt_bold),
			padding      = scene.pad_xy(7, 4),
			bg           = cav.sticker_bg(p),
			radius       = 8,
			cross_align  = .Center,
		)
		prof_seg_w := max(f32(120), rail_w - 44)
		prof_min_tab_w := max(f32(48), (prof_seg_w - 6 - f32(max(0, len(st.profiles) - 1)) * 3) / f32(len(st.profiles)))
		prof_card := cav.card(
			cav.Card_Props{key = "rail-profile-card", tier = .Hairline, padding = 10, gap = 8},
			ui.row(
				mono_badge,
				ui.col(
					ui.text(prof.display_name, st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
					ui.text(prof.subtitle if len(prof.subtitle) > 0 else "Private workspace", st = ui.Style{font_size = 11.0, color = p.fg_mute}),
					st = ui.Style{gap = f32(1)},
				),
				st = ui.Style{gap = f32(8), align_items = .Center},
			),
			cav.segmented_tabs(cav.Segmented_Tabs_Props{
				key       = "rail-profile-seg",
				options   = seg_opts,
				active    = st.active_profile_idx,
				on_change = ui.Int_Binding{on_change = on_profile_seg_change, user = st},
				height    = 28,
				min_tab_w = prof_min_tab_w,
				max_width = prof_seg_w,
			}),
		)
		append(&parts, prof_card)
	}

	append(&parts, ui.text("YOUR DESK", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute, letter_spacing = f32(0.6), padding_x = f32(6)}))

	nav_home := new(Nav_Click_Ctx, context.temp_allocator)
	nav_home^ = Nav_Click_Ctx{st = st, view = .Home}
	append(&parts, rail_row_item(
		"nav-home",
		"Home",
		-1,
		st.view == .Home || (st.view == .Workbench && len(st.roles) == 0),
		{},
		false,
		.Grid,
		ui.call(on_rail_nav_click, nav_home),
	))

	nav_picks := new(Nav_Click_Ctx, context.temp_allocator)
	nav_picks^ = Nav_Click_Ctx{st = st, view = .Workbench}
	_, has_stage_filter := st.filter.stage.?
	append(&parts, rail_row_item(
		"rail-nav-picks",
		"Today's Picks",
		counts.total,
		(st.view == .Workbench || st.view == .Kanban) && !has_stage_filter && len(st.roles) > 0,
		{},
		false,
		.Sparkles,
		ui.call(on_rail_nav_click, nav_picks),
	))

	nav_resumes := new(Nav_Click_Ctx, context.temp_allocator)
	nav_resumes^ = Nav_Click_Ctx{st = st, view = .Resumes}
	resumes_count := len(st.cover_letter_role_ids) if len(st.cover_letter_role_ids) > 0 else -1
	append(&parts, rail_row_item(
		"rail-nav-resumes",
		"Resumes & Letters",
		resumes_count,
		st.view == .Resumes,
		{},
		false,
		.Book_Open,
		ui.call(on_rail_nav_click, nav_resumes),
	))

	nav_offers := new(Nav_Click_Ctx, context.temp_allocator)
	nav_offers^ = Nav_Click_Ctx{st = st, view = .Offers}
	append(&parts, rail_row_item(
		"rail-nav-offers",
		"Offers",
		counts.offer,
		st.view == .Offers,
		{},
		false,
		.Star,
		ui.call(on_rail_nav_click, nav_offers),
	))

	stale_cnt := 0
	for role in st.roles {
		if !role.is_archived && role.is_stale {
			stale_cnt += 1
		}
	}
	nav_trends := new(Nav_Click_Ctx, context.temp_allocator)
	nav_trends^ = Nav_Click_Ctx{st = st, view = .Trends}
	append(&parts, rail_row_item(
		"rail-nav-trends",
		"Insights",
		stale_cnt if stale_cnt > 0 else -1,
		st.view == .Trends,
		{},
		false,
		.Sliders,
		ui.call(on_rail_nav_click, nav_trends),
	))

	append(&parts, scene.spacer(6))
	append(&parts, ui.text("WHERE THINGS STAND", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute, letter_spacing = f32(0.6), padding_x = f32(6)}))

	stage_defs := [4]struct {
		key:   string,
		stage: model.Stage,
		count: int,
		col:   render.Color,
	}{
		{"rail-stage-upnext", .Up_Next, counts.up_next, stage_dot_color(p, .Up_Next)},
		{"rail-stage-applied", .Applied, counts.applied, stage_dot_color(p, .Applied)},
		{"rail-stage-interviewing", .Interviewing, counts.interviewing, stage_dot_color(p, .Interviewing)},
		{"rail-stage-offer", .Offer, counts.offer, stage_dot_color(p, .Offer)},
	}

	for sd in stage_defs {
		sctx := new(Stage_Click_Ctx, context.temp_allocator)
		sctx^ = Stage_Click_Ctx{st = st, stage = sd.stage}
		cur_st, has_st := st.filter.stage.?
		is_act := has_st && cur_st == sd.stage && st.view == .Workbench
		append(&parts, rail_row_item(
			sd.key,
			model.stage_label(sd.stage),
			sd.count,
			is_act,
			sd.col,
			true,
			.None,
			ui.call(on_rail_stage_click, sctx),
		))
	}

	append(&parts, ui.flex_spacer())

	footer_row := ui.row(
		ui.pressable(
			ui.icon_view(&fc.sctx, .Settings, size = 14, color = p.fg2),
			ui.text("Private & Local", st = ui.Style{font_size = 12.0, font_id = fnt_semi, color = p.fg}),
			ui.flex_spacer(),
			ui.icon_view(&fc.sctx, .Chevron_Right, size = 12, color = p.fg_mute),
			on_click       = ui.call(on_open_settings, st),
			direction      = .Row,
			st             = ui.Style{
				flex          = f32(1),
				padding_x     = f32(10),
				padding_y     = f32(8),
				gap           = f32(6),
				align_items   = .Center,
				background    = p.surface,
				border_radius = f32(9),
				border_width  = f32(1),
				border_color  = p.line,
			},
			hover_style    = ui.Style{background = p.bg_muted},
			a11y_role      = .Button,
			a11y_label     = "Private and Local Settings",
			key            = "rail-settings-btn",
			burst_on_click = true,
		),
		ui.pressable(
			ui.text("?", st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
			on_click       = ui.call(on_open_shortcuts, st),
			st             = ui.Style{
				width           = f32(34),
				height          = f32(34),
				align_items     = .Center,
				justify_content = .Center,
				background      = p.surface,
				border_radius   = f32(9),
				border_width    = f32(1),
				border_color    = p.line,
			},
			hover_style    = ui.Style{background = p.bg_muted},
			a11y_role      = .Button,
			a11y_label     = "Keyboard Shortcuts",
			key            = "rail-shortcuts-btn",
			burst_on_click = true,
		),
		st = ui.Style{gap = f32(6), align_items = .Center},
	)
	append(&parts, footer_row)

	ver_txt := model.app_version_display(context.temp_allocator)
	ver_node, _ := scene.zone(
		&fc.sctx,
		ui.row(
			ui.text(ver_txt, st = ui.Style{font_size = 11.0, color = p.fg_mute}),
			ui.flex_spacer(),
			st = ui.Style{padding_x = f32(6), padding_top = f32(2), align_items = .Center},
		),
		ui.scoped_id("rail-version-label") | scene.WIDGET_ID_EXPLICIT_BIT,
	)
	append(&parts, ver_node)

	return ui.row(
		scene.col(
			..parts[:],
			spacing     = 6,
			padding     = [4]f32{12, 10, 12, 10},
			width       = rail_w - 1,
			bg          = p.bg_subtle,
			cross_align = .Stretch,
		),
		scene.rect({1, 0}, p.line),
		st = ui.Style{width = rail_w, align_items = .Stretch},
	)
}
