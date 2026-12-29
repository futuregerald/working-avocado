package wa_ui

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import jatelo "jatelo:."
import cav "jatelo:cavendish"
import "jatelo:db"
import "jatelo:scene"
import "jatelo:ui"
import "../model"
import store "../store"
import "../sys"

Workspace_View :: enum u8 {
	Workbench,
	Kanban,
	Resumes,
	Offers,
}

Detail_Tab :: enum u8 {
	Overview,
	Resume_Letter,
	Prep,
	Notes,
	Offer,
}

Overview_Sub_View :: enum u8 {
	Summary,
	Full_JD,
	In_App_Browser,
}

App_State :: struct {
	db_store:             ^store.Store,
	plat:                 sys.Platform_Ops,
	file_pick:            sys.File_Pick_Slot,
	settings:             model.App_Settings,
	profiles:             [dynamic]model.Profile,
	active_profile_idx:   int,
	roles:                [dynamic]model.Role,
	visible_role_indices: [dynamic]int,
	selected_role_id:     i64,
	cover_letter_role_ids: map[i64]bool,
	offer_summaries:      [dynamic]model.Offer_Summary,

	notes:                [dynamic]model.Role_Note,
	cover_letter:         model.Cover_Letter,
	has_cover_letter:     bool,
	prep_items:           [dynamic]model.Prep_Item,
	offer:                model.Offer_Details,
	has_offer:            bool,
	vault_items:          [dynamic]model.Offer_Vault_Item,
	primary_resume:       model.Resume_Record,
	has_primary_resume:   bool,

	view:                 Workspace_View,
	detail_tab:           Detail_Tab,
	overview_sub:         Overview_Sub_View,
	filter:               model.Role_Filter,
	search_query:         string,

	filter_popover_open:  bool,
	dock_stage_pop_open:  bool,
	settings_modal_open:  bool,
	shortcuts_modal_open: bool,
	palette_open:         bool,
	palette_query:        cav.Drag_Text_Buf,
	drag_state:           cav.Drag_State,

	open_prep_idx:        int,
	new_note_draft:       string,
	new_note_ai_learn:    bool,
	editing_note_id:      i64,
	editing_note_draft:   string,

	resume_paste_draft:   string,
	cover_letter_draft:   string,

	offer_base_draft:     string,
	offer_bonus_draft:    string,
	offer_signon_draft:   string,
	offer_equity_draft:   string,
	offer_deadline_draft: string,
	offer_benefits_draft: string,
	offer_notes_draft:    string,

	vault_paste_open:     bool,
	vault_title_draft:    string,
	vault_category_draft: string,
	vault_body_draft:     string,
	expanded_vault_id:    i64,

	onboard_name_draft:   string,
	onboard_sub_draft:    string,
	new_prof_name_draft:  string,
	new_prof_sub_draft:   string,

	toast_visible:        bool,
	toast_title:          string,
	toast_body:           string,
	toast_kind:           ui.Toast_Kind,
	toast_until_ns:       i64,

	focus_search_pending: bool,
	prev_text_area_ids:   [dynamic]scene.Widget_ID,
	curr_text_area_ids:   [dynamic]scene.Widget_ID,
	allocator:            mem.Allocator,
}

@(private="package")
set_owned_str :: proc(dst: ^string, val: string, alloc: mem.Allocator) {
	if len(dst^) > 0 {
		delete(dst^, alloc)
		dst^ = ""
	}
	if len(val) > 0 {
		dst^ = strings.clone(val, alloc)
	}
}

@(private="file")
clear_profiles :: proc(st: ^App_State) {
	for i in 0 ..< len(st.profiles) {
		model.destroy_profile(&st.profiles[i], st.allocator)
	}
	clear(&st.profiles)
}

@(private="file")
clear_roles :: proc(st: ^App_State) {
	for i in 0 ..< len(st.roles) {
		model.destroy_role(&st.roles[i], st.allocator)
	}
	clear(&st.roles)
}

@(private="file")
clear_summaries :: proc(st: ^App_State) {
	clear(&st.cover_letter_role_ids)
	for i in 0 ..< len(st.offer_summaries) {
		model.destroy_offer_summary(&st.offer_summaries[i], st.allocator)
	}
	clear(&st.offer_summaries)
}

clear_role_composer_drafts :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	a := st.allocator
	set_owned_str(&st.new_note_draft, "", a)
	st.new_note_ai_learn = false
	st.editing_note_id = 0
	set_owned_str(&st.editing_note_draft, "", a)
	st.vault_paste_open = false
	set_owned_str(&st.vault_title_draft, "", a)
	set_owned_str(&st.vault_category_draft, "", a)
	set_owned_str(&st.vault_body_draft, "", a)
	st.expanded_vault_id = 0
	st.open_prep_idx = 0
	st.dock_stage_pop_open = false
}

@(private="file")
clear_role_details :: proc(st: ^App_State) {
	for i in 0 ..< len(st.notes) {
		model.destroy_role_note(&st.notes[i], st.allocator)
	}
	clear(&st.notes)
	model.destroy_cover_letter(&st.cover_letter, st.allocator)
	st.cover_letter = {}
	st.has_cover_letter = false
	for i in 0 ..< len(st.prep_items) {
		model.destroy_prep_item(&st.prep_items[i], st.allocator)
	}
	clear(&st.prep_items)
	model.destroy_offer_details(&st.offer, st.allocator)
	st.offer = {}
	st.has_offer = false
	for i in 0 ..< len(st.vault_items) {
		model.destroy_offer_vault_item(&st.vault_items[i], st.allocator)
	}
	clear(&st.vault_items)
}

app_state_init :: proc(
	st: ^App_State,
	db_store: ^store.Store,
	plat: sys.Platform_Ops,
	init_dark_override: Maybe(bool) = nil,
	allocator := context.allocator,
) {
	st^ = App_State{
		db_store              = db_store,
		plat                  = plat,
		profiles              = make([dynamic]model.Profile, 0, 4, allocator),
		roles                 = make([dynamic]model.Role, 0, 16, allocator),
		visible_role_indices  = make([dynamic]int, 0, 16, allocator),
		cover_letter_role_ids = make(map[i64]bool, 16, allocator),
		offer_summaries       = make([dynamic]model.Offer_Summary, 0, 4, allocator),
		notes                 = make([dynamic]model.Role_Note, 0, 8, allocator),
		prep_items            = make([dynamic]model.Prep_Item, 0, 8, allocator),
		vault_items           = make([dynamic]model.Offer_Vault_Item, 0, 8, allocator),
		prev_text_area_ids    = make([dynamic]scene.Widget_ID, 0, 16, allocator),
		curr_text_area_ids    = make([dynamic]scene.Widget_ID, 0, 16, allocator),
		allocator             = allocator,
	}
	if db_store != nil {
		loaded, err := store.load_settings(db_store, allocator)
		if db.error_ok(err) {
			st.settings = loaded
		} else {
			st.settings = model.default_settings(allocator)
		}
	} else {
		st.settings = model.default_settings(allocator)
	}

	if dark_ov, has_ov := init_dark_override.?; has_ov {
		st.settings.dark_theme = dark_ov
	}

	app_state_reload_profiles(st)
}

app_state_destroy :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	a := st.allocator
	clear_profiles(st)
	delete(st.profiles)
	clear_roles(st)
	delete(st.roles)
	delete(st.visible_role_indices)
	clear_summaries(st)
	delete(st.cover_letter_role_ids)
	delete(st.offer_summaries)
	clear_role_details(st)
	delete(st.notes)
	delete(st.prep_items)
	delete(st.vault_items)
	model.destroy_resume_record(&st.primary_resume, a)
	model.destroy_settings(&st.settings, a)

	set_owned_str(&st.search_query, "", a)
	set_owned_str(&st.new_note_draft, "", a)
	set_owned_str(&st.editing_note_draft, "", a)
	set_owned_str(&st.resume_paste_draft, "", a)
	set_owned_str(&st.cover_letter_draft, "", a)
	set_owned_str(&st.offer_base_draft, "", a)
	set_owned_str(&st.offer_bonus_draft, "", a)
	set_owned_str(&st.offer_signon_draft, "", a)
	set_owned_str(&st.offer_equity_draft, "", a)
	set_owned_str(&st.offer_deadline_draft, "", a)
	set_owned_str(&st.offer_benefits_draft, "", a)
	set_owned_str(&st.offer_notes_draft, "", a)
	set_owned_str(&st.vault_title_draft, "", a)
	set_owned_str(&st.vault_category_draft, "", a)
	set_owned_str(&st.vault_body_draft, "", a)
	set_owned_str(&st.onboard_name_draft, "", a)
	set_owned_str(&st.onboard_sub_draft, "", a)
	set_owned_str(&st.new_prof_name_draft, "", a)
	set_owned_str(&st.new_prof_sub_draft, "", a)
	set_owned_str(&st.toast_title, "", a)
	set_owned_str(&st.toast_body, "", a)

	delete(st.prev_text_area_ids)
	delete(st.curr_text_area_ids)
	st^ = {}
}

active_profile :: proc(st: ^App_State) -> (^model.Profile, bool) {
	if st == nil || len(st.profiles) == 0 {
		return nil, false
	}
	idx := clamp(st.active_profile_idx, 0, len(st.profiles) - 1)
	return &st.profiles[idx], true
}

selected_role :: proc(st: ^App_State) -> (^model.Role, bool) {
	if st == nil || len(st.roles) == 0 {
		return nil, false
	}
	for i in 0 ..< len(st.roles) {
		if st.roles[i].id == st.selected_role_id {
			return &st.roles[i], true
		}
	}
	return &st.roles[0], true
}

show_toast :: proc(st: ^App_State, title: string, body := "", kind: ui.Toast_Kind = .Success) {
	if st == nil {
		return
	}
	set_owned_str(&st.toast_title, title, st.allocator)
	set_owned_str(&st.toast_body, body, st.allocator)
	st.toast_kind = kind
	st.toast_visible = true
	fc := ui.current_ctx()
	now := fc.sctx.now_ns if (fc != nil && fc.sctx.now_ns > 0) else time.now()._nsec
	st.toast_until_ns = now + 2_800_000_000
}

app_state_apply_theme_and_motion :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	jatelo.set_theme(cav.tokens_dark() if st.settings.dark_theme else cav.tokens_light())
	jatelo.set_reduced_motion(st.settings.reduced_motion)
}

app_state_persist_settings :: proc(st: ^App_State) {
	if st == nil || st.db_store == nil {
		return
	}
	_ = store.save_settings(st.db_store, st.settings)
}

app_state_reload_profiles :: proc(st: ^App_State) {
	if st == nil || st.db_store == nil {
		return
	}
	clear_profiles(st)
	loaded, err := store.list_profiles(st.db_store, st.allocator)
	if db.error_ok(err) && len(loaded) > 0 {
		for p in loaded {
			append(&st.profiles, p)
		}
		delete(loaded, st.allocator)
	}

	if len(st.profiles) == 0 {
		st.active_profile_idx = 0
		clear_roles(st)
		clear(&st.visible_role_indices)
		clear_summaries(st)
		clear_role_composer_drafts(st)
		clear_role_details(st)
		set_owned_str(&st.cover_letter_draft, "", st.allocator)
		set_owned_str(&st.offer_base_draft, "", st.allocator)
		set_owned_str(&st.offer_bonus_draft, "", st.allocator)
		set_owned_str(&st.offer_signon_draft, "", st.allocator)
		set_owned_str(&st.offer_equity_draft, "", st.allocator)
		set_owned_str(&st.offer_deadline_draft, "", st.allocator)
		set_owned_str(&st.offer_benefits_draft, "", st.allocator)
		set_owned_str(&st.offer_notes_draft, "", st.allocator)
		model.destroy_resume_record(&st.primary_resume, st.allocator)
		st.primary_resume = {}
		st.has_primary_resume = false
		return
	}

	found_idx := 0
	if st.settings.active_profile_id > 0 {
		for p, i in st.profiles {
			if p.id == st.settings.active_profile_id {
				found_idx = i
				break
			}
		}
	}
	st.active_profile_idx = found_idx
	st.settings.active_profile_id = st.profiles[found_idx].id
	app_state_reload_roles(st)
}

app_state_reload_summaries :: proc(st: ^App_State) {
	if st == nil || st.db_store == nil {
		return
	}
	clear_summaries(st)
	prof, ok := active_profile(st)
	if !ok {
		return
	}
	if cl_ids, cerr := store.list_cover_letter_role_ids(st.db_store, prof.id, context.temp_allocator); db.error_ok(cerr) {
		for rid in cl_ids {
			st.cover_letter_role_ids[rid] = true
		}
	}
	if sums, serr := store.list_offer_summaries(st.db_store, prof.id, st.allocator); db.error_ok(serr) && len(sums) > 0 {
		for s in sums {
			append(&st.offer_summaries, s)
		}
		delete(sums, st.allocator)
	}
}

app_state_reload_roles :: proc(st: ^App_State) {
	if st == nil || st.db_store == nil {
		return
	}
	prof, ok := active_profile(st)
	if !ok {
		return
	}

	model.destroy_resume_record(&st.primary_resume, st.allocator)
	st.primary_resume = {}
	st.has_primary_resume = false
	if res, has_r, rerr := store.get_primary_resume(st.db_store, prof.id, st.allocator); db.error_ok(rerr) && has_r {
		st.primary_resume = res
		st.has_primary_resume = true
		set_owned_str(&st.resume_paste_draft, res.body_text, st.allocator)
	} else {
		set_owned_str(&st.resume_paste_draft, "", st.allocator)
	}

	clear_roles(st)
	all_roles, rerr := store.list_roles(st.db_store, prof.id, st.allocator)
	if db.error_ok(rerr) && len(all_roles) > 0 {
		for r in all_roles {
			append(&st.roles, r)
		}
		delete(all_roles, st.allocator)
	}

	app_state_reload_summaries(st)
	app_state_recompute_visible_roles(st)
	app_state_reload_selected_role_details(st)
}

app_state_recompute_visible_roles :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	prev_sel := st.selected_role_id
	clear(&st.visible_role_indices)
	prof, ok := active_profile(st)
	if !ok || len(st.roles) == 0 {
		st.selected_role_id = 0
		if prev_sel != 0 {
			clear_role_composer_drafts(st)
			app_state_reload_selected_role_details(st)
		}
		return
	}

	st.filter.search = st.search_query
	ignore_stage := st.view == .Kanban
	trimmed_q := strings.trim_space(st.search_query)

	if len(trimmed_q) > 0 && st.db_store != nil {
		matched, err := store.search_roles(st.db_store, prof.id, st.filter, ignore_stage, context.temp_allocator)
		if db.error_ok(err) {
			for m in matched {
				for r, idx in st.roles {
					if r.id == m.id {
						append(&st.visible_role_indices, idx)
						break
					}
				}
			}
			for i in 0 ..< len(matched) {
				model.destroy_role(&matched[i], context.temp_allocator)
			}
		}
	} else {
		indices := model.filter_and_sort_roles(st.roles[:], st.filter, ignore_stage, context.temp_allocator)
		for idx in indices {
			append(&st.visible_role_indices, idx)
		}
	}

	sel_visible := false
	for idx in st.visible_role_indices {
		if st.roles[idx].id == st.selected_role_id {
			sel_visible = true
			break
		}
	}
	if !sel_visible && len(st.visible_role_indices) > 0 {
		st.selected_role_id = st.roles[st.visible_role_indices[0]].id
	} else if st.selected_role_id == 0 && len(st.roles) > 0 {
		st.selected_role_id = st.roles[0].id
	}

	if st.selected_role_id != prev_sel {
		clear_role_composer_drafts(st)
		app_state_reload_selected_role_details(st)
	}
}

app_state_reload_selected_role_details :: proc(st: ^App_State) {
	if st == nil || st.db_store == nil {
		return
	}
	clear_role_details(st)
	set_owned_str(&st.cover_letter_draft, "", st.allocator)
	set_owned_str(&st.offer_base_draft, "", st.allocator)
	set_owned_str(&st.offer_bonus_draft, "", st.allocator)
	set_owned_str(&st.offer_signon_draft, "", st.allocator)
	set_owned_str(&st.offer_equity_draft, "", st.allocator)
	set_owned_str(&st.offer_deadline_draft, "", st.allocator)
	set_owned_str(&st.offer_benefits_draft, "", st.allocator)
	set_owned_str(&st.offer_notes_draft, "", st.allocator)

	prof, pok := active_profile(st)
	role, rok := selected_role(st)
	if !pok || !rok {
		return
	}

	if notes, nerr := store.list_notes(st.db_store, prof.id, role.id, st.allocator); db.error_ok(nerr) && len(notes) > 0 {
		for n in notes {
			append(&st.notes, n)
		}
		delete(notes, st.allocator)
	}

	if cl, has_cl, cerr := store.get_cover_letter(st.db_store, prof.id, role.id, st.allocator); db.error_ok(cerr) && has_cl {
		st.cover_letter = cl
		st.has_cover_letter = true
		set_owned_str(&st.cover_letter_draft, cl.body, st.allocator)
	} else {
		set_owned_str(&st.cover_letter_draft, "", st.allocator)
	}

	if preps, perr := store.list_prep_items(st.db_store, prof.id, role.id, st.allocator); db.error_ok(perr) && len(preps) > 0 {
		for p in preps {
			append(&st.prep_items, p)
		}
		delete(preps, st.allocator)
	}

	if off, has_off, oerr := store.get_offer(st.db_store, prof.id, role.id, st.allocator); db.error_ok(oerr) && has_off {
		st.offer = off
		st.has_offer = true
		set_owned_str(&st.offer_base_draft, fmt.tprintf("%d", off.base_salary), st.allocator)
		set_owned_str(&st.offer_bonus_draft, fmt.tprintf("%d", off.annual_bonus), st.allocator)
		set_owned_str(&st.offer_signon_draft, fmt.tprintf("%d", off.sign_on), st.allocator)
		set_owned_str(&st.offer_equity_draft, off.equity, st.allocator)
		set_owned_str(&st.offer_deadline_draft, off.deadline, st.allocator)
		set_owned_str(&st.offer_benefits_draft, off.benefits, st.allocator)
		set_owned_str(&st.offer_notes_draft, off.notes, st.allocator)
	} else {
		set_owned_str(&st.offer_base_draft, "", st.allocator)
		set_owned_str(&st.offer_bonus_draft, "", st.allocator)
		set_owned_str(&st.offer_signon_draft, "", st.allocator)
		set_owned_str(&st.offer_equity_draft, "", st.allocator)
		set_owned_str(&st.offer_deadline_draft, "", st.allocator)
		set_owned_str(&st.offer_benefits_draft, "", st.allocator)
		set_owned_str(&st.offer_notes_draft, "", st.allocator)
	}

	if vitems, verr := store.list_vault_items(st.db_store, prof.id, role.id, st.allocator); db.error_ok(verr) && len(vitems) > 0 {
		for v in vitems {
			append(&st.vault_items, v)
		}
		delete(vitems, st.allocator)
	}
}

app_state_select_profile :: proc(st: ^App_State, profile_id: i64) {
	if st == nil {
		return
	}
	for p, i in st.profiles {
		if p.id == profile_id {
			st.active_profile_idx = i
			st.settings.active_profile_id = p.id
			st.filter = {}
			set_owned_str(&st.search_query, "", st.allocator)
			st.selected_role_id = 0
			st.filter_popover_open = false
			clear_role_composer_drafts(st)
			app_state_persist_settings(st)
			app_state_reload_roles(st)
			return
		}
	}
}

app_state_select_role :: proc(st: ^App_State, role_id: i64) {
	if st == nil || role_id == 0 {
		return
	}
	if st.selected_role_id == role_id {
		return
	}
	st.selected_role_id = role_id
	clear_role_composer_drafts(st)
	app_state_reload_selected_role_details(st)
}

app_state_jump_to_role :: proc(st: ^App_State, role_id: i64, view: Workspace_View, tab: Detail_Tab) {
	if st == nil || role_id == 0 {
		return
	}
	st.filter.fit = .All
	st.filter.work_mode = .Any
	st.filter.recency = .Any
	st.filter.stage = nil
	set_owned_str(&st.search_query, "", st.allocator)
	st.view = view
	st.detail_tab = tab
	st.selected_role_id = role_id
	clear_role_composer_drafts(st)
	app_state_recompute_visible_roles(st)
	app_state_reload_selected_role_details(st)
}

register_text_area_id :: proc(st: ^App_State, fc: ^ui.Frame_Ctx, key: string) {
	if st == nil || fc == nil || len(key) == 0 {
		return
	}
	rid := scene.widget_resolve_id(&fc.sctx, ui.scoped_id(key))
	append(&st.curr_text_area_ids, rid)
}

is_any_text_editor_focused :: proc(st: ^App_State, fc: ^ui.Frame_Ctx) -> bool {
	if fc == nil {
		return false
	}
	if scene.is_typing(&fc.sctx) {
		return true
	}
	if fc.sctx.widgets != nil && fc.sctx.widgets.focused_id != 0 {
		fid := fc.sctx.widgets.focused_id
		if st != nil {
			for tid in st.prev_text_area_ids {
				if tid == fid {
					return true
				}
			}
		}
	}
	if fc.sctx.a11y != nil {
		for n in scene.a11y_prev_nodes(fc.sctx.a11y) {
			if n.focused && n.is_editable {
				return true
			}
		}
	}
	return false
}

has_open_select :: proc(fc: ^ui.Frame_Ctx) -> bool {
	if fc == nil || fc.sctx.widgets == nil {
		return false
	}
	for _, wst in fc.sctx.widgets.states {
		if wst.kind == .Select && wst.open {
			return true
		}
	}
	return false
}

has_open_overlay :: proc(st: ^App_State, fc: ^ui.Frame_Ctx = nil) -> bool {
	if st == nil {
		return false
	}
	if st.palette_open || st.shortcuts_modal_open || st.settings_modal_open || st.filter_popover_open || st.dock_stage_pop_open {
		return true
	}
	return has_open_select(fc)
}

trigger_primary_dock_action :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	role, rok := selected_role(st)
	if !rok {
		return
	}
	if role.stage == .Offer {
		st.view = .Workbench
		st.detail_tab = .Offer
		show_toast(st, "Reviewing Offer & Vault", role.company, .Info)
		return
	}
	if st.plat.open_url != nil && len(role.apply_url) > 0 {
		_ = st.plat.open_url(st.plat.user, role.apply_url)
	}
	if role.stage == .Up_Next && st.settings.open_resume_folder && st.plat.reveal_in_file_manager != nil && len(st.primary_resume.file_path) > 0 {
		_ = st.plat.reveal_in_file_manager(st.plat.user, st.primary_resume.file_path)
		show_toast(st, fmt.tprintf("Opened %s & resume folder", role.company), "", .Success)
	} else {
		show_toast(st, fmt.tprintf("Opened %s posting", role.company), "", .Success)
	}
}

draft_cover_letter_for_selected :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	prof, pok := active_profile(st)
	role, rok := selected_role(st)
	if !pok || !rok {
		return
	}
	draft := fmt.tprintf(
		"Hi %s team,\n\nI was drawn to the %s role because of %s\n\nMy background aligns closely with this scope, and I would welcome a concise conversation about how I can contribute to your upcoming roadmap.\n\nBest,\n%s",
		role.company,
		role.title,
		role.why_fits if len(role.why_fits) > 0 else "the clarity of your team's mission.",
		prof.display_name,
	)
	set_owned_str(&st.cover_letter_draft, draft, st.allocator)
	show_toast(st, "Draft ready to review and save", "", .Info)
}

process_pending_file_pick :: proc(st: ^App_State) {
	if st == nil || st.db_store == nil {
		return
	}
	res, has := sys.file_pick_poll(&st.file_pick, context.temp_allocator)
	if !has || !res.ok || len(res.path) == 0 {
		return
	}
	prof, pok := active_profile(st)
	if !pok || prof.id != res.target_profile_id {
		return
	}
	switch res.target_kind {
	case .None:
	case .Resume:
		err := store.upsert_primary_resume(st.db_store, prof.id, .File, res.path, st.primary_resume.body_text)
		if db.error_ok(err) {
			app_state_reload_roles(st)
			show_toast(st, "Resume file linked", os.base(res.path), .Success)
		}
	case .Offer_Vault:
		role, rok := selected_role(st)
		if !rok || role.id != res.target_role_id {
			return
		}
		base := os.base(res.path)
		_, verr := store.create_vault_item(st.db_store, prof.id, role.id, model.Offer_Vault_Item{
			kind      = .File,
			title     = base,
			category  = "Attached file",
			meta      = "Local file",
			file_path = res.path,
			content   = fmt.tprintf("Local file attached: %s", res.path),
			ai_learn  = false,
		})
		if db.error_ok(verr) {
			app_state_reload_selected_role_details(st)
			app_state_reload_summaries(st)
			show_toast(st, "Added file to Offer Vault (AI learning OFF)", base, .Success)
		}
	}
}

handle_global_key :: proc(st: ^App_State, fc: ^ui.Frame_Ctx) {
	if st == nil || fc == nil || fc.sctx.input == nil {
		return
	}
	inp := fc.sctx.input
	cmd_or_ctrl := (.Super in inp.modifiers) || (.Ctrl in inp.modifiers)

	if cmd_or_ctrl && .K in inp.keys_pressed {
		st.palette_open = !st.palette_open
		st.palette_query = {}
		if st.palette_open {
			st.shortcuts_modal_open = false
			st.settings_modal_open = false
			st.filter_popover_open = false
			st.dock_stage_pop_open = false
		}
		if fc.sctx.widgets != nil {
			scene.widget_request_frame_at(&fc.sctx, 1)
		}
		return
	}

	if .Escape in inp.keys_pressed {
		if has_open_select(fc) {
			return
		}
		if st.palette_open {
			st.palette_open = false
		} else if st.shortcuts_modal_open {
			st.shortcuts_modal_open = false
		} else if st.settings_modal_open {
			st.settings_modal_open = false
		} else if st.filter_popover_open {
			st.filter_popover_open = false
		} else if st.dock_stage_pop_open {
			st.dock_stage_pop_open = false
		} else if fc.sctx.widgets != nil && fc.sctx.widgets.focused_id != 0 {
			scene.widget_focus(&fc.sctx, 0)
		}
		return
	}

	if len(st.profiles) == 0 || has_open_overlay(st, fc) || is_any_text_editor_focused(st, fc) {
		return
	}

	if (.Ctrl in inp.modifiers) || (.Super in inp.modifiers) || (.Alt in inp.modifiers) {
		return
	}

	if .Slash in inp.keys_pressed && .Shift in inp.modifiers {
		st.shortcuts_modal_open = !st.shortcuts_modal_open
		return
	}

	if .Slash in inp.keys_pressed && .Shift not_in inp.modifiers {
		if st.view != .Workbench && st.view != .Kanban {
			st.view = .Workbench
		}
		st.focus_search_pending = true
		return
	}

	if .J in inp.keys_pressed || .Down in inp.keys_pressed {
		if len(st.visible_role_indices) > 0 {
			cur := 0
			for idx, pos in st.visible_role_indices {
				if st.roles[idx].id == st.selected_role_id {
					cur = pos
					break
				}
			}
			next := min(cur + 1, len(st.visible_role_indices) - 1)
			app_state_select_role(st, st.roles[st.visible_role_indices[next]].id)
		}
		return
	}

	if .K in inp.keys_pressed || .Up in inp.keys_pressed {
		if len(st.visible_role_indices) > 0 {
			cur := 0
			for idx, pos in st.visible_role_indices {
				if st.roles[idx].id == st.selected_role_id {
					cur = pos
					break
				}
			}
			prev := max(cur - 1, 0)
			app_state_select_role(st, st.roles[st.visible_role_indices[prev]].id)
		}
		return
	}

	if .N1 in inp.keys_pressed {
		st.view = .Workbench
		st.detail_tab = .Overview
		return
	}
	if .N2 in inp.keys_pressed {
		st.view = .Workbench
		st.detail_tab = .Resume_Letter
		return
	}
	if .N3 in inp.keys_pressed {
		st.view = .Workbench
		st.detail_tab = .Prep
		return
	}
	if .N4 in inp.keys_pressed {
		st.view = .Workbench
		st.detail_tab = .Notes
		return
	}
	if .N5 in inp.keys_pressed {
		st.view = .Workbench
		st.detail_tab = .Offer
		return
	}

	if .L in inp.keys_pressed {
		st.view = .Workbench
		app_state_recompute_visible_roles(st)
		return
	}
	if .B in inp.keys_pressed {
		st.view = .Kanban
		app_state_recompute_visible_roles(st)
		return
	}
	if .N in inp.keys_pressed {
		st.view = .Workbench
		st.detail_tab = .Notes
		return
	}
	if .O in inp.keys_pressed {
		st.view = .Workbench
		st.detail_tab = .Offer
		return
	}
	if .A in inp.keys_pressed {
		trigger_primary_dock_action(st)
		return
	}
}

@(private="package")
parse_i64_loose :: proc(s: string) -> i64 {
	trimmed := strings.trim_space(s)
	if len(trimmed) == 0 || trimmed[0] == '-' {
		return 0
	}
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(trimmed), context.temp_allocator)
	for i in 0 ..< len(trimmed) {
		ch := trimmed[i]
		if ch == '.' {
			break
		}
		if ch >= '0' && ch <= '9' {
			strings.write_byte(&sb, ch)
		}
	}
	cleaned := strings.to_string(sb)
	if len(cleaned) == 0 {
		return 0
	}
	v, ok := strconv.parse_i64(cleaned)
	return v if (ok && v > 0) else 0
}
