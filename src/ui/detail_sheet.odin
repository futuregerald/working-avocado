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
import "../hunt"
import "../model"
import store "../store"
import "../sys"

@(private="file")
on_detail_tab_change :: proc(idx: int, user: rawptr) {
	st := cast(^App_State)user
	switch idx {
	case 0: st.detail_tab = .Overview
	case 1: st.detail_tab = .Resume_Letter
	case 2: st.detail_tab = .Prep
	case 3: st.detail_tab = .Notes
	case 4: st.detail_tab = .Offer
	}
}

@(private="file")
on_overview_mode_change :: proc(idx: int, user: rawptr) {
	st := cast(^App_State)user
	switch idx {
	case 1: st.overview_sub = .Full_JD
	case 2: st.overview_sub = .In_App_Browser
	case:   st.overview_sub = .Summary
	}
}

@(private="file")
Feedback_Click_Ctx :: struct {
	st:   ^App_State,
	kind: model.Feedback_Kind,
}

@(private="file")
on_feedback_click :: proc(user: rawptr) {
	c := cast(^Feedback_Click_Ctx)user
	prof, pok := active_profile(c.st)
	role, rok := selected_role(c.st)
	if !pok || !rok || c.st.db_store == nil {
		return
	}
	next_kind := model.Feedback_Kind.None if role.feedback == c.kind else c.kind
	if db.error_ok(store.set_role_feedback(c.st.db_store, prof.id, role.id, next_kind)) {
		app_state_recompute_taste_and_rescore(c.st)
		msg := "Noted - will prioritize similar roles" if next_kind == .Like else ("Noted - will show fewer like this" if next_kind == .Pass else "Feedback cleared")
		show_toast(c.st, msg, "", .Info)
	}
}

@(private="file")
on_refresh_jd_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_refresh_selected_jd(st)
}

@(private="file")
on_browser_back :: proc(user: rawptr) {
	st := cast(^App_State)user
	if st != nil && st.webview.go_back != nil {
		st.webview.go_back(st.webview.user)
	}
}

@(private="file")
on_browser_forward :: proc(user: rawptr) {
	st := cast(^App_State)user
	if st != nil && st.webview.go_forward != nil {
		st.webview.go_forward(st.webview.user)
	}
}

@(private="file")
on_browser_reload :: proc(user: rawptr) {
	st := cast(^App_State)user
	if st != nil && st.webview.reload != nil {
		st.webview.reload(st.webview.user)
	}
}

@(private="file")
on_popout_browser :: proc(user: rawptr) {
	st := cast(^App_State)user
	role, rok := selected_role(st)
	if !rok {
		return
	}
	if st.plat.open_url != nil && len(role.apply_url) > 0 {
		_ = st.plat.open_url(st.plat.user, role.apply_url)
		show_toast(st, fmt.tprintf("Opened %s in browser", role.company), "", .Success)
	}
}

@(private="package")
on_mark_applied :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	role, rok := selected_role(st)
	if !pok || !rok || st.db_store == nil || role.stage != .Up_Next {
		return
	}
	rid := role.id
	comp := strings.clone(role.company, context.temp_allocator)
	if db.error_ok(store.update_role_stage(st.db_store, prof.id, rid, .Applied, "Applied via portal")) {
		app_state_clear_apply_checkin_for_role(st, rid)
		app_state_reload_roles(st)
		show_toast(st, fmt.tprintf("Sent to %s. Closing 14 tabs in spirit.", comp), "", .Success)
	}
}

@(private="file")
on_checkin_mark_applied :: proc(user: rawptr) {
	on_mark_applied(user)
}

@(private="file")
on_checkin_dismiss :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_clear_apply_checkin_for_role(st, 0)
}

@(private="file")
on_detail_empty_search :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_open_find_roles_modal(st, 0)
}

compute_role_readiness :: proc(st: ^App_State, role: ^model.Role) -> [5]bool {
	if st == nil || role == nil {
		return {}
	}
	has_jd := len(strings.trim_space(role.full_jd_mandate)) > 0 ||
		len(strings.trim_space(role.full_jd_responsibilities)) > 0 ||
		len(strings.trim_space(role.full_jd_requirements)) > 0
	has_resume := st.has_primary_resume && (len(strings.trim_space(st.primary_resume.file_path)) > 0 || len(strings.trim_space(st.primary_resume.body_text)) > 0)
	has_letter := st.has_cover_letter && (st.cover_letter.saved || len(strings.trim_space(st.cover_letter.file_path)) > 0 || len(strings.trim_space(st.cover_letter.body)) > 0)
	q_total := 0
	q_done := 0
	for item in st.prep_items {
		if item.kind == .Question {
			q_total += 1
			if item.done {
				q_done += 1
			}
		}
	}
	prep_ready := q_total > 0 && q_done == q_total
	applied := role.stage != .Up_Next
	return [5]bool{has_jd, has_resume, has_letter, prep_ready, applied}
}

@(private="file")
build_role_readiness_strip :: proc(st: ^App_State, role: ^model.Role) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	fnt_bold := cav.resolve_font_bold(fc.sctx.renderer, th.fonts)

	steps := compute_role_readiness(st, role)
	labels := [5]string{"JD", "Resume", "Letter", "Prep", "Applied"}
	items := make([dynamic]ui.Node, 0, 10, context.temp_allocator)
	for lbl, i in labels {
		if i > 0 {
			append(&items, ui.text("→", st = ui.Style{font_size = 11.0, color = p.fg_mute}))
		}
		done := steps[i]
		append(&items, scene.row(
			ui.icon_view(&fc.sctx, .Check, size = 11, color = p.green_text) if done else scene.rect({6, 6}, p.line, radius = 3),
			ui.text(lbl, st = ui.Style{font_size = 11.0, font_id = fnt_bold if done else 0, color = p.green_text if done else p.fg_mute}),
			spacing     = 4,
			padding     = scene.pad_xy(7, 3),
			bg          = p.green_tint if done else p.bg_subtle,
			radius      = 999,
			cross_align = .Center,
		))
	}
	return ui.row(..items[:], st = ui.Style{gap = f32(5), align_items = .Center})
}

@(private="file")
build_apply_checkin_ribbon :: proc(st: ^App_State, role: ^model.Role) -> (ui.Node, bool) {
	if st == nil || role == nil || st.pending_apply_checkin_role_id != role.id || role.stage != .Up_Next {
		return ui.box(), false
	}
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	fnt_bold := cav.resolve_font_bold(fc.sctx.renderer, th.fonts)

	comp := st.pending_apply_checkin_company if len(st.pending_apply_checkin_company) > 0 else role.company
	return scene.row(
		ui.col(
			ui.text(fmt.tprintf("Did you submit your application at %s?", comp), st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
			ui.text("Confirm to stamp it Sent and move it to Applied, or keep it in Up Next.", wrap = true, st = ui.Style{font_size = 11.5, color = p.fg2}),
			st = ui.Style{flex = f32(1), gap = f32(2)},
		),
		wa_button(cav.Button_Props{
			key      = "checkin-mark-applied-btn",
			label    = "Mark Applied",
			icon     = .Check,
			variant  = .Primary,
			size     = .Compact,
			on_click = ui.call(on_checkin_mark_applied, st),
		}),
		wa_button(cav.Button_Props{
			key      = "checkin-dismiss-btn",
			label    = "Still deciding",
			variant  = .Secondary,
			size     = .Compact,
			on_click = ui.call(on_checkin_dismiss, st),
		}),
		spacing      = 8,
		padding      = scene.pad_xy(12, 10),
		bg           = p.yellow_callout,
		radius       = 10,
		border_width = 1,
		border_color = p.ochre,
		cross_align  = .Center,
	), true
}

@(private="file")
on_resume_mode_change :: proc(idx: int, user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	if !pok || st.db_store == nil {
		return
	}
	mode := model.Resume_Mode.Paste if idx == 1 else model.Resume_Mode.File
	if db.error_ok(store.upsert_primary_resume(st.db_store, prof.id, mode, st.primary_resume.file_path, st.resume_paste_draft)) {
		st.primary_resume.mode = mode
		set_owned_str(&st.primary_resume.body_text, st.resume_paste_draft, st.allocator)
	}
}

@(private="file")
on_pick_resume_file :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	if !pok {
		return
	}
	_ = sys.pick_file_for_slot(st.plat, &st.file_pick, .Resume, prof.id, 0, "Choose Resume File", st.primary_resume.file_path)
}

@(private="file")
on_reveal_resume_folder :: proc(user: rawptr) {
	st := cast(^App_State)user
	if st.plat.reveal_in_file_manager != nil && len(st.primary_resume.file_path) > 0 {
		_ = st.plat.reveal_in_file_manager(st.plat.user, st.primary_resume.file_path)
		show_toast(st, "Opened resume folder", "", .Info)
	}
}

@(private="file")
on_resume_paste_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.resume_paste_draft, val, st.allocator)
}

@(private="file")
on_save_resume_paste :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	if !pok || st.db_store == nil {
		return
	}
	if db.error_ok(store.upsert_primary_resume(st.db_store, prof.id, .Paste, st.primary_resume.file_path, st.resume_paste_draft)) {
		app_state_reload_roles(st)
		changed := app_state_recompute_taste_and_rescore(st, true)
		if !changed {
			show_toast(st, "Resume text saved locally", "", .Success)
		}
	}
}

@(private="file")
on_cover_letter_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.cover_letter_draft, val, st.allocator)
}

@(private="file")
on_draft_cover_letter :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_draft_cover_letter_ai(st)
}

@(private="file")
on_cancel_cover_letter :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_cancel_ai(st)
}

@(private="file")
on_save_cover_letter :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	role, rok := selected_role(st)
	if !pok || !rok || st.db_store == nil {
		return
	}
	if db.error_ok(store.upsert_cover_letter(st.db_store, prof.id, role.id, st.cover_letter_draft, true)) {
		app_state_reload_selected_role_details(st)
		app_state_reload_summaries(st)
		show_toast(st, "Cover letter saved", role.company, .Success)
	}
}

@(private="file")
on_copy_cover_letter :: proc(user: rawptr) {
	st := cast(^App_State)user
	fc := ui.current_ctx()
	if fc != nil && len(st.cover_letter_draft) > 0 {
		scene.clipboard_set(&fc.sctx, st.cover_letter_draft)
		show_toast(st, "Cover letter copied to clipboard", "", .Success)
	}
}

@(private="file")
Prep_Toggle_Ctx :: struct {
	st:  ^App_State,
	idx: int,
}

@(private="file")
on_toggle_prep_accordion :: proc(user: rawptr) {
	c := cast(^Prep_Toggle_Ctx)user
	if c.st.open_prep_idx == c.idx {
		c.st.open_prep_idx = -1
	} else {
		c.st.open_prep_idx = c.idx
	}
}

@(private="file")
Prep_Item_Ctx :: struct {
	st:      ^App_State,
	item_id: i64,
}

@(private="file")
on_prep_note_change :: proc(val: string, user: rawptr) {
	c := cast(^Prep_Item_Ctx)user
	prof, pok := active_profile(c.st)
	if !pok || c.st.db_store == nil {
		return
	}
	if db.error_ok(store.update_prep_notes(c.st.db_store, prof.id, c.item_id, val)) {
		for &it in c.st.prep_items {
			if it.id == c.item_id {
				set_owned_str(&it.user_notes, val, c.st.allocator)
				break
			}
		}
	}
}

@(private="file")
on_prep_done_change :: proc(val: bool, user: rawptr) {
	c := cast(^Prep_Item_Ctx)user
	prof, pok := active_profile(c.st)
	if !pok || c.st.db_store == nil {
		return
	}
	if db.error_ok(store.toggle_prep_done(c.st.db_store, prof.id, c.item_id, val)) {
		for &it in c.st.prep_items {
			if it.id == c.item_id {
				it.done = val
				break
			}
		}
	}
}

@(private="file")
on_research_prep_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_start_prep_research(st)
}

@(private="file")
on_practice_with_ask_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.detail_tab = .Prep
	st.ask_drawer_open = true
	close_settings_modal(st)
	st.shortcuts_modal_open = false
	st.palette_open = false
	if len(strings.trim_space(st.ask_prompt_draft)) == 0 {
		role, rok := selected_role(st)
		if rok {
			set_owned_str(&st.ask_prompt_draft, fmt.tprintf("Quiz me on the hardest interview question for %s at %s and critique my talking points.", role.title, role.company), st.allocator)
		}
	}
}

@(private="file")
on_toggle_custom_prep_form :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.custom_prep_form_open = !st.custom_prep_form_open
}

@(private="file")
on_custom_prep_prompt_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.custom_prep_prompt_draft, val, st.allocator)
}

@(private="file")
on_custom_prep_hint_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.custom_prep_hint_draft, val, st.allocator)
}

@(private="file")
on_save_custom_prep_question :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	role, rok := selected_role(st)
	if !pok || !rok || st.db_store == nil {
		return
	}
	prompt := strings.trim_space(st.custom_prep_prompt_draft)
	if len(prompt) == 0 {
		return
	}
	hint := strings.trim_space(st.custom_prep_hint_draft)
	_, err := store.create_prep_item(st.db_store, prof.id, role.id, model.Prep_Item{
		kind       = .Question,
		prompt     = prompt,
		hint       = hint,
		source     = "Custom",
		sort_order = len(st.prep_items),
	})
	if db.error_ok(err) {
		set_owned_str(&st.custom_prep_prompt_draft, "", st.allocator)
		set_owned_str(&st.custom_prep_hint_draft, "", st.allocator)
		st.custom_prep_form_open = false
		app_state_reload_selected_role_details(st)
		show_toast(st, "Custom interview question saved", "", .Success)
	}
}

@(private="file")
on_new_note_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.new_note_draft, val, st.allocator)
}

@(private="file")
on_new_note_ai_change :: proc(val: bool, user: rawptr) {
	st := cast(^App_State)user
	st.new_note_ai_learn = val
}

@(private="file")
on_save_new_note :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	role, rok := selected_role(st)
	if !pok || !rok || st.db_store == nil {
		return
	}
	if len(strings.trim_space(st.new_note_draft)) == 0 {
		return
	}
	was_learn := st.new_note_ai_learn
	_, err := store.create_note(st.db_store, prof.id, role.id, st.new_note_draft, was_learn)
	if db.error_ok(err) {
		set_owned_str(&st.new_note_draft, "", st.allocator)
		st.new_note_ai_learn = false
		app_state_reload_selected_role_details(st)
		if was_learn {
			app_state_recompute_taste_and_rescore(st)
		}
		show_toast(st, "Private note saved", "", .Success)
	}
}

@(private="file")
Note_Item_Ctx :: struct {
	st:      ^App_State,
	note_id: i64,
}

@(private="file")
on_note_ai_change :: proc(val: bool, user: rawptr) {
	c := cast(^Note_Item_Ctx)user
	prof, pok := active_profile(c.st)
	if !pok || c.st.db_store == nil {
		return
	}
	if db.error_ok(store.set_note_ai_learn(c.st.db_store, prof.id, c.note_id, val)) {
		for &n in c.st.notes {
			if n.id == c.note_id {
				n.ai_learn = val
				break
			}
		}
		app_state_recompute_taste_and_rescore(c.st)
		show_toast(c.st, "AI learning ON for this note" if val else "Note kept strictly private", "", .Info)
	}
}

@(private="file")
on_start_edit_note :: proc(user: rawptr) {
	c := cast(^Note_Item_Ctx)user
	for n in c.st.notes {
		if n.id == c.note_id {
			c.st.editing_note_id = n.id
			set_owned_str(&c.st.editing_note_draft, n.body, c.st.allocator)
			break
		}
	}
}

@(private="file")
on_edit_note_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.editing_note_draft, val, st.allocator)
}

@(private="file")
on_save_edit_note :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	if !pok || st.db_store == nil || st.editing_note_id == 0 {
		return
	}
	if db.error_ok(store.update_note_body(st.db_store, prof.id, st.editing_note_id, st.editing_note_draft)) {
		st.editing_note_id = 0
		set_owned_str(&st.editing_note_draft, "", st.allocator)
		app_state_reload_selected_role_details(st)
		app_state_recompute_taste_and_rescore(st)
		show_toast(st, "Note updated", "", .Success)
	}
}

@(private="file")
on_cancel_edit_note :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.editing_note_id = 0
	set_owned_str(&st.editing_note_draft, "", st.allocator)
}

@(private="file")
on_delete_note :: proc(user: rawptr) {
	c := cast(^Note_Item_Ctx)user
	prof, pok := active_profile(c.st)
	if !pok || c.st.db_store == nil {
		return
	}
	saved_note: model.Role_Note
	has_saved := false
	for n in c.st.notes {
		if n.id == c.note_id {
			saved_note = model.Role_Note{
				role_id  = n.role_id,
				body     = strings.clone(n.body, context.temp_allocator),
				ai_learn = n.ai_learn,
			}
			has_saved = true
			break
		}
	}
	if db.error_ok(store.delete_note(c.st.db_store, prof.id, c.note_id)) {
		if c.st.editing_note_id == c.note_id {
			c.st.editing_note_id = 0
		}
		app_state_reload_selected_role_details(c.st)
		app_state_recompute_taste_and_rescore(c.st)
		if has_saved {
			undo_arm_note(c.st, prof.id, saved_note)
		} else {
			show_toast(c.st, "Note deleted", "", .Info)
		}
	}
}

@(private="file")
on_record_offer :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	role, rok := selected_role(st)
	if !pok || !rok || st.db_store == nil {
		return
	}
	if db.error_ok(store.upsert_offer(st.db_store, prof.id, role.id, model.Offer_Details{})) {
		app_state_reload_roles(st)
		show_toast(st, fmt.tprintf("Offer recorded for %s", role.company), "", .Success)
	}
}

@(private="file")
on_offer_base_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.offer_base_draft, val, st.allocator)
}

@(private="file")
on_offer_bonus_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.offer_bonus_draft, val, st.allocator)
}

@(private="file")
on_offer_signon_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.offer_signon_draft, val, st.allocator)
}

@(private="file")
on_offer_equity_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.offer_equity_draft, val, st.allocator)
}

@(private="file")
on_offer_deadline_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.offer_deadline_draft, val, st.allocator)
}

@(private="file")
on_offer_benefits_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.offer_benefits_draft, val, st.allocator)
}

@(private="file")
on_offer_notes_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.offer_notes_draft, val, st.allocator)
}

@(private="file")
on_save_offer :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	role, rok := selected_role(st)
	if !pok || !rok || st.db_store == nil {
		return
	}
	off := model.Offer_Details{
		base_salary  = parse_i64_loose(st.offer_base_draft),
		annual_bonus = parse_i64_loose(st.offer_bonus_draft),
		sign_on      = parse_i64_loose(st.offer_signon_draft),
		equity       = st.offer_equity_draft,
		deadline     = st.offer_deadline_draft,
		benefits     = st.offer_benefits_draft,
		notes        = st.offer_notes_draft,
	}
	if db.error_ok(store.upsert_offer(st.db_store, prof.id, role.id, off)) {
		app_state_reload_roles(st)
		show_toast(st, "Offer details saved", role.company, .Success)
	}
}

@(private="file")
on_vault_attach_file :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	role, rok := selected_role(st)
	if !pok || !rok {
		return
	}
	_ = sys.pick_file_for_slot(st.plat, &st.file_pick, .Offer_Vault, prof.id, role.id, "Attach Offer Document", "")
}

@(private="file")
on_toggle_vault_paste :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.vault_paste_open = !st.vault_paste_open
}

@(private="file")
on_vault_title_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.vault_title_draft, val, st.allocator)
}

@(private="file")
on_vault_cat_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.vault_category_draft, val, st.allocator)
}

@(private="file")
Vault_Cat_Chip_Ctx :: struct {
	st:  ^App_State,
	cat: string,
}

@(private="file")
on_vault_cat_chip_click :: proc(user: rawptr) {
	c := cast(^Vault_Cat_Chip_Ctx)user
	set_owned_str(&c.st.vault_category_draft, c.cat, c.st.allocator)
}

@(private="file")
on_vault_body_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.vault_body_draft, val, st.allocator)
}

word_count_label :: proc(body: string, allocator := context.temp_allocator) -> string {
	words := strings.fields(body, context.temp_allocator)
	n := len(words)
	if n == 1 {
		return strings.clone("Pasted excerpt · 1 word", allocator)
	}
	return fmt.aprintf("Pasted excerpt · %d words", n, allocator = allocator)
}

@(private="file")
on_save_vault_paste :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	role, rok := selected_role(st)
	if !pok || !rok || st.db_store == nil {
		return
	}
	title := strings.trim_space(st.vault_title_draft)
	body := strings.trim_space(st.vault_body_draft)
	if len(title) == 0 || len(body) == 0 {
		return
	}
	cat := strings.trim_space(st.vault_category_draft)
	if len(cat) == 0 {
		cat = "Offer note"
	}
	_, vok, vmsg := app_state_add_offer_vault_item(st, prof.id, role.id, model.Offer_Vault_Item{
		kind     = .Text,
		title    = title,
		category = cat,
		meta     = word_count_label(body, context.temp_allocator),
		content  = body,
		ai_learn = false,
	})
	if vok {
		set_owned_str(&st.vault_title_draft, "", st.allocator)
		set_owned_str(&st.vault_category_draft, "", st.allocator)
		set_owned_str(&st.vault_body_draft, "", st.allocator)
		st.vault_paste_open = false
		app_state_reload_selected_role_details(st)
		app_state_reload_summaries(st)
		show_toast(st, "Saved to Offer Vault (AI learning OFF)", "", .Success)
	} else {
		show_toast(st, "Could not save to Offer Vault", vmsg, .Warning)
	}
}

@(private="file")
Vault_Item_Ctx :: struct {
	st:      ^App_State,
	item_id: i64,
}

@(private="file")
on_vault_ai_change :: proc(val: bool, user: rawptr) {
	c := cast(^Vault_Item_Ctx)user
	prof, pok := active_profile(c.st)
	if !pok || c.st.db_store == nil {
		return
	}
	if db.error_ok(store.set_vault_item_ai_learn(c.st.db_store, prof.id, c.item_id, val)) {
		for &v in c.st.vault_items {
			if v.id == c.item_id {
				v.ai_learn = val
				break
			}
		}
		app_state_reload_summaries(c.st)
		app_state_recompute_taste_and_rescore(c.st)
		show_toast(c.st, "Vault item shared with AI" if val else "Vault item kept private", "", .Info)
	}
}

@(private="file")
on_vault_toggle_expand :: proc(user: rawptr) {
	c := cast(^Vault_Item_Ctx)user
	if c.st.expanded_vault_id == c.item_id {
		c.st.expanded_vault_id = 0
	} else {
		c.st.expanded_vault_id = c.item_id
	}
}

@(private="file")
on_vault_copy :: proc(user: rawptr) {
	c := cast(^Vault_Item_Ctx)user
	fc := ui.current_ctx()
	if fc == nil {
		return
	}
	for v in c.st.vault_items {
		if v.id == c.item_id {
			scene.clipboard_set(&fc.sctx, v.content)
			show_toast(c.st, "Copied vault text", v.title, .Success)
			break
		}
	}
}

@(private="file")
on_vault_delete :: proc(user: rawptr) {
	c := cast(^Vault_Item_Ctx)user
	prof, pok := active_profile(c.st)
	if !pok || c.st.db_store == nil {
		return
	}
	saved_item: model.Offer_Vault_Item
	has_saved := false
	for v in c.st.vault_items {
		if v.id == c.item_id {
			saved_item = model.Offer_Vault_Item{
				role_id   = v.role_id,
				kind      = v.kind,
				title     = strings.clone(v.title, context.temp_allocator),
				category  = strings.clone(v.category, context.temp_allocator),
				meta      = strings.clone(v.meta, context.temp_allocator),
				file_path = strings.clone(v.file_path, context.temp_allocator),
				content   = strings.clone(v.content, context.temp_allocator),
				ai_learn  = v.ai_learn,
			}
			has_saved = true
			break
		}
	}
	if db.error_ok(store.delete_vault_item(c.st.db_store, prof.id, c.item_id)) {
		app_state_reload_selected_role_details(c.st)
		app_state_reload_summaries(c.st)
		app_state_recompute_taste_and_rescore(c.st)
		if has_saved {
			undo_arm_vault_item(c.st, prof.id, saved_item)
		} else {
			show_toast(c.st, "Removed from Offer Vault", "", .Info)
		}
	}
}

@(private="file")
on_dock_primary :: proc(user: rawptr) {
	st := cast(^App_State)user
	trigger_primary_dock_action(st)
}

@(private="file")
on_dock_resume_chk :: proc(val: bool, user: rawptr) {
	st := cast(^App_State)user
	st.settings.open_resume_folder = val
	app_state_persist_settings(st)
}

@(private="file")
on_dock_jump_prep :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.detail_tab = .Prep
}

@(private="file")
on_toggle_dock_stage_pop :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.dock_stage_pop_open = !st.dock_stage_pop_open
	if st.dock_stage_pop_open {
		st.filter_popover_open = false
	}
}

@(private="file")
on_dismiss_dock_stage_pop :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.dock_stage_pop_open = false
}

@(private="file")
Dock_Stage_Choice_Ctx :: struct {
	st:    ^App_State,
	stage: model.Stage,
}

@(private="file")
on_dock_stage_pick :: proc(user: rawptr) {
	c := cast(^Dock_Stage_Choice_Ctx)user
	prof, pok := active_profile(c.st)
	role, rok := selected_role(c.st)
	if !pok || !rok || c.st.db_store == nil {
		return
	}
	rid := role.id
	comp := strings.clone(role.company, context.temp_allocator)
	c.st.dock_stage_pop_open = false
	if db.error_ok(store.update_role_stage(c.st.db_store, prof.id, rid, c.stage)) {
		if c.stage != .Up_Next {
			app_state_clear_apply_checkin_for_role(c.st, rid)
		}
		app_state_reload_roles(c.st)
		show_toast(c.st, fmt.tprintf("Stage updated to %s", model.stage_label(c.stage)), comp, .Success)
	}
}

@(private="file")
build_overview_tab :: proc(st: ^App_State, role: ^model.Role, inner_w: f32) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	ty := th.typography
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)
	fnt_semi := cav.resolve_font_semibold(r, th.fonts)

	mode_opts := [3]cav.Segmented_Tab_Option{
		{label = "Summary & Vibe"},
		{label = "Full Description"},
		{label = "In-App Browser"},
	}
	mode_idx := 0
	if st.overview_sub == .Full_JD {
		mode_idx = 1
	} else if st.overview_sub == .In_App_Browser {
		mode_idx = 2
	}

	has_saved_jd := len(strings.trim_space(role.full_jd_mandate)) > 0 ||
		len(strings.trim_space(role.full_jd_responsibilities)) > 0 ||
		len(strings.trim_space(role.full_jd_requirements)) > 0
	jd_status_pill: ui.Node
	if st.overview_sub == .Full_JD {
		if has_saved_jd {
			jd_status_pill = cav.pill(cav.Pill_Props{label = "Saved offline & searchable", tone = .Green, icon = .Check, compact = true})
		} else {
			jd_status_pill = cav.pill(cav.Pill_Props{label = "Not saved yet", tone = .Neutral, compact = true})
		}
	}

	bar_items := make([dynamic]ui.Node, 0, 3, context.temp_allocator)
	append(&bar_items, cav.segmented_tabs(cav.Segmented_Tabs_Props{
		key       = "overview-mode-seg",
		options   = mode_opts[:],
		active    = mode_idx,
		on_change = ui.Int_Binding{on_change = on_overview_mode_change, user = st},
		height    = 32,
		min_tab_w = 100,
		max_width = inner_w,
	}))
	wrap_jd_pill := st.overview_sub == .Full_JD && inner_w < 580
	if st.overview_sub == .Full_JD && !wrap_jd_pill {
		append(&bar_items, ui.flex_spacer())
		append(&bar_items, jd_status_pill)
	}

	body: ui.Node
	switch st.overview_sub {
	case .Summary:
		is_stretch := role.fit_tier == .Stretch || len(role.stretch_note) > 0
		fit_bg := p.coral_tint if is_stretch else p.green_tint
		fit_bdr := p.coral if is_stretch else p.green
		fit_fg := p.coral_text if is_stretch else p.green_text
		fit_title := "Honest Stretch Check" if is_stretch else "Right in Your Wheelhouse"
		fit_copy := role.stretch_note if len(role.stretch_note) > 0 else "Every core requirement aligns with your background and target scope."

		like_ctx := new(Feedback_Click_Ctx, context.temp_allocator)
		like_ctx^ = Feedback_Click_Ctx{st = st, kind = .Like}
		pass_ctx := new(Feedback_Click_Ctx, context.temp_allocator)
		pass_ctx^ = Feedback_Click_Ctx{st = st, kind = .Pass}

		body = ui.col(
			ui.col(
				ui.text("WHY IT FITS", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute, letter_spacing = f32(0.6)}),
				wa_prose_text(role.why_fits if len(role.why_fits) > 0 else "Strong alignment with your target criteria.", ty.reader_body, 1.55, p.fg, 0, inner_w, false),
				st = ui.Style{gap = f32(6), padding_y = f32(4), align_items = .Stretch},
			),
			scene.rect({0, 1}, p.line),
			ui.col(
				ui.row(
					ui.text("COMPANY FEEL", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute, letter_spacing = f32(0.6)}),
					ui.flex_spacer(),
					ui.text(role.vibe_source, st = ui.Style{font_size = 11.5, color = p.fg_mute}),
					st = ui.Style{align_items = .Center},
				),
				wa_prose_text(role.vibe_text if len(role.vibe_text) > 0 else "No company notes captured yet.", ty.card_body, 1.55, p.fg2, 0, inner_w, false),
				st = ui.Style{gap = f32(6), padding_y = f32(4), align_items = .Stretch},
			),
			scene.rect({0, 1}, p.line),
			scene.col(
				ui.text(fit_title, st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = fit_fg}),
				ui.text(fit_copy, wrap = true, st = ui.Style{font_size = 13.0, color = fit_fg}),
				spacing      = 4,
				padding      = scene.pad(13),
				bg           = fit_bg,
				radius       = 12,
				border_width = 1,
				border_color = fit_bdr,
				cross_align  = .Stretch,
			),
			ui.row(
				ui.text("Does this feel like your kind of role?", st = ui.Style{font_size = 12.5, font_id = fnt_semi, color = p.fg2}),
				ui.flex_spacer(),
				wa_button(cav.Button_Props{
					key      = "fb-like-btn",
					label    = "More like this",
					icon     = .Check if role.feedback == .Like else .Star,
					variant  = .Primary if role.feedback == .Like else .Secondary,
					size     = .Compact,
					on_click = ui.call(on_feedback_click, like_ctx),
				}),
				wa_button(cav.Button_Props{
					key      = "fb-pass-btn",
					label    = "Less like this",
					variant  = .Danger if role.feedback == .Pass else .Secondary,
					size     = .Compact,
					on_click = ui.call(on_feedback_click, pass_ctx),
				}),
				st = ui.Style{gap = f32(8), align_items = .Center, padding_top = f32(4)},
			),
			st = ui.Style{gap = f32(12), align_items = .Stretch},
		)

	case .Full_JD:
		fetching_jd := hunt.runner_status(&st.hunt_runner) == .Fetching_JD
		comp_mode_txt := fmt.tprintf("%s · %s", role.comp_display if len(role.comp_display) > 0 else "Compensation unlisted", model.work_mode_label(role.work_mode))
		if len(role.full_jd_benefits) > 0 {
			comp_mode_txt = fmt.tprintf("%s\n%s", comp_mode_txt, role.full_jd_benefits)
		}
		jd_prose_w := max(f32(200), inner_w - 32)
		body = ui.col(
			ui.row(
				wa_button(cav.Button_Props{
					key      = "jd-refresh-btn",
					label    = "Refreshing..." if fetching_jd else "Refresh description",
					variant  = .Secondary,
					size     = .Compact,
					disabled = fetching_jd || len(role.apply_url) == 0,
					on_click = ui.call(on_refresh_jd_click, st),
				}),
				ui.flex_spacer(),
				wa_button(cav.Button_Props{
					key      = "jd-source-link-btn",
					label    = "Open original posting",
					icon     = .External_Link,
					variant  = .Ghost,
					size     = .Compact,
					disabled = len(role.apply_url) == 0,
					on_click = ui.call(on_popout_browser, st),
				}),
				st = ui.Style{gap = f32(8), align_items = .Center},
			),
			cav.card(
				cav.Card_Props{key = "jd-full-card", tier = .Hairline, padding = 16, gap = 12},
				ui.col(
					ui.text("THE MANDATE", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute, letter_spacing = f32(0.6)}),
					wa_prose_text(role.full_jd_mandate if len(role.full_jd_mandate) > 0 else "No saved description yet. Click Refresh description to pull the latest posting.", ty.card_body, 1.55, p.fg, 0, jd_prose_w, true),
					st = ui.Style{gap = f32(6), align_items = .Stretch},
				),
				scene.rect({0, 1}, p.line),
				ui.col(
					ui.text("RESPONSIBILITIES", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute, letter_spacing = f32(0.6)}),
					wa_prose_text(role.full_jd_responsibilities if len(role.full_jd_responsibilities) > 0 else "See full employer posting.", ty.card_body, 1.55, p.fg2, 0, jd_prose_w, true),
					st = ui.Style{gap = f32(6), align_items = .Stretch},
				),
				scene.rect({0, 1}, p.line),
				ui.col(
					ui.text("REQUIREMENTS", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute, letter_spacing = f32(0.6)}),
					wa_prose_text(role.full_jd_requirements if len(role.full_jd_requirements) > 0 else "See full employer posting.", ty.card_body, 1.55, p.fg2, 0, jd_prose_w, true),
					st = ui.Style{gap = f32(6), align_items = .Stretch},
				),
				scene.rect({0, 1}, p.line),
				ui.col(
					ui.text("COMPENSATION & WORK MODE", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute, letter_spacing = f32(0.6)}),
					wa_prose_text(comp_mode_txt, ty.card_body, 1.55, p.fg2, 0, jd_prose_w, true),
					st = ui.Style{gap = f32(6), align_items = .Stretch},
				),
			),
			st = ui.Style{gap = f32(10), align_items = .Stretch},
		)

	case .In_App_Browser:
		prof, has_prof := active_profile(st)
		prefill_name := prof.display_name if has_prof else "Candidate"
		has_email := has_prof && len(strings.trim_space(prof.email)) > 0
		applicant_line := fmt.tprintf("Applicant: %s (%s)", prefill_name, strings.trim_space(prof.email)) if has_email else fmt.tprintf("Applicant: %s", prefill_name)
		resume_file := st.primary_resume.file_path if len(st.primary_resume.file_path) > 0 else "No resume file linked yet"
		url_valid := sys.validate_webview_url(role.apply_url)
		show_live_url := st.webview_visible && len(st.webview_last_url) > 0 && st.webview_last_url == role.apply_url && len(st.webview_state.current_url) > 0
		shown_url := st.webview_state.current_url if show_live_url else (role.apply_url if len(role.apply_url) > 0 else "No application URL saved")
		compact_toolbar := inner_w < 640
		url_max_w := max(f32(120), inner_w - (250 if compact_toolbar else 440))
		wv_avail := st.webview_state.available && url_valid

		viewport_inner: ui.Node
		if wv_avail {
			viewport_inner = scene.col(
				ui.text("Live employer portal mounted in this frame.", st = ui.Style{font_size = 12.0, color = p.fg_mute}),
				padding      = scene.pad(14),
				min_height   = 340,
				bg           = p.surface,
				radius       = 10,
				border_width = 1,
				border_color = p.line,
				cross_align  = .Stretch,
			)
		} else if !url_valid {
			viewport_inner = scene.col(
				ui.text("Add a secure link to preview here", st = ui.Style{font_size = 13.5, font_id = fnt_bold, color = p.fg}),
				ui.text("This role needs a public https:// job link before it can open inside the in-app view.", wrap = true, st = ui.Style{font_size = 12.5, color = p.fg2}),
				spacing      = 6,
				padding      = scene.pad(16),
				min_height   = 340,
				bg           = p.bg_subtle,
				radius       = 10,
				border_width = 1,
				border_color = p.line,
				cross_align  = .Stretch,
			)
		} else {
			viewport_inner = scene.col(
				ui.text("In-app browser isn't available here", st = ui.Style{font_size = 13.5, font_id = fnt_bold, color = p.fg}),
				ui.text("Open the role in your main browser to apply, then mark it Applied when you return.", wrap = true, st = ui.Style{font_size = 12.5, color = p.fg2}),
				ui.col(
					ui.text(applicant_line, st = ui.Style{font_size = 12.5, font_id = fnt_semi, color = p.fg}),
					ui.text(fmt.tprintf("Resume ready: %s", resume_file), st = ui.Style{font_size = 12.0, color = p.fg2}),
					st = ui.Style{gap = f32(4), padding_top = f32(8)},
				),
				spacing      = 6,
				padding      = scene.pad(16),
				min_height   = 340,
				bg           = p.bg_subtle,
				radius       = 10,
				border_width = 1,
				border_color = p.line,
				cross_align  = .Stretch,
			)
		}
		vp_id := ui.scoped_id("in-app-browser-viewport") | scene.WIDGET_ID_EXPLICIT_BIT
		viewport_node, _ := scene.zone(&fc.sctx, viewport_inner, vp_id)

		popout_btn := wa_button(cav.Button_Props{
			key      = "browser-popout-btn",
			label    = "Open in main browser",
			icon     = .External_Link,
			variant  = .Secondary,
			size     = .Compact,
			on_click = ui.call(on_popout_browser, st),
		})

		toolbar_items := make([dynamic]ui.Node, 0, 6, context.temp_allocator)
		append(&toolbar_items, wa_button(cav.Button_Props{
			key      = "browser-back-btn",
			label    = "Back",
			variant  = .Secondary,
			size     = .Compact,
			disabled = !wv_avail || !st.webview_state.can_go_back,
			on_click = ui.call(on_browser_back, st),
		}))
		append(&toolbar_items, wa_button(cav.Button_Props{
			key      = "browser-fwd-btn",
			label    = "Fwd",
			variant  = .Secondary,
			size     = .Compact,
			disabled = !wv_avail || !st.webview_state.can_go_forward,
			on_click = ui.call(on_browser_forward, st),
		}))
		append(&toolbar_items, wa_button(cav.Button_Props{
			key      = "browser-reload-btn",
			label    = "Reload",
			variant  = .Secondary,
			size     = .Compact,
			disabled = !wv_avail,
			on_click = ui.call(on_browser_reload, st),
		}))
		append(&toolbar_items, scene.row(
			ui.text(shown_url, max_width = url_max_w, overflow = .Ellipsis, st = ui.Style{font_size = 11.5, font_id = fnt_semi, color = p.fg2}),
			padding      = scene.pad_xy(9, 5),
			min_height   = 30,
			bg           = p.bg_subtle,
			radius       = 9,
			border_width = 1,
			border_color = p.line,
			cross_align  = .Center,
		))
		if !compact_toolbar {
			append(&toolbar_items, ui.flex_spacer())
			append(&toolbar_items, popout_btn)
		}

		action_row_items := make([dynamic]ui.Node, 0, 3, context.temp_allocator)
		if role.stage == .Up_Next {
			append(&action_row_items, wa_button(cav.Button_Props{
				key      = "browser-mark-applied-btn",
				label    = "Mark Applied",
				icon     = .Check,
				variant  = .Secondary,
				size     = .Compact,
				on_click = ui.call(on_mark_applied, st),
			}))
		} else {
			append(&action_row_items, cav.pill(cav.Pill_Props{
				label   = model.stage_label(role.stage),
				tone    = stage_pill_tone(role.stage),
				icon    = .Check,
				compact = true,
			}))
		}
		append(&action_row_items, ui.flex_spacer())
		if !compact_toolbar {
			append(&action_row_items, ui.text("Secure in-app view · your profile stays on this device", st = ui.Style{font_size = 11.5, color = p.fg_mute}))
		} else {
			append(&action_row_items, popout_btn)
		}

		browser_card_items := make([dynamic]ui.Node, 0, 4, context.temp_allocator)
		append(&browser_card_items, ui.row(..toolbar_items[:], st = ui.Style{gap = f32(6), align_items = .Center}))
		if wv_avail {
			append(&browser_card_items, scene.col(
				ui.text("System AutoFill works here; for browser password extensions, open in your main browser.", wrap = true, st = ui.Style{font_size = 12.0, color = p.fg2}),
				padding      = scene.pad_xy(10, 8),
				bg           = p.yellow_callout,
				radius       = 10,
				border_width = 1,
				border_color = p.line,
				cross_align  = .Stretch,
			))
		}
		append(&browser_card_items, ui.row(..action_row_items[:], st = ui.Style{gap = f32(8), align_items = .Center}))
		append(&browser_card_items, viewport_node)

		body = cav.card(
			cav.Card_Props{key = "ov-browser-card", tier = .Hairline, padding = 12, gap = 10},
			..browser_card_items[:],
		)
	}

	header_bar := ui.row(..bar_items[:], st = ui.Style{gap = f32(8), align_items = .Center})
	if wrap_jd_pill {
		header_bar = ui.col(
			header_bar,
			ui.row(jd_status_pill, ui.flex_spacer(), st = ui.Style{align_items = .Center}),
			st = ui.Style{gap = f32(6), align_items = .Stretch},
		)
	}

	return ui.col(
		header_bar,
		body,
		st = ui.Style{gap = f32(12), align_items = .Stretch},
	)
}

@(private="package")
build_resume_editor_card :: proc(st: ^App_State, inner_w: f32) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)

	mode_opts := [2]cav.Segmented_Tab_Option{
		{label = "Local File"},
		{label = "Paste Text"},
	}
	is_paste := st.primary_resume.mode == .Paste
	ta_w := max(f32(240), inner_w - 30)

	resume_body: ui.Node
	if !is_paste {
		path_display := st.primary_resume.file_path if len(st.primary_resume.file_path) > 0 else "No resume file attached yet"
		resume_body = ui.col(
			ui.row(
				ui.icon_view(&fc.sctx, .Folder, size = 15, color = p.fg2),
				ui.text(path_display, st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
				ui.flex_spacer(),
				wa_button(cav.Button_Props{
					key      = "resume-pick-btn",
					label    = "Choose file",
					variant  = .Secondary,
					size     = .Compact,
					on_click = ui.call(on_pick_resume_file, st),
				}),
				wa_button(cav.Button_Props{
					key      = "resume-reveal-btn",
					label    = "Open folder",
					variant  = .Ghost,
					size     = .Compact,
					on_click = ui.call(on_reveal_resume_folder, st),
				}),
				st = ui.Style{gap = f32(8), align_items = .Center},
			),
			ui.text(
				st.primary_resume.body_text if len(st.primary_resume.body_text) > 0 else "Switch to Paste Text anytime to keep a searchable text copy on this device.",
				wrap = true,
				st   = ui.Style{font_size = 12.5, color = p.fg2},
			),
			st = ui.Style{gap = f32(8), align_items = .Stretch},
		)
	} else {
		register_text_area_id(st, fc, "resume-paste-area")
		resume_body = ui.col(
			ui.text("Resume Text", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
			ui.text_area(
				st.resume_paste_draft,
				on_change   = ui.String_Binding{on_change = on_resume_paste_change, user = st},
				placeholder = "Paste your resume text here...",
				width       = ta_w,
				height      = 128,
				key         = "resume-paste-area",
			),
			ui.row(
				ui.flex_spacer(),
				wa_button(cav.Button_Props{
					key      = "resume-save-btn",
					label    = "Save Resume",
					icon     = .Check,
					variant  = .Primary,
					size     = .Compact,
					on_click = ui.call(on_save_resume_paste, st),
				}),
			),
			st = ui.Style{gap = f32(8), align_items = .Stretch},
		)
	}

	return cav.card(
		cav.Card_Props{key = "resume-card", tier = .Hairline, padding = 14, gap = 10},
		ui.row(
			ui.text("Your Resume", st = ui.Style{font_size = 14.0, font_id = fnt_bold, color = p.fg}),
			ui.flex_spacer(),
			cav.segmented_tabs(cav.Segmented_Tabs_Props{
				key       = "resume-mode-seg",
				options   = mode_opts[:],
				active    = 1 if is_paste else 0,
				on_change = ui.Int_Binding{on_change = on_resume_mode_change, user = st},
				height    = 30,
				min_tab_w = 88,
				max_width = min(f32(216), ta_w),
			}),
			st = ui.Style{align_items = .Center},
		),
		resume_body,
	)
}

@(private="file")
on_pick_cover_letter_file :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	role, rok := selected_role(st)
	if !pok || !rok {
		return
	}
	_ = sys.pick_file_for_slot(st.plat, &st.file_pick, .Cover_Letter, prof.id, role.id, "Attach Cover Letter File", "~")
}

@(private="file")
on_reveal_cover_letter_file :: proc(user: rawptr) {
	st := cast(^App_State)user
	if len(st.cover_letter.file_path) == 0 {
		return
	}
	if !st.plat.reveal_in_file_manager(st.plat.user, st.cover_letter.file_path) {
		show_toast(st, "Could not open file folder", os.base(st.cover_letter.file_path), .Warning)
	}
}

@(private="file")
on_remove_cover_letter_file :: proc(user: rawptr) {
	st := cast(^App_State)user
	prof, pok := active_profile(st)
	role, rok := selected_role(st)
	if !pok || !rok || st.db_store == nil {
		return
	}
	prev_path := strings.clone(st.cover_letter.file_path, context.temp_allocator)
	if db.error_ok(store.set_cover_letter_file_path(st.db_store, prof.id, role.id, "")) {
		app_state_reload_selected_role_details(st)
		app_state_reload_summaries(st)
		if len(prev_path) > 0 {
			undo_arm_cover_letter_file(st, prof.id, role.id, prev_path)
		} else {
			show_toast(st, "Removed cover letter file", "", .Info)
		}
	}
}

@(private="file")
build_resume_tab :: proc(st: ^App_State, role: ^model.Role, inner_w: f32) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)
	ta_w := max(f32(240), inner_w - 30)

	resume_card := build_resume_editor_card(st, inner_w)

	prof, pok := active_profile(st)
	is_drafting_this_role := st.letter_generating && role != nil && pok &&
		prof.id == st.letter_target_profile_id && role.id == st.letter_target_role_id

	register_text_area_id(st, fc, "cover-letter-area")
	letter_hdr_actions := make([dynamic]ui.Node, 0, 5, context.temp_allocator)
	append(&letter_hdr_actions, ui.text("Cover Letter", st = ui.Style{font_size = 14.0, font_id = fnt_bold, color = p.fg}))
	append(&letter_hdr_actions, cav.pill(cav.Pill_Props{
		label   = "Drafting" if is_drafting_this_role else ("Saved" if (st.has_cover_letter && st.cover_letter.saved) else "Draft"),
		tone    = .Yellow if is_drafting_this_role else (.Green if (st.has_cover_letter && st.cover_letter.saved) else .Neutral),
		compact = true,
	}))
	append(&letter_hdr_actions, ui.flex_spacer())
	if is_drafting_this_role {
		append(&letter_hdr_actions, wa_button(cav.Button_Props{
			key      = "letter-cancel-btn",
			label    = "Cancel",
			icon     = .Close,
			variant  = .Secondary,
			size     = .Compact,
			on_click = ui.call(on_cancel_cover_letter, st),
		}))
	} else {
		append(&letter_hdr_actions, wa_button(cav.Button_Props{
			key      = "letter-draft-btn",
			label    = "Draft tailored letter",
			icon     = .Sparkles,
			variant  = .Secondary,
			size     = .Compact,
			on_click = ui.call(on_draft_cover_letter, st),
		}))
	}

	prov_name := ui_provider_display_name(app_state_active_provider(st))
	letter_placeholder := fmt.tprintf("Drafting with %s...", prov_name) if is_drafting_this_role else "Write or draft a concise, tailored cover letter..."
	letter_empty := len(strings.trim_space(st.cover_letter_draft)) == 0
	has_letter_file := st.has_cover_letter && len(strings.trim_space(st.cover_letter.file_path)) > 0
	letter_file_name := sys.portable_basename(st.cover_letter.file_path) if has_letter_file else "No cover letter file attached"

	letter_file_actions := make([dynamic]ui.Node, 0, 6, context.temp_allocator)
	append(&letter_file_actions, ui.icon_view(&fc.sctx, .Folder, size = 14, color = p.fg2))
	append(&letter_file_actions, ui.text(
		letter_file_name,
		max_width = max(f32(120), ta_w - 230),
		overflow  = .Ellipsis,
		st        = ui.Style{font_size = 12.5, font_id = fnt_bold if has_letter_file else 0, color = p.fg if has_letter_file else p.fg_mute},
	))
	append(&letter_file_actions, ui.flex_spacer())
	append(&letter_file_actions, wa_button(cav.Button_Props{
		key      = "letter-pick-file-btn",
		label    = "Replace file" if has_letter_file else "Attach file",
		variant  = .Secondary,
		size     = .Compact,
		on_click = ui.call(on_pick_cover_letter_file, st),
	}))
	if has_letter_file {
		append(&letter_file_actions, wa_button(cav.Button_Props{
			key      = "letter-reveal-file-btn",
			label    = "Open folder",
			variant  = .Ghost,
			size     = .Compact,
			on_click = ui.call(on_reveal_cover_letter_file, st),
		}))
		append(&letter_file_actions, wa_button(cav.Button_Props{
			key      = "letter-remove-file-btn",
			label    = "Remove",
			variant  = .Ghost,
			size     = .Compact,
			on_click = ui.call(on_remove_cover_letter_file, st),
		}))
	}
	letter_file_bar := scene.row(
		..letter_file_actions[:],
		spacing     = 6,
		padding     = scene.pad_xy(10, 7),
		bg          = p.bg_subtle,
		radius      = 8,
		cross_align = .Center,
	)

	letter_card := cav.card(
		cav.Card_Props{key = "cover-letter-card", tier = .Hairline, padding = 14, gap = 10},
		ui.row(..letter_hdr_actions[:], st = ui.Style{gap = f32(8), align_items = .Center}),
		letter_file_bar,
		ui.text("Cover Letter Draft", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
		ui.text_area(
			st.cover_letter_draft,
			on_change   = ui.String_Binding{on_change = on_cover_letter_change, user = st},
			placeholder = letter_placeholder,
			width       = ta_w,
			height      = 176,
			key         = "cover-letter-area",
		),
		ui.row(
			ui.flex_spacer(),
			wa_button(cav.Button_Props{
				key      = "letter-copy-btn",
				label    = "Copy Text",
				icon     = .Copy,
				variant  = .Secondary,
				size     = .Compact,
				disabled = is_drafting_this_role || letter_empty,
				on_click = ui.call(on_copy_cover_letter, st),
			}),
			wa_button(cav.Button_Props{
				key      = "letter-save-btn",
				label    = "Save Letter",
				icon     = .Check,
				variant  = .Primary,
				size     = .Compact,
				disabled = is_drafting_this_role,
				on_click = ui.call(on_save_cover_letter, st),
			}),
			st = ui.Style{gap = f32(8)},
		),
	)

	return ui.col(resume_card, letter_card, st = ui.Style{gap = f32(12), align_items = .Stretch})
}

@(private="file")
build_prep_tab :: proc(st: ^App_State, inner_w: f32) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)
	ta_w := max(f32(220), inner_w - 56)
	input_w := max(f32(220), inner_w - 30)

	is_researching := hunt.runner_status(&st.hunt_runner) == .Researching_Prep

	q_nodes := make([dynamic]ui.Node, 0, len(st.prep_items), context.temp_allocator)
	imp_nodes := make([dynamic]ui.Node, 0, len(st.prep_items), context.temp_allocator)
	q_num := 0
	q_practiced := 0
	imp_total := 0
	imp_done := 0

	for item in st.prep_items {
		if item.kind == .Question {
			q_idx := q_num
			q_num += 1
			if item.done {
				q_practiced += 1
			}
			is_open := st.open_prep_idx == q_idx
			tctx := new(Prep_Toggle_Ctx, context.temp_allocator)
			tctx^ = Prep_Toggle_Ctx{st = st, idx = q_idx}

			pctx := new(Prep_Item_Ctx, context.temp_allocator)
			pctx^ = Prep_Item_Ctx{st = st, item_id = item.id}

			acc_key := fmt.tprintf("prep-q-btn-%d", item.id)
			ta_key := fmt.tprintf("prep-q-note-%d", item.id)
			chk_key := fmt.tprintf("prep-q-chk-%d", item.id)
			unf_key := fmt.tprintf("prep-q-unfurl-%d", item.id)
			if is_open {
				register_text_area_id(st, fc, ta_key)
			}

			q_lbl := fmt.tprintf("Q%d", q_num)
			hdr_badges := make([dynamic]ui.Node, 0, 3, context.temp_allocator)
			append(&hdr_badges, cav.pill(cav.Pill_Props{label = q_lbl, tone = .Yellow if is_open else .Neutral, compact = true}))
			if item.done {
				append(&hdr_badges, cav.pill(cav.Pill_Props{label = "Practiced", tone = .Green, compact = true}))
				if len(item.source) > 0 {
					append(&hdr_badges, ui.text(item.source, st = ui.Style{font_size = 11.0, color = p.fg_mute}))
				}
			} else if len(item.source) > 0 {
				append(&hdr_badges, cav.pill(cav.Pill_Props{label = item.source, tone = .Neutral, compact = true}))
			}

			header_btn := ui.pressable(
				ui.col(
					ui.row(..hdr_badges[:], st = ui.Style{gap = f32(6), align_items = .Center}),
					ui.text(item.prompt, wrap = true, st = ui.Style{font_size = 13.5, font_id = fnt_bold, color = p.fg}),
					st = ui.Style{flex = f32(1), gap = f32(4), align_items = .Stretch},
				),
				ui.icon_view(&fc.sctx, .Chevron_Down if is_open else .Chevron_Right, size = 14, color = p.fg_mute),
				on_click       = ui.call(on_toggle_prep_accordion, tctx),
				direction      = .Row,
				st             = ui.Style{padding = f32(10), gap = f32(8), align_items = .Center, border_radius = f32(10), background = p.bg_subtle if is_open else render.Color{}},
				hover_style    = ui.Style{background = p.bg_subtle},
				a11y_label     = item.prompt,
				key            = acc_key,
				burst_on_click = true,
			)

			drawer_items := make([dynamic]ui.Node, 0, 4, context.temp_allocator)
			if len(strings.trim_space(item.hint)) > 0 {
				append(&drawer_items, ui.text(fmt.tprintf("Angle: %s", item.hint), wrap = true, st = ui.Style{font_size = 12.5, color = p.fg2}))
			}
			append(&drawer_items, ui.checkbox(
				item.done,
				"Practiced",
				on_change = ui.Bool_Binding{on_change = on_prep_done_change, user = pctx},
				key       = chk_key,
			))
			append(&drawer_items, ui.col(
				ui.text("Your Talking Points", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
				ui.text_area(
					item.user_notes,
					on_change   = ui.String_Binding{on_change = on_prep_note_change, user = pctx},
					placeholder = "Jot down your story or metrics...",
					width       = ta_w,
					height      = 88,
					key         = ta_key,
				),
				st = ui.Style{gap = f32(4), align_items = .Stretch},
			))

			drawer := cav.unfurl(
				is_open,
				248,
				ui.col(..drawer_items[:], st = ui.Style{gap = f32(8), padding = f32(10), align_items = .Stretch}),
				key = unf_key,
			)

			if len(q_nodes) > 0 {
				append(&q_nodes, scene.rect({0, 1}, p.line))
			}
			append(&q_nodes, ui.col(
				header_btn,
				drawer,
				st = ui.Style{gap = f32(2), align_items = .Stretch},
			))
		} else {
			imp_total += 1
			if item.done {
				imp_done += 1
			}
			pctx := new(Prep_Item_Ctx, context.temp_allocator)
			pctx^ = Prep_Item_Ctx{st = st, item_id = item.id}
			chk_key := fmt.tprintf("prep-chk-%d", item.id)

			imp_inner := make([dynamic]ui.Node, 0, 2, context.temp_allocator)
			append(&imp_inner, ui.checkbox(
				item.done,
				item.prompt,
				on_change = ui.Bool_Binding{on_change = on_prep_done_change, user = pctx},
				key       = chk_key,
			))
			if len(strings.trim_space(item.hint)) > 0 {
				append(&imp_inner, ui.text(item.hint, wrap = true, st = ui.Style{font_size = 12.0, color = p.fg2, padding_left = f32(24)}))
			}
			append(&imp_nodes, ui.col(..imp_inner[:], st = ui.Style{gap = f32(3), align_items = .Stretch}))
		}
	}

	if len(q_nodes) == 0 {
		append(&q_nodes, scene.row(
			ui.col(
				ui.text("No interview questions yet", st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
				ui.text("Generate role-grounded questions from this job description and your resume.", wrap = true, st = ui.Style{font_size = 12.0, color = p.fg2}),
				st = ui.Style{flex = f32(1), gap = f32(2)},
			),
			wa_button(cav.Button_Props{
				key      = "prep-empty-research-btn",
				label    = "Research & Generate Prep",
				icon     = .Sparkles,
				variant  = .Primary,
				size     = .Compact,
				disabled = is_researching,
				on_click = ui.call(on_research_prep_click, st),
			}),
			spacing     = 10,
			padding     = scene.pad(12),
			bg          = p.bg_subtle,
			radius      = 10,
			cross_align = .Center,
		))
	}
	if len(imp_nodes) == 0 {
		append(&imp_nodes, ui.text("No skill-gap coaching notes recorded yet.", st = ui.Style{font_size = 13.0, color = p.fg_mute}))
	}

	btn_research := wa_button(cav.Button_Props{
		key      = "prep-research-btn",
		label    = "Researching..." if is_researching else "Research & Generate Prep",
		icon     = .Sparkles,
		variant  = .Primary if q_num == 0 else .Secondary,
		size     = .Compact,
		disabled = is_researching,
		on_click = ui.call(on_research_prep_click, st),
	})
	btn_ask := wa_button(cav.Button_Props{
		key      = "prep-ask-btn",
		label    = "Practice with Ask Avocado",
		icon     = .Book_Open,
		variant  = .Secondary,
		size     = .Compact,
		on_click = ui.call(on_practice_with_ask_click, st),
	})
	btn_custom := wa_button(cav.Button_Props{
		key      = "prep-custom-toggle-btn",
		label    = "Cancel" if st.custom_prep_form_open else "Add custom question",
		icon     = .Close if st.custom_prep_form_open else .Plus,
		variant  = .Secondary,
		size     = .Compact,
		on_click = ui.call(on_toggle_custom_prep_form, st),
	})

	action_bar: ui.Node
	if inner_w < 640 {
		action_bar = ui.col(
			ui.row(btn_research, btn_ask, st = ui.Style{gap = f32(8), align_items = .Center}),
			ui.row(btn_custom, st = ui.Style{gap = f32(8), align_items = .Center}),
			st = ui.Style{gap = f32(8), align_items = .Stretch},
		)
	} else {
		action_bar = ui.row(
			btn_research,
			btn_ask,
			ui.flex_spacer(),
			btn_custom,
			st = ui.Style{gap = f32(8), align_items = .Center},
		)
	}

	sections := make([dynamic]ui.Node, 0, 4, context.temp_allocator)
	append(&sections, action_bar)

	if st.custom_prep_form_open {
		append(&sections, cav.card(
			cav.Card_Props{key = "prep-custom-form-card", tier = .Hairline, padding = 14, gap = 8},
			ui.text("Add Custom Interview Question", st = ui.Style{font_size = 13.5, font_id = fnt_bold, color = p.fg}),
			ui.col(
				ui.text("Question", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
				ui.input(
					st.custom_prep_prompt_draft,
					on_change   = ui.String_Binding{on_change = on_custom_prep_prompt_change, user = st},
					placeholder = "e.g. Walk through a technical trade-off you disagreed with...",
					width       = input_w,
					height      = 34,
					key         = "prep-custom-prompt-input",
					a11y_label  = "Custom interview question",
				),
				st = ui.Style{gap = f32(3), align_items = .Stretch},
			),
			ui.col(
				ui.text("Angle or Talking Points (optional)", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
				ui.input(
					st.custom_prep_hint_draft,
					on_change   = ui.String_Binding{on_change = on_custom_prep_hint_change, user = st},
					placeholder = "Optional angle or talking points...",
					width       = input_w,
					height      = 34,
					key         = "prep-custom-hint-input",
					a11y_label  = "Question angle or talking points",
				),
				st = ui.Style{gap = f32(3), align_items = .Stretch},
			),
			ui.row(
				ui.flex_spacer(),
				wa_button(cav.Button_Props{
					key      = "prep-custom-save-btn",
					label    = "Save question",
					icon     = .Check,
					variant  = .Primary,
					size     = .Compact,
					on_click = ui.call(on_save_custom_prep_question, st),
				}),
			),
		))
	}

	q_badge: ui.Node
	if q_num > 0 && q_practiced == q_num {
		q_badge = cav.sticker(cav.Sticker_Props{label = "RIPE & READY", tone = .Green})
	} else if q_num > 0 {
		q_badge = cav.pill(cav.Pill_Props{label = fmt.tprintf("%d left to season", q_num - q_practiced), tone = .Neutral, compact = true})
	} else {
		q_badge = cav.pill(cav.Pill_Props{label = "0 questions", tone = .Neutral, compact = true})
	}
	q_card := cav.card(
		cav.Card_Props{key = "prep-q-card", tier = .Hairline, padding = 14, gap = 10},
		ui.row(
			ui.text("Likely Interview Questions", st = ui.Style{font_size = 14.0, font_id = fnt_bold, color = p.fg}),
			ui.flex_spacer(),
			q_badge,
			st = ui.Style{align_items = .Center},
		),
		ui.col(..q_nodes[:], st = ui.Style{gap = f32(8), align_items = .Stretch}),
	)
	append(&sections, q_card)

	imp_summary := fmt.tprintf("%d of %d completed", imp_done, imp_total)
	imp_card := cav.card(
		cav.Card_Props{key = "prep-imp-card", tier = .Hairline, padding = 14, gap = 10},
		ui.row(
			ui.text("How to Strengthen Your Fit", st = ui.Style{font_size = 14.0, font_id = fnt_bold, color = p.fg}),
			ui.flex_spacer(),
			cav.pill(cav.Pill_Props{label = imp_summary, tone = .Green if (imp_total > 0 && imp_done == imp_total) else .Neutral, compact = true}),
			st = ui.Style{align_items = .Center},
		),
		ui.col(..imp_nodes[:], st = ui.Style{gap = f32(8), align_items = .Stretch}),
	)
	append(&sections, imp_card)

	return ui.col(..sections[:], st = ui.Style{gap = f32(12), align_items = .Stretch})
}

@(private="file")
build_notes_tab :: proc(st: ^App_State, inner_w: f32) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)
	ta_w := max(f32(220), inner_w - 30)

	privacy_banner := scene.col(
		ui.text("Private on this device. AI learning is off by default - flip a switch only on notes you want included in future drafting.", wrap = true, st = ui.Style{font_size = 12.5, color = p.fg2}),
		padding      = scene.pad(12),
		bg           = p.bg_subtle,
		radius       = 12,
		border_width = 1,
		border_color = p.line,
		cross_align  = .Stretch,
	)

	note_bar_items := make([dynamic]ui.Node, 0, 4, context.temp_allocator)
	append(&note_bar_items, cav.toggle_switch(cav.Switch_Props{
		key       = "new-note-ai-switch",
		on        = st.new_note_ai_learn,
		label     = "Let AI learn from this",
		compact   = true,
		on_change = ui.Bool_Binding{on_change = on_new_note_ai_change, user = st},
	}))
	append(&note_bar_items, ui.flex_spacer())
	append(&note_bar_items, voice_mic_button(st, .Notes_Composer, "notes-voice-btn", compact = true))
	append(&note_bar_items, wa_button(cav.Button_Props{
		key      = "save-note-btn",
		label    = "Save Note",
		icon     = .Check,
		variant  = .Primary,
		size     = .Compact,
		on_click = ui.call(on_save_new_note, st),
	}))

	register_text_area_id(st, fc, "new-note-input")
	composer_nodes := make([dynamic]ui.Node, 0, 5, context.temp_allocator)
	append(&composer_nodes, ui.text("Add a Private Note", st = ui.Style{font_size = 14.0, font_id = fnt_bold, color = p.fg}))
	append(&composer_nodes, ui.text("Note Text", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}))
	append(&composer_nodes, ui.text_area(
		st.new_note_draft,
		on_change   = ui.String_Binding{on_change = on_new_note_change, user = st},
		placeholder = "Capture recruiter impressions, referrals, or follow-up reminders...",
		width       = ta_w,
		height      = 88,
		key         = "new-note-input",
	))
	append(&composer_nodes, ui.row(..note_bar_items[:], st = ui.Style{gap = f32(8), align_items = .Center}))
	if npill, has_np := voice_status_pill(st, .Notes_Composer); has_np {
		append(&composer_nodes, ui.row(npill, st = ui.Style{align_items = .Center}))
	}
	composer := cav.card(
		cav.Card_Props{key = "notes-composer-card", tier = .Hairline, padding = 14, gap = 10},
		..composer_nodes[:],
	)

	note_cards := make([dynamic]ui.Node, 0, len(st.notes), context.temp_allocator)
	if len(st.notes) == 0 {
		append(&note_cards, ui.text("No notes saved for this role yet.", st = ui.Style{font_size = 13.0, color = p.fg_mute, padding = f32(6)}))
	} else {
		for n in st.notes {
			nctx := new(Note_Item_Ctx, context.temp_allocator)
			nctx^ = Note_Item_Ctx{st = st, note_id = n.id}
			is_editing := st.editing_note_id == n.id

			body_node: ui.Node
			if is_editing {
				register_text_area_id(st, fc, "edit-note-input")
				body_node = ui.col(
					ui.text("Edit Note", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
					ui.text_area(
						st.editing_note_draft,
						on_change  = ui.String_Binding{on_change = on_edit_note_change, user = st},
						width      = ta_w,
						height     = 84,
						key        = "edit-note-input",
					),
					ui.row(
						ui.flex_spacer(),
						wa_button(cav.Button_Props{key = "edit-note-cancel", label = "Cancel", variant = .Ghost, size = .Compact, on_click = ui.call(on_cancel_edit_note, st)}),
						wa_button(cav.Button_Props{key = "edit-note-save", label = "Save Changes", variant = .Primary, size = .Compact, on_click = ui.call(on_save_edit_note, st)}),
						st = ui.Style{gap = f32(6)},
					),
					st = ui.Style{gap = f32(8), align_items = .Stretch},
				)
			} else {
				body_node = ui.text(n.body, wrap = true, st = ui.Style{font_size = 13.5, color = p.fg})
			}

			sw_key := fmt.tprintf("note-ai-sw-%d", n.id)
			edit_key := fmt.tprintf("note-edit-%d", n.id)
			del_key := fmt.tprintf("note-del-%d", n.id)
			card_key := fmt.tprintf("note-card-%d", n.id)

			append(&note_cards, cav.card(
				cav.Card_Props{key = card_key, tier = .Hairline, padding = 13, gap = 8},
				body_node,
				ui.row(
					cav.toggle_switch(cav.Switch_Props{
						key       = sw_key,
						on        = n.ai_learn,
						label     = "Let AI learn from this",
						compact   = true,
						on_change = ui.Bool_Binding{on_change = on_note_ai_change, user = nctx},
					}),
					cav.pill(cav.Pill_Props{
						label   = "Shared with AI" if n.ai_learn else "Private only",
						tone    = .Yellow if n.ai_learn else .Neutral,
						compact = true,
					}),
					ui.flex_spacer(),
					ui.text(n.created_at, st = ui.Style{font_size = 11.5, color = p.fg_mute}),
					wa_button(cav.Button_Props{key = edit_key, label = "Edit", variant = .Ghost, size = .Compact, on_click = ui.call(on_start_edit_note, nctx)}),
					wa_button(cav.Button_Props{key = del_key, label = "Delete", variant = .Danger, size = .Compact, on_click = ui.call(on_delete_note, nctx)}),
					st = ui.Style{gap = f32(6), align_items = .Center},
				),
			))
		}
	}

	return ui.col(
		privacy_banner,
		composer,
		ui.col(..note_cards[:], st = ui.Style{gap = f32(10), align_items = .Stretch}),
		st = ui.Style{gap = f32(12), align_items = .Stretch},
	)
}

@(private="file")
build_offer_tab :: proc(st: ^App_State, role: ^model.Role, inner_w: f32) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)

	if !st.has_offer {
		return cav.empty_state(cav.Empty_State_Props{
			key           = "offer-empty",
			glyph         = avocado_resting(42),
			title         = "No offer recorded for this role yet",
			body          = "When an offer arrives, capture base salary, bonus, sign-on, equity, and private vault documents right here.",
			primary_label = "Record an offer",
			on_primary    = ui.call(on_record_offer, st),
		})
	}

	live_offer := model.Offer_Details{
		base_salary  = parse_i64_loose(st.offer_base_draft),
		annual_bonus = parse_i64_loose(st.offer_bonus_draft),
		sign_on      = parse_i64_loose(st.offer_signon_draft),
	}
	annual_cash := model.format_usd(model.offer_total_annual_cash(live_offer))
	first_yr_cash := model.format_usd(model.offer_first_year_cash(live_offer))

	hero := cav.card(
		cav.Card_Props{key = "offer-hero-card", tier = .Elevated, selected = true, padding = 16, gap = 8},
		ui.row(
			avocado_ripe_hero(40),
			ui.col(
				ui.row(
					ui.text(fmt.tprintf("Offer from %s", role.company), st = ui.Style{font_size = 16.0, font_id = fnt_bold, color = p.fg}),
					cav.sticker(cav.Sticker_Props{label = "RIPE OFFER", tone = .Yellow}),
					st = ui.Style{gap = f32(8), align_items = .Center},
				),
				ui.text(fmt.tprintf("Decision deadline: %s", st.offer_deadline_draft if len(st.offer_deadline_draft) > 0 else "Flexible"), st = ui.Style{font_size = 12.5, color = p.fg2}),
				st = ui.Style{gap = f32(3)},
			),
			ui.flex_spacer(),
			ui.col(
				ui.text("TOTAL ANNUAL CASH", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute}),
				wa_tabular_text(annual_cash, 19.0, p.fg, fnt_bold, .End),
				ui.text(fmt.tprintf("Year 1 w/ sign-on: %s", first_yr_cash), st = ui.Style{font_size = 11.5, color = p.fg2}),
				st = ui.Style{gap = f32(2), align_items = .End},
			),
			st = ui.Style{gap = f32(12), align_items = .Center},
		),
	)

	field_w := max(f32(130), (inner_w - 52) / 3.0)
	half_w := max(f32(180), (inner_w - 42) / 2.0)
	ta_w := max(f32(220), inner_w - 30)

	eq_ann_usd, has_eq_ann := model.parse_annualized_equity_usd(st.offer_equity_draft)
	eq_hint_txt: string
	if has_eq_ann {
		eq_hint_txt = fmt.tprintf("Annualized: %s/yr", model.format_usd(eq_ann_usd)) if model.equity_string_is_annual(st.offer_equity_draft) else fmt.tprintf("Annualized: %s/yr (÷4)", model.format_usd(eq_ann_usd))
	} else {
		eq_hint_txt = "Enter 4-yr grant (e.g. $400k) for automatic /yr calc"
	}

	register_text_area_id(st, fc, "offer-notes-area")
	terms_card := cav.card(
		cav.Card_Props{key = "offer-terms-card", tier = .Hairline, padding = 14, gap = 10},
		ui.text("Offer Numbers & Terms", st = ui.Style{font_size = 14.0, font_id = fnt_bold, color = p.fg}),
		ui.row(
			ui.col(
				ui.text("Base · /yr ($)", st = ui.Style{font_size = 11.5, color = p.fg_mute}),
				ui.input(st.offer_base_draft, on_change = ui.String_Binding{on_change = on_offer_base_change, user = st}, width = field_w, height = 32, key = "offer-base-input", a11y_label = "Base salary per year"),
				st = ui.Style{gap = f32(3)},
			),
			ui.col(
				ui.text("Bonus · /yr ($)", st = ui.Style{font_size = 11.5, color = p.fg_mute}),
				ui.input(st.offer_bonus_draft, on_change = ui.String_Binding{on_change = on_offer_bonus_change, user = st}, width = field_w, height = 32, key = "offer-bonus-input", a11y_label = "Annual bonus per year"),
				st = ui.Style{gap = f32(3)},
			),
			ui.col(
				ui.text("Sign-on · One-time ($)", st = ui.Style{font_size = 11.5, color = p.fg_mute}),
				ui.input(st.offer_signon_draft, on_change = ui.String_Binding{on_change = on_offer_signon_change, user = st}, width = field_w, height = 32, key = "offer-signon-input", a11y_label = "One-time sign-on bonus"),
				st = ui.Style{gap = f32(3)},
			),
			st = ui.Style{gap = f32(10)},
		),
		ui.row(
			ui.col(
				ui.text("Equity · 4-yr grant", st = ui.Style{font_size = 11.5, color = p.fg_mute}),
				ui.input(st.offer_equity_draft, on_change = ui.String_Binding{on_change = on_offer_equity_change, user = st}, width = half_w, height = 32, key = "offer-equity-input", a11y_label = "Equity 4-year grant"),
				ui.text(eq_hint_txt, st = ui.Style{font_size = 11.0, color = p.green_text if has_eq_ann else p.fg_mute}),
				st = ui.Style{gap = f32(3)},
			),
			ui.col(
				ui.text("Decision Deadline", st = ui.Style{font_size = 11.5, color = p.fg_mute}),
				ui.input(st.offer_deadline_draft, on_change = ui.String_Binding{on_change = on_offer_deadline_change, user = st}, width = half_w, height = 32, key = "offer-deadline-input", a11y_label = "Decision deadline"),
				st = ui.Style{gap = f32(3)},
			),
			st = ui.Style{gap = f32(10)},
		),
		ui.col(
			ui.text("Benefits & Perks", st = ui.Style{font_size = 11.5, color = p.fg_mute}),
			ui.input(st.offer_benefits_draft, on_change = ui.String_Binding{on_change = on_offer_benefits_change, user = st}, width = ta_w, height = 32, key = "offer-benefits-input", a11y_label = "Benefits and perks"),
			st = ui.Style{gap = f32(3)},
		),
		ui.col(
			ui.text("Negotiation Notes", st = ui.Style{font_size = 11.5, color = p.fg_mute}),
			ui.text_area(st.offer_notes_draft, on_change = ui.String_Binding{on_change = on_offer_notes_change, user = st}, placeholder = "Private negotiation leverage or questions...", width = ta_w, height = 76, key = "offer-notes-area"),
			st = ui.Style{gap = f32(3)},
		),
		ui.row(
			ui.flex_spacer(),
			wa_button(cav.Button_Props{
				key      = "save-offer-btn",
				label    = "Save Offer Details",
				icon     = .Check,
				variant  = .Primary,
				size     = .Compact,
				on_click = ui.call(on_save_offer, st),
			}),
		),
	)

	shared_count := 0
	for v in st.vault_items {
		if v.ai_learn {
			shared_count += 1
		}
	}

	vault_nodes := make([dynamic]ui.Node, 0, len(st.vault_items) * 2 + 2, context.temp_allocator)
	if st.vault_paste_open {
		register_text_area_id(st, fc, "vault-body-area")
		cat_defs := [5]struct {
			key:   string,
			label: string,
		}{
			{"vault-cat-chip-base", "Base"},
			{"vault-cat-chip-equity", "Equity"},
			{"vault-cat-chip-bonus", "Bonus"},
			{"vault-cat-chip-recruiter", "Recruiter"},
			{"vault-cat-chip-other", "Other"},
		}
		cat_chips := make([dynamic]ui.Node, 0, 5, context.temp_allocator)
		for cd in cat_defs {
			cctx := new(Vault_Cat_Chip_Ctx, context.temp_allocator)
			cctx^ = Vault_Cat_Chip_Ctx{st = st, cat = cd.label}
			append(&cat_chips, wa_button(cav.Button_Props{
				key      = cd.key,
				label    = cd.label,
				variant  = .Primary if strings.equal_fold(strings.trim_space(st.vault_category_draft), cd.label) else .Secondary,
				size     = .Compact,
				on_click = ui.call(on_vault_cat_chip_click, cctx),
			}))
		}
		append(&vault_nodes, scene.col(
			ui.row(
				ui.col(
					ui.text("Document Title", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
					ui.input(st.vault_title_draft, on_change = ui.String_Binding{on_change = on_vault_title_change, user = st}, placeholder = "e.g. Recruiter Comp Email", width = half_w, height = 32, key = "vault-title-input", a11y_label = "Vault item title"),
					st = ui.Style{gap = f32(3)},
				),
				ui.col(
					ui.text("Category", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
					ui.input(st.vault_category_draft, on_change = ui.String_Binding{on_change = on_vault_cat_change, user = st}, placeholder = "e.g. Offer letter", width = max(f32(140), half_w - 20), height = 32, key = "vault-cat-input", a11y_label = "Vault item category"),
					st = ui.Style{gap = f32(3)},
				),
				st = ui.Style{gap = f32(8)},
			),
			ui.row(..cat_chips[:], st = ui.Style{gap = f32(6), align_items = .Center}),
			ui.col(
				ui.text("Excerpt or Details", st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
				ui.text_area(st.vault_body_draft, on_change = ui.String_Binding{on_change = on_vault_body_change, user = st}, placeholder = "Paste offer letter excerpt, benefits summary, or recruiter email...", width = ta_w - 20, height = 84, key = "vault-body-area"),
				st = ui.Style{gap = f32(3)},
			),
			ui.row(
				ui.text("Saved with AI learning OFF by default.", st = ui.Style{font_size = 11.5, color = p.fg_mute}),
				ui.flex_spacer(),
				wa_button(cav.Button_Props{key = "vault-paste-save-btn", label = "Save to Vault", icon = .Check, variant = .Primary, size = .Compact, on_click = ui.call(on_save_vault_paste, st)}),
				st = ui.Style{align_items = .Center},
			),
			spacing     = 8,
			padding     = scene.pad(10),
			bg          = p.bg_subtle,
			radius      = 8,
			cross_align = .Stretch,
		))
	}

	if len(st.vault_items) == 0 {
		append(&vault_nodes, scene.row(
			ui.col(
				ui.text("No offer documents stored yet", st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
				ui.text("Keep offer letters, equity grants, and recruiter emails private on this device.", wrap = true, st = ui.Style{font_size = 12.0, color = p.fg2}),
				st = ui.Style{flex = f32(1), gap = f32(2)},
			),
			wa_button(cav.Button_Props{
				key      = "vault-empty-paste-btn",
				label    = "Paste text",
				icon     = .Plus,
				variant  = .Primary,
				size     = .Compact,
				on_click = ui.call(on_toggle_vault_paste, st),
			}),
			spacing     = 10,
			padding     = scene.pad(12),
			bg          = p.bg_subtle,
			radius      = 10,
			cross_align = .Center,
		))
	} else {
		for item, v_idx in st.vault_items {
			vctx := new(Vault_Item_Ctx, context.temp_allocator)
			vctx^ = Vault_Item_Ctx{st = st, item_id = item.id}
			is_exp := st.expanded_vault_id == item.id

			sw_key := fmt.tprintf("vault-ai-sw-%d", item.id)
			view_key := fmt.tprintf("vault-view-%d", item.id)
			copy_key := fmt.tprintf("vault-copy-%d", item.id)
			del_key := fmt.tprintf("vault-del-%d", item.id)
			unf_key := fmt.tprintf("vault-unfurl-%d", item.id)

			if v_idx > 0 {
				append(&vault_nodes, scene.rect({0, 1}, p.line))
			}
			append(&vault_nodes, ui.col(
				ui.row(
					ui.col(
						ui.row(
							ui.text(item.title, st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
							cav.pill(cav.Pill_Props{label = item.category if len(item.category) > 0 else "Vault", tone = .Neutral, compact = true}),
							st = ui.Style{gap = f32(6), align_items = .Center},
						),
						ui.text(fmt.tprintf("%s · %s", item.meta, item.created_at), st = ui.Style{font_size = 11.5, color = p.fg_mute}),
						st = ui.Style{gap = f32(2)},
					),
					ui.flex_spacer(),
					wa_button(cav.Button_Props{key = view_key, label = "Hide" if is_exp else "View", variant = .Ghost, size = .Compact, on_click = ui.call(on_vault_toggle_expand, vctx)}),
					wa_button(cav.Button_Props{key = copy_key, label = "Copy", variant = .Ghost, size = .Compact, on_click = ui.call(on_vault_copy, vctx)}),
					wa_button(cav.Button_Props{key = del_key, label = "Remove", variant = .Danger, size = .Compact, on_click = ui.call(on_vault_delete, vctx)}),
					st = ui.Style{gap = f32(4), align_items = .Center},
				),
				cav.unfurl(
					is_exp,
					96,
					scene.col(
						ui.text(item.content, wrap = true, st = ui.Style{font_size = 12.0, color = p.fg2}),
						padding     = scene.pad(10),
						bg          = p.bg_subtle,
						radius      = 8,
						cross_align = .Stretch,
					),
					key = unf_key,
				),
				ui.row(
					cav.toggle_switch(cav.Switch_Props{
						key       = sw_key,
						on        = item.ai_learn,
						label     = "Let AI learn from this",
						compact   = true,
						on_change = ui.Bool_Binding{on_change = on_vault_ai_change, user = vctx},
					}),
					ui.flex_spacer(),
					cav.pill(cav.Pill_Props{
						label   = "Shared with AI" if item.ai_learn else "Private on device",
						tone    = .Yellow if item.ai_learn else .Neutral,
						compact = true,
					}),
					st = ui.Style{align_items = .Center},
				),
				st = ui.Style{gap = f32(8), padding_y = f32(6), align_items = .Stretch},
			))
		}
	}

	vault_summary := fmt.tprintf("%d of %d vault items shared with AI", shared_count, len(st.vault_items))
	vault_card := cav.card(
		cav.Card_Props{key = "offer-vault-card", tier = .Hairline, padding = 14, gap = 10},
		ui.row(
			ui.col(
				ui.text("Offer & Role Vault", st = ui.Style{font_size = 14.0, font_id = fnt_bold, color = p.fg}),
				ui.text(vault_summary, st = ui.Style{font_size = 12.0, color = p.fg_mute}),
				st = ui.Style{gap = f32(2)},
			),
			ui.flex_spacer(),
			wa_button(cav.Button_Props{
				key      = "vault-attach-btn",
				label    = "Attach file",
				icon     = .Folder,
				variant  = .Secondary,
				size     = .Compact,
				on_click = ui.call(on_vault_attach_file, st),
			}),
			wa_button(cav.Button_Props{
				key      = "vault-paste-toggle-btn",
				label    = "Close paste" if st.vault_paste_open else "Paste text",
				icon     = .Plus,
				variant  = .Secondary,
				size     = .Compact,
				on_click = ui.call(on_toggle_vault_paste, st),
			}),
			st = ui.Style{gap = f32(6), align_items = .Center},
		),
		ui.col(..vault_nodes[:], st = ui.Style{gap = f32(8), align_items = .Stretch}),
	)

	return ui.col(hero, terms_card, vault_card, st = ui.Style{gap = f32(12), align_items = .Stretch})
}

build_action_dock :: proc(st: ^App_State, role: ^model.Role, detail_w: f32) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	ty := th.typography
	fnt_semi := cav.resolve_font_semibold(fc.sctx.renderer, th.fonts)
	compact := detail_w < 680
	wrap_dock := detail_w < 520

	primary_btn: ui.Node
	secondary_items := make([dynamic]ui.Node, 0, 4, context.temp_allocator)
	switch role.stage {
	case .Up_Next:
		primary_btn = wa_button(cav.Button_Props{
			key      = "dock-primary-btn",
			label    = fmt.tprintf("Apply at %s", role.company),
			icon     = .External_Link,
			variant  = .Primary,
			size     = .Compact if compact else .Default,
			on_click = ui.call(on_dock_primary, st),
		})
		append(&secondary_items, ui.checkbox(
			st.settings.open_resume_folder,
			"Open resume folder" if compact else "Always open resume folder",
			on_change = ui.Bool_Binding{on_change = on_dock_resume_chk, user = st},
			key       = "dock-resume-folder-chk",
		))
	case .Applied:
		primary_btn = wa_button(cav.Button_Props{
			key      = "dock-primary-btn",
			label    = fmt.tprintf("Open %s", role.company) if compact else fmt.tprintf("Open %s Posting", role.company),
			icon     = .External_Link,
			variant  = .Secondary,
			size     = .Compact,
			on_click = ui.call(on_dock_primary, st),
		})
		if !compact && len(role.stage_note) > 0 {
			append(&secondary_items, ui.text(role.stage_note, st = ui.Style{font_size = 12.0, color = p.fg_mute}))
		}
	case .Interviewing:
		primary_btn = wa_button(cav.Button_Props{
			key      = "dock-primary-btn",
			label    = fmt.tprintf("Open %s", role.company) if compact else fmt.tprintf("Open %s Posting", role.company),
			icon     = .External_Link,
			variant  = .Secondary,
			size     = .Compact,
			on_click = ui.call(on_dock_primary, st),
		})
		append(&secondary_items, wa_button(cav.Button_Props{
			key      = "dock-jump-prep-btn",
			label    = "Prep" if compact else "Jump to Prep",
			icon     = .Book_Open,
			variant  = .Secondary,
			size     = .Compact,
			on_click = ui.call(on_dock_jump_prep, st),
		}))
	case .Offer:
		primary_btn = wa_button(cav.Button_Props{
			key      = "dock-primary-btn",
			label    = "Review Offer & Vault",
			icon     = .Star,
			variant  = .Primary,
			size     = .Compact if compact else .Default,
			on_click = ui.call(on_dock_primary, st),
		})
		if !compact && len(st.offer_deadline_draft) > 0 {
			append(&secondary_items, ui.text(fmt.tprintf("Due %s", st.offer_deadline_draft), st = ui.Style{font_size = 12.0, color = p.fg_mute}))
		}
	}

	if role.stage != .Offer && len(st.cover_letter_draft) > 0 {
		append(&secondary_items, wa_button(cav.Button_Props{
			key      = "dock-copy-letter-btn",
			label    = "Copy" if compact else "Copy letter",
			icon     = .Copy,
			variant  = .Secondary,
			size     = .Compact,
			on_click = ui.call(on_copy_cover_letter, st),
		}))
	}

	stage_lbl := model.stage_label(role.stage) if compact else fmt.tprintf("Stage: %s", model.stage_label(role.stage))
	stage_bg := p.bg_muted if p.is_dark else p.surface
	stage_hover := render.color_tint(p.bg_muted, 0.06) if p.is_dark else p.bg_subtle
	stage_bdr := control_border_color(p.is_dark)
	stage_btn := ui.pressable(
		ui.text(stage_lbl, st = ui.Style{font_size = ty.compact_button_label, font_id = fnt_semi, color = p.fg}),
		ui.icon_view(&fc.sctx, .Chevron_Down, size = 13, color = p.fg2),
		on_click       = ui.call(on_toggle_dock_stage_pop, st),
		direction      = .Row,
		st             = ui.Style{
			height        = f32(30),
			padding_x     = f32(11),
			gap           = f32(6),
			align_items   = .Center,
			background    = stage_bg,
			border_radius = f32(9),
			border_width  = f32(1.5),
			border_color  = stage_bdr,
		},
		hover_style    = ui.Style{background = stage_hover},
		a11y_role      = .Button,
		a11y_label     = stage_lbl,
		key            = "dock-stage-btn",
		burst_on_click = true,
	)

	pad_x: f32 = 12 if compact else 18
	gap_v: f32 = 6 if compact else 10
	apply_helper: ui.Node
	has_apply_helper := role.stage == .Up_Next
	if has_apply_helper {
		apply_helper = ui.text(
			"Opens employer page · Status stays Up Next until you confirm",
			wrap = true,
			st   = ui.Style{font_size = 11.0, color = p.fg_mute},
		)
	}
	if wrap_dock {
		dock_rows := make([dynamic]ui.Node, 0, 3, context.temp_allocator)
		append(&dock_rows, scene.row(
			primary_btn,
			scene.flex(1, scene.spacer(0)),
			stage_btn,
			spacing     = 8,
			cross_align = .Center,
		))
		if len(secondary_items) > 0 {
			append(&dock_rows, scene.row(
				..secondary_items[:],
				spacing     = 10,
				cross_align = .Center,
			))
		}
		if has_apply_helper {
			append(&dock_rows, apply_helper)
		}
		return scene.col(
			scene.rect({0, 1}, p.line),
			scene.col(
				..dock_rows[:],
				spacing     = 6,
				padding     = [4]f32{11, pad_x, 16, pad_x},
				bg          = p.surface,
				cross_align = .Stretch,
			),
			cross_align = .Stretch,
		)
	}

	left_items := make([dynamic]ui.Node, 0, 1 + len(secondary_items), context.temp_allocator)
	append(&left_items, primary_btn)
	for n in secondary_items {
		append(&left_items, n)
	}
	dock_inner_rows := make([dynamic]ui.Node, 0, 2, context.temp_allocator)
	append(&dock_inner_rows, scene.row(
		scene.row(..left_items[:], spacing = gap_v, cross_align = .Center),
		scene.flex(1, scene.spacer(0)),
		stage_btn,
		cross_align = .Center,
	))
	if has_apply_helper {
		append(&dock_inner_rows, apply_helper)
	}
	return scene.col(
		scene.rect({0, 1}, p.line),
		scene.col(
			..dock_inner_rows[:],
			spacing     = 6,
			padding     = [4]f32{11, pad_x, 16, pad_x},
			min_height  = 78 if has_apply_helper else 64,
			bg          = p.surface,
			cross_align = .Stretch,
		),
		cross_align = .Stretch,
	)
}

build_dock_stage_popover :: proc(st: ^App_State) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)

	role, rok := selected_role(st)
	if !rok {
		return scene.spacer(0)
	}

	btn_id := ui.scoped_id("dock-stage-btn") | scene.WIDGET_ID_EXPLICIT_BIT
	anchor := scene.widget_last_rect(&fc.sctx, btn_id)
	if anchor.w <= 0 {
		win_w := fc.window_size.x if fc != nil else f32(1440)
		win_h := fc.window_size.y if fc != nil else f32(900)
		anchor = ui.Rect{win_w - 180, win_h - 48, 140, 32}
	}

	stages := [4]model.Stage{.Up_Next, .Applied, .Interviewing, .Offer}
	items := make([dynamic]ui.Node, 0, 5, context.temp_allocator)
	append(&items, ui.text("WHERE THINGS STAND", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute}))
	for stg in stages {
		sctx := new(Dock_Stage_Choice_Ctx, context.temp_allocator)
		sctx^ = Dock_Stage_Choice_Ctx{st = st, stage = stg}
		key := fmt.tprintf("dock-stage-opt-%d", int(stg))
		append(&items, wa_button(cav.Button_Props{
			key      = key,
			label    = model.stage_label(stg),
			icon     = .Check if role.stage == stg else .None,
			variant  = .Primary if role.stage == stg else .Ghost,
			size     = .Compact,
			width    = 172,
			on_click = ui.call(on_dock_stage_pick, sctx),
		}))
	}

	return cav.popover(
		st.dock_stage_pop_open,
		anchor,
		204,
		ui.col(..items[:], st = ui.Style{gap = f32(6), align_items = .Stretch}),
		on_dismiss = ui.call(on_dismiss_dock_stage_pop, st),
		placement  = .Above,
		key        = "dock-stage-popover",
	)
}

build_detail_sheet :: proc(st: ^App_State, detail_w: f32) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	ty := th.typography
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)

	role, rok := selected_role(st)
	if !rok {
		return ui.col(
			ui.flex_spacer(),
			ui.row(
				ui.flex_spacer(),
				cav.empty_state(cav.Empty_State_Props{
					key           = "detail-empty",
					glyph         = avocado_resting(42),
					title         = "Your reading desk is clear",
					body          = "Select any role in the queue to review fit notes, resumes, prep, and offers.",
					primary_label = "Search for Roles",
					on_primary    = ui.call(on_detail_empty_search, st),
				}),
				ui.flex_spacer(),
			),
			ui.flex_spacer(),
			st = ui.Style{flex = f32(1), background = p.bg, align_items = .Stretch},
		)
	}

	tab_narrow := detail_w < 500
	sheet_pad: f32 = 16 if tab_narrow else 20
	inner_w := max(f32(280), min(f32(820), detail_w - sheet_pad * 2))

	eyebrow := fmt.tprintf("%s · %s · %s", role.company, role.source if len(role.source) > 0 else "Saved role", role.age_label)
	if len(role.org_note) > 0 {
		eyebrow = fmt.tprintf("%s · %s", eyebrow, role.org_note)
	}

	meta_row_items := make([dynamic]ui.Node, 0, 3, context.temp_allocator)
	append(&meta_row_items, ui.text(fmt.tprintf("%s · %s", role.comp_display, role.location), st = ui.Style{font_size = 13.0, color = p.fg2}))
	append(&meta_row_items, cav.pill(cav.Pill_Props{
		label   = model.stage_label(role.stage),
		tone    = stage_pill_tone(role.stage),
		compact = true,
	}))
	if role.stage == .Applied {
		append(&meta_row_items, cav.sticker(cav.Sticker_Props{label = "SENT", tone = .Green}))
	}

	sheet_hdr := ui.row(
		ui.col(
			ui.text(eyebrow, st = ui.Style{font_size = 12.0, font_id = fnt_bold, color = p.fg_mute}),
			wa_prose_text(role.title, ty.screen_title, 1.20, p.fg, fnt_bold, max(f32(180), inner_w - 76), false),
			ui.row(..meta_row_items[:], st = ui.Style{gap = f32(8), align_items = .Center}),
			st = ui.Style{flex = f32(1), gap = f32(4), align_items = .Stretch},
		),
		fit_ring_gauge(role.fit_score, role.fit_tier == .Stretch, 56),
		st = ui.Style{gap = f32(14), align_items = .Center},
	)

	readiness_strip := build_role_readiness_strip(st, role)

	tab_items := [5]cav.Underline_Tab_Item{
		{label = "Overview"},
		{label = "Resume" if tab_narrow else "Resume & Letter"},
		{label = "Prep", count = len(st.prep_items)},
		{label = "Notes", count = len(st.notes)},
		{label = "Offer", count = 1 if st.has_offer else 0},
	}
	tabs_bar := cav.underline_tabs(cav.Underline_Tabs_Props{
		key       = "detail-tabs",
		items     = tab_items[:],
		active    = int(st.detail_tab),
		on_change = ui.Int_Binding{on_change = on_detail_tab_change, user = st},
		min_tab_w = 48 if tab_narrow else 64,
	})

	tab_body: ui.Node
	switch st.detail_tab {
	case .Overview:
		tab_body = build_overview_tab(st, role, inner_w)
	case .Resume_Letter:
		tab_body = build_resume_tab(st, role, inner_w)
	case .Prep:
		tab_body = build_prep_tab(st, inner_w)
	case .Notes:
		tab_body = build_notes_tab(st, inner_w)
	case .Offer:
		tab_body = build_offer_tab(st, role, inner_w)
	}

	scroll_items := make([dynamic]ui.Node, 0, 5, context.temp_allocator)
	append(&scroll_items, sheet_hdr)
	append(&scroll_items, readiness_strip)
	if checkin_node, has_checkin := build_apply_checkin_ribbon(st, role); has_checkin {
		append(&scroll_items, checkin_node)
	}
	append(&scroll_items, tabs_bar)
	append(&scroll_items, tab_body)

	scroll_inner := ui.col(
		..scroll_items[:],
		st = ui.Style{gap = f32(12), padding = sheet_pad, max_width = inner_w + sheet_pad * 2, align_items = .Stretch},
	)

	sheet_scroll := ui.scroll(
		scroll_inner,
		key = "detail-sheet-scroll",
		st  = ui.Style{flex = f32(1)},
	)
	scroll_zone_id := ui.scoped_id("detail-sheet-scroll-zone") | scene.WIDGET_ID_EXPLICIT_BIT
	sheet_scroll_zoned, _ := scene.zone(&fc.sctx, sheet_scroll, scroll_zone_id)

	return ui.col(
		ui.box(sheet_scroll_zoned, st = ui.Style{flex = f32(1), align_items = .Stretch}),
		build_action_dock(st, role, detail_w),
		st = ui.Style{flex = f32(1), background = p.bg, align_items = .Stretch},
	)
}
