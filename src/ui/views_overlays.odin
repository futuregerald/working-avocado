package wa_ui

import "core:fmt"
import "core:strings"
import cav "jatelo:cavendish"
import "jatelo:db"
import "jatelo:scene"
import "jatelo:ui"
import "../model"
import store "../store"

@(private="file")
on_onboard_name_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.onboard_name_draft, val, st.allocator)
}

@(private="file")
on_onboard_sub_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.onboard_sub_draft, val, st.allocator)
}

@(private="file")
on_onboard_create :: proc(user: rawptr) {
	st := cast(^App_State)user
	if st.db_store == nil {
		return
	}
	name := strings.trim_space(st.onboard_name_draft)
	if len(name) == 0 {
		name = "My Workspace"
	}
	pid, err := store.create_profile(st.db_store, name, st.onboard_sub_draft)
	if db.error_ok(err) {
		set_owned_str(&st.onboard_name_draft, "", st.allocator)
		set_owned_str(&st.onboard_sub_draft, "", st.allocator)
		st.settings.active_profile_id = pid
		app_state_persist_settings(st)
		app_state_reload_profiles(st)
		show_toast(st, "Workspace created on this device", name, .Success)
	}
}

@(private="file")
on_onboard_demo :: proc(user: rawptr) {
	st := cast(^App_State)user
	if st.db_store == nil {
		return
	}
	if db.error_ok(store.seed_demo_profiles(st.db_store)) {
		app_state_reload_profiles(st)
		show_toast(st, "Sample workspaces loaded", "", .Success)
	}
}

build_onboarding_view :: proc(st: ^App_State) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	ty := th.typography
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)

	card := cav.card(
		cav.Card_Props{key = "onboard-card", tier = .Elevated, padding = 24, gap = 14, width = 480},
		ui.row(
			avocado_ripe_hero(44),
			ui.col(
				ui.text("Welcome to Working Avocado", st = ui.Style{font_size = ty.screen_title, font_id = fnt_bold, color = p.fg}),
				ui.text("A quiet, local-first job-search desk for any career path.", wrap = true, st = ui.Style{font_size = 13.0, color = p.fg2}),
				st = ui.Style{gap = f32(3)},
			),
			st = ui.Style{gap = f32(12), align_items = .Center},
		),
		scene.rect({0, 1}, p.line),
		ui.col(
			ui.text("Your name or workspace label", st = ui.Style{font_size = 12.0, font_id = fnt_bold, color = p.fg2}),
			ui.input(
				st.onboard_name_draft,
				on_change   = ui.String_Binding{on_change = on_onboard_name_change, user = st},
				placeholder = "e.g. Jordan Rivera",
				width       = 428,
				height      = 36,
				key         = "onboard-name-input",
				a11y_label  = "Your name",
			),
			st = ui.Style{gap = f32(4)},
		),
		ui.col(
			ui.text("Target role & pay (optional)", st = ui.Style{font_size = 12.0, font_id = fnt_bold, color = p.fg2}),
			ui.input(
				st.onboard_sub_draft,
				on_change   = ui.String_Binding{on_change = on_onboard_sub_change, user = st},
				placeholder = "e.g. Product Designer · Remote · $160k+",
				width       = 428,
				height      = 36,
				key         = "onboard-sub-input",
				a11y_label  = "Target role and pay",
			),
			st = ui.Style{gap = f32(4)},
		),
		ui.row(
			cav.button(cav.Button_Props{
				key      = "onboard-create-btn",
				label    = "Create Workspace",
				icon     = .Check,
				variant  = .Primary,
				size     = .Default,
				on_click = ui.call(on_onboard_create, st),
			}),
			cav.button(cav.Button_Props{
				key      = "onboard-demo-btn",
				label    = "Try sample roles",
				icon     = .Sparkles,
				variant  = .Secondary,
				size     = .Default,
				on_click = ui.call(on_onboard_demo, st),
			}),
			st = ui.Style{gap = f32(10), align_items = .Center},
		),
		ui.text("Everything stays private in a local database on this device. AI learning toggles start OFF by default.", wrap = true, st = ui.Style{font_size = 11.5, color = p.fg_mute}),
	)

	return ui.col(
		ui.flex_spacer(),
		ui.row(ui.flex_spacer(), card, ui.flex_spacer()),
		ui.flex_spacer(),
		st = ui.Style{flex = f32(1), background = p.bg, padding = f32(24), align_items = .Stretch},
	)
}

@(private="file")
Jump_Role_Tab_Ctx :: struct {
	st:      ^App_State,
	role_id: i64,
	tab:     Detail_Tab,
}

@(private="file")
on_jump_role_tab :: proc(user: rawptr) {
	c := cast(^Jump_Role_Tab_Ctx)user
	app_state_select_role(c.st, c.role_id)
	c.st.view = .Workbench
	c.st.detail_tab = c.tab
	app_state_recompute_visible_roles(c.st)
}

build_resumes_view :: proc(st: ^App_State) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	ty := th.typography
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)

	prof, has_prof := active_profile(st)
	heading := fmt.tprintf("%s's Resumes & Letters", prof.first_name if has_prof else "Your")

	master_card := cav.card(
		cav.Card_Props{key = "resumes-master-card", tier = .Hairline, padding = 16, gap = 8},
		ui.row(
			ui.text("Primary Resume", st = ui.Style{font_size = 15.0, font_id = fnt_bold, color = p.fg}),
			ui.flex_spacer(),
			cav.pill(cav.Pill_Props{
				label   = "Paste Text" if st.primary_resume.mode == .Paste else "Local File",
				tone    = .Yellow,
				compact = true,
			}),
			st = ui.Style{align_items = .Center},
		),
		ui.text(st.primary_resume.file_path if len(st.primary_resume.file_path) > 0 else "No file attached yet", st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg2}),
		ui.text(st.primary_resume.body_text if len(st.primary_resume.body_text) > 0 else "Open any role's Resume & Letter tab to attach a file or paste resume text.", wrap = true, st = ui.Style{font_size = 12.5, color = p.fg_mute}),
	)

	role_cards := make([dynamic]ui.Node, 0, len(st.roles), context.temp_allocator)
	for role in st.roles {
		jctx := new(Jump_Role_Tab_Ctx, context.temp_allocator)
		jctx^ = Jump_Role_Tab_Ctx{st = st, role_id = role.id, tab = .Resume_Letter}
		has_cl := false
		if st.db_store != nil && has_prof {
			cl, found, cerr := store.get_cover_letter(st.db_store, prof.id, role.id, context.temp_allocator)
			if db.error_ok(cerr) && found && len(cl.body) > 0 {
				has_cl = true
			}
		}
		card_key := fmt.tprintf("resumes-role-%d", role.id)
		append(&role_cards, cav.card(
			cav.Card_Props{
				key         = card_key,
				tier        = .Hairline,
				interactive = true,
				on_click    = ui.call(on_jump_role_tab, jctx),
				padding     = 13,
				gap         = 5,
			},
			ui.row(
				ui.text(role.company, st = ui.Style{font_size = 13.5, font_id = fnt_bold, color = p.fg}),
				ui.flex_spacer(),
				cav.pill(cav.Pill_Props{
					label   = "Letter ready" if has_cl else "No letter yet",
					tone    = .Green if has_cl else .Neutral,
					compact = true,
				}),
				st = ui.Style{align_items = .Center},
			),
			ui.text(role.title, st = ui.Style{font_size = 13.0, color = p.fg2}),
		))
	}

	content := ui.col(
		ui.text(heading, st = ui.Style{font_size = ty.screen_title, font_id = fnt_bold, color = p.fg}),
		master_card,
		ui.text("TAILORED COVER LETTERS", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute, padding_top = f32(6)}),
		ui.col(..role_cards[:], st = ui.Style{gap = f32(8), align_items = .Stretch}),
		st = ui.Style{gap = f32(12), padding = f32(22), max_width = f32(820), align_items = .Stretch},
	)
	return ui.box(ui.scroll(content, key = "resumes-view-scroll", st = ui.Style{flex = f32(1)}), st = ui.Style{flex = f32(1), background = p.bg, align_items = .Stretch})
}

build_offers_view :: proc(st: ^App_State) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	ty := th.typography
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)

	prof, has_prof := active_profile(st)
	cards := make([dynamic]ui.Node, 0, len(st.roles), context.temp_allocator)

	for role in st.roles {
		if !has_prof || st.db_store == nil {
			continue
		}
		off, has_off, oerr := store.get_offer(st.db_store, prof.id, role.id, context.temp_allocator)
		if !db.error_ok(oerr) {
			continue
		}
		if !has_off && role.stage != .Offer {
			continue
		}
		vaults, verr := store.list_vault_items(st.db_store, prof.id, role.id, context.temp_allocator)
		shared := 0
		if db.error_ok(verr) {
			for v in vaults {
				if v.ai_learn {
					shared += 1
				}
			}
		}

		jctx := new(Jump_Role_Tab_Ctx, context.temp_allocator)
		jctx^ = Jump_Role_Tab_Ctx{st = st, role_id = role.id, tab = .Offer}
		card_key := fmt.tprintf("offers-card-%d", role.id)

		append(&cards, cav.card(
			cav.Card_Props{
				key         = card_key,
				tier        = .Elevated,
				selected    = true,
				interactive = true,
				on_click    = ui.call(on_jump_role_tab, jctx),
				padding     = 16,
				gap         = 8,
			},
			ui.row(
				avocado_ripe_hero(36),
				ui.col(
					ui.row(
						ui.text(role.company, st = ui.Style{font_size = 16.0, font_id = fnt_bold, color = p.fg}),
						cav.sticker(cav.Sticker_Props{label = "OFFER", tone = .Coral}),
						st = ui.Style{gap = f32(8), align_items = .Center},
					),
					ui.text(role.title, st = ui.Style{font_size = 13.0, color = p.fg2}),
					st = ui.Style{gap = f32(2)},
				),
				ui.flex_spacer(),
				ui.col(
					ui.text(model.format_usd(model.offer_total_annual_cash(off)), st = ui.Style{font_size = 18.0, font_id = fnt_bold, color = p.fg}),
					ui.text(fmt.tprintf("Vault: %d items (%d shared)", len(vaults), shared), st = ui.Style{font_size = 11.5, color = p.fg_mute}),
					st = ui.Style{gap = f32(2), align_items = .End},
				),
				st = ui.Style{gap = f32(12), align_items = .Center},
			),
		))
	}

	if len(cards) == 0 {
		append(&cards, cav.empty_state(cav.Empty_State_Props{
			key   = "offers-empty",
			glyph = avocado_resting(42),
			title = "No offers on the table yet",
			body  = "Open any role's Offer tab to record compensation numbers and store private offer documents.",
		}))
	}

	content := ui.col(
		ui.text("Offers & Vault Comparison", st = ui.Style{font_size = ty.screen_title, font_id = fnt_bold, color = p.fg}),
		ui.col(..cards[:], st = ui.Style{gap = f32(12), align_items = .Stretch}),
		st = ui.Style{gap = f32(14), padding = f32(22), max_width = f32(820), align_items = .Stretch},
	)
	return ui.box(ui.scroll(content, key = "offers-view-scroll", st = ui.Style{flex = f32(1)}), st = ui.Style{flex = f32(1), background = p.bg, align_items = .Stretch})
}

@(private="file")
on_close_settings :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.settings_modal_open = false
}

@(private="file")
on_settings_theme_seg :: proc(idx: int, user: rawptr) {
	st := cast(^App_State)user
	st.settings.dark_theme = idx == 1
	app_state_apply_theme_and_motion(st)
	app_state_persist_settings(st)
}

@(private="file")
on_settings_reduced_sw :: proc(val: bool, user: rawptr) {
	st := cast(^App_State)user
	st.settings.reduced_motion = val
	app_state_apply_theme_and_motion(st)
	app_state_persist_settings(st)
}

@(private="file")
on_settings_vault_seg :: proc(idx: int, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.settings.vault_mode, "1password" if idx == 1 else "keychain", st.allocator)
	app_state_persist_settings(st)
}

@(private="file")
on_settings_engine_select :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.settings.ai_engine, val, st.allocator)
	app_state_persist_settings(st)
}

@(private="file")
on_new_prof_name_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.new_prof_name_draft, val, st.allocator)
}

@(private="file")
on_new_prof_sub_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.new_prof_sub_draft, val, st.allocator)
}

@(private="file")
on_add_profile_submit :: proc(user: rawptr) {
	st := cast(^App_State)user
	if st.db_store == nil {
		return
	}
	name := strings.trim_space(st.new_prof_name_draft)
	if len(name) == 0 {
		return
	}
	pid, err := store.create_profile(st.db_store, name, st.new_prof_sub_draft)
	if db.error_ok(err) {
		set_owned_str(&st.new_prof_name_draft, "", st.allocator)
		set_owned_str(&st.new_prof_sub_draft, "", st.allocator)
		app_state_reload_profiles(st)
		app_state_select_profile(st, pid)
		show_toast(st, "Added isolated workspace", name, .Success)
	}
}

build_settings_modal :: proc(st: ^App_State) -> ui.Node {
	th := cav.use_theme()
	p := th.palette

	theme_opts := [2]cav.Segmented_Tab_Option{{label = "Light"}, {label = "Dark"}}
	vault_opts := [2]cav.Segmented_Tab_Option{{label = "System Keychain"}, {label = "1Password (op://)"}}
	engine_opts := [5]string{"Claude Code (local)", "Antigravity (local)", "Anthropic", "OpenAI / Local", "Google Gemini"}
	cur_engine := st.settings.ai_engine if len(st.settings.ai_engine) > 0 else "Claude Code (local)"
	if cur_engine == "acp-claude" {
		cur_engine = "Claude Code (local)"
	}

	opt_in_notes := 0
	for n in st.notes {
		if n.ai_learn {
			opt_in_notes += 1
		}
	}
	opt_in_vault := 0
	for v in st.vault_items {
		if v.ai_learn {
			opt_in_vault += 1
		}
	}
	role, has_role := selected_role(st)
	ctx_line := fmt.tprintf(
		"Active role: %s · Opted-in context: %d notes, %d vault items",
		role.company if has_role else "None selected",
		opt_in_notes,
		opt_in_vault,
	)

	prof_summary := make([dynamic]string, 0, len(st.profiles), context.temp_allocator)
	for pr in st.profiles {
		append(&prof_summary, pr.display_name)
	}
	prof_list_txt := strings.join(prof_summary[:], " · ", context.temp_allocator) if len(prof_summary) > 0 else "No profiles yet"

	body_inner := ui.col(
		cav.settings_group(
			cav.Settings_Group_Props{
				eyebrow  = "Appearance & Motion",
				title    = "Desk Lighting & Accessibility",
				subtitle = "Persisted locally on this device.",
			},
			cav.settings_row(cav.Settings_Row_Props{
				title    = "Theme",
				subtitle = "Switch between Cavendish Press Light and Dark.",
				trailing = cav.segmented_tabs(cav.Segmented_Tabs_Props{
					key       = "settings-theme-seg",
					options   = theme_opts[:],
					active    = 1 if st.settings.dark_theme else 0,
					on_change = ui.Int_Binding{on_change = on_settings_theme_seg, user = st},
					height    = 30,
					min_tab_w = 64,
				}),
			}),
			cav.settings_row(cav.Settings_Row_Props{
				title            = "Reduced Motion",
				subtitle         = "Collapse transitions to 0ms, straighten stickers, and suppress radial action lines.",
				show_top_divider = true,
				trailing         = cav.toggle_switch(cav.Switch_Props{
					key       = "settings-reduced-sw",
					on        = st.settings.reduced_motion,
					compact   = true,
					on_change = ui.Bool_Binding{on_change = on_settings_reduced_sw, user = st},
				}),
			}),
		),
		cav.settings_group(
			cav.Settings_Group_Props{
				eyebrow  = "Workspaces",
				title    = "Isolated Profiles",
				subtitle = prof_list_txt,
			},
			ui.col(
				ui.row(
					ui.input(st.new_prof_name_draft, on_change = ui.String_Binding{on_change = on_new_prof_name_change, user = st}, placeholder = "New profile name", width = 180, height = 32, key = "settings-prof-name"),
					ui.input(st.new_prof_sub_draft, on_change = ui.String_Binding{on_change = on_new_prof_sub_change, user = st}, placeholder = "Target role (optional)", width = 170, height = 32, key = "settings-prof-sub"),
					cav.button(cav.Button_Props{
						key      = "settings-add-profile-btn",
						label    = "Add",
						icon     = .Plus,
						variant  = .Primary,
						size     = .Compact,
						on_click = ui.call(on_add_profile_submit, st),
					}),
					st = ui.Style{gap = f32(6), align_items = .Center},
				),
				st = ui.Style{padding_top = f32(8)},
			),
		),
		cav.settings_group(
			cav.Settings_Group_Props{
				eyebrow  = "Privacy & AI Connection",
				title    = "Private on This Device",
				subtitle = "Local 0600 SQLite vault with biometric unlock via System Keychain or 1Password (op://). Notes and Offer Vault items stay OFF by default.",
			},
			cav.settings_row(cav.Settings_Row_Props{
				title    = "Credential Vault",
				trailing = cav.segmented_tabs(cav.Segmented_Tabs_Props{
					key       = "settings-vault-seg",
					options   = vault_opts[:],
					active    = 1 if st.settings.vault_mode == "1password" else 0,
					on_change = ui.Int_Binding{on_change = on_settings_vault_seg, user = st},
					height    = 30,
					min_tab_w = 104,
					max_width = 248,
				}),
			}),
			cav.settings_row(cav.Settings_Row_Props{
				title            = "AI Engine",
				show_top_divider = true,
				trailing         = ui.select(cur_engine, engine_opts[:], on_change = ui.String_Binding{on_change = on_settings_engine_select, user = st}, width = 188, key = "settings-engine-select"),
			}),
			cav.settings_row(cav.Settings_Row_Props{
				title            = "Ask Avocado Scope",
				subtitle         = ctx_line,
				show_top_divider = true,
			}),
		),
		st = ui.Style{gap = f32(12), padding_right = f32(6), align_items = .Stretch},
	)

	body := ui.scroll(body_inner, size = {508, 430}, key = "settings-modal-scroll")

	return cav.modal_sheet(
		st.settings_modal_open,
		"Ask Avocado · Private & Local",
		body,
		footer = ui.row(
			ui.text("Local database protected on this device", st = ui.Style{font_size = 11.5, color = p.fg_mute}),
			ui.flex_spacer(),
			cav.button(cav.Button_Props{
				key      = "settings-close-btn",
				label    = "Done",
				variant  = .Primary,
				size     = .Compact,
				on_click = ui.call(on_close_settings, st),
			}),
			st = ui.Style{align_items = .Center},
		),
		on_dismiss = ui.call(on_close_settings, st),
		width      = 560,
		key        = "settings-modal",
	)
}

@(private="file")
on_close_shortcuts :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.shortcuts_modal_open = false
}

@(private="file")
shortcut_row :: proc(desc: string, keys: string) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	fnt_bold := cav.resolve_font_bold(fc.sctx.renderer, th.fonts)
	return ui.row(
		ui.text(desc, st = ui.Style{font_size = 12.5, color = p.fg2}),
		ui.flex_spacer(),
		scene.row(
			scene.text(keys, size = 11.0, color = p.fg, font = fnt_bold),
			padding      = scene.pad_xy(7, 2),
			bg           = p.bg_subtle,
			radius       = 6,
			border_width = 1,
			border_color = p.line,
			cross_align  = .Center,
		),
		st = ui.Style{align_items = .Center, padding_y = f32(3)},
	)
}

build_shortcuts_modal :: proc(st: ^App_State) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	fnt_bold := cav.resolve_font_bold(fc.sctx.renderer, th.fonts)

	left_col := ui.col(
		ui.text("MOVING AROUND", st = ui.Style{font_size = 10.5, font_id = fnt_bold, color = p.fg_mute}),
		shortcut_row("Next / previous role", "J / K"),
		shortcut_row("Switch reading tabs", "1 - 5"),
		shortcut_row("List / Board view", "L / B"),
		shortcut_row("Focus queue search", "/"),
		st = ui.Style{flex = f32(1), gap = f32(4), align_items = .Stretch},
	)

	right_col := ui.col(
		ui.text("QUICK ACTIONS", st = ui.Style{font_size = 10.5, font_id = fnt_bold, color = p.fg_mute}),
		shortcut_row("Primary dock action", "A"),
		shortcut_row("Jump to Notes tab", "N"),
		shortcut_row("Jump to Offer tab", "O"),
		shortcut_row("Command Palette", "Ctrl+K"),
		shortcut_row("Shortcuts / Close", "? / Esc"),
		st = ui.Style{flex = f32(1), gap = f32(4), align_items = .Stretch},
	)

	return cav.modal_sheet(
		st.shortcuts_modal_open,
		"Keyboard Shortcuts",
		ui.row(left_col, right_col, st = ui.Style{gap = f32(22), align_items = .Start}),
		footer = ui.row(
			ui.flex_spacer(),
			cav.button(cav.Button_Props{
				key      = "shortcuts-close-btn",
				label    = "Done",
				variant  = .Primary,
				size     = .Compact,
				on_click = ui.call(on_close_shortcuts, st),
			}),
		),
		on_dismiss = ui.call(on_close_shortcuts, st),
		width      = 560,
		key        = "shortcuts-modal",
	)
}

build_command_palette :: proc(st: ^App_State) -> ui.Node {
	actions := make([dynamic]ui.Palette_Action, 0, 16 + len(st.roles) + len(st.profiles), context.temp_allocator)
	append(&actions, ui.Palette_Action{title = "Switch to List View", category = "View", shortcut = "L", icon = .List})
	append(&actions, ui.Palette_Action{title = "Switch to Board View", category = "View", shortcut = "B", icon = .Columns})
	append(&actions, ui.Palette_Action{title = "Toggle Light / Dark Theme", category = "Appearance", shortcut = "", icon = .Sun})
	append(&actions, ui.Palette_Action{title = "Open Resumes & Letters", category = "View", shortcut = "", icon = .Book_Open})
	append(&actions, ui.Palette_Action{title = "Open Offers Summary", category = "View", shortcut = "", icon = .Star})
	append(&actions, ui.Palette_Action{title = "Open Private & Local Settings", category = "Settings", shortcut = "", icon = .Settings})
	append(&actions, ui.Palette_Action{title = "Show Keyboard Shortcuts", category = "Help", shortcut = "?", icon = .Command})
	append(&actions, ui.Palette_Action{title = "Add a Private Note", category = "Role", shortcut = "N", icon = .Plus})
	append(&actions, ui.Palette_Action{title = "Jump to Offer & Vault", category = "Role", shortcut = "O", icon = .Star})

	fixed_count := len(actions)
	prof_start := fixed_count
	if len(st.profiles) >= 2 {
		for pr in st.profiles {
			append(&actions, ui.Palette_Action{
				title    = fmt.tprintf("Switch workspace: %s", pr.display_name),
				category = "Profile",
				icon     = .Layers,
			})
		}
	}
	role_start := len(actions)
	for role in st.roles {
		append(&actions, ui.Palette_Action{
			title    = fmt.tprintf("%s - %s", role.company, role.title),
			category = model.stage_label(role.stage),
			icon     = .Search,
		})
	}

	node, res := cav.command_palette(
		st.palette_open,
		cav.drag_buf_str(&st.palette_query),
		actions[:],
		key         = "wa-cmd-palette",
		placeholder = "Jump to role, view, workspace, or action...",
	)
	if res.query_changed {
		cav.drag_buf_set(&st.palette_query, res.query)
	}
	if res.invoked {
		st.palette_open = false
		idx := res.invoked_idx
		switch idx {
		case 0:
			st.view = .Workbench
			app_state_recompute_visible_roles(st)
		case 1:
			st.view = .Kanban
			app_state_recompute_visible_roles(st)
		case 2:
			st.settings.dark_theme = !st.settings.dark_theme
			app_state_apply_theme_and_motion(st)
			app_state_persist_settings(st)
		case 3:
			st.view = .Resumes
		case 4:
			st.view = .Offers
		case 5:
			st.settings_modal_open = true
		case 6:
			st.shortcuts_modal_open = true
		case 7:
			st.view = .Workbench
			st.detail_tab = .Notes
		case 8:
			st.view = .Workbench
			st.detail_tab = .Offer
		case:
			if idx >= prof_start && idx < role_start {
				p_idx := idx - prof_start
				if p_idx >= 0 && p_idx < len(st.profiles) {
					app_state_select_profile(st, st.profiles[p_idx].id)
				}
			} else if idx >= role_start {
				r_idx := idx - role_start
				if r_idx >= 0 && r_idx < len(st.roles) {
					app_state_select_role(st, st.roles[r_idx].id)
					st.view = .Workbench
					app_state_recompute_visible_roles(st)
				}
			}
		}
	} else if res.dismissed {
		st.palette_open = false
	}

	return node
}
