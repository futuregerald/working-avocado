package wa_ui

import "core:fmt"
import "core:strings"
import "core:time"
import "jatelo:anim"
import cav "jatelo:cavendish"
import "jatelo:render"
import "jatelo:scene"
import "jatelo:ui"
import "../ai"
import "../sys"

normalize_streaming_markdown :: proc(src: string, allocator := context.temp_allocator) -> string {
	if len(src) == 0 {
		return ""
	}
	in_fence := false
	fence_ch: u8 = 0
	fence_len := 0
	lines := strings.split(src, "\n", context.temp_allocator)
	for raw_line in lines {
		line := strings.trim_left_space(raw_line)
		if len(line) >= 3 && (line[0] == '`' || line[0] == '~') {
			ch := line[0]
			cnt := 0
			for cnt < len(line) && line[cnt] == ch {
				cnt += 1
			}
			if !in_fence {
				in_fence = true
				fence_ch = ch
				fence_len = cnt
			} else if ch == fence_ch && cnt >= fence_len {
				rest := strings.trim_space(line[cnt:])
				if len(rest) == 0 {
					in_fence = false
					fence_ch = 0
					fence_len = 0
				}
			}
		}
	}
	if !in_fence {
		return strings.clone(src, allocator)
	}
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(src) + fence_len + 2, allocator)
	strings.write_string(&sb, src)
	if !strings.has_suffix(src, "\n") {
		strings.write_byte(&sb, '\n')
	}
	for _ in 0 ..< fence_len {
		strings.write_byte(&sb, fence_ch)
	}
	return strings.to_string(sb)
}

on_ask_md_link :: proc(url: string, user: rawptr) {
	st := cast(^App_State)user
	if st == nil || st.plat.open_url == nil {
		return
	}
	if !sys.validate_external_url(url) {
		return
	}
	_ = st.plat.open_url(st.plat.user, url)
}

@(private="file")
render_ask_markdown :: proc(st: ^App_State, src: string, max_w: f32, key: string) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette

	prev_accent: render.Color
	swapped := false
	if !p.is_dark && fc != nil && fc.sctx.tokens != nil {
		prev_accent = fc.sctx.tokens.colors[.Accent]
		fc.sctx.tokens.colors[.Accent] = p.green_text
		swapped = true
	}
	node := ui.markdown(
		src,
		max_width    = max_w,
		on_link      = on_ask_md_link,
		on_link_user = st,
		selectable   = true,
		key          = key,
	)
	if swapped {
		fc.sctx.tokens.colors[.Accent] = prev_accent
	}
	if fc != nil && fc.sctx.a11y != nil && len(src) > 0 {
		md_id := scene.widget_resolve_id(&fc.sctx, ui.scoped_id(key))
		scene.a11y_emit(fc.sctx.a11y, .Text, "Avocado reply", id = md_id, text_value = src)
	}
	return node
}

@(private="file")
on_ask_model_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.settings.ai_model, model_stored_value(val), st.allocator)
	app_state_persist_settings(st)
}

@(private="file")
on_ask_thinking_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.settings.ai_thinking_level, thinking_value_from_label(val), st.allocator)
	app_state_persist_settings(st)
}

@(private="file")
on_ask_thought_toggle :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.ask_thought_expanded = !st.ask_thought_expanded
}

@(private="file")
on_ask_close :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.ask_drawer_open = false
	if fc := ui.current_ctx(); fc != nil && fc.sctx.widgets != nil && fc.sctx.widgets.focused_id != 0 {
		scene.widget_focus(&fc.sctx, 0)
	}
}

@(private="file")
on_ask_open_settings :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.ask_drawer_open = false
	st.settings_modal_open = true
	app_state_refresh_saved_key_status(st)
}

@(private="file")
on_ask_prompt_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.ask_prompt_draft, val, st.allocator)
}

@(private="file")
on_ask_send_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_send_ask_prompt(st, st.ask_prompt_draft)
}

@(private="file")
on_ask_cancel_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_cancel_ai(st)
}

@(private="file")
on_ask_clear_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_clear_ask_chat(st)
}

@(private="file")
on_ask_quick_fit :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_send_ask_prompt(st, "Summarize my fit and top 3 risks for this role.")
}

@(private="file")
on_ask_quick_prep :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_send_ask_prompt(st, "Give me 3 sharp interview questions to prepare for this role.")
}

@(private="file")
on_ask_quick_outreach :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_send_ask_prompt(st, "Draft a concise 3-sentence outreach note to the hiring manager.")
}

@(private="file")
on_ask_quick_research :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_send_ask_prompt(st, "Research similar open roles using my taste profile and tracked job boards.")
}

@(private="file")
on_ask_quick_onboard_prefs :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_send_ask_prompt(st, "Help me set my target role, preferred location or work mode, and minimum compensation using update_profile_search_prefs.")
}

@(private="file")
on_ask_quick_onboard_search :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_send_ask_prompt(st, "Search for matching open roles now using my saved target role and resume, and save strong matches to my desk.")
}

@(private="file")
on_ask_quick_onboard_import :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_send_ask_prompt(st, "Walk me through importing my job tracker spreadsheet (.csv, .tsv, or .xlsx) into this workspace.")
}

@(private="file")
on_ask_quick_schedule :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_send_ask_prompt(st, "Schedule a daily morning hunt at 8:00 UTC with stale-link auditing.")
}

ask_drawer_panel_width :: proc(win_w: f32) -> f32 {
	max_w: f32 = 360 if win_w <= 1120 else 420
	return min(max_w, max(f32(320), win_w - 40))
}

build_ask_drawer :: proc(st: ^App_State) -> ui.Node {
	fc := ui.current_ctx()
	if st == nil || fc == nil {
		return scene.spacer(0)
	}
	th := cav.use_theme()
	p := th.palette
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)

	rid := scene.widget_resolve_id(&fc.sctx, ui.scoped_id("ask-avocado-drawer"))

	if !st.ask_drawer_open {
		st.ask_drawer_anim_p = 0
		return scene.spacer(0)
	}

	drawer_p := clamp(
		anim.animate_f32(fc.anim, anim.transition_key_u64(u64(rid), 0xd4a3), 1.0, anim.DUR_UNFURL, anim.EASE_OUT_QUINT),
		0, 1,
	)
	st.ask_drawer_anim_p = drawer_p

	fb_w := fc.window_size.x if fc.window_size.x > 0 else f32(1440)
	drawer_w := ask_drawer_panel_width(fb_w)
	inner_w := drawer_w - 32

	if fc.sctx.a11y != nil {
		scene.a11y_emit(fc.sctx.a11y, .Dialog, "Ask Avocado", id = rid)
	}

	prov := app_state_active_provider(st)
	role, has_role := selected_role(st)
	role_chip_txt := fmt.tprintf("%s · %s", role.company, role.title) if has_role else "General desk"

	opt_notes := 0
	for n in st.notes {
		if n.ai_learn { opt_notes += 1 }
	}
	opt_vault := 0
	for v in st.vault_items {
		if v.ai_learn { opt_vault += 1 }
	}
	count_txt := fmt.tprintf("%d notes · %d vault", opt_notes, opt_vault)

	header := ui.row(
		avocado_emblem(22),
		ui.text("Ask Avocado", st = ui.Style{font_size = 15.0, font_id = fnt_bold, color = p.fg}),
		cav.pill(cav.Pill_Props{label = ai.provider_display_name(prov), tone = .Neutral, compact = true}),
		ui.flex_spacer(),
		cav.button(cav.Button_Props{
			key      = "ask-settings-btn",
			icon     = .Settings,
			variant  = .Ghost,
			size     = .Compact,
			on_click = ui.call(on_ask_open_settings, st),
		}),
		cav.button(cav.Button_Props{
			key      = "ask-close-btn",
			icon     = .Close,
			variant  = .Ghost,
			size     = .Compact,
			on_click = ui.call(on_ask_close, st),
		}),
		st = ui.Style{gap = f32(8), align_items = .Center},
	)

	chip_bg := p.yellow_soft if has_role else p.bg_subtle
	chip_fg := p.fg if has_role else p.fg2
	chip_bdr := p.ochre if has_role else p.line
	chip_text_max_w := max(f32(120), inner_w - 40)
	role_chip := scene.row(
		ui.text(
			role_chip_txt,
			max_width = chip_text_max_w,
			overflow  = .Ellipsis,
			st        = ui.Style{font_size = 11.0, font_id = fnt_bold, color = chip_fg},
		),
		padding      = scene.pad_xy(8, 3),
		min_height   = 20,
		bg           = chip_bg,
		radius       = 999,
		border_width = 1,
		border_color = chip_bdr,
		cross_align  = .Center,
	)

	trust_row: ui.Node
	if inner_w >= 370 {
		trust_row = ui.row(
			cav.pill(cav.Pill_Props{label = "Only opted-in notes & vault items shared", tone = .Green, compact = true}),
			ui.flex_spacer(),
			ui.text(count_txt, st = ui.Style{font_size = 10.5, color = p.fg_mute}),
			st = ui.Style{gap = f32(6), align_items = .Center},
		)
	} else {
		trust_row = ui.col(
			cav.pill(cav.Pill_Props{label = "Only opted-in notes & vault items shared", tone = .Green, compact = true}),
			ui.text(count_txt, st = ui.Style{font_size = 10.5, color = p.fg_mute}),
			st = ui.Style{gap = f32(4), align_items = .Start},
		)
	}

	context_strip := scene.col(
		ui.row(role_chip, st = ui.Style{align_items = .Center}),
		trust_row,
		spacing      = 6,
		padding      = scene.pad(10),
		bg           = p.bg_subtle,
		radius       = 10,
		border_width = 1,
		border_color = p.line,
		cross_align  = .Stretch,
	)

	model_opts := model_options_for_state(st, st.settings.ai_model, context.temp_allocator)
	think_opts := thinking_options_for_state(st, st.settings.ai_thinking_level, context.temp_allocator)
	model_sel_w := max(f32(130), inner_w - 116)
	routing_bar := ui.row(
		ui.col(
			ui.text("Model", st = ui.Style{font_size = 10.5, font_id = fnt_bold, color = p.fg_mute}),
			ui.select(
				model_display_value(st.settings.ai_model),
				model_opts,
				on_change  = ui.String_Binding{on_change = on_ask_model_change, user = st},
				width      = model_sel_w,
				key        = "ask-model-select",
				a11y_label = "Ask Avocado chat model",
			),
			st = ui.Style{gap = f32(3), align_items = .Stretch},
		),
		ui.col(
			ui.text("Thinking", st = ui.Style{font_size = 10.5, font_id = fnt_bold, color = p.fg_mute}),
			ui.select(
				thinking_label_from_value(st.settings.ai_thinking_level),
				think_opts,
				on_change  = ui.String_Binding{on_change = on_ask_thinking_change, user = st},
				width      = 108,
				key        = "ask-thinking-select",
				a11y_label = "Ask Avocado thinking level",
			),
			st = ui.Style{gap = f32(3), align_items = .Stretch},
		),
		st = ui.Style{gap = f32(8), align_items = .End},
	)

	md_max_w := max(f32(200), inner_w - 30)

	msg_nodes := make([dynamic]ui.Node, 0, len(st.ask_messages) + 4, context.temp_allocator)
	if len(st.ask_messages) == 0 && len(st.ask_streaming_reply) == 0 && !st.ask_busy {
		empty_heading := "Quiet counsel on this role" if has_role else "Quiet counsel for your desk"
		empty_sub := "Ask about role fit, interview angles, or outreach. Only opted-in notes and vault items are included." if has_role else "Tell me your target role, start a search, import an existing tracker, or set a daily hunt. Only opted-in notes and vault items are included."
		starter_chips: ui.Node
		if has_role {
			starter_chips = ui.col(
				cav.button(cav.Button_Props{
					key      = "ask-chip-fit",
					label    = "Summarize fit & risks",
					variant  = .Secondary,
					size     = .Compact,
					on_click = ui.call(on_ask_quick_fit, st),
				}),
				cav.button(cav.Button_Props{
					key      = "ask-chip-prep",
					label    = "Prep 3 interview questions",
					variant  = .Secondary,
					size     = .Compact,
					on_click = ui.call(on_ask_quick_prep, st),
				}),
				cav.button(cav.Button_Props{
					key      = "ask-chip-outreach",
					label    = "Draft outreach note",
					variant  = .Secondary,
					size     = .Compact,
					on_click = ui.call(on_ask_quick_outreach, st),
				}),
				cav.button(cav.Button_Props{
					key      = "ask-chip-research",
					label    = "Research & find similar roles",
					variant  = .Secondary,
					size     = .Compact,
					on_click = ui.call(on_ask_quick_research, st),
				}),
				st = ui.Style{gap = f32(6), padding_top = f32(6), align_items = .Start},
			)
		} else {
			starter_chips = ui.col(
				cav.button(cav.Button_Props{
					key      = "ask-chip-onboard-prefs",
					label    = "Set my target role & search prefs",
					variant  = .Secondary,
					size     = .Compact,
					on_click = ui.call(on_ask_quick_onboard_prefs, st),
				}),
				cav.button(cav.Button_Props{
					key      = "ask-chip-onboard-search",
					label    = "Search for matching roles now",
					variant  = .Secondary,
					size     = .Compact,
					on_click = ui.call(on_ask_quick_onboard_search, st),
				}),
				cav.button(cav.Button_Props{
					key      = "ask-chip-onboard-import",
					label    = "Import a job tracker spreadsheet",
					variant  = .Secondary,
					size     = .Compact,
					on_click = ui.call(on_ask_quick_onboard_import, st),
				}),
				cav.button(cav.Button_Props{
					key      = "ask-chip-schedule",
					label    = "Schedule a daily hunt",
					variant  = .Secondary,
					size     = .Compact,
					on_click = ui.call(on_ask_quick_schedule, st),
				}),
				st = ui.Style{gap = f32(6), padding_top = f32(6), align_items = .Start},
			)
		}
		append(&msg_nodes, ui.col(
			avocado_resting(36),
			ui.text(empty_heading, st = ui.Style{font_size = 14.0, font_id = fnt_bold, color = p.fg}),
			ui.text(empty_sub, wrap = true, st = ui.Style{font_size = 12.0, color = p.fg_mute}),
			starter_chips,
			st = ui.Style{gap = f32(8), padding = f32(12), width = inner_w - 8, align_items = .Stretch},
		))
	} else {
		for m, idx in st.ask_messages {
			is_user := m.role == .User
			lbl := "You" if is_user else "Avocado"
			bubble_bg := p.yellow_callout if is_user else p.bg_subtle
			bubble_border := p.ochre if is_user else p.line
			body_node: ui.Node
			if is_user {
				body_node = ui.text(m.content, wrap = true, st = ui.Style{font_size = 12.5, color = p.fg})
			} else {
				md_key := fmt.tprintf("ask-msg-md-%d", idx)
				body_node = render_ask_markdown(st, m.content, md_max_w, md_key)
			}
			append(&msg_nodes, scene.col(
				ui.text(lbl, st = ui.Style{font_size = 10.5, font_id = fnt_bold, color = p.fg_mute}),
				body_node,
				spacing      = 4,
				padding      = scene.pad(10),
				bg           = bubble_bg,
				radius       = 10,
				border_width = 1,
				border_color = bubble_border,
				cross_align  = .Stretch,
			))
		}
		if st.ask_busy {
			now_ns := fc.sctx.now_ns if (fc != nil && fc.sctx.now_ns > 0) else time.now()._nsec
			elapsed_s := int(max(i64(0), (now_ns - st.ask_started_ns) / 1_000_000_000)) if st.ask_started_ns > 0 else 0
			elapsed_txt := fmt.tprintf("%ds", elapsed_s)
			phase_lbl := st.ask_tool_status if len(st.ask_tool_status) > 0 else (st.ask_phase_text if len(st.ask_phase_text) > 0 else "Thinking...")

			act_children := make([dynamic]ui.Node, 0, 5, context.temp_allocator)
			hdr_items := make([dynamic]ui.Node, 0, 5, context.temp_allocator)
			append(&hdr_items, cav.pill(cav.Pill_Props{label = "Working", tone = .Yellow, compact = true}))
			append(&hdr_items, ui.text(elapsed_txt, st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}))
			if st.ask_roles_saved_this_turn > 0 {
				saved_lbl := fmt.tprintf("%d %s saved", st.ask_roles_saved_this_turn, "role" if st.ask_roles_saved_this_turn == 1 else "roles")
				append(&hdr_items, cav.pill(cav.Pill_Props{label = saved_lbl, tone = .Green, compact = true}))
			}
			append(&hdr_items, ui.flex_spacer())
			append(&hdr_items, cav.button(cav.Button_Props{
				key      = "ask-activity-stop-btn",
				label    = "Stop",
				icon     = .Close,
				variant  = .Danger,
				size     = .Compact,
				on_click = ui.call(on_ask_cancel_click, st),
			}))
			append(&act_children, ui.row(..hdr_items[:], st = ui.Style{gap = f32(6), align_items = .Center}))
			append(&act_children, ui.text(phase_lbl, wrap = true, st = ui.Style{font_size = 12.0, font_id = fnt_bold, color = p.fg}))

			if len(strings.trim_space(st.ask_thought_preview)) > 0 {
				append(&act_children, ui.row(
					cav.button(cav.Button_Props{
						key      = "ask-thought-toggle-btn",
						label    = "Hide thoughts" if st.ask_thought_expanded else "Show thoughts",
						icon     = .Chevron_Down if st.ask_thought_expanded else .Chevron_Right,
						variant  = .Ghost,
						size     = .Compact,
						on_click = ui.call(on_ask_thought_toggle, st),
					}),
					ui.flex_spacer(),
					st = ui.Style{align_items = .Center},
				))
				if st.ask_thought_expanded {
					append(&act_children, ui.text(st.ask_thought_preview, wrap = true, st = ui.Style{font_size = 11.5, color = p.fg_mute}))
				}
			}

			append(&msg_nodes, scene.col(
				..act_children[:],
				spacing      = 6,
				padding      = scene.pad(10),
				bg           = p.yellow_callout,
				radius       = 10,
				border_width = 1,
				border_color = p.ochre,
				cross_align  = .Stretch,
			))
		}
		if len(st.ask_streaming_reply) > 0 {
			norm_md := normalize_streaming_markdown(st.ask_streaming_reply, context.temp_allocator)
			append(&msg_nodes, scene.col(
				ui.row(
					ui.text("Avocado", st = ui.Style{font_size = 10.5, font_id = fnt_bold, color = p.fg_mute}),
					cav.pill(cav.Pill_Props{label = "Streaming", tone = .Yellow, compact = true}),
					st = ui.Style{gap = f32(6), align_items = .Center},
				),
				render_ask_markdown(st, norm_md, md_max_w, "ask-stream-md"),
				spacing      = 4,
				padding      = scene.pad(10),
				bg           = p.bg_subtle,
				radius       = 10,
				border_width = 1,
				border_color = p.line,
				cross_align  = .Stretch,
			))
		}
	}

	if len(st.ask_action_pills) > 0 {
		pill_nodes := make([dynamic]ui.Node, 0, len(st.ask_action_pills) + 1, context.temp_allocator)
		append(&pill_nodes, ui.text("AI ACTIONS APPLIED", st = ui.Style{font_size = 10.0, font_id = fnt_bold, color = p.fg_mute}))
		action_pill_max_w := max(f32(120), inner_w - 44)
		for pill_txt in st.ask_action_pills {
			append(&pill_nodes, scene.row(
				ui.text(
					pill_txt,
					max_width = action_pill_max_w,
					overflow  = .Ellipsis,
					st        = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.green_text},
				),
				padding      = scene.pad_xy(8, 3),
				min_height   = 20,
				bg           = p.green_tint,
				radius       = 999,
				border_width = 1,
				border_color = p.green,
				cross_align  = .Center,
			))
		}
		append(&msg_nodes, scene.col(
			..pill_nodes[:],
			spacing      = 5,
			padding      = scene.pad(10),
			bg           = p.bg_subtle,
			radius       = 10,
			border_width = 1,
			border_color = p.line,
			cross_align  = .Start,
		))
	}

	if len(st.ask_error_text) > 0 {
		append(&msg_nodes, scene.col(
			ui.text("Could not complete request", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.coral_text}),
			ui.text(st.ask_error_text, wrap = true, st = ui.Style{font_size = 12.0, color = p.coral_text}),
			spacing      = 4,
			padding      = scene.pad(10),
			bg           = p.coral_tint,
			radius       = 10,
			border_width = 1,
			border_color = p.coral,
			cross_align  = .Stretch,
		))
	}

	transcript := ui.box(
		ui.scroll(
			ui.col(..msg_nodes[:], st = ui.Style{gap = f32(10), padding_right = f32(6), align_items = .Stretch}),
			key = "ask-transcript-scroll",
			st  = ui.Style{flex = f32(1)},
		),
		st = ui.Style{flex = f32(1), align_items = .Stretch},
	)

	send_or_cancel: ui.Node
	if st.ask_busy {
		send_or_cancel = cav.button(cav.Button_Props{
			key      = "ask-cancel-btn",
			label    = "Stop",
			icon     = .Close,
			variant  = .Danger,
			size     = .Compact,
			on_click = ui.call(on_ask_cancel_click, st),
		})
	} else {
		has_prompt := len(strings.trim_space(st.ask_prompt_draft)) > 0
		send_or_cancel = cav.button(cav.Button_Props{
			key      = "ask-send-btn",
			label    = "Send",
			icon     = .Chevron_Right,
			variant  = .Primary if has_prompt else .Secondary,
			size     = .Compact,
			disabled = !has_prompt,
			on_click = ui.call(on_ask_send_click, st),
		})
	}

	has_clearable := len(st.ask_messages) > 0 || len(st.ask_streaming_reply) > 0 || len(st.ask_error_text) > 0
	composer_actions := make([dynamic]ui.Node, 0, 5, context.temp_allocator)
	if has_clearable {
		append(&composer_actions, cav.button(cav.Button_Props{
			key      = "ask-clear-btn",
			label    = "Clear",
			variant  = .Ghost,
			size     = .Compact,
			on_click = ui.call(on_ask_clear_click, st),
		}))
	}
	if vpill, has_vp := voice_status_pill(st, .Ask_Composer); has_vp {
		append(&composer_actions, vpill)
	}
	append(&composer_actions, ui.flex_spacer())
	append(&composer_actions, send_or_cancel)

	ask_input_w := max(f32(160), inner_w - 42)
	composer := ui.col(
		ui.row(
			ui.input(
				st.ask_prompt_draft,
				on_change   = ui.String_Binding{on_change = on_ask_prompt_change, user = st},
				on_submit   = ui.call(on_ask_send_click, st),
				placeholder = "Ask about roles, trends, or speak commands...",
				width       = ask_input_w,
				height      = 34,
				key         = "ask-prompt-input",
			),
			voice_mic_button(st, .Ask_Composer, "ask-voice-btn", compact = true),
			st = ui.Style{gap = f32(8), align_items = .Center},
		),
		ui.row(..composer_actions[:], st = ui.Style{gap = f32(8), align_items = .Center}),
		st = ui.Style{gap = f32(8), align_items = .Stretch},
	)

	panel_content := ui.col(
		header,
		scene.rect({0, 1}, p.line),
		context_strip,
		routing_bar,
		transcript,
		scene.rect({0, 1}, p.line),
		composer,
		st = ui.Style{
			flex        = f32(1),
			gap         = f32(10),
			padding     = f32(16),
			width       = drawer_w,
			background  = p.surface,
			align_items = .Stretch,
		},
	)

	drawer_with_div := ui.row(
		scene.rect({2, 0}, p.border),
		panel_content,
		st = ui.Style{
			width       = drawer_w + 2,
			align_items = .Stretch,
		},
	)

	return scene.opacity(max(f32(0.001), drawer_p), drawer_with_div)
}
