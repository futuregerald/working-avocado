package wa_ui

import "core:fmt"
import "core:os"
import "core:strings"
import cav "jatelo:cavendish"
import "jatelo:db"
import "jatelo:render"
import "jatelo:scene"
import "jatelo:ui"
import "../ai"
import "../model"
import "../sec"
import store "../store"
import "../sys"
import "../voice"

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
				ui.text("Set up your job-search desk", st = ui.Style{font_size = ty.screen_title, font_id = fnt_bold, color = p.fg}),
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
			wa_button(cav.Button_Props{
				key      = "onboard-create-btn",
				label    = "Create Workspace",
				icon     = .Check,
				variant  = .Primary,
				size     = .Default,
				on_click = ui.call(on_onboard_create, st),
			}),
			wa_button(cav.Button_Props{
				key      = "onboard-demo-btn",
				label    = "Try sample roles",
				icon     = .Sparkles,
				variant  = .Secondary,
				size     = .Default,
				on_click = ui.call(on_onboard_demo, st),
			}),
			st = ui.Style{gap = f32(10), align_items = .Center},
		),
		ui.text("Everything stays in a private local vault on this device. AI learning toggles start OFF by default.", wrap = true, st = ui.Style{font_size = 11.5, color = p.fg_mute}),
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
	app_state_jump_to_role(c.st, c.role_id, .Workbench, c.tab)
}

@(private="file")
on_resumes_add_first_role :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_open_add_role_modal(st)
}

@(private="file")
on_offers_browse_roles :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.view = .Workbench
	app_state_recompute_visible_roles(st)
}

build_resumes_view :: proc(st: ^App_State, avail_w: f32 = 0) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	ty := th.typography
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)

	prof, has_prof := active_profile(st)
	heading := fmt.tprintf("%s's Resumes & Letters", prof.first_name if has_prof else "Your")

	win_w := fc.window_size.x if (fc != nil && fc.window_size.x > 0) else f32(1440)
	eff_w := avail_w if avail_w > 0 else (win_w - 226)
	card_w := max(f32(280), min(f32(776), eff_w - 52))
	master_card := build_resume_editor_card(st, card_w)
	base_cl_card := build_base_cover_letter_card(st, card_w)

	role_cards := make([dynamic]ui.Node, 0, len(st.roles), context.temp_allocator)
	for role in st.roles {
		jctx := new(Jump_Role_Tab_Ctx, context.temp_allocator)
		jctx^ = Jump_Role_Tab_Ctx{st = st, role_id = role.id, tab = .Resume_Letter}
		has_cl := st.cover_letter_role_ids[role.id]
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

	if len(role_cards) == 0 {
		append(&role_cards, cav.empty_state(cav.Empty_State_Props{
			key           = "resumes-letters-empty",
			glyph         = avocado_resting(38),
			title         = "No tailored cover letters yet",
			body          = "Add a role to draft and store role-specific cover letters alongside your base documents.",
			primary_label = "Add your first role",
			on_primary    = ui.call(on_resumes_add_first_role, st),
		}))
	}

	content := ui.col(
		ui.text(heading, st = ui.Style{font_size = ty.screen_title, font_id = fnt_bold, color = p.fg}),
		master_card,
		base_cl_card,
		ui.text("TAILORED COVER LETTERS", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute, padding_top = f32(6)}),
		ui.col(..role_cards[:], st = ui.Style{gap = f32(8), align_items = .Stretch}),
		st = ui.Style{gap = f32(12), padding = f32(22), max_width = f32(820), align_items = .Stretch},
	)
	return ui.box(ui.scroll(content, key = "resumes-view-scroll", st = ui.Style{flex = f32(1)}), st = ui.Style{flex = f32(1), background = p.bg, align_items = .Stretch})
}

@(private="file")
format_delta_vs_floor :: proc(annual_total: i64, floor_usd: i64) -> (string, cav.Pill_Tone) {
	diff := annual_total - floor_usd
	if diff == 0 {
		return "Meets target floor", .Neutral
	}
	abs_d := diff if diff >= 0 else -diff
	k := (abs_d + 500) / 1000
	if diff > 0 {
		if k > 0 {
			return fmt.tprintf("+$%dk vs. target", k), .Green
		}
		return fmt.tprintf("+%s vs. target", model.format_usd(abs_d)), .Green
	}
	if k > 0 {
		return fmt.tprintf("-$%dk vs. target", k), .Coral
	}
	return fmt.tprintf("-%s vs. target", model.format_usd(abs_d)), .Coral
}

@(private="file")
build_offer_cutting_board :: proc(st: ^App_State) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)
	fnt_semi := cav.resolve_font_semibold(r, th.fonts)

	prof, has_prof := active_profile(st)
	floor_usd, has_floor := model.parse_target_floor_usd(prof.target_min_comp if has_prof else "")
	win_w := fc.window_size.x if (fc != nil && fc.window_size.x > 0) else f32(1440)
	avail_w := max(f32(480), min(f32(1016), win_w - 280))
	label_w: f32 = 178 if win_w < 1160 else 204
	n_offers := len(st.offer_summaries)
	col_w := clamp((avail_w - label_w - 24) / f32(max(1, n_offers)), f32(168), f32(236))
	needs_hscroll := label_w + col_w * f32(n_offers) > avail_w - 20

	hdr_cells := make([dynamic]ui.Node, 0, n_offers + 1, context.temp_allocator)
	append(&hdr_cells, ui.box(
		ui.text("OFFER CUTTING BOARD", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute, letter_spacing = f32(0.5)}),
		st = ui.Style{width = label_w},
	))
	for sum in st.offer_summaries {
		append(&hdr_cells, ui.box(
			ui.col(
				ui.text(sum.company, max_width = col_w - 8, overflow = .Ellipsis, st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
				ui.text(sum.title, max_width = col_w - 8, overflow = .Ellipsis, st = ui.Style{font_size = 11.5, color = p.fg2}),
				st = ui.Style{gap = f32(2), align_items = .Start},
			),
			st = ui.Style{width = col_w},
		))
	}

	make_num_row :: proc(
		label: string,
		vals: []string,
		label_w: f32,
		col_w: f32,
		p: cav.Palette,
		fnt_semi: render.Font_ID,
		fnt_val: render.Font_ID,
		bold_row: bool = false,
	) -> ui.Node {
		cells := make([dynamic]ui.Node, 0, len(vals) + 1, context.temp_allocator)
		append(&cells, ui.box(
			ui.text(label, st = ui.Style{font_size = 12.0, font_id = fnt_semi, color = p.fg if bold_row else p.fg2}),
			st = ui.Style{width = label_w},
		))
		for v in vals {
			append(&cells, ui.box(
				wa_tabular_text(v, 13.0 if bold_row else 12.5, p.fg if bold_row else p.fg2, fnt_val),
				st = ui.Style{width = col_w},
			))
		}
		return ui.row(..cells[:], st = ui.Style{gap = f32(8), padding_y = f32(5), align_items = .Center})
	}

	base_vals := make([]string, n_offers, context.temp_allocator)
	eq_vals := make([]string, n_offers, context.temp_allocator)
	bonus_vals := make([]string, n_offers, context.temp_allocator)
	yr1_vals := make([]string, n_offers, context.temp_allocator)
	ann_vals := make([]string, n_offers, context.temp_allocator)
	wm_cells := make([dynamic]ui.Node, 0, n_offers + 1, context.temp_allocator)
	append(&wm_cells, ui.box(
		ui.text("PTO / Work Mode", st = ui.Style{font_size = 12.0, font_id = fnt_semi, color = p.fg2}),
		st = ui.Style{width = label_w},
	))
	delta_cells := make([dynamic]ui.Node, 0, n_offers + 1, context.temp_allocator)
	append(&delta_cells, ui.box(
		ui.text("Vs. Target Floor", st = ui.Style{font_size = 12.0, font_id = fnt_semi, color = p.fg2}),
		st = ui.Style{width = label_w},
	))

	for sum, i in st.offer_summaries {
		off := model.Offer_Details{
			base_salary  = sum.base_salary,
			annual_bonus = sum.annual_bonus,
			sign_on      = sum.sign_on,
		}
		base_vals[i] = model.format_usd(sum.base_salary)
		bonus_vals[i] = model.format_usd(sum.annual_bonus)
		yr1_vals[i] = model.format_usd(model.offer_first_year_cash(off))
		eq_yr, has_eq := model.parse_annualized_equity_usd(sum.equity)
		eq_vals[i] = fmt.tprintf("%s/yr", model.format_usd(eq_yr)) if has_eq else ("—" if len(strings.trim_space(sum.equity)) == 0 else "Unparsed")
		ann_total := model.offer_total_annual_cash(off) + (eq_yr if has_eq else 0)
		ann_vals[i] = model.format_usd(ann_total)

		wm_lbl := model.work_mode_label(sum.work_mode)
		if len(strings.trim_space(sum.benefits)) > 0 {
			wm_lbl = fmt.tprintf("%s · %s", wm_lbl, strings.trim_space(sum.benefits))
		}
		append(&wm_cells, ui.box(
			ui.text(wm_lbl, max_width = col_w - 8, overflow = .Ellipsis, st = ui.Style{font_size = 11.5, color = p.fg2}),
			st = ui.Style{width = col_w},
		))

		if has_floor && floor_usd > 0 {
			dlbl, dtone := format_delta_vs_floor(ann_total, floor_usd)
			append(&delta_cells, ui.box(
				cav.pill(cav.Pill_Props{label = dlbl, tone = dtone, compact = true}),
				st = ui.Style{width = col_w},
			))
		} else {
			append(&delta_cells, ui.box(
				ui.text("Set min comp on Home", st = ui.Style{font_size = 11.5, color = p.fg_mute}),
				st = ui.Style{width = col_w},
			))
		}
	}

	rows := make([dynamic]ui.Node, 0, 14, context.temp_allocator)
	append(&rows, ui.row(..hdr_cells[:], st = ui.Style{gap = f32(8), padding_bottom = f32(6), align_items = .Center}))
	append(&rows, scene.rect({0, 1}, p.line))
	append(&rows, make_num_row("Base / yr", base_vals, label_w, col_w, p, fnt_semi, fnt_semi))
	append(&rows, scene.rect({0, 1}, p.line))
	append(&rows, make_num_row("Annualized Equity (÷4)", eq_vals, label_w, col_w, p, fnt_semi, fnt_semi))
	append(&rows, scene.rect({0, 1}, p.line))
	append(&rows, make_num_row("Target Bonus / yr", bonus_vals, label_w, col_w, p, fnt_semi, fnt_semi))
	append(&rows, scene.rect({0, 1}, p.line))
	append(&rows, make_num_row("Year 1 Cash (incl. sign-on)", yr1_vals, label_w, col_w, p, fnt_semi, fnt_bold, true))
	append(&rows, scene.rect({0, 1}, p.line))
	append(&rows, make_num_row("Annualized Total / yr", ann_vals, label_w, col_w, p, fnt_bold, fnt_bold, true))
	append(&rows, scene.rect({0, 1}, p.line))
	append(&rows, ui.row(..wm_cells[:], st = ui.Style{gap = f32(8), padding_y = f32(5), align_items = .Center}))
	append(&rows, scene.rect({0, 1}, p.line))
	append(&rows, ui.row(..delta_cells[:], st = ui.Style{gap = f32(8), padding_top = f32(6), align_items = .Center}))

	table_col := ui.col(..rows[:], st = ui.Style{gap = f32(2), align_items = .Stretch})
	table_body := table_col
	if needs_hscroll {
		table_w := label_w + (col_w + 8) * f32(n_offers)
		measured := scene.measure_node(fc.sctx.renderer, table_col, {table_w, 10_000})
		scroll_w := max(f32(280), avail_w - 32)
		scroll_h := max(f32(220), measured.y + 14)
		table_body = ui.scroll(table_col, horizontal = true, size = {scroll_w, scroll_h}, key = "offer-cutting-board-hscroll")
	}

	sub_copy := fmt.tprintf("Like-for-like annualized comparison against your %s target floor.", model.format_usd(floor_usd)) if (has_floor && floor_usd > 0) else "Like-for-like annualized comparison. Sign-on bonuses stay separate in Year 1 Cash."

	return cav.card(
		cav.Card_Props{key = "offer-cutting-board", tier = .Hairline, padding = 16, gap = 10},
		ui.col(
			ui.text("Offer Cutting Board", st = ui.Style{font_size = 15.0, font_id = fnt_bold, color = p.fg}),
			ui.text(sub_copy, wrap = true, st = ui.Style{font_size = 12.0, color = p.fg2}),
			st = ui.Style{gap = f32(2)},
		),
		table_body,
	)
}

build_offers_view :: proc(st: ^App_State) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	ty := th.typography
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)

	cards := make([dynamic]ui.Node, 0, len(st.offer_summaries) + 1, context.temp_allocator)
	if len(st.offer_summaries) > 0 {
		append(&cards, build_offer_cutting_board(st))
	}
	for sum in st.offer_summaries {
		jctx := new(Jump_Role_Tab_Ctx, context.temp_allocator)
		jctx^ = Jump_Role_Tab_Ctx{st = st, role_id = sum.role_id, tab = .Offer}
		card_key := fmt.tprintf("offers-card-%d", sum.role_id)
		cash := model.offer_total_annual_cash(model.Offer_Details{
			base_salary  = sum.base_salary,
			annual_bonus = sum.annual_bonus,
			sign_on      = sum.sign_on,
		})

		append(&cards, cav.card(
			cav.Card_Props{
				key         = card_key,
				tier        = .Elevated,
				selected    = sum.role_id == st.selected_role_id,
				interactive = true,
				on_click    = ui.call(on_jump_role_tab, jctx),
				padding     = 16,
				gap         = 8,
			},
			ui.row(
				avocado_ripe_hero(36),
				ui.col(
					ui.row(
						ui.text(sum.company, st = ui.Style{font_size = 16.0, font_id = fnt_bold, color = p.fg}),
						cav.sticker(cav.Sticker_Props{label = "OFFER", tone = .Yellow}),
						st = ui.Style{gap = f32(8), align_items = .Center},
					),
					ui.text(sum.title, st = ui.Style{font_size = 13.0, color = p.fg2}),
					st = ui.Style{gap = f32(2)},
				),
				ui.flex_spacer(),
				ui.col(
					wa_tabular_text(model.format_usd(cash), 18.0, p.fg, fnt_bold, .End),
					ui.text(fmt.tprintf("Vault: %d items (%d shared)", sum.vault_total, sum.vault_shared), st = ui.Style{font_size = 11.5, color = p.fg_mute}),
					st = ui.Style{gap = f32(2), align_items = .End},
				),
				st = ui.Style{gap = f32(12), align_items = .Center},
			),
		))
	}

	if len(cards) == 0 {
		append(&cards, cav.empty_state(cav.Empty_State_Props{
			key           = "offers-empty",
			glyph         = avocado_resting(42),
			title         = "No offers on the table yet",
			body          = "Open any role's Offer tab to record compensation numbers and store private offer documents.",
			primary_label = "Browse roles",
			on_primary    = ui.call(on_offers_browse_roles, st),
		}))
	}

	content := ui.col(
		ui.text("Offers & Vault Comparison", st = ui.Style{font_size = ty.screen_title, font_id = fnt_bold, color = p.fg}),
		ui.col(..cards[:], st = ui.Style{gap = f32(12), align_items = .Stretch}),
		st = ui.Style{gap = f32(14), padding = f32(22), max_width = f32(1060), align_items = .Stretch},
	)
	return ui.box(ui.scroll(content, key = "offers-view-scroll", st = ui.Style{flex = f32(1)}), st = ui.Style{flex = f32(1), background = p.bg, align_items = .Stretch})
}

@(private="file")
on_close_settings :: proc(user: rawptr) {
	st := cast(^App_State)user
	close_settings_modal(st)
}

@(private="file")
on_settings_vibe_seg :: proc(idx: int, user: rawptr) {
	st := cast(^App_State)user
	st.settings.desk_vibe = .Quiet_Linen if idx == 1 else .Sunshine
	app_state_apply_theme_and_motion(st)
	app_state_persist_settings(st)
}

@(private="file")
on_toggle_under_hood :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.settings_under_hood_open = !st.settings_under_hood_open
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
on_settings_cap_60hz_sw :: proc(val: bool, user: rawptr) {
	st := cast(^App_State)user
	st.settings.cap_60hz = val
	app_state_apply_theme_and_motion(st)
	app_state_persist_settings(st)
}

@(private="file")
on_settings_vault_seg :: proc(idx: int, user: rawptr) {
	st := cast(^App_State)user
	sec.wipe_string(&st.settings_api_key_draft, st.allocator)
	set_owned_str(&st.settings.vault_mode, "1password" if idx == 1 else "keychain", st.allocator)
	app_state_refresh_saved_key_status(st)
	app_state_persist_settings(st)
}

@(private="file")
on_settings_provider_mode_seg :: proc(idx: int, user: rawptr) {
	st := cast(^App_State)user
	sec.wipe_string(&st.settings_api_key_draft, st.allocator)
	if idx == 1 {
		set_owned_str(&st.settings.provider_mode, "direct", st.allocator)
		cur_prov := app_state_active_provider(st)
		if ai.provider_is_acp(cur_prov) {
			set_owned_str(&st.settings.ai_engine, "Anthropic", st.allocator)
		}
	} else {
		set_owned_str(&st.settings.provider_mode, "acp", st.allocator)
		cur_prov := app_state_active_provider(st)
		if !ai.provider_is_acp(cur_prov) {
			set_owned_str(&st.settings.ai_engine, "Claude Code (ACP)", st.allocator)
		}
	}
	st.settings_conn_ok = nil
	set_owned_str(&st.settings_conn_status, "", st.allocator)
	app_state_reset_acp_safe(st)
	app_state_refresh_saved_key_status(st)
	app_state_persist_settings(st)
}

@(private="file")
on_settings_engine_select :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	sec.wipe_string(&st.settings_api_key_draft, st.allocator)
	set_owned_str(&st.settings.ai_engine, val, st.allocator)
	st.settings_conn_ok = nil
	set_owned_str(&st.settings_conn_status, "", st.allocator)
	app_state_reset_acp_safe(st)
	app_state_refresh_saved_key_status(st)
	app_state_persist_settings(st)
}

@(private="file")
on_settings_chat_model_select :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.settings.ai_model, model_stored_value(val), st.allocator)
	app_state_persist_settings(st)
}

@(private="file")
on_settings_chat_think_select :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.settings.ai_thinking_level, thinking_value_from_label(val), st.allocator)
	app_state_persist_settings(st)
}

@(private="file")
on_settings_search_model_select :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.settings.search_model, model_stored_value(val), st.allocator)
	app_state_persist_settings(st)
}

@(private="file")
on_settings_search_think_select :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.settings.search_thinking_level, thinking_value_from_label(val), st.allocator)
	app_state_persist_settings(st)
}

@(private="file")
on_settings_writing_model_select :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.settings.writing_model, model_stored_value(val), st.allocator)
	app_state_persist_settings(st)
}

@(private="file")
on_settings_writing_think_select :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.settings.writing_thinking_level, thinking_value_from_label(val), st.allocator)
	app_state_persist_settings(st)
}

@(private="file")
on_settings_api_key_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	sec.wipe_string(&st.settings_api_key_draft, st.allocator)
	if len(val) > 0 {
		st.settings_api_key_draft = strings.clone(val, st.allocator)
	}
}

@(private="file")
on_settings_save_key :: proc(user: rawptr) {
	st := cast(^App_State)user
	ok, msg := app_state_save_api_key(st)
	show_toast(st, msg, "", .Success if ok else .Warning)
}

@(private="file")
on_settings_clear_key :: proc(user: rawptr) {
	st := cast(^App_State)user
	ok, msg := app_state_clear_api_key(st)
	if !ok || !st.undo.active {
		show_toast(st, msg, "", .Info if ok else .Warning)
	}
}

@(private="file")
on_settings_op_ref_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.settings.op_secret_ref, val, st.allocator)
	trimmed := strings.trim_space(val)
	if len(trimmed) == 0 {
		app_state_persist_settings(st)
		return
	}
	if _, perr := sec.parse_op_uri(trimmed, context.temp_allocator); perr == .None {
		app_state_persist_settings(st)
	}
}

@(private="file")
on_settings_acp_cmd_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.settings.custom_acp_cmd, val, st.allocator)
	st.acp_reset_pending = true
	app_state_persist_settings(st)
}

@(private="file")
on_settings_base_url_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.settings.custom_base_url, val, st.allocator)
	app_state_persist_settings(st)
}

@(private="file")
on_settings_loopback_sw :: proc(val: bool, user: rawptr) {
	st := cast(^App_State)user
	st.settings.allow_local_endpoint = val
	app_state_persist_settings(st)
}

@(private="file")
on_settings_test_conn :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_test_ai_connection(st)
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

@(private="file")
on_settings_manage_sources :: proc(user: rawptr) {
	st := cast(^App_State)user
	close_settings_modal(st)
	app_state_open_find_roles_modal(st, 0)
}

@(private="file")
on_settings_import_spreadsheet :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	if !pok { return }
	_ = sys.pick_file_for_slot(st.plat, &st.file_pick, .Import_Spreadsheet, prof.id, 0, "Import CSV / TSV / XLSX", "~")
}

@(private="file")
on_settings_export_csv :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	if !pok { return }
	def_name := fmt.tprintf("~/working-avocado-%s.csv", prof.slug if len(prof.slug) > 0 else "roles")
	_ = sys.save_file_for_slot(st.plat, &st.file_pick, .Export_CSV, prof.id, "Export CSV Tracker", def_name)
}

@(private="file")
on_settings_import_json :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	if !pok { return }
	_ = sys.pick_file_for_slot(st.plat, &st.file_pick, .Import_JSON, prof.id, 0, "Import Workspace JSON", "~")
}

@(private="file")
on_settings_export_json :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	if !pok { return }
	def_name := fmt.tprintf("~/working-avocado-%s.json", prof.slug if len(prof.slug) > 0 else "workspace")
	_ = sys.save_file_for_slot(st.plat, &st.file_pick, .Export_JSON, prof.id, "Export Workspace JSON", def_name)
}

@(private="file")
on_settings_backup_dir_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.settings_backup_dir_draft, val, st.allocator)
	trimmed := strings.trim_space(val)
	if len(trimmed) == 0 {
		set_owned_str(&st.settings.backup_dir, "", st.allocator)
		app_state_persist_settings(st)
		return
	}
	if resolved, ok := sys.validate_backup_folder(trimmed, context.temp_allocator); ok {
		set_owned_str(&st.settings.backup_dir, resolved, st.allocator)
		app_state_persist_settings(st)
	}
}

@(private="file")
on_settings_choose_backup_folder :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	if !pok { return }
	def_dir := st.settings.backup_dir if len(st.settings.backup_dir) > 0 else "~"
	_ = sys.pick_folder_for_slot(st.plat, &st.file_pick, .Backup_Folder, prof.id, "Choose Backup Folder", def_dir)
}

@(private="file")
on_settings_backup_pass_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	sec.wipe_string(&st.settings_backup_passphrase_draft, st.allocator)
	if len(val) > 0 {
		st.settings_backup_passphrase_draft = strings.clone(val, st.allocator)
	}
}

@(private="file")
on_settings_backup_now :: proc(user: rawptr) {
	st := cast(^App_State)user
	_ = app_state_backup_now(st)
}

@(private="file")
on_settings_restore_backup :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	if !pok { return }
	def_dir := st.settings.backup_dir if len(st.settings.backup_dir) > 0 else "~"
	_ = sys.pick_file_for_slot(st.plat, &st.file_pick, .Restore_Backup, prof.id, 0, "Restore Encrypted Backup", def_dir)
}

@(private="file")
on_settings_complete_pending_restore :: proc(user: rawptr) {
	st := cast(^App_State)user
	if len(st.pending_restore_backup_path) == 0 {
		return
	}
	target := strings.clone(st.pending_restore_backup_path, context.temp_allocator)
	_ = app_state_stage_restore_preview(st, target)
}

@(private="file")
on_settings_confirm_staged_restore :: proc(user: rawptr) {
	st := cast(^App_State)user
	_ = app_state_confirm_staged_restore(st)
}

@(private="file")
on_settings_cancel_staged_restore :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_cancel_staged_restore(st)
	show_toast(st, "Restore cancelled", "No changes were written to your workspace.", .Info)
}

@(private="file")
on_settings_enable_encryption :: proc(user: rawptr) {
	st := cast(^App_State)user
	ok, msg := app_state_ensure_db_encryption(st)
	if ok {
		show_toast(st, "Local encryption enabled", "Sensitive records are now encrypted with System Keychain.", .Success)
	} else {
		show_toast(st, "Could not enable local encryption", msg, .Warning)
	}
}

build_settings_modal :: proc(st: ^App_State) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	fnt_bold := cav.resolve_font_bold(fc.sctx.renderer, th.fonts)

	vibe_opts := [2]cav.Segmented_Tab_Option{{label = "Sunshine Desk"}, {label = "Quiet Linen"}}
	theme_opts := [2]cav.Segmented_Tab_Option{{label = "Light"}, {label = "Dark"}}
	vault_opts := [2]cav.Segmented_Tab_Option{{label = "System Keychain"}, {label = "1Password (op://)"}}
	mode_opts := [2]cav.Segmented_Tab_Option{{label = "ACP Agent"}, {label = "Direct API"}}
	acp_opts := [3]string{"Claude Code (ACP)", "Antigravity (ACP)", "Custom ACP"}
	direct_opts := [3]string{"Anthropic", "OpenAI / Local", "Google Gemini"}

	active_prov := app_state_active_provider(st)
	is_direct := !ai.provider_is_acp(active_prov)
	cur_engine := ai.provider_display_name(active_prov)
	engine_opts := direct_opts[:] if is_direct else acp_opts[:]
	field_w := f32(500)

	is_db_enc := store.is_encrypted(st.db_store)
	enc_label := "Encrypted (System Keychain)" if is_db_enc else "On-demand (locks when you save a secret)"
	enc_tone := cav.Pill_Tone.Green if is_db_enc else cav.Pill_Tone.Neutral

	priv_rows := make([dynamic]ui.Node, 0, 12, context.temp_allocator)
	append(&priv_rows, cav.settings_row(cav.Settings_Row_Props{
		title          = "Local Vault Encryption",
		subtitle       = "Resumes, cover letters, notes, and offer vault items stay private on this device.",
		wrap_on_narrow = true,
	}))
	if is_db_enc {
		append(&priv_rows, ui.row(
			cav.pill(cav.Pill_Props{label = enc_label, tone = enc_tone, compact = true}),
			ui.flex_spacer(),
			st = ui.Style{gap = f32(8), padding_bottom = f32(6), align_items = .Center},
		))
	} else {
		append(&priv_rows, ui.row(
			cav.pill(cav.Pill_Props{label = enc_label, tone = enc_tone, compact = true}),
			ui.flex_spacer(),
			wa_button(cav.Button_Props{
				key      = "settings-enable-encryption-btn",
				label    = "Enable Local Encryption",
				variant  = .Secondary,
				size     = .Compact,
				on_click = ui.call(on_settings_enable_encryption, st),
			}),
			st = ui.Style{gap = f32(8), padding_bottom = f32(6), align_items = .Center},
		))
	}
	append(&priv_rows, cav.settings_row(cav.Settings_Row_Props{
		title            = "Connection Mode",
		show_top_divider = true,
		wrap_on_narrow   = true,
		trailing         = cav.segmented_tabs(cav.Segmented_Tabs_Props{
			key       = "settings-provider-mode-seg",
			options   = mode_opts[:],
			active    = 1 if is_direct else 0,
			on_change = ui.Int_Binding{on_change = on_settings_provider_mode_seg, user = st},
			height    = 30,
			min_tab_w = 92,
			max_width = 216,
		}),
	}))
	append(&priv_rows, cav.settings_row(cav.Settings_Row_Props{
		title            = "AI Assistant",
		show_top_divider = true,
		wrap_on_narrow   = true,
		trailing         = ui.select(cur_engine, engine_opts, on_change = ui.String_Binding{on_change = on_settings_engine_select, user = st}, width = 196, key = "settings-engine-select", a11y_label = "AI assistant provider"),
	}))

	if is_direct && st.settings.vault_mode != "1password" {
		key_status_lbl := "Saved in System Keychain" if st.settings_has_saved_key else "Not set"
		key_status_tone := cav.Pill_Tone.Green if st.settings_has_saved_key else cav.Pill_Tone.Neutral
		append(&priv_rows, ui.col(
			ui.row(
				ui.text("API Key (Stored in System Keychain)", st = ui.Style{font_size = 12.0, color = p.fg2}),
				ui.flex_spacer(),
				cav.pill(cav.Pill_Props{label = key_status_lbl, tone = key_status_tone, compact = true}),
				st = ui.Style{align_items = .Center},
			),
			ui.input(
				st.settings_api_key_draft,
				on_change   = ui.String_Binding{on_change = on_settings_api_key_change, user = st},
				placeholder = "Paste API key (stored only in System Keychain)",
				password    = true,
				width       = field_w,
				height      = 32,
				key         = "settings-api-key-input",
				a11y_label  = "Provider API key",
			),
			ui.row(
				wa_button(cav.Button_Props{
					key      = "settings-save-key-btn",
					label    = "Save key",
					icon     = .Check,
					variant  = .Primary,
					size     = .Compact,
					on_click = ui.call(on_settings_save_key, st),
				}),
				wa_button(cav.Button_Props{
					key      = "settings-clear-key-btn",
					label    = "Remove",
					variant  = .Secondary,
					size     = .Compact,
					on_click = ui.call(on_settings_clear_key, st),
				}),
				st = ui.Style{gap = f32(8), align_items = .Center},
			),
			st = ui.Style{gap = f32(6), padding_top = f32(8), align_items = .Stretch},
		))
	}

	conn_children := make([dynamic]ui.Node, 0, 3, context.temp_allocator)
	append(&conn_children, wa_button(cav.Button_Props{
		key      = "settings-test-conn-btn",
		label    = "Testing..." if st.settings_conn_testing else "Test connection",
		icon     = .Check,
		variant  = .Secondary,
		size     = .Compact,
		on_click = ui.call(on_settings_test_conn, st),
	}))
	if st.settings_conn_testing {
		append(&conn_children, cav.pill(cav.Pill_Props{label = "Testing", tone = .Neutral, compact = true}))
	} else if ok_val, has_ok := st.settings_conn_ok.?; has_ok {
		append(&conn_children, cav.pill(cav.Pill_Props{
			label   = "Connected" if ok_val else "Failed",
			tone    = .Green if ok_val else .Coral,
			compact = true,
		}))
	}
	conn_block := make([dynamic]ui.Node, 0, 2, context.temp_allocator)
	append(&conn_block, ui.row(..conn_children[:], st = ui.Style{gap = f32(8), align_items = .Center}))
	if len(st.settings_conn_status) > 0 {
		detail_col := p.fg2
		if ok_val, has_ok := st.settings_conn_ok.?; has_ok && !ok_val {
			detail_col = p.coral_text
		}
		append(&conn_block, ui.text(st.settings_conn_status, wrap = true, st = ui.Style{font_size = 11.5, color = detail_col}))
	}
	append(&priv_rows, ui.col(..conn_block[:], st = ui.Style{gap = f32(6), padding_top = f32(8), width = field_w, align_items = .Stretch}))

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
	append(&priv_rows, cav.settings_row(cav.Settings_Row_Props{
		title            = "Ask Avocado Scope",
		subtitle         = ctx_line,
		show_top_divider = true,
	}))

	enabled_srcs := 0
	auto_srcs := 0
	for js in st.job_sources {
		if js.enabled { enabled_srcs += 1 }
		if js.auto_discovered { auto_srcs += 1 }
	}
	active_bl := 0
	for bl in st.blocklist_rules {
		if bl.enabled { active_bl += 1 }
	}
	disc_line := fmt.tprintf("%d active job sources (%d auto) · %d blocklist rules · taste %s", enabled_srcs, auto_srcs, active_bl, "synced" if st.has_profile_taste else "ready")
	append(&priv_rows, cav.settings_row(cav.Settings_Row_Props{
		title            = "Discovery & Taste",
		subtitle         = disc_line,
		show_top_divider = true,
		wrap_on_narrow   = true,
		trailing         = wa_button(cav.Button_Props{
			key      = "settings-manage-sources-btn",
			label    = "Manage Search, Blocklist & Sources",
			variant  = .Secondary,
			size     = .Compact,
			on_click = ui.call(on_settings_manage_sources, st),
		}),
	}))

	prof_summary := make([dynamic]string, 0, len(st.profiles), context.temp_allocator)
	for pr in st.profiles {
		append(&prof_summary, pr.display_name)
	}
	prof_list_txt := strings.join(prof_summary[:], " · ", context.temp_allocator) if len(prof_summary) > 0 else "No profiles yet"

	voice_mode_opts := [2]cav.Segmented_Tab_Option{
		{label = "Local (Private)"},
		{label = "Cloud (Opt-In)"},
	}
	voice_preset_opts := [2]cav.Segmented_Tab_Option{
		{label = "Tiny (Fast)"},
		{label = "Base (Accurate)"},
	}
	voice_cloud_opts := [2]cav.Segmented_Tab_Option{
		{label = "OpenAI Whisper"},
		{label = "Gemini Audio"},
	}
	v_data_dir := app_state_voice_data_dir(st, context.temp_allocator)
	has_vbin, has_vmodel := voice.detect_local_voice_readiness(v_data_dir, st.settings.voice_whisper_bin, st.settings.voice_model_preset)
	tiny_ready := has_vmodel && st.settings.voice_model_preset == .Tiny_En
	dl_lbl := fmt.tprintf("Downloading %d%%...", int(st.voice_model_progress * 100.0)) if st.voice_model_downloading else ("Tiny model ready" if tiny_ready else "Download Tiny Model")
	voice_ready := has_vbin && has_vmodel
	voice_pill_lbl := "Offline on this device · Ready" if voice_ready else "Offline on this device · Setup in Under the Hood"
	voice_sub := fmt.tprintf("Record short notes with %s or the mic button. Audio stays private on this device unless Cloud fallback is enabled.", sys.shortcut_mod_shift_v())

	voice_group := cav.settings_group(
		cav.Settings_Group_Props{
			eyebrow  = "Voice Notes",
			title    = "Private On-Device Dictation",
			subtitle = voice_sub,
		},
		ui.row(
			cav.pill(cav.Pill_Props{
				label   = voice_pill_lbl,
				tone    = .Green if voice_ready else .Neutral,
				compact = true,
			}),
			ui.flex_spacer(),
			st = ui.Style{padding_bottom = f32(6), align_items = .Center},
		),
		cav.settings_row(cav.Settings_Row_Props{
			title            = "Transcription Mode",
			subtitle         = "Offline dictation runs privately on this device.",
			show_top_divider = true,
			wrap_on_narrow   = true,
			trailing         = cav.segmented_tabs(cav.Segmented_Tabs_Props{
				key       = "settings-voice-mode-seg",
				options   = voice_mode_opts[:],
				active    = 1 if st.settings.voice_stt_mode == .Cloud else 0,
				on_change = ui.Int_Binding{on_change = on_voice_mode_seg, user = st},
				height    = 30,
				min_tab_w = 104,
				max_width = 248,
			}),
		}),
		cav.settings_row(cav.Settings_Row_Props{
			title            = "Allow Cloud fallback",
			subtitle         = "Off by default. Sends recorded speech only when turned on and Cloud mode is selected.",
			show_top_divider = true,
			wrap_on_narrow   = true,
			trailing         = cav.toggle_switch(cav.Switch_Props{
				key       = "settings-voice-cloud-sw",
				on        = st.settings.voice_cloud_opt_in,
				compact   = true,
				on_change = ui.Bool_Binding{on_change = on_voice_cloud_opt_in_sw, user = st},
			}),
		}),
		cav.settings_row(cav.Settings_Row_Props{
			title            = "Cloud Provider",
			subtitle         = "Uses your saved provider key.",
			show_top_divider = true,
			wrap_on_narrow   = true,
			trailing         = cav.segmented_tabs(cav.Segmented_Tabs_Props{
				key       = "settings-voice-cloud-prov-seg",
				options   = voice_cloud_opts[:],
				active    = 1 if strings.equal_fold(st.settings.voice_cloud_provider, "gemini") else 0,
				on_change = ui.Int_Binding{on_change = on_voice_cloud_prov_seg, user = st},
				height    = 30,
				min_tab_w = 104,
				max_width = 248,
			}),
		}) if st.settings.voice_cloud_opt_in else ui.box(),
	)

	chat_m_opts := model_options_for_state(st, st.settings.ai_model, context.temp_allocator)
	chat_t_opts := thinking_options_for_state(st, st.settings.ai_thinking_level, context.temp_allocator)
	search_m_opts := model_options_for_state(st, st.settings.search_model, context.temp_allocator)
	search_t_opts := thinking_options_for_state(st, st.settings.search_thinking_level, context.temp_allocator)
	write_m_opts := model_options_for_state(st, st.settings.writing_model, context.temp_allocator)
	write_t_opts := thinking_options_for_state(st, st.settings.writing_thinking_level, context.temp_allocator)

	routing_group := cav.settings_group(
		cav.Settings_Group_Props{
			eyebrow  = "Model & Thinking Routing",
			title    = "Per-Activity AI Defaults",
			subtitle = "Choose separate models and thinking budgets for chat, job search, and writing. Blank slots inherit Ask Avocado Chat.",
		},
		ui.row(
			ui.flex_spacer(),
			ui.box(
				ui.text("Model", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute}),
				st = ui.Style{width = f32(176)},
			),
			ui.box(
				ui.text("Thinking", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute}),
				st = ui.Style{width = f32(104)},
			),
			st = ui.Style{gap = f32(6), padding_top = f32(4), align_items = .Center},
		),
		cav.settings_row(cav.Settings_Row_Props{
			title          = "Ask Avocado Chat",
			wrap_on_narrow = true,
			trailing       = ui.row(
				ui.select(model_display_value(st.settings.ai_model), chat_m_opts, on_change = ui.String_Binding{on_change = on_settings_chat_model_select, user = st}, width = 176, key = "settings-chat-model-select", a11y_label = "Ask Avocado chat model"),
				ui.select(thinking_label_from_value(st.settings.ai_thinking_level), chat_t_opts, on_change = ui.String_Binding{on_change = on_settings_chat_think_select, user = st}, width = 104, key = "settings-chat-thinking-select", a11y_label = "Ask Avocado chat thinking level"),
				st = ui.Style{gap = f32(6), align_items = .Center},
			),
		}),
		cav.settings_row(cav.Settings_Row_Props{
			title            = "Job Search & Discovery",
			show_top_divider = true,
			wrap_on_narrow   = true,
			trailing         = ui.row(
				ui.select(model_display_value(st.settings.search_model), search_m_opts, on_change = ui.String_Binding{on_change = on_settings_search_model_select, user = st}, width = 176, key = "settings-search-model-select", a11y_label = "Job search model"),
				ui.select(thinking_label_from_value(st.settings.search_thinking_level), search_t_opts, on_change = ui.String_Binding{on_change = on_settings_search_think_select, user = st}, width = 104, key = "settings-search-thinking-select", a11y_label = "Job search thinking level"),
				st = ui.Style{gap = f32(6), align_items = .Center},
			),
		}),
		cav.settings_row(cav.Settings_Row_Props{
			title            = "Cover Letters & Writing",
			show_top_divider = true,
			wrap_on_narrow   = true,
			trailing         = ui.row(
				ui.select(model_display_value(st.settings.writing_model), write_m_opts, on_change = ui.String_Binding{on_change = on_settings_writing_model_select, user = st}, width = 176, key = "settings-writing-model-select", a11y_label = "Writing model"),
				ui.select(thinking_label_from_value(st.settings.writing_thinking_level), write_t_opts, on_change = ui.String_Binding{on_change = on_settings_writing_think_select, user = st}, width = 104, key = "settings-writing-thinking-select", a11y_label = "Writing thinking level"),
				st = ui.Style{gap = f32(6), align_items = .Center},
			),
		}),
	)

	under_hood_items := make([dynamic]ui.Node, 0, 14, context.temp_allocator)
	append(&under_hood_items, ui.pressable(
		ui.col(
			ui.text("UNDER THE HOOD", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute, letter_spacing = f32(0.6)}),
			ui.text("Power Controls & Technical Details", st = ui.Style{font_size = 14.0, font_id = fnt_bold, color = p.fg}),
			ui.text("1Password op://, custom ACP commands, local HTTP endpoints, voice model files, 60 Hz display cap & backup folder.", wrap = true, st = ui.Style{font_size = 11.5, color = p.fg2}),
			st = ui.Style{flex = f32(1), gap = f32(2), align_items = .Stretch},
		),
		ui.icon_view(&fc.sctx, .Chevron_Down if st.settings_under_hood_open else .Chevron_Right, size = 15, color = p.fg2),
		on_click       = ui.call(on_toggle_under_hood, st),
		direction      = .Row,
		st             = ui.Style{padding = f32(6), gap = f32(8), border_radius = f32(8), align_items = .Center},
		hover_style    = ui.Style{background = p.bg_subtle},
		a11y_role      = .Button,
		a11y_label     = "Toggle Under the Hood settings",
		key            = "settings-under-the-hood-hdr",
		burst_on_click = true,
	))

	if st.settings_under_hood_open {
		append(&under_hood_items, scene.rect({0, 1}, p.line))
		append(&under_hood_items, cav.settings_row(cav.Settings_Row_Props{
			title          = "Credential Vault",
			subtitle       = "Choose System Keychain or 1Password (op://) secret references.",
			wrap_on_narrow = true,
			trailing       = cav.segmented_tabs(cav.Segmented_Tabs_Props{
				key       = "settings-vault-seg",
				options   = vault_opts[:],
				active    = 1 if st.settings.vault_mode == "1password" else 0,
				on_change = ui.Int_Binding{on_change = on_settings_vault_seg, user = st},
				height    = 30,
				min_tab_w = 104,
				max_width = 248,
			}),
		}))

		if is_direct && st.settings.vault_mode == "1password" {
			op_ref_trimmed := strings.trim_space(st.settings.op_secret_ref)
			op_badge_lbl := "Not set"
			op_badge_tone := cav.Pill_Tone.Neutral
			if len(op_ref_trimmed) > 0 {
				_, perr := sec.parse_op_uri(op_ref_trimmed, context.temp_allocator)
				if perr == .None {
					op_badge_lbl = "Valid op:// ref"
					op_badge_tone = .Green
				} else {
					op_badge_lbl = "Invalid op:// format"
					op_badge_tone = .Coral
				}
			}
			append(&under_hood_items, ui.col(
				ui.row(
					ui.text("1Password Secret Reference", st = ui.Style{font_size = 12.0, color = p.fg2}),
					ui.flex_spacer(),
					cav.pill(cav.Pill_Props{label = op_badge_lbl, tone = op_badge_tone, compact = true}),
					st = ui.Style{align_items = .Center},
				),
				ui.input(
					st.settings.op_secret_ref,
					on_change   = ui.String_Binding{on_change = on_settings_op_ref_change, user = st},
					placeholder = "op://Vault/Item/field",
					width       = field_w,
					height      = 32,
					key         = "settings-op-ref-input",
					a11y_label  = "1Password secret reference",
				),
				st = ui.Style{gap = f32(6), padding_top = f32(6), align_items = .Stretch},
			))
		}

		if !is_direct && active_prov == .ACP_Custom {
			append(&under_hood_items, ui.col(
				ui.text("Custom ACP Command (stdio)", st = ui.Style{font_size = 12.0, color = p.fg2}),
				ui.input(
					st.settings.custom_acp_cmd,
					on_change   = ui.String_Binding{on_change = on_settings_acp_cmd_change, user = st},
					placeholder = "e.g. my-acp-agent --stdio",
					width       = field_w,
					height      = 32,
					key         = "settings-acp-cmd-input",
					a11y_label  = "Custom ACP command",
				),
				st = ui.Style{gap = f32(6), padding_top = f32(6), align_items = .Stretch},
			))
		}

		if is_direct && active_prov == .Direct_OpenAI {
			append(&under_hood_items, ui.col(
				ui.text("Custom Base URL (Optional)", st = ui.Style{font_size = 12.0, color = p.fg2}),
				ui.input(
					st.settings.custom_base_url,
					on_change   = ui.String_Binding{on_change = on_settings_base_url_change, user = st},
					placeholder = "https://api.openai.com/v1 or http://127.0.0.1:11434/v1",
					width       = field_w,
					height      = 32,
					key         = "settings-base-url-input",
					a11y_label  = "Custom API base URL",
				),
				st = ui.Style{gap = f32(6), padding_top = f32(6), align_items = .Stretch},
			))
			append(&under_hood_items, cav.settings_row(cav.Settings_Row_Props{
				title            = "Allow local loopback",
				subtitle         = "Permit plain HTTP strictly to 127.0.0.1, localhost, or [::1] for local models.",
				show_top_divider = true,
				wrap_on_narrow   = true,
				trailing         = cav.toggle_switch(cav.Switch_Props{
					key       = "settings-loopback-sw",
					on        = st.settings.allow_local_endpoint,
					compact   = true,
					on_change = ui.Bool_Binding{on_change = on_settings_loopback_sw, user = st},
				}),
			}))
		}

		append(&under_hood_items, cav.settings_row(cav.Settings_Row_Props{
			title            = "Local Voice Model Preset",
			subtitle         = "Tiny (~75 MiB) downloads verified by SHA-256; Base can be placed in models/.",
			show_top_divider = true,
			wrap_on_narrow   = true,
			trailing         = cav.segmented_tabs(cav.Segmented_Tabs_Props{
				key       = "settings-voice-preset-seg",
				options   = voice_preset_opts[:],
				active    = 1 if st.settings.voice_model_preset == .Base_En else 0,
				on_change = ui.Int_Binding{on_change = on_voice_preset_seg, user = st},
				height    = 30,
				min_tab_w = 104,
				max_width = 248,
			}),
		}))
		append(&under_hood_items, ui.row(
			cav.pill(cav.Pill_Props{
				label   = "whisper-cli detected" if has_vbin else "whisper-cli not found",
				tone    = .Green if has_vbin else .Neutral,
				compact = true,
			}),
			cav.pill(cav.Pill_Props{
				label   = "Model installed" if has_vmodel else "Model missing",
				tone    = .Green if has_vmodel else .Yellow,
				compact = true,
			}),
			ui.flex_spacer(),
			wa_button(cav.Button_Props{
				key      = "settings-voice-dl-btn",
				label    = dl_lbl,
				variant  = .Secondary,
				size     = .Compact,
				disabled = st.voice_model_downloading || tiny_ready,
				on_click = ui.call(on_voice_download_tiny, st),
			}),
			st = ui.Style{gap = f32(6), padding_top = f32(4), align_items = .Center},
		))
		append(&under_hood_items, cav.settings_row(cav.Settings_Row_Props{
			title            = "Cap animation rate at 60 Hz",
			subtitle         = "Save battery on high-refresh-rate displays. Off uses your monitor's native refresh rate.",
			show_top_divider = true,
			wrap_on_narrow   = true,
			trailing         = cav.toggle_switch(cav.Switch_Props{
				key       = "settings-cap-60hz-sw",
				on        = st.settings.cap_60hz,
				compact   = true,
				on_change = ui.Bool_Binding{on_change = on_settings_cap_60hz_sw, user = st},
			}),
		}))
		append(&under_hood_items, ui.col(
			ui.text("Encrypted .wabak Backup Folder", st = ui.Style{font_size = 12.0, color = p.fg2}),
			ui.row(
				ui.input(
					st.settings_backup_dir_draft,
					on_change   = ui.String_Binding{on_change = on_settings_backup_dir_change, user = st},
					placeholder = "/path/to/synced-folder/backups",
					width       = 356,
					height      = 32,
					key         = "settings-backup-dir-input",
					a11y_label  = "Encrypted backup folder path",
				),
				wa_button(cav.Button_Props{
					key      = "settings-backup-folder-btn",
					label    = "Choose folder",
					icon     = .Folder,
					variant  = .Secondary,
					size     = .Compact,
					on_click = ui.call(on_settings_choose_backup_folder, st),
				}),
				st = ui.Style{gap = f32(8), align_items = .Center},
			),
			st = ui.Style{gap = f32(6), padding_top = f32(8), align_items = .Stretch},
		))
		if len(st.pending_restore_backup_path) == 0 {
			append(&under_hood_items, ui.col(
				ui.text("Optional .wabak Backup Passphrase (blank uses System Keychain)", st = ui.Style{font_size = 12.0, color = p.fg2}),
				ui.input(
					st.settings_backup_passphrase_draft,
					on_change   = ui.String_Binding{on_change = on_settings_backup_pass_change, user = st},
					placeholder = "Optional passphrase to restore on another device",
					password    = true,
					width       = field_w,
					height      = 32,
					key         = "settings-backup-pass-input",
					a11y_label  = "Backup encryption passphrase",
				),
				st = ui.Style{gap = f32(6), padding_top = f32(6), align_items = .Stretch},
			))
		}
	}

	under_hood_card := cav.card(
		cav.Card_Props{key = "settings-under-the-hood-card", tier = .Hairline, padding = 14, gap = 8},
		..under_hood_items[:],
	)

	body_inner := ui.col(
		cav.settings_group(
			cav.Settings_Group_Props{
				eyebrow  = "Appearance & Desk Vibe",
				title    = "Desk Lighting & Look",
				subtitle = "Choose your desk palette and motion comfort. Saved locally on this device.",
			},
			cav.settings_row(cav.Settings_Row_Props{
				title          = "Desk Vibe",
				subtitle       = "Sunshine Desk brings warm daylight color; Quiet Linen stays neutral paper.",
				wrap_on_narrow = true,
				trailing       = cav.segmented_tabs(cav.Segmented_Tabs_Props{
					key       = "settings-vibe-seg",
					options   = vibe_opts[:],
					active    = 1 if st.settings.desk_vibe == .Quiet_Linen else 0,
					on_change = ui.Int_Binding{on_change = on_settings_vibe_seg, user = st},
					height    = 30,
					min_tab_w = 104,
					max_width = 236,
				}),
			}),
			cav.settings_row(cav.Settings_Row_Props{
				title            = "Theme",
				subtitle         = "Choose light or dark lighting for your desk.",
				show_top_divider = true,
				wrap_on_narrow   = true,
				trailing         = cav.segmented_tabs(cav.Segmented_Tabs_Props{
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
				subtitle         = "Turn off animations, tilted badges, and click bursts.",
				show_top_divider = true,
				wrap_on_narrow   = true,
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
				eyebrow  = "Privacy & AI Assistant",
				title    = "Private on This Device",
				subtitle = "Your notes and Offer Vault items stay off by default until you opt them in.",
			},
			..priv_rows[:],
		),
		routing_group,
		voice_group,
		cav.settings_group(
			cav.Settings_Group_Props{
				eyebrow  = "Workspaces",
				title    = "Isolated Profiles",
				subtitle = prof_list_txt,
			},
			ui.col(
				ui.row(
					ui.col(
						ui.text("Workspace Name", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg2}),
						ui.input(st.new_prof_name_draft, on_change = ui.String_Binding{on_change = on_new_prof_name_change, user = st}, placeholder = "New profile name", width = 196, height = 32, key = "settings-prof-name", a11y_label = "New workspace name"),
						st = ui.Style{gap = f32(3)},
					),
					ui.col(
						ui.text("Target Role (optional)", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg2}),
						ui.input(st.new_prof_sub_draft, on_change = ui.String_Binding{on_change = on_new_prof_sub_change, user = st}, placeholder = "Target role (optional)", width = 188, height = 32, key = "settings-prof-sub", a11y_label = "New workspace target role"),
						st = ui.Style{gap = f32(3)},
					),
					wa_button(cav.Button_Props{
						key      = "settings-add-profile-btn",
						label    = "Add",
						icon     = .Plus,
						variant  = .Primary,
						size     = .Compact,
						on_click = ui.call(on_add_profile_submit, st),
					}),
					st = ui.Style{gap = f32(6), align_items = .End},
				),
				st = ui.Style{padding_top = f32(8)},
			),
		),
		cav.settings_group(
			cav.Settings_Group_Props{
				eyebrow  = "Portability & Backups",
				title    = "Import, Export & Backups",
				subtitle = "Move spreadsheets or full workspaces in and out, or save an encrypted backup.",
			},
			ui.col(
				ui.text("Import & Export", st = ui.Style{font_size = 12.0, color = p.fg2}),
				ui.row(
					wa_button(cav.Button_Props{
						key      = "settings-import-spreadsheet-btn",
						label    = "Import CSV / XLSX",
						variant  = .Secondary,
						size     = .Compact,
						on_click = ui.call(on_settings_import_spreadsheet, st),
					}),
					wa_button(cav.Button_Props{
						key      = "settings-import-json-btn",
						label    = "Import JSON",
						variant  = .Secondary,
						size     = .Compact,
						on_click = ui.call(on_settings_import_json, st),
					}),
					st = ui.Style{gap = f32(6), align_items = .Center},
				),
				ui.row(
					wa_button(cav.Button_Props{
						key      = "settings-export-csv-btn",
						label    = "Export CSV",
						variant  = .Secondary,
						size     = .Compact,
						on_click = ui.call(on_settings_export_csv, st),
					}),
					wa_button(cav.Button_Props{
						key      = "settings-export-json-btn",
						label    = "Export JSON",
						variant  = .Secondary,
						size     = .Compact,
						on_click = ui.call(on_settings_export_json, st),
					}),
					st = ui.Style{gap = f32(6), align_items = .Center},
				),
				st = ui.Style{gap = f32(6), padding_top = f32(6), align_items = .Stretch},
			),
			ui.col(
				ui.row(
					wa_button(cav.Button_Props{
						key      = "settings-backup-now-btn",
						label    = "Backup now",
						icon     = .Check,
						variant  = .Primary,
						size     = .Compact,
						on_click = ui.call(on_settings_backup_now, st),
					}),
					wa_button(cav.Button_Props{
						key      = "settings-restore-backup-btn",
						label    = "Restore backup",
						icon     = .Folder,
						variant  = .Secondary,
						size     = .Compact,
						on_click = ui.call(on_settings_restore_backup, st),
					}),
					ui.flex_spacer(),
					cav.pill(cav.Pill_Props{
						label   = fmt.tprintf("Backed up %s", st.settings.last_backup_at) if len(st.settings.last_backup_at) > 0 else "Never backed up",
						tone    = .Green if len(st.settings.last_backup_at) > 0 else .Neutral,
						compact = true,
					}),
					st = ui.Style{gap = f32(8), align_items = .Center},
				),
				scene.col(
					ui.text(fmt.tprintf("Passphrase required for %s", os.base(st.pending_restore_backup_path)), max_width = field_w, overflow = .Ellipsis, st = ui.Style{font_size = 12.0, font_id = fnt_bold, color = p.fg}),
					ui.text("Backup Passphrase", st = ui.Style{font_size = 11.5, color = p.fg2}),
					ui.input(
						st.settings_backup_passphrase_draft,
						on_change   = ui.String_Binding{on_change = on_settings_backup_pass_change, user = st},
						placeholder = "Enter backup passphrase",
						password    = true,
						width       = max(f32(240), field_w - 20),
						height      = 32,
						key         = "settings-backup-pass-input",
						a11y_label  = "Backup encryption passphrase",
					),
					ui.row(
						wa_button(cav.Button_Props{
							key      = "settings-complete-restore-btn",
							label    = "Complete passphrase restore",
							icon     = .Check,
							variant  = .Primary,
							size     = .Compact,
							on_click = ui.call(on_settings_complete_pending_restore, st),
						}),
						wa_button(cav.Button_Props{
							key      = "settings-cancel-pending-restore-btn",
							label    = "Cancel",
							variant  = .Secondary,
							size     = .Compact,
							on_click = ui.call(on_settings_cancel_staged_restore, st),
						}),
						st = ui.Style{gap = f32(8), align_items = .Center},
					),
					spacing      = 6,
					padding      = scene.pad(10),
					bg           = p.bg_subtle,
					radius       = 10,
					border_width = 1,
					border_color = p.line,
					cross_align  = .Stretch,
				) if len(st.pending_restore_backup_path) > 0 else ui.box(),
				scene.col(
					ui.row(
						ui.text("Ready to restore backup", st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
						ui.flex_spacer(),
						cav.pill(cav.Pill_Props{label = os.base(st.pending_restore_preview.source_path), tone = .Yellow, compact = true}),
						st = ui.Style{gap = f32(8), align_items = .Center},
					),
					ui.text(
						fmt.tprintf(
							"Adds %d new %s · Keeps %d existing %s · Preserves notes (%d), offers (%d) & vault (%d)",
							st.pending_restore_preview.roles_to_add,
							"role" if st.pending_restore_preview.roles_to_add == 1 else "roles",
							st.pending_restore_preview.roles_existing,
							"role" if st.pending_restore_preview.roles_existing == 1 else "roles",
							st.pending_restore_preview.notes_count,
							st.pending_restore_preview.offers_count,
							st.pending_restore_preview.vault_count,
						),
						wrap = true,
						st   = ui.Style{font_size = 12.0, color = p.fg2},
					),
					ui.row(
						wa_button(cav.Button_Props{
							key      = "settings-confirm-restore-btn",
							label    = "Confirm restore",
							icon     = .Check,
							variant  = .Primary,
							size     = .Compact,
							on_click = ui.call(on_settings_confirm_staged_restore, st),
						}),
						wa_button(cav.Button_Props{
							key      = "settings-cancel-restore-btn",
							label    = "Cancel restore",
							variant  = .Secondary,
							size     = .Compact,
							on_click = ui.call(on_settings_cancel_staged_restore, st),
						}),
						st = ui.Style{gap = f32(8), align_items = .Center},
					),
					spacing      = 8,
					padding      = scene.pad(12),
					bg           = p.yellow_callout,
					radius       = 10,
					border_width = 1,
					border_color = p.ochre,
					cross_align  = .Stretch,
				) if st.pending_restore_preview.active else ui.box(),
				st = ui.Style{gap = f32(6), padding_top = f32(8), align_items = .Stretch},
			),
		),
		under_hood_card,
		st = ui.Style{gap = f32(12), padding_right = f32(14), align_items = .Stretch},
	)

	fb_h := fc.window_size.y if (fc != nil && fc.window_size.y > 0) else f32(900)
	scroll_h := clamp(fb_h - 240, f32(300), f32(540))
	body := ui.scroll(body_inner, size = {548, scroll_h}, key = "settings-modal-scroll")

	return cav.modal_sheet(
		st.settings_modal_open,
		"Private & Local",
		body,
		footer = ui.col(
			scene.rect({0, 1}, p.line),
			ui.row(
				ui.text(fmt.tprintf("Private local vault on this device · %s", model.app_version_display(context.temp_allocator)), st = ui.Style{font_size = 11.5, color = p.fg_mute}),
				ui.flex_spacer(),
				wa_button(cav.Button_Props{
					key      = "settings-close-btn",
					label    = "Done",
					variant  = .Primary,
					size     = .Compact,
					on_click = ui.call(on_close_settings, st),
				}),
				st = ui.Style{align_items = .Center},
			),
			st = ui.Style{gap = f32(12), align_items = .Stretch},
		),
		on_dismiss          = ui.call(on_close_settings, st),
		width               = 600,
		key                 = "settings-modal",
		dismiss_on_backdrop = !(st.toast_visible && st.undo.active),
	)
}

@(private="file")
on_voice_mode_seg :: proc(idx: int, user: rawptr) {
	st := cast(^App_State)user
	if idx == 1 && !st.settings.voice_cloud_opt_in {
		show_toast(st, "Enable Cloud STT fallback switch first", "Local speech recognition is private on this device.", .Info)
		return
	}
	st.settings.voice_stt_mode = .Cloud if idx == 1 else .Local
	app_state_persist_settings(st)
}

@(private="file")
on_voice_preset_seg :: proc(idx: int, user: rawptr) {
	st := cast(^App_State)user
	st.settings.voice_model_preset = .Base_En if idx == 1 else .Tiny_En
	app_state_persist_settings(st)
}

@(private="file")
on_voice_cloud_opt_in_sw :: proc(on: bool, user: rawptr) {
	st := cast(^App_State)user
	st.settings.voice_cloud_opt_in = on
	if !on && st.settings.voice_stt_mode == .Cloud {
		st.settings.voice_stt_mode = .Local
	}
	app_state_persist_settings(st)
}

@(private="file")
on_voice_cloud_prov_seg :: proc(idx: int, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.settings.voice_cloud_provider, "gemini" if idx == 1 else "openai", st.allocator)
	app_state_persist_settings(st)
}

@(private="file")
on_voice_download_tiny :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_start_model_download(st)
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
		ui.text("MOVING AROUND", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute}),
		shortcut_row("Next / previous role", "J / K"),
		shortcut_row("Switch reading tabs", "1 - 5"),
		shortcut_row("List / Board view", "L / B"),
		shortcut_row("Focus queue search", "/"),
		st = ui.Style{flex = f32(1), gap = f32(4), align_items = .Stretch},
	)

	right_col := ui.col(
		ui.text("QUICK ACTIONS", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute}),
		shortcut_row("Primary dock action", "A"),
		shortcut_row("Jump to Notes tab", "N"),
		shortcut_row("Jump to Offer tab", "O"),
		shortcut_row("Command Palette", sys.shortcut_mod_k()),
		shortcut_row("Voice dictation", sys.shortcut_mod_shift_v()),
		shortcut_row("Shortcuts / Close", "? / Esc"),
		st = ui.Style{flex = f32(1), gap = f32(4), align_items = .Stretch},
	)

	return cav.modal_sheet(
		st.shortcuts_modal_open,
		"Keyboard Shortcuts",
		ui.row(left_col, right_col, st = ui.Style{gap = f32(22), align_items = .Start}),
		footer = ui.row(
			ui.flex_spacer(),
			wa_button(cav.Button_Props{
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
	actions := make([dynamic]ui.Palette_Action, 0, 20 + len(st.roles) + len(st.profiles), context.temp_allocator)
	append(&actions, ui.Palette_Action{title = "Ask Avocado", category = "Assistant", shortcut = "", icon = .Sparkles})
	append(&actions, ui.Palette_Action{title = "Search for Roles", category = "Discovery", shortcut = "", icon = .Search})
	append(&actions, ui.Palette_Action{title = "Add or Import Role by URL", category = "Discovery", shortcut = "", icon = .Plus})
	append(&actions, ui.Palette_Action{title = "Import Spreadsheet (CSV / TSV / XLSX)", category = "Data", shortcut = "", icon = .Folder})
	append(&actions, ui.Palette_Action{title = "Switch to List View", category = "View", shortcut = "L", icon = .List})
	append(&actions, ui.Palette_Action{title = "Switch to Board View", category = "View", shortcut = "B", icon = .Columns})
	append(&actions, ui.Palette_Action{title = "Toggle Light / Dark Theme", category = "Appearance", shortcut = "", icon = .Sun})
	append(&actions, ui.Palette_Action{title = "Open Resumes & Letters", category = "View", shortcut = "", icon = .Book_Open})
	append(&actions, ui.Palette_Action{title = "Open Offers Summary", category = "View", shortcut = "", icon = .Star})
	append(&actions, ui.Palette_Action{title = "Open Private & Local Settings", category = "Settings", shortcut = "", icon = .Settings})
	append(&actions, ui.Palette_Action{title = "Show Keyboard Shortcuts", category = "Help", shortcut = "?", icon = .Command})
	append(&actions, ui.Palette_Action{title = "Add a Private Note", category = "Role", shortcut = "N", icon = .Plus})
	append(&actions, ui.Palette_Action{title = "Jump to Offer & Vault", category = "Role", shortcut = "O", icon = .Star})
	append(&actions, ui.Palette_Action{title = "View market trends & stale links", category = "Insights", shortcut = "", icon = .Sliders})
	append(&actions, ui.Palette_Action{title = "Check for closed links", category = "Insights", shortcut = "", icon = .Clock})
	append(&actions, ui.Palette_Action{title = "Export CSV tracker", category = "Data", shortcut = "", icon = .Copy})
	append(&actions, ui.Palette_Action{title = "Backup workspace now", category = "Backup", shortcut = "", icon = .Check})
	append(&actions, ui.Palette_Action{title = "Restore encrypted backup", category = "Backup", shortcut = "", icon = .Folder})
	append(&actions, ui.Palette_Action{title = "Manage scheduled hunts", category = "Discovery", shortcut = "", icon = .Clock})
	append(&actions, ui.Palette_Action{title = "Go to Home", category = "View", shortcut = "", icon = .Grid})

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
			st.ask_drawer_open = true
			close_settings_modal(st)
		case 1:
			app_state_open_find_roles_modal(st, 0)
		case 2:
			app_state_open_add_role_modal(st)
		case 3:
			if prof, pok := active_profile(st); pok {
				_ = sys.pick_file_for_slot(st.plat, &st.file_pick, .Import_Spreadsheet, prof.id, 0, "Import CSV / TSV / XLSX", "~")
			}
		case 4:
			st.view = .Workbench
			app_state_recompute_visible_roles(st)
		case 5:
			st.view = .Kanban
			app_state_recompute_visible_roles(st)
		case 6:
			st.settings.dark_theme = !st.settings.dark_theme
			app_state_apply_theme_and_motion(st)
			app_state_persist_settings(st)
		case 7:
			st.view = .Resumes
		case 8:
			st.view = .Offers
		case 9:
			st.settings_modal_open = true
			st.ask_drawer_open = false
			st.add_role_modal_open = false
			st.find_roles_modal_open = false
			set_owned_str(&st.settings_backup_dir_draft, st.settings.backup_dir, st.allocator)
			app_state_refresh_saved_key_status(st)
		case 10:
			close_settings_modal(st)
			st.shortcuts_modal_open = true
		case 11:
			st.view = .Workbench
			st.detail_tab = .Notes
		case 12:
			st.view = .Workbench
			st.detail_tab = .Offer
		case 13:
			st.view = .Trends
		case 14:
			st.view = .Trends
			app_state_start_stale_audit(st)
		case 15:
			if prof, pok := active_profile(st); pok {
				def_name := fmt.tprintf("~/working-avocado-%s.csv", prof.slug if len(prof.slug) > 0 else "roles")
				_ = sys.save_file_for_slot(st.plat, &st.file_pick, .Export_CSV, prof.id, "Export CSV Tracker", def_name)
			}
		case 16:
			if len(strings.trim_space(st.settings.backup_dir)) == 0 {
				st.settings_modal_open = true
				st.ask_drawer_open = false
				st.shortcuts_modal_open = false
				st.add_role_modal_open = false
				st.find_roles_modal_open = false
				set_owned_str(&st.settings_backup_dir_draft, st.settings.backup_dir, st.allocator)
				app_state_refresh_saved_key_status(st)
				show_toast(st, "Choose a backup folder first", "Set your local backup folder in Private & Local.", .Info)
			} else {
				_ = app_state_backup_now(st)
			}
		case 17:
			if prof, pok := active_profile(st); pok {
				def_dir := st.settings.backup_dir if len(st.settings.backup_dir) > 0 else "~"
				_ = sys.pick_file_for_slot(st.plat, &st.file_pick, .Restore_Backup, prof.id, 0, "Restore Encrypted Backup", def_dir)
			}
		case 18:
			st.view = .Trends
		case 19:
			st.view = .Home
		case:
			if idx >= prof_start && idx < role_start {
				p_idx := idx - prof_start
				if p_idx >= 0 && p_idx < len(st.profiles) {
					app_state_select_profile(st, st.profiles[p_idx].id)
				}
			} else if idx >= role_start {
				r_idx := idx - role_start
				if r_idx >= 0 && r_idx < len(st.roles) {
					app_state_jump_to_role(st, st.roles[r_idx].id, .Workbench, .Overview)
				}
			}
		}
	} else if res.dismissed {
		st.palette_open = false
	}

	return node
}
