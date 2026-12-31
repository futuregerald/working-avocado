package wa_ui

import "core:fmt"
import "core:strings"
import cav "jatelo:cavendish"
import "jatelo:scene"
import "jatelo:ui"
import "../ai"
import "../model"
import "../sys"

@(private="package")
model_options_for_state :: proc(st: ^App_State, current_val: string, allocator := context.temp_allocator) -> []string {
	opts := make([dynamic]string, 0, 12, allocator)
	append(&opts, "Default")

	add_unique :: proc(list: ^[dynamic]string, v: string) {
		t := strings.trim_space(v)
		if len(t) == 0 || strings.equal_fold(t, "default") {
			return
		}
		for ex in list^ {
			if ex == t {
				return
			}
		}
		append(list, t)
	}

	prov := app_state_active_provider(st)
	if ai.provider_is_acp(prov) && len(st.acp_discovered_options.models) > 0 {
		for m in st.acp_discovered_options.models {
			add_unique(&opts, m.id)
		}
	} else {
		switch prov {
		case .ACP_Antigravity:
			add_unique(&opts, "gemini-4-neon-high")
			add_unique(&opts, "gemini-4-neon-xhigh")
			add_unique(&opts, "gemini-helium-xhigh")
			add_unique(&opts, "gemini-helium-high")
		case .ACP_Claude:
			add_unique(&opts, "claude-sonnet-4-5")
			add_unique(&opts, "claude-opus-4-5")
			add_unique(&opts, "claude-haiku-4-5")
		case .ACP_Custom:
		case .Direct_Anthropic:
			add_unique(&opts, "claude-sonnet-4-5")
			add_unique(&opts, "claude-opus-4-5")
			add_unique(&opts, "claude-haiku-4-5")
		case .Direct_OpenAI:
			add_unique(&opts, "gpt-4.1")
			add_unique(&opts, "o4-mini")
			add_unique(&opts, "o3")
		case .Direct_Gemini:
			add_unique(&opts, "gemini-2.5-pro")
			add_unique(&opts, "gemini-2.5-flash")
		}
	}

	add_unique(&opts, current_val)
	return opts[:]
}

@(private="package")
thinking_options_for_state :: proc(st: ^App_State, current_val: string, allocator := context.temp_allocator) -> []string {
	opts := make([dynamic]string, 0, 8, allocator)
	append(&opts, "Default")

	add_unique :: proc(list: ^[dynamic]string, lbl: string) {
		if len(lbl) == 0 { return }
		for ex in list^ {
			if ex == lbl { return }
		}
		append(list, lbl)
	}

	prov := app_state_active_provider(st)
	if ai.provider_is_acp(prov) && len(st.acp_discovered_options.thinking_levels) > 0 {
		for tl in st.acp_discovered_options.thinking_levels {
			add_unique(&opts, thinking_label_from_value(tl.id))
		}
	} else {
		add_unique(&opts, "Off")
		add_unique(&opts, "Low")
		add_unique(&opts, "Medium")
		add_unique(&opts, "High")
		add_unique(&opts, "XHigh")
	}

	if len(strings.trim_space(current_val)) > 0 {
		add_unique(&opts, thinking_label_from_value(current_val))
	}
	return opts[:]
}

@(private="package")
thinking_label_from_value :: proc(val: string) -> string {
	t := strings.to_lower(strings.trim_space(val), context.temp_allocator)
	switch t {
	case "", "default": return "Default"
	case "off":         return "Off"
	case "low":         return "Low"
	case "medium":      return "Medium"
	case "high":        return "High"
	case "xhigh":       return "XHigh"
	}
	return val
}

@(private="package")
thinking_value_from_label :: proc(lbl: string) -> string {
	t := strings.to_lower(strings.trim_space(lbl), context.temp_allocator)
	switch t {
	case "", "default": return ""
	case "off":         return "off"
	case "low":         return "low"
	case "medium":      return "medium"
	case "high":        return "high"
	case "xhigh":       return "xhigh"
	}
	return t
}

@(private="package")
model_display_value :: proc(val: string) -> string {
	t := strings.trim_space(val)
	return t if len(t) > 0 else "Default"
}

@(private="package")
model_stored_value :: proc(lbl: string) -> string {
	t := strings.trim_space(lbl)
	if len(t) == 0 || strings.equal_fold(t, "default") {
		return ""
	}
	return t
}

@(private="file")
on_gs_target_role_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.gs_target_role_draft, val, st.allocator)
}

@(private="file")
on_gs_target_loc_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.gs_target_location_draft, val, st.allocator)
}

@(private="file")
on_gs_target_comp_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.gs_target_min_comp_draft, val, st.allocator)
}

@(private="file")
on_gs_save_target_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	_ = app_state_save_target_role(st)
}

@(private="file")
on_gs_attach_resume_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	if !pok { return }
	_ = sys.pick_file_for_slot(st.plat, &st.file_pick, .Resume, prof.id, 0, "Choose Primary Resume", "~")
}

@(private="file")
on_gs_attach_base_cl_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_pick_base_cover_letter(st)
}

@(private="file")
on_base_cl_reveal_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	if !pok || len(strings.trim_space(prof.base_cover_letter_path)) == 0 {
		return
	}
	if st.plat.reveal_in_file_manager != nil {
		if !st.plat.reveal_in_file_manager(st.plat.user, prof.base_cover_letter_path) {
			show_toast(st, "Could not open file folder", sys.portable_basename(prof.base_cover_letter_path), .Warning)
		}
	}
}

@(private="file")
on_base_cl_remove_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_clear_base_cover_letter(st)
}

@(private="file")
on_home_open_picks_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.view = .Workbench
	st.filter.stage = nil
	app_state_recompute_visible_roles(st)
}

@(private="file")
on_gs_search_roles_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	if pok && len(strings.trim_space(prof.target_role)) > 0 {
		saved_target := strings.trim_space(prof.target_role)
		if !app_state_start_agent_search(st, saved_target) {
			notice := strings.clone(st.find_roles_ai_notice, context.temp_allocator)
			app_state_open_find_roles_modal(st, 0)
			if len(notice) > 0 {
				set_owned_str(&st.find_roles_ai_notice, notice, st.allocator)
			}
		}
		return
	}
	app_state_open_find_roles_modal(st, 0)
}

@(private="file")
on_gs_search_options_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_open_find_roles_modal(st, 0)
}

@(private="file")
on_gs_add_url_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_open_add_role_modal(st)
}

@(private="file")
on_gs_import_sheet_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	if !pok { return }
	_ = sys.pick_file_for_slot(st.plat, &st.file_pick, .Import_Spreadsheet, prof.id, 0, "Import CSV / TSV / XLSX", "~")
}

@(private="file")
on_gs_import_json_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	if !pok { return }
	_ = sys.pick_file_for_slot(st.plat, &st.file_pick, .Import_JSON, prof.id, 0, "Import Workspace JSON", "~")
}

@(private="package")
build_base_cover_letter_card :: proc(st: ^App_State, card_w: f32) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	fnt_bold := cav.resolve_font_bold(fc.sctx.renderer, th.fonts)

	prof, pok := active_profile(st)
	has_base_cl := pok && len(strings.trim_space(prof.base_cover_letter_path)) > 0
	base_name := sys.portable_basename(prof.base_cover_letter_path) if has_base_cl else "No base cover letter attached yet"
	narrow := card_w < 460

	actions := make([dynamic]ui.Node, 0, 3, context.temp_allocator)
	append(&actions, cav.button(cav.Button_Props{
		key      = "base-cl-pick-btn",
		label    = "Replace file" if has_base_cl else "Choose file",
		icon     = .Folder,
		variant  = .Secondary,
		size     = .Compact,
		on_click = ui.call(on_gs_attach_base_cl_click, st),
	}))
	if has_base_cl {
		append(&actions, cav.button(cav.Button_Props{
			key      = "base-cl-reveal-btn",
			label    = "Open folder",
			variant  = .Ghost,
			size     = .Compact,
			on_click = ui.call(on_base_cl_reveal_click, st),
		}))
		append(&actions, cav.button(cav.Button_Props{
			key      = "base-cl-remove-btn",
			label    = "Remove",
			variant  = .Ghost,
			size     = .Compact,
			on_click = ui.call(on_base_cl_remove_click, st),
		}))
	}

	file_row := ui.row(
		ui.icon_view(&fc.sctx, .Book_Open, size = 15, color = p.fg2),
		ui.text(base_name, max_width = max(f32(160), card_w - 64), overflow = .Ellipsis, st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
		st = ui.Style{gap = f32(8), align_items = .Center},
	)

	top_row: ui.Node
	if narrow {
		top_row = ui.col(
			file_row,
			ui.row(..actions[:], st = ui.Style{gap = f32(6), align_items = .Center}),
			st = ui.Style{gap = f32(8), align_items = .Stretch},
		)
	} else {
		top_row = ui.row(
			file_row,
			ui.flex_spacer(),
			ui.row(..actions[:], st = ui.Style{gap = f32(6), align_items = .Center}),
			st = ui.Style{gap = f32(8), align_items = .Center},
		)
	}

	return cav.card(
		cav.Card_Props{key = "base-cl-card", tier = .Hairline, padding = 14, gap = 8},
		ui.row(
			ui.text("Base Cover Letter", st = ui.Style{font_size = 14.0, font_id = fnt_bold, color = p.fg}),
			ui.flex_spacer(),
			cav.pill(cav.Pill_Props{
				label   = "Attached" if has_base_cl else "Optional",
				tone    = .Green if has_base_cl else .Neutral,
				compact = true,
			}),
			st = ui.Style{align_items = .Center},
		),
		top_row,
		ui.text("Used as your baseline voice when drafting tailored cover letters for individual roles. Encrypted at rest on this device.", wrap = true, st = ui.Style{font_size = 12.0, color = p.fg2}),
	)
}

build_get_started_workspace :: proc(st: ^App_State, avail_w: f32) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	ty := th.typography
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)

	prof, has_prof := active_profile(st)
	has_target := has_prof && len(strings.trim_space(prof.target_role)) > 0
	has_resume := st.has_primary_resume && (len(strings.trim_space(st.primary_resume.file_path)) > 0 || len(strings.trim_space(st.primary_resume.body_text)) > 0)
	has_base_cl := has_prof && len(strings.trim_space(prof.base_cover_letter_path)) > 0

	pad_x: f32 = 16 if avail_w < 540 else 28
	content_w := max(f32(280), min(f32(820), avail_w - pad_x * 2 - 14))
	card_inner_w := max(f32(240), content_w - 32)
	stack_cards := avail_w < 600
	very_narrow_buttons := content_w < 440
	narrow_buttons := content_w < 740

	has_roles := len(st.roles) > 0
	hero_eyebrow := "HOME" if has_roles else "GET STARTED"
	hero_title := "Your job search desk" if has_roles else "Build your private shortlist"
	hero_sub := "Manage your target role, base documents, and searches, or jump back into your active pipeline." if has_roles else "Save what you are looking for, attach your base documents, and start discovering roles."

	hero := ui.row(
		avocado_ripe_hero(40),
		ui.col(
			ui.text(hero_eyebrow, st = ui.Style{font_size = 10.5, font_id = fnt_bold, color = p.fg_mute, letter_spacing = f32(0.6)}),
			ui.text(hero_title, wrap = true, st = ui.Style{font_size = ty.screen_title, font_id = fnt_bold, color = p.fg}),
			ui.text(hero_sub, wrap = true, st = ui.Style{font_size = 12.5, color = p.fg2}),
			st = ui.Style{flex = f32(1), gap = f32(3), align_items = .Stretch},
		),
		st = ui.Style{gap = f32(12), align_items = .Center},
	)

	role_input := ui.col(
		ui.text("Target Role", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
		ui.input(
			st.gs_target_role_draft,
			on_change   = ui.String_Binding{on_change = on_gs_target_role_change, user = st},
			placeholder = "e.g. Staff Systems Engineer or Engineering Director",
			width       = card_inner_w,
			height      = 34,
			key         = "gs-target-role-input",
		),
		st = ui.Style{gap = f32(4), align_items = .Stretch},
	)

	half_w := max(f32(140), (card_inner_w - 10) * 0.5)
	loc_field := ui.col(
		ui.text("Location / Work Mode", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
		ui.input(
			st.gs_target_location_draft,
			on_change   = ui.String_Binding{on_change = on_gs_target_loc_change, user = st},
			placeholder = "e.g. Remote or Hybrid (Chicago)",
			width       = card_inner_w if stack_cards else half_w,
			height      = 34,
			key         = "gs-target-location-input",
		),
		st = ui.Style{gap = f32(4), align_items = .Stretch},
	)
	comp_field := ui.col(
		ui.text("Minimum Compensation", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
		ui.input(
			st.gs_target_min_comp_draft,
			on_change   = ui.String_Binding{on_change = on_gs_target_comp_change, user = st},
			placeholder = "e.g. $140k+",
			width       = card_inner_w if stack_cards else half_w,
			height      = 34,
			key         = "gs-target-comp-input",
		),
		st = ui.Style{gap = f32(4), align_items = .Stretch},
	)

	loc_comp_row := ui.col(loc_field, comp_field, st = ui.Style{gap = f32(8), align_items = .Stretch}) if stack_cards else ui.row(loc_field, comp_field, st = ui.Style{gap = f32(10), align_items = .Start})

	step1_card_raw := cav.card(
		cav.Card_Props{key = "gs-step-1-card", tier = .Elevated, padding = 16, gap = 10},
		ui.row(
			cav.pill(cav.Pill_Props{label = "Step 1", tone = .Yellow, compact = true}),
			ui.text("Save Your Target Role", st = ui.Style{font_size = 14.5, font_id = fnt_bold, color = p.fg}),
			ui.flex_spacer(),
			cav.pill(cav.Pill_Props{
				label   = "Saved" if has_target else "Not set",
				tone    = .Green if has_target else .Neutral,
				compact = true,
			}),
			st = ui.Style{gap = f32(8), align_items = .Center},
		),
		role_input,
		loc_comp_row,
		ui.row(
			cav.button(cav.Button_Props{
				key      = "gs-save-target-btn",
				label    = "Save Target Role",
				icon     = .Check,
				variant  = .Primary,
				size     = .Compact,
				on_click = ui.call(on_gs_save_target_click, st),
			}),
			ui.flex_spacer(),
			st = ui.Style{align_items = .Center},
		),
	)
	step1_node, _ := scene.zone(&fc.sctx, step1_card_raw, ui.scoped_id("gs-step-1") | scene.WIDGET_ID_EXPLICIT_BIT)

	resume_lbl := sys.portable_basename(st.primary_resume.file_path) if (st.has_primary_resume && len(strings.trim_space(st.primary_resume.file_path)) > 0) else ("Pasted resume saved" if has_resume else "No resume attached yet")
	base_cl_lbl := sys.portable_basename(prof.base_cover_letter_path) if has_base_cl else "No base cover letter attached yet"
	doc_card_w := card_inner_w if stack_cards else max(f32(180), (card_inner_w - 10) * 0.5)
	doc_text_w := max(f32(120), doc_card_w - 28)

	resume_subcard := cav.card(
		cav.Card_Props{key = "gs-resume-subcard", tier = .Hairline, padding = 12, gap = 8},
		ui.row(
			ui.text("Base Resume", st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
			ui.flex_spacer(),
			cav.pill(cav.Pill_Props{label = "Ready" if has_resume else "Optional", tone = .Green if has_resume else .Neutral, compact = true}),
			st = ui.Style{align_items = .Center},
		),
		ui.text(resume_lbl, max_width = doc_text_w, overflow = .Ellipsis, st = ui.Style{font_size = 12.0, color = p.fg2}),
		ui.row(
			cav.button(cav.Button_Props{
				key      = "empty-attach-resume-btn",
				label    = "Replace Resume" if has_resume else "Attach Resume",
				icon     = .Folder,
				variant  = .Secondary,
				size     = .Compact,
				on_click = ui.call(on_gs_attach_resume_click, st),
			}),
			ui.flex_spacer(),
			st = ui.Style{align_items = .Center},
		),
	)

	base_cl_subcard := cav.card(
		cav.Card_Props{key = "gs-base-cl-subcard", tier = .Hairline, padding = 12, gap = 8},
		ui.row(
			ui.text("Base Cover Letter", st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
			ui.flex_spacer(),
			cav.pill(cav.Pill_Props{label = "Ready" if has_base_cl else "Optional", tone = .Green if has_base_cl else .Neutral, compact = true}),
			st = ui.Style{align_items = .Center},
		),
		ui.text(base_cl_lbl, max_width = doc_text_w, overflow = .Ellipsis, st = ui.Style{font_size = 12.0, color = p.fg2}),
		ui.row(
			cav.button(cav.Button_Props{
				key      = "gs-attach-base-cl-btn",
				label    = "Replace Cover Letter" if has_base_cl else "Attach Cover Letter",
				icon     = .Folder,
				variant  = .Secondary,
				size     = .Compact,
				on_click = ui.call(on_gs_attach_base_cl_click, st),
			}),
			ui.flex_spacer(),
			st = ui.Style{align_items = .Center},
		),
	)

	step2_docs := ui.col(resume_subcard, base_cl_subcard, st = ui.Style{gap = f32(8), align_items = .Stretch}) if stack_cards else ui.row(
		ui.box(resume_subcard, st = ui.Style{width = doc_card_w, align_items = .Stretch}),
		ui.box(base_cl_subcard, st = ui.Style{width = doc_card_w, align_items = .Stretch}),
		st = ui.Style{gap = f32(10), align_items = .Stretch},
	)

	step2_card_raw := cav.card(
		cav.Card_Props{key = "gs-step-2-card", tier = .Hairline, padding = 16, gap = 10},
		ui.row(
			cav.pill(cav.Pill_Props{label = "Step 2", tone = .Neutral, compact = true}),
			ui.text("Upload Base Documents", st = ui.Style{font_size = 14.5, font_id = fnt_bold, color = p.fg}),
			st = ui.Style{gap = f32(8), align_items = .Center},
		),
		step2_docs,
	)
	step2_node, _ := scene.zone(&fc.sctx, step2_card_raw, ui.scoped_id("gs-step-2") | scene.WIDGET_ID_EXPLICIT_BIT)

	btn_search := cav.button(cav.Button_Props{
		key      = "empty-search-roles-btn",
		label    = "Search for Roles",
		icon     = .Sparkles,
		variant  = .Primary,
		size     = .Compact,
		on_click = ui.call(on_gs_search_roles_click, st),
	})
	btn_search_options := cav.button(cav.Button_Props{
		key      = "empty-search-options-btn",
		label    = "Search Options",
		variant  = .Secondary,
		size     = .Compact,
		on_click = ui.call(on_gs_search_options_click, st),
	})
	btn_add_url := cav.button(cav.Button_Props{
		key      = "empty-add-url-btn",
		label    = "Add / Import URL",
		icon     = .Plus,
		variant  = .Secondary,
		size     = .Compact,
		on_click = ui.call(on_gs_add_url_click, st),
	})
	btn_import_sheet := cav.button(cav.Button_Props{
		key      = "empty-import-spreadsheet-btn",
		label    = "Import CSV / XLSX",
		icon     = .Folder,
		variant  = .Secondary,
		size     = .Compact,
		on_click = ui.call(on_gs_import_sheet_click, st),
	})
	btn_import_json := cav.button(cav.Button_Props{
		key      = "empty-import-json-btn",
		label    = "Import JSON",
		icon     = .Folder,
		variant  = .Secondary,
		size     = .Compact,
		on_click = ui.call(on_gs_import_json_click, st),
	})

	step3_actions: ui.Node
	if very_narrow_buttons {
		step3_actions = ui.col(
			ui.row(btn_search, btn_search_options, st = ui.Style{gap = f32(8), align_items = .Center}),
			ui.row(btn_add_url, btn_import_json, st = ui.Style{gap = f32(8), align_items = .Center}),
			ui.row(btn_import_sheet, st = ui.Style{gap = f32(8), align_items = .Center}),
			st = ui.Style{gap = f32(8), align_items = .Start},
		)
	} else if narrow_buttons {
		step3_actions = ui.col(
			ui.row(btn_search, btn_search_options, btn_add_url, st = ui.Style{gap = f32(8), align_items = .Center}),
			ui.row(btn_import_sheet, btn_import_json, st = ui.Style{gap = f32(8), align_items = .Center}),
			st = ui.Style{gap = f32(8), align_items = .Start},
		)
	} else {
		step3_actions = ui.row(
			btn_search,
			btn_search_options,
			btn_add_url,
			btn_import_sheet,
			btn_import_json,
			st = ui.Style{gap = f32(8), align_items = .Center},
		)
	}

	step3_card_raw := cav.card(
		cav.Card_Props{key = "gs-step-3-card", tier = .Hairline, padding = 16, gap = 10},
		ui.row(
			cav.pill(cav.Pill_Props{label = "Step 3", tone = .Neutral, compact = true}),
			ui.text("Start Finding Roles", st = ui.Style{font_size = 14.5, font_id = fnt_bold, color = p.fg}),
			st = ui.Style{gap = f32(8), align_items = .Center},
		),
		ui.text("Run an AI-guided or native search, paste a posting link, or import an existing tracker.", wrap = true, st = ui.Style{font_size = 12.0, color = p.fg2}),
		step3_actions,
	)
	step3_node, _ := scene.zone(&fc.sctx, step3_card_raw, ui.scoped_id("gs-step-3") | scene.WIDGET_ID_EXPLICIT_BIT)

	inner_items := make([dynamic]ui.Node, 0, 5, context.temp_allocator)
	append(&inner_items, hero)
	if has_roles {
		counts := model.compute_stage_counts(st.roles[:])
		picks_lbl := fmt.tprintf("Open Today's Picks (%d)", counts.total)
		breakdown_txt := fmt.tprintf(
			"Up Next: %d · Applied: %d · Interviewing: %d · Offer: %d",
			counts.up_next,
			counts.applied,
			counts.interviewing,
			counts.offer,
		)
		open_picks_btn := cav.button(cav.Button_Props{
			key      = "home-open-picks-btn",
			label    = picks_lbl,
			icon     = .Sparkles,
			variant  = .Primary,
			size     = .Compact,
			on_click = ui.call(on_home_open_picks_click, st),
		})
		pipe_hdr: ui.Node
		if stack_cards {
			pipe_hdr = ui.col(
				ui.row(
					ui.text("Your Active Pipeline", st = ui.Style{font_size = 14.5, font_id = fnt_bold, color = p.fg}),
					ui.flex_spacer(),
					cav.pill(cav.Pill_Props{label = fmt.tprintf("%d active", counts.total), tone = .Green, compact = true}),
					st = ui.Style{gap = f32(8), align_items = .Center},
				),
				ui.text(breakdown_txt, wrap = true, st = ui.Style{font_size = 12.0, color = p.fg2}),
				ui.row(open_picks_btn, ui.flex_spacer(), st = ui.Style{align_items = .Center}),
				st = ui.Style{gap = f32(8), align_items = .Stretch},
			)
		} else {
			pipe_hdr = ui.row(
				ui.col(
					ui.row(
						ui.text("Your Active Pipeline", st = ui.Style{font_size = 14.5, font_id = fnt_bold, color = p.fg}),
						cav.pill(cav.Pill_Props{label = fmt.tprintf("%d active", counts.total), tone = .Green, compact = true}),
						st = ui.Style{gap = f32(8), align_items = .Center},
					),
					ui.text(breakdown_txt, wrap = true, st = ui.Style{font_size = 12.0, color = p.fg2}),
					st = ui.Style{flex = f32(1), gap = f32(4), align_items = .Stretch},
				),
				open_picks_btn,
				st = ui.Style{gap = f32(12), align_items = .Center},
			)
		}
		pipeline_card := cav.card(
			cav.Card_Props{key = "home-pipeline-card", tier = .Elevated, padding = 16, gap = 8},
			pipe_hdr,
		)
		append(&inner_items, pipeline_card)
	}
	append(&inner_items, step1_node, step2_node, step3_node)

	inner := ui.col(
		..inner_items[:],
		st = ui.Style{
			width       = content_w + pad_x * 2,
			gap         = f32(14),
			padding_x   = pad_x,
			padding_y   = f32(20),
			align_items = .Stretch,
		},
	)

	return ui.box(
		ui.scroll(inner, key = "get-started-scroll", st = ui.Style{flex = f32(1)}),
		st = ui.Style{width = avail_w, flex = f32(1), background = p.bg, align_items = .Stretch},
	)
}
