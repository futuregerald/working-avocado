package wa_ui

import "core:fmt"
import "core:strings"
import cav "jatelo:cavendish"
import "jatelo:db"
import "jatelo:render"
import "jatelo:scene"
import "jatelo:ui"
import "../ai"
import "../hunt"
import "../model"
import store "../store"
import "../sys"

@(private="file")
on_close_add_role_modal :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_close_add_role_modal(st)
}

@(private="file")
on_add_role_url_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.add_role_url_draft, val, st.allocator)
}

@(private="file")
on_add_role_fetch_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	_ = app_state_start_url_import(st, st.add_role_url_draft)
}

@(private="file")
on_add_role_company_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.add_role_company_draft, val, st.allocator)
	if len(strings.trim_space(val)) > 0 {
		set_owned_str(&st.add_role_company_err, "", st.allocator)
	}
}

@(private="file")
on_add_role_title_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.add_role_title_draft, val, st.allocator)
	if len(strings.trim_space(val)) > 0 {
		set_owned_str(&st.add_role_title_err, "", st.allocator)
	}
}

@(private="file")
on_add_role_comp_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.add_role_comp_draft, val, st.allocator)
}

@(private="file")
on_add_role_location_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.add_role_location_draft, val, st.allocator)
}

@(private="file")
on_add_role_work_mode_seg :: proc(idx: int, user: rawptr) {
	st := cast(^App_State)user
	st.add_role_work_mode_idx = clamp(idx, 0, 2)
}

@(private="file")
on_add_role_stage_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	if st_e, ok := model.stage_from_label(val); ok {
		st.add_role_stage = st_e
	}
}

@(private="file")
on_add_role_jd_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.add_role_jd_draft, val, st.allocator)
}

@(private="file")
on_add_role_save_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	_ = app_state_save_add_role_modal(st)
}

@(private="package")
add_role_fetch_status_color :: proc(p: cav.Palette, fetching: bool, is_error: bool, status: string) -> render.Color {
	if fetching {
		return p.fg2
	}
	if is_error {
		return p.coral_text
	}
	if strings.contains(status, "work-mode wording") {
		return p.ochre
	}
	return p.green_text
}

build_add_role_modal :: proc(st: ^App_State) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	fnt_bold := cav.resolve_font_bold(fc.sctx.renderer, th.fonts)

	fetching := hunt.runner_status(&st.hunt_runner) == .Importing_URL
	wm_opts := [3]cav.Segmented_Tab_Option{
		{label = "Remote"},
		{label = "Hybrid"},
		{label = "Onsite"},
	}
	stage_opts := [4]string{"Up Next", "Applied", "Interviewing", "Offer"}

	if st.add_role_modal_open {
		register_text_area_id(st, fc, "add-role-jd-area")
	}

	status_node: ui.Node
	if len(st.add_role_fetch_status) > 0 {
		status_color := add_role_fetch_status_color(p, fetching, st.add_role_fetch_error, st.add_role_fetch_status)
		status_node = ui.text(
			st.add_role_fetch_status,
			wrap = true,
			st   = ui.Style{font_size = 12.0, color = status_color},
		)
	} else {
		status_node = ui.box()
	}

	body_inner := ui.col(
		ui.col(
			ui.text("Paste Job Posting URL (optional)", st = ui.Style{font_size = 12.0, font_id = fnt_bold, color = p.fg2}),
			ui.row(
				ui.input(
					st.add_role_url_draft,
					on_change   = ui.String_Binding{on_change = on_add_role_url_change, user = st},
					placeholder = "https://jobs.ashbyhq.com/... or any careers link",
					width       = 416,
					height      = 32,
					key         = "add-role-url-input",
					a11y_label  = "Job posting URL",
				),
				wa_button(cav.Button_Props{
					key      = "add-role-fetch-btn",
					label    = "Fetching..." if fetching else "Fetch URL",
					icon     = .Search,
					variant  = .Secondary,
					size     = .Compact,
					disabled = fetching,
					on_click = ui.call(on_add_role_fetch_click, st),
				}),
				st = ui.Style{gap = f32(8), align_items = .Center},
			),
			status_node,
			st = ui.Style{gap = f32(6), align_items = .Stretch},
		),
		scene.rect({0, 1}, p.line),
		ui.row(
			ui.col(
				ui.text("Company *", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
				ui.input(
					st.add_role_company_draft,
					on_change   = ui.String_Binding{on_change = on_add_role_company_change, user = st},
					placeholder = "e.g. Acme Health",
					width       = 254,
					height      = 32,
					key         = "add-role-company-input",
					a11y_label  = "Company name",
				),
				ui.text(st.add_role_company_err, st = ui.Style{font_size = 11.5, color = p.coral_text}) if len(st.add_role_company_err) > 0 else ui.box(),
				st = ui.Style{gap = f32(4), align_items = .Stretch},
			),
			ui.col(
				ui.text("Role Title *", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
				ui.input(
					st.add_role_title_draft,
					on_change   = ui.String_Binding{on_change = on_add_role_title_change, user = st},
					placeholder = "e.g. Senior Operations Manager",
					width       = 254,
					height      = 32,
					key         = "add-role-title-input",
					a11y_label  = "Role title",
				),
				ui.text(st.add_role_title_err, st = ui.Style{font_size = 11.5, color = p.coral_text}) if len(st.add_role_title_err) > 0 else ui.box(),
				st = ui.Style{gap = f32(4), align_items = .Stretch},
			),
			st = ui.Style{gap = f32(10), align_items = .Start},
		),
		ui.row(
			ui.col(
				ui.text("Compensation", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
				ui.input(
					st.add_role_comp_draft,
					on_change   = ui.String_Binding{on_change = on_add_role_comp_change, user = st},
					placeholder = "e.g. $110k - $135k",
					width       = 254,
					height      = 32,
					key         = "add-role-comp-input",
					a11y_label  = "Compensation",
				),
				st = ui.Style{gap = f32(4), align_items = .Stretch},
			),
			ui.col(
				ui.text("Location", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
				ui.input(
					st.add_role_location_draft,
					on_change   = ui.String_Binding{on_change = on_add_role_location_change, user = st},
					placeholder = "e.g. Remote or Austin, TX",
					width       = 254,
					height      = 32,
					key         = "add-role-location-input",
					a11y_label  = "Location",
				),
				st = ui.Style{gap = f32(4), align_items = .Stretch},
			),
			st = ui.Style{gap = f32(10), align_items = .Start},
		),
		ui.row(
			ui.col(
				ui.text("Work Mode", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
				cav.segmented_tabs(cav.Segmented_Tabs_Props{
					key       = "add-role-work-mode-seg",
					options   = wm_opts[:],
					active    = st.add_role_work_mode_idx,
					on_change = ui.Int_Binding{on_change = on_add_role_work_mode_seg, user = st},
					height    = 30,
					min_tab_w = 78,
				}),
				st = ui.Style{gap = f32(4), align_items = .Start},
			),
			ui.flex_spacer(),
			ui.col(
				ui.text("Stage", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
				ui.select(
					model.stage_label(st.add_role_stage),
					stage_opts[:],
					on_change  = ui.String_Binding{on_change = on_add_role_stage_change, user = st},
					width      = 148,
					key        = "add-role-stage-select",
					a11y_label = "Initial stage",
				),
				st = ui.Style{gap = f32(4), align_items = .Start},
			),
			st = ui.Style{gap = f32(12), align_items = .Center},
		),
		ui.col(
			ui.text("Description / Mandate (optional)", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
			ui.text_area(
				st.add_role_jd_draft,
				on_change   = ui.String_Binding{on_change = on_add_role_jd_change, user = st},
				placeholder = "Fetched job description or paste summary...",
				width       = 518,
				height      = 112,
				key         = "add-role-jd-area",
			),
			st = ui.Style{gap = f32(4), align_items = .Stretch},
		),
		st = ui.Style{gap = f32(10), padding_right = f32(12), align_items = .Stretch},
	)

	fb_h := fc.window_size.y if (fc != nil && fc.window_size.y > 0) else f32(900)
	scroll_h := clamp(fb_h - 220, f32(260), f32(520))
	body := ui.scroll(body_inner, size = {532, scroll_h}, key = "add-role-modal-scroll")

	return cav.modal_sheet(
		st.add_role_modal_open,
		"Add or Import Role",
		body,
		footer = ui.row(
			wa_button(cav.Button_Props{
				key      = "add-role-cancel-btn",
				label    = "Cancel",
				variant  = .Secondary,
				size     = .Compact,
				on_click = ui.call(on_close_add_role_modal, st),
			}),
			ui.flex_spacer(),
			wa_button(cav.Button_Props{
				key      = "add-role-save-btn",
				label    = "Save Role",
				icon     = .Check,
				variant  = .Primary,
				size     = .Compact,
				on_click = ui.call(on_add_role_save_click, st),
			}),
			st = ui.Style{align_items = .Center},
		),
		on_dismiss          = ui.call(on_close_add_role_modal, st),
		width               = 580,
		key                 = "add-role-modal",
		dismiss_on_backdrop = !(st.toast_visible && st.undo.active),
	)
}

@(private="file")
on_close_find_roles_modal :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.find_roles_modal_open = false
}

@(private="file")
on_find_roles_tab_seg :: proc(idx: int, user: rawptr) {
	st := cast(^App_State)user
	st.find_roles_tab_idx = clamp(idx, 0, 2)
}

@(private="file")
on_find_roles_query_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.find_roles_query_draft, val, st.allocator)
}

@(private="file")
on_find_roles_agent_search_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	_ = app_state_start_agent_search(st, st.find_roles_query_draft)
}

@(private="file")
on_find_roles_open_settings :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.find_roles_modal_open = false
	st.settings_modal_open = true
	st.ask_drawer_open = false
	st.shortcuts_modal_open = false
	st.palette_open = false
	set_owned_str(&st.settings_backup_dir_draft, st.settings.backup_dir, st.allocator)
	app_state_refresh_saved_key_status(st)
}

@(private="file")
on_find_roles_channel_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	switch val {
	case "Ashby":           st.find_roles_channel_idx = 1
	case "Greenhouse":      st.find_roles_channel_idx = 2
	case "Lever":           st.find_roles_channel_idx = 3
	case "SmartRecruiters": st.find_roles_channel_idx = 4
	case "Workable":        st.find_roles_channel_idx = 5
	case "Recruitee":       st.find_roles_channel_idx = 6
	case "Pinpoint":        st.find_roles_channel_idx = 7
	case "Careers URL":     st.find_roles_channel_idx = 8
	case "RSS / Blog":      st.find_roles_channel_idx = 9
	case:                   st.find_roles_channel_idx = 0
	}
}

@(private="file")
on_find_roles_target_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.find_roles_target_draft, val, st.allocator)
}

@(private="file")
on_find_roles_save_src_sw :: proc(on: bool, user: rawptr) {
	st := cast(^App_State)user
	st.find_roles_save_source = on
}

@(private="file")
on_find_roles_native_search_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	_ = app_state_run_adhoc_native_search(st)
}

@(private="file")
on_find_roles_run_sources_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.find_roles_modal_open = false
	app_state_start_hunt(st)
}

@(private="file")
on_find_roles_open_schedules :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.find_roles_modal_open = false
	st.view = .Trends
}

@(private="file")
on_find_search_model_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.settings.search_model, model_stored_value(val), st.allocator)
	app_state_persist_settings(st)
}

@(private="file")
on_find_search_thinking_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.settings.search_thinking_level, thinking_value_from_label(val), st.allocator)
	app_state_persist_settings(st)
}

@(private="file")
on_agent_instructions_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.agent_instructions_draft, val, st.allocator)
}

@(private="file")
on_save_agent_instructions_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	_ = app_state_save_agent_instructions(st)
}

@(private="file")
on_blocklist_scope_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	switch val {
	case "Company": st.blocklist_scope_idx = 1
	case "Domain":  st.blocklist_scope_idx = 2
	case "Title":   st.blocklist_scope_idx = 3
	case:           st.blocklist_scope_idx = 0
	}
}

@(private="file")
on_blocklist_pattern_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.blocklist_pattern_draft, val, st.allocator)
}

@(private="file")
on_blocklist_chip_staffing :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.blocklist_scope_idx = 0
	set_owned_str(&st.blocklist_pattern_draft, "*staffing*", st.allocator)
}

@(private="file")
on_blocklist_chip_intern :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.blocklist_scope_idx = 3
	set_owned_str(&st.blocklist_pattern_draft, "*intern*", st.allocator)
}

@(private="file")
on_blocklist_chip_agency :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.blocklist_scope_idx = 1
	set_owned_str(&st.blocklist_pattern_draft, "*agency*", st.allocator)
}

@(private="file")
on_blocklist_add_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	sc := model.Blocklist_Scope.Any
	switch st.blocklist_scope_idx {
	case 1: sc = .Company
	case 2: sc = .Domain
	case 3: sc = .Title
	}
	_ = app_state_add_blocklist_rule(st, sc, st.blocklist_pattern_draft)
}

@(private="file")
Blocklist_Row_Ctx :: struct {
	st:      ^App_State,
	rule_id: i64,
	enabled: bool,
}

@(private="file")
on_blocklist_toggle_click :: proc(user: rawptr) {
	c := cast(^Blocklist_Row_Ctx)user
	_ = app_state_toggle_blocklist_rule(c.st, c.rule_id, !c.enabled)
}

@(private="file")
on_blocklist_del_click :: proc(user: rawptr) {
	c := cast(^Blocklist_Row_Ctx)user
	_ = app_state_delete_blocklist_rule(c.st, c.rule_id)
}

@(private="file")
on_find_src_kind_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	switch val {
	case "Greenhouse":                st.find_src_kind_idx = 1
	case "Lever":                     st.find_src_kind_idx = 2
	case "SmartRecruiters":           st.find_src_kind_idx = 3
	case "Workable":                  st.find_src_kind_idx = 4
	case "Recruitee":                 st.find_src_kind_idx = 5
	case "Pinpoint":                  st.find_src_kind_idx = 6
	case "Hacker News", "HN Algolia": st.find_src_kind_idx = 7
	case "Careers URL":               st.find_src_kind_idx = 8
	case "RSS / Blog":                st.find_src_kind_idx = 9
	case:                             st.find_src_kind_idx = 0
	}
}

@(private="file")
on_find_src_slug_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.find_src_slug_draft, val, st.allocator)
}

@(private="file")
on_find_src_label_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.find_src_label_draft, val, st.allocator)
}

@(private="package")
find_roles_channel_kind :: proc(idx: int) -> model.Job_Source_Kind {
	switch idx {
	case 1: return .Ashby
	case 2: return .Greenhouse
	case 3: return .Lever
	case 4: return .SmartRecruiters
	case 5: return .Workable
	case 6: return .Recruitee
	case 7: return .Pinpoint
	case 8: return .Careers_URL
	case 9: return .RSS_Blog
	}
	return .HN_Algolia
}

@(private="package")
find_src_kind_from_idx :: proc(idx: int) -> model.Job_Source_Kind {
	switch idx {
	case 1: return .Greenhouse
	case 2: return .Lever
	case 3: return .SmartRecruiters
	case 4: return .Workable
	case 5: return .Recruitee
	case 6: return .Pinpoint
	case 7: return .HN_Algolia
	case 8: return .Careers_URL
	case 9: return .RSS_Blog
	}
	return .Ashby
}

@(private="package")
job_source_input_placeholder :: proc(kind: model.Job_Source_Kind) -> string {
	switch kind {
	case .HN_Algolia:
		return "e.g. remote staff"
	case .Ashby, .Greenhouse, .Lever, .SmartRecruiters, .Workable:
		return "Board name, e.g. acme"
	case .Recruitee, .Pinpoint:
		return "Subdomain, e.g. acme"
	case .Careers_URL:
		return "https://company.com/careers"
	case .RSS_Blog:
		return "https://company.com/feed.xml"
	}
	return "Board name, e.g. acme"
}

@(private="package")
validate_job_source_input :: proc(kind: model.Job_Source_Kind, raw: string) -> (string, bool) {
	trimmed := strings.trim_space(raw)
	if len(trimmed) == 0 {
		return "Enter a board name, search term, or HTTPS URL", false
	}
	#partial switch kind {
	case .Recruitee, .Pinpoint:
		if !hunt.validate_subdomain_slug(trimmed) {
			return "Enter just the company subdomain (letters, numbers, hyphens — e.g. acme)", false
		}
	case .Ashby, .Greenhouse, .Lever, .SmartRecruiters, .Workable:
		if !hunt.validate_board_slug(trimmed) {
			return "Enter just the board name (letters, numbers, hyphens — e.g. acme)", false
		}
	case .Careers_URL, .RSS_Blog:
		gerr, gmsg, _, _ := ai.validate_web_fetch_url_static(trimmed)
		if gerr != .None {
			return gmsg if len(gmsg) > 0 else "Enter a valid public https:// URL", false
		}
	}
	return "", true
}

@(private="file")
format_job_source_kind_pill :: proc(kind: model.Job_Source_Kind) -> string {
	switch kind {
	case .Ashby:           return "Ashby"
	case .Greenhouse:      return "Greenhouse"
	case .Lever:           return "Lever"
	case .SmartRecruiters: return "SmartRecruiters"
	case .Workable:        return "Workable"
	case .Recruitee:       return "Recruitee"
	case .Pinpoint:        return "Pinpoint"
	case .HN_Algolia:      return "Hacker News"
	case .Careers_URL:     return "Careers URL"
	case .RSS_Blog:        return "RSS / Blog"
	}
	return model.job_source_kind_label(kind)
}

@(private="file")
on_find_src_add_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	if st.db_store == nil { return }
	prof, pok := active_profile(st)
	if !pok { return }
	slug := strings.trim_space(st.find_src_slug_draft)
	if len(slug) == 0 {
		show_toast(st, "Enter a board name, search term, or HTTPS URL", "", .Info)
		return
	}
	kind := find_src_kind_from_idx(st.find_src_kind_idx)
	if vmsg, vok := validate_job_source_input(kind, slug); !vok {
		show_toast(st, vmsg, "", .Warning)
		return
	}
	_, _, err := store.upsert_job_source(st.db_store, prof.id, model.Job_Source{
		kind        = kind,
		slug_or_url = slug,
		label       = strings.trim_space(st.find_src_label_draft),
		enabled     = true,
	})
	if !db.error_ok(err) {
		show_toast(st, "Could not add tracked source", "", .Warning)
		return
	}
	set_owned_str(&st.find_src_slug_draft, "", st.allocator)
	set_owned_str(&st.find_src_label_draft, "", st.allocator)
	app_state_reload_roles(st)
	show_toast(st, "Added tracked source", slug, .Success)
}

@(private="file")
Source_Row_Ctx :: struct {
	st:        ^App_State,
	source_id: i64,
	enabled:   bool,
}

@(private="file")
on_find_src_toggle_click :: proc(user: rawptr) {
	c := cast(^Source_Row_Ctx)user
	if c.st.db_store == nil { return }
	if prof, pok := active_profile(c.st); pok {
		if db.error_ok(store.set_job_source_enabled(c.st.db_store, prof.id, c.source_id, !c.enabled)) {
			app_state_reload_roles(c.st)
		}
	}
}

@(private="file")
on_find_src_del_click :: proc(user: rawptr) {
	c := cast(^Source_Row_Ctx)user
	if c.st.db_store == nil { return }
	if prof, pok := active_profile(c.st); pok {
		saved_src: model.Job_Source
		has_saved := false
		for js in c.st.job_sources {
			if js.id == c.source_id {
				saved_src = model.Job_Source{
					kind            = js.kind,
					slug_or_url     = strings.clone(js.slug_or_url, context.temp_allocator),
					label           = strings.clone(js.label, context.temp_allocator),
					enabled         = js.enabled,
					auto_discovered = js.auto_discovered,
				}
				has_saved = true
				break
			}
		}
		if db.error_ok(store.delete_job_source(c.st.db_store, prof.id, c.source_id)) {
			app_state_reload_roles(c.st)
			if has_saved {
				undo_arm_job_source(c.st, prof.id, saved_src)
			} else {
				show_toast(c.st, "Removed tracked source", "", .Info)
			}
		}
	}
}

build_find_roles_modal :: proc(st: ^App_State) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	fnt_bold := cav.resolve_font_bold(fc.sctx.renderer, th.fonts)

	tab_opts := [3]cav.Segmented_Tab_Option{
		{label = "Search Now"},
		{label = "Instructions & Blocklist"},
		{label = "Tracked Sources"},
	}

	hunting_now := hunt.runner_status(&st.hunt_runner) == .Hunting
	enabled_sources := 0
	for js in st.job_sources {
		if js.enabled { enabled_sources += 1 }
	}

	if st.find_roles_modal_open && st.find_roles_tab_idx == 1 {
		register_text_area_id(st, fc, "find-agent-instructions-area")
	}

	tab_body: ui.Node
	switch st.find_roles_tab_idx {
	case 0:
		chan_opts := [10]string{"Hacker News", "Ashby", "Greenhouse", "Lever", "SmartRecruiters", "Workable", "Recruitee", "Pinpoint", "Careers URL", "RSS / Blog"}
		cur_chan := chan_opts[clamp(st.find_roles_channel_idx, 0, len(chan_opts) - 1)]

		ai_notice_card: ui.Node
		if len(st.find_roles_ai_notice) > 0 {
			notice_inner := scene.col(
				ui.text(st.find_roles_ai_notice, wrap = true, st = ui.Style{font_size = 12.0, color = p.coral_text}),
				ui.row(
					wa_button(cav.Button_Props{
						key      = "find-roles-open-settings-btn",
						label    = "Connect AI in Settings",
						icon     = .Settings,
						variant  = .Secondary,
						size     = .Compact,
						on_click = ui.call(on_find_roles_open_settings, st),
					}),
					ui.flex_spacer(),
					st = ui.Style{align_items = .Center},
				),
				spacing     = 8,
				padding     = scene.pad(10),
				bg          = p.coral_tint,
				radius      = 8,
				cross_align = .Stretch,
			)
			ai_notice_card, _ = scene.zone(&fc.sctx, notice_inner, ui.scoped_id("find-roles-ai-callout") | scene.WIDGET_ID_EXPLICIT_BIT)
		} else {
			ai_notice_card = ui.box()
		}

		active_scheds := 0
		for sc in st.schedules {
			if sc.enabled { active_scheds += 1 }
		}
		sched_lbl := fmt.tprintf("Scheduled Searches (%d active)", active_scheds) if active_scheds > 0 else "Scheduled Searches"
		footer_actions := make([dynamic]ui.Node, 0, 3, context.temp_allocator)
		if enabled_sources > 0 {
			append(&footer_actions, wa_button(cav.Button_Props{
				key      = "find-roles-run-sources-btn",
				label    = "Hunting..." if hunting_now else fmt.tprintf("Run All Saved Sources (%d)", enabled_sources),
				icon     = .Search,
				variant  = .Secondary,
				size     = .Compact,
				disabled = hunting_now,
				on_click = ui.call(on_find_roles_run_sources_click, st),
			}))
		}
		append(&footer_actions, wa_button(cav.Button_Props{
			key      = "find-roles-open-schedules-btn",
			label    = sched_lbl,
			icon     = .Chevron_Right,
			variant  = .Secondary,
			size     = .Compact,
			on_click = ui.call(on_find_roles_open_schedules, st),
		}))

		prov_lbl := ui_provider_display_name(app_state_active_provider(st))
		prof, has_prof := active_profile(st)
		saved_target := strings.trim_space(prof.target_role) if has_prof else ""
		search_m_opts := model_options_for_state(st, st.settings.search_model, context.temp_allocator)
		search_t_opts := thinking_options_for_state(st, st.settings.search_thinking_level, context.temp_allocator)

		agent_hdr_items := make([dynamic]ui.Node, 0, 4, context.temp_allocator)
		append(&agent_hdr_items, ui.text("AI-Guided Search", st = ui.Style{font_size = 13.5, font_id = fnt_bold, color = p.fg}))
		append(&agent_hdr_items, ui.flex_spacer())
		if len(saved_target) > 0 {
			capped_target := saved_target
			if len(capped_target) > 26 {
				cut := 23
				for cut > 0 && (capped_target[cut] & 0xC0) == 0x80 {
					cut -= 1
				}
				capped_target = fmt.tprintf("%s...", capped_target[:cut])
			}
			append(&agent_hdr_items, cav.pill(cav.Pill_Props{label = fmt.tprintf("Target: %s", capped_target), tone = .Green, compact = true}))
		}
		append(&agent_hdr_items, cav.pill(cav.Pill_Props{label = prov_lbl, tone = .Neutral, compact = true}))

		tab_body = ui.col(
			cav.card(
				cav.Card_Props{key = "find-roles-agent-card", tier = .Hairline, padding = 12, gap = 8},
				ui.row(..agent_hdr_items[:], st = ui.Style{gap = f32(6), align_items = .Center}),
				ui.text("Uses your resume, saved target role, custom instructions, blocklist, and Job-Search Playbook. Roles save live as they are verified.", wrap = true, st = ui.Style{font_size = 12.0, color = p.fg2}),
				ui.text("Optional Search Focus", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
				ui.row(
					ui.input(
						st.find_roles_query_draft,
						on_change   = ui.String_Binding{on_change = on_find_roles_query_change, user = st},
						placeholder = "e.g. Remote Staff Product Designer, healthcare...",
						width       = 358,
						height      = 32,
						key         = "find-roles-query-input",
						a11y_label  = "Optional search focus",
					),
					wa_button(cav.Button_Props{
						key      = "find-roles-agent-search-btn",
						label    = "Search for Roles",
						icon     = .Sparkles,
						variant  = .Primary,
						size     = .Compact,
						on_click = ui.call(on_find_roles_agent_search_click, st),
					}),
					st = ui.Style{gap = f32(8), align_items = .Center},
				),
				ui.row(
					ui.text("Search Model", st = ui.Style{font_size = 11.5, color = p.fg2}),
					ui.select(
						model_display_value(st.settings.search_model),
						search_m_opts,
						on_change  = ui.String_Binding{on_change = on_find_search_model_change, user = st},
						width      = 196,
						key        = "find-search-model-select",
						a11y_label = "Job search model",
					),
					ui.text("Thinking", st = ui.Style{font_size = 11.5, color = p.fg2}),
					ui.select(
						thinking_label_from_value(st.settings.search_thinking_level),
						search_t_opts,
						on_change  = ui.String_Binding{on_change = on_find_search_thinking_change, user = st},
						width      = 112,
						key        = "find-search-thinking-select",
						a11y_label = "Job search thinking level",
					),
					st = ui.Style{gap = f32(8), align_items = .Center},
				),
				ai_notice_card,
			),
			cav.card(
				cav.Card_Props{key = "find-roles-native-card", tier = .Hairline, padding = 12, gap = 8},
				ui.text("Direct Search (No AI Required)", st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
				ui.row(
					ui.col(
						ui.text("Channel", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg2}),
						ui.select(
							cur_chan,
							chan_opts[:],
							on_change  = ui.String_Binding{on_change = on_find_roles_channel_change, user = st},
							width      = 148,
							key        = "find-roles-channel-select",
							a11y_label = "Direct search channel",
						),
						st = ui.Style{gap = f32(3)},
					),
					ui.col(
						ui.text("Query, Board, or Link", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg2}),
						ui.input(
							st.find_roles_target_draft,
							on_change   = ui.String_Binding{on_change = on_find_roles_target_change, user = st},
							placeholder = job_source_input_placeholder(find_roles_channel_kind(st.find_roles_channel_idx)),
							width       = 242,
							height      = 32,
							key         = "find-roles-target-input",
							a11y_label  = "Direct search query or link",
						),
						st = ui.Style{gap = f32(3)},
					),
					wa_button(cav.Button_Props{
						key      = "find-roles-native-search-btn",
						label    = "Search",
						icon     = .Search,
						variant  = .Secondary,
						size     = .Compact,
						disabled = hunting_now,
						on_click = ui.call(on_find_roles_native_search_click, st),
					}),
					st = ui.Style{gap = f32(8), align_items = .End},
				),
				ui.row(
					cav.toggle_switch(cav.Switch_Props{
						key       = "find-roles-save-src-sw",
						on        = st.find_roles_save_source,
						compact   = true,
						on_change = ui.Bool_Binding{on_change = on_find_roles_save_src_sw, user = st},
					}),
					ui.text("Also save to Tracked Sources", st = ui.Style{font_size = 12.0, color = p.fg2}),
					st = ui.Style{gap = f32(8), align_items = .Center},
				),
			),
			ui.row(..footer_actions[:], st = ui.Style{gap = f32(8), align_items = .Center}),
			st = ui.Style{gap = f32(10), align_items = .Stretch},
		)

	case 1:
		scope_opts := [4]string{"Any", "Company", "Domain", "Title"}
		cur_scope := scope_opts[clamp(st.blocklist_scope_idx, 0, len(scope_opts) - 1)]

		rule_nodes := make([dynamic]ui.Node, 0, max(1, len(st.blocklist_rules)), context.temp_allocator)
		if len(st.blocklist_rules) == 0 {
			append(&rule_nodes, ui.text("No blocklist rules yet.", st = ui.Style{font_size = 12.0, color = p.fg_mute}))
		} else {
			for rule in st.blocklist_rules {
				rctx := new(Blocklist_Row_Ctx, context.temp_allocator)
				rctx^ = Blocklist_Row_Ctx{st = st, rule_id = rule.id, enabled = rule.enabled}
				append(&rule_nodes, ui.row(
					cav.pill(cav.Pill_Props{label = model.blocklist_scope_label(rule.scope), tone = .Neutral, compact = true}),
					ui.text(rule.pattern, st = ui.Style{font_size = 12.5, font_id = fnt_bold, color = p.fg if rule.enabled else p.fg_mute}),
					ui.flex_spacer(),
					wa_button(cav.Button_Props{
						key      = fmt.tprintf("blocklist-toggle-%d", rule.id),
						label    = "Pause" if rule.enabled else "Enable",
						variant  = .Ghost,
						size     = .Compact,
						on_click = ui.call(on_blocklist_toggle_click, rctx),
					}),
					wa_button(cav.Button_Props{
						key      = fmt.tprintf("blocklist-del-%d", rule.id),
						label    = "Remove",
						variant  = .Ghost,
						size     = .Compact,
						on_click = ui.call(on_blocklist_del_click, rctx),
					}),
					st = ui.Style{gap = f32(6), align_items = .Center},
				))
			}
		}

		tab_body = ui.col(
			cav.card(
				cav.Card_Props{key = "find-instructions-card", tier = .Hairline, padding = 12, gap = 8},
				ui.text("Custom Agent Instructions (per profile)", st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
				ui.text("Included in Ask Avocado chats, searches, cover letter drafts, and interview prep.", wrap = true, st = ui.Style{font_size = 11.5, color = p.fg2}),
				ui.text("Instructions", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg2}),
				ui.text_area(
					st.agent_instructions_draft,
					on_change   = ui.String_Binding{on_change = on_agent_instructions_change, user = st},
					placeholder = "e.g. Remote or hybrid rules, target salary floor, preferred industries, team size, or deal-breakers...",
					width       = 518,
					height      = 88,
					key         = "find-agent-instructions-area",
				),
				ui.row(
					ui.flex_spacer(),
					wa_button(cav.Button_Props{
						key      = "find-save-instructions-btn",
						label    = "Save Instructions",
						icon     = .Check,
						variant  = .Primary,
						size     = .Compact,
						on_click = ui.call(on_save_agent_instructions_click, st),
					}),
				),
			),
			cav.card(
				cav.Card_Props{key = "find-blocklist-card", tier = .Hairline, padding = 12, gap = 8},
				ui.text("Blocklist Rules", st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
				ui.text("Matches company, site, or title keywords (supports * wildcards) across searches, manual adds, and imports.", wrap = true, st = ui.Style{font_size = 11.5, color = p.fg2}),
				ui.row(
					ui.col(
						ui.text("Field", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg2}),
						ui.select(
							cur_scope,
							scope_opts[:],
							on_change  = ui.String_Binding{on_change = on_blocklist_scope_change, user = st},
							width      = 106,
							key        = "blocklist-scope-select",
							a11y_label = "Blocklist scope",
						),
						st = ui.Style{gap = f32(3)},
					),
					ui.col(
						ui.text("Pattern", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg2}),
						ui.input(
							st.blocklist_pattern_draft,
							on_change   = ui.String_Binding{on_change = on_blocklist_pattern_change, user = st},
							placeholder = "e.g. *staffing*, *Recruiting*, *Intern*",
							width       = 300,
							height      = 32,
							key         = "blocklist-pattern-input",
							a11y_label  = "Blocklist pattern",
						),
						st = ui.Style{gap = f32(3)},
					),
					wa_button(cav.Button_Props{
						key      = "blocklist-add-btn",
						label    = "Add Rule",
						icon     = .Plus,
						variant  = .Secondary,
						size     = .Compact,
						on_click = ui.call(on_blocklist_add_click, st),
					}),
					st = ui.Style{gap = f32(8), align_items = .End},
				),
				ui.row(
					ui.text("Quick picks:", st = ui.Style{font_size = 11.5, color = p.fg_mute}),
					wa_button(cav.Button_Props{
						key      = "blocklist-chip-staffing",
						label    = "*staffing*",
						variant  = .Secondary,
						size     = .Compact,
						on_click = ui.call(on_blocklist_chip_staffing, st),
					}),
					wa_button(cav.Button_Props{
						key      = "blocklist-chip-intern",
						label    = "*intern*",
						variant  = .Secondary,
						size     = .Compact,
						on_click = ui.call(on_blocklist_chip_intern, st),
					}),
					wa_button(cav.Button_Props{
						key      = "blocklist-chip-agency",
						label    = "*agency*",
						variant  = .Secondary,
						size     = .Compact,
						on_click = ui.call(on_blocklist_chip_agency, st),
					}),
					st = ui.Style{gap = f32(6), align_items = .Center},
				),
				ui.col(..rule_nodes[:], st = ui.Style{gap = f32(4), align_items = .Stretch}),
			),
			st = ui.Style{gap = f32(10), align_items = .Stretch},
		)

	case:
		kind_opts := [10]string{"Ashby", "Greenhouse", "Lever", "SmartRecruiters", "Workable", "Recruitee", "Pinpoint", "Hacker News", "Careers URL", "RSS / Blog"}
		cur_kind := kind_opts[clamp(st.find_src_kind_idx, 0, len(kind_opts) - 1)]

		src_nodes := make([dynamic]ui.Node, 0, max(1, len(st.job_sources)), context.temp_allocator)
		if len(st.job_sources) == 0 {
			append(&src_nodes, ui.text("No tracked sources saved yet. Tracked sources are completely optional.", st = ui.Style{font_size = 12.0, color = p.fg_mute}))
		} else {
			for js in st.job_sources {
				sctx := new(Source_Row_Ctx, context.temp_allocator)
				sctx^ = Source_Row_Ctx{st = st, source_id = js.id, enabled = js.enabled}
				lbl := js.label if len(js.label) > 0 else js.slug_or_url
				src_kind_lbl := format_job_source_kind_pill(js.kind)
				append(&src_nodes, ui.row(
					cav.pill(cav.Pill_Props{label = src_kind_lbl, tone = .Neutral, compact = true}),
					ui.text(lbl, max_width = 250, overflow = .Ellipsis, st = ui.Style{font_size = 12.5, font_id = fnt_bold, color = p.fg if js.enabled else p.fg_mute}),
					ui.flex_spacer(),
					wa_button(cav.Button_Props{
						key      = fmt.tprintf("find-src-toggle-%d", js.id),
						label    = "Pause" if js.enabled else "Enable",
						variant  = .Ghost,
						size     = .Compact,
						on_click = ui.call(on_find_src_toggle_click, sctx),
					}),
					wa_button(cav.Button_Props{
						key      = fmt.tprintf("find-src-del-%d", js.id),
						label    = "Remove",
						variant  = .Ghost,
						size     = .Compact,
						on_click = ui.call(on_find_src_del_click, sctx),
					}),
					st = ui.Style{gap = f32(6), align_items = .Center},
				))
			}
		}

		tab_body = ui.col(
			cav.card(
				cav.Card_Props{key = "find-sources-add-card", tier = .Hairline, padding = 12, gap = 8},
				ui.text("Tracked Sources (Optional)", st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
				ui.row(
					ui.col(
						ui.text("Source", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg2}),
						ui.select(
							cur_kind,
							kind_opts[:],
							on_change  = ui.String_Binding{on_change = on_find_src_kind_change, user = st},
							width      = 148,
							key        = "find-src-kind-select",
							a11y_label = "Source kind",
						),
						st = ui.Style{gap = f32(3)},
					),
					ui.col(
						ui.text("Board, Term, or Link", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg2}),
						ui.input(
							st.find_src_slug_draft,
							on_change   = ui.String_Binding{on_change = on_find_src_slug_change, user = st},
							placeholder = job_source_input_placeholder(find_src_kind_from_idx(st.find_src_kind_idx)),
							width       = 170,
							height      = 32,
							key         = "find-src-slug-input",
							a11y_label  = "Source board name, query, or URL",
						),
						st = ui.Style{gap = f32(3)},
					),
					ui.col(
						ui.text("Label", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg2}),
						ui.input(
							st.find_src_label_draft,
							on_change   = ui.String_Binding{on_change = on_find_src_label_change, user = st},
							placeholder = "Optional",
							width       = 108,
							height      = 32,
							key         = "find-src-label-input",
							a11y_label  = "Source label",
						),
						st = ui.Style{gap = f32(3)},
					),
					wa_button(cav.Button_Props{
						key      = "find-src-add-btn",
						label    = "Add",
						icon     = .Plus,
						variant  = .Secondary,
						size     = .Compact,
						on_click = ui.call(on_find_src_add_click, st),
					}),
					st = ui.Style{gap = f32(6), align_items = .End},
				),
				ui.col(..src_nodes[:], st = ui.Style{gap = f32(4), align_items = .Stretch}),
			),
			ui.row(
				wa_button(cav.Button_Props{
					key      = "find-roles-run-sources-btn",
					label    = "Hunting..." if hunting_now else fmt.tprintf("Run All Saved Sources (%d)", enabled_sources),
					icon     = .Search,
					variant  = .Primary,
					size     = .Compact,
					disabled = hunting_now || enabled_sources == 0,
					on_click = ui.call(on_find_roles_run_sources_click, st),
				}),
				ui.flex_spacer(),
				st = ui.Style{align_items = .Center},
			),
			st = ui.Style{gap = f32(10), align_items = .Stretch},
		)
	}

	body_inner := ui.col(
		cav.segmented_tabs(cav.Segmented_Tabs_Props{
			key       = "find-roles-tab-seg",
			options   = tab_opts[:],
			active    = st.find_roles_tab_idx,
			on_change = ui.Int_Binding{on_change = on_find_roles_tab_seg, user = st},
			height    = 32,
			min_tab_w = 136,
			max_width = 548,
		}),
		tab_body,
		st = ui.Style{gap = f32(12), padding_right = f32(8), align_items = .Stretch},
	)

	fb_h := fc.window_size.y if (fc != nil && fc.window_size.y > 0) else f32(900)
	scroll_h := clamp(fb_h - 240, f32(300), f32(520))
	body := ui.scroll(body_inner, size = {556, scroll_h}, key = "find-roles-modal-scroll")

	return cav.modal_sheet(
		st.find_roles_modal_open,
		"Search for Roles",
		body,
		footer = ui.row(
			ui.flex_spacer(),
			wa_button(cav.Button_Props{
				key      = "find-roles-close-btn",
				label    = "Done",
				variant  = .Secondary,
				size     = .Compact,
				on_click = ui.call(on_close_find_roles_modal, st),
			}),
		),
		on_dismiss          = ui.call(on_close_find_roles_modal, st),
		width               = 608,
		key                 = "find-roles-modal",
		dismiss_on_backdrop = !(st.toast_visible && st.undo.active),
	)
}
