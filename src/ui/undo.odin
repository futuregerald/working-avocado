package wa_ui

import "core:mem"
import "core:strings"
import cav "jatelo:cavendish"
import "jatelo:db"
import "jatelo:scene"
import "jatelo:ui"
import "../model"
import "../sec"
import store "../store"

UNDO_TOAST_DURATION_NS :: i64(6_000_000_000)

Undo_Kind :: enum u8 {
	None,
	Note,
	Vault_Item,
	Cover_Letter_File,
	Base_Cover_Letter,
	Blocklist_Rule,
	Job_Source,
	Schedule,
	API_Key,
}

Undo_Slot :: struct {
	active:          bool,
	kind:            Undo_Kind,
	profile_id:      i64,
	role_id:         i64,
	note:            model.Role_Note,
	vault_item:      model.Offer_Vault_Item,
	file_path:       string,
	blocklist_rule:  model.Blocklist_Rule,
	job_source:      model.Job_Source,
	schedule:        model.Hunt_Schedule,
	api_key_account: string,
	api_key_secret:  string,
}

undo_slot_clear :: proc(u: ^Undo_Slot, alloc: mem.Allocator) {
	if u == nil {
		return
	}
	model.destroy_role_note(&u.note, alloc)
	model.destroy_offer_vault_item(&u.vault_item, alloc)
	if len(u.file_path) > 0 {
		delete(u.file_path, alloc)
		u.file_path = ""
	}
	model.destroy_blocklist_rule(&u.blocklist_rule, alloc)
	model.destroy_job_source(&u.job_source, alloc)
	model.destroy_hunt_schedule(&u.schedule, alloc)
	if len(u.api_key_account) > 0 {
		delete(u.api_key_account, alloc)
		u.api_key_account = ""
	}
	sec.wipe_string(&u.api_key_secret, alloc)
	u^ = {}
}

app_state_clear_undo :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	undo_slot_clear(&st.undo, st.allocator)
}

app_state_show_undo_toast :: proc(st: ^App_State, title: string, slot: Undo_Slot) {
	if st == nil {
		return
	}
	app_state_clear_undo(st)
	st.undo = slot
	st.undo.active = true
	set_owned_str(&st.toast_title, title, st.allocator)
	set_owned_str(&st.toast_body, "", st.allocator)
	st.toast_kind = .Info
	st.toast_visible = true
	st.toast_duration_ns = UNDO_TOAST_DURATION_NS
	fc := ui.current_ctx()
	if fc != nil && fc.sctx.now_ns > 0 {
		st.toast_until_ns = fc.sctx.now_ns + UNDO_TOAST_DURATION_NS
	} else {
		st.toast_until_ns = 0
	}
}

undo_arm_note :: proc(st: ^App_State, profile_id: i64, note: model.Role_Note) {
	a := st.allocator
	slot := Undo_Slot{
		kind       = .Note,
		profile_id = profile_id,
		role_id    = note.role_id,
		note       = model.Role_Note{
			profile_id = profile_id,
			role_id    = note.role_id,
			body       = strings.clone(note.body, a) if len(note.body) > 0 else "",
			ai_learn   = note.ai_learn,
		},
	}
	app_state_show_undo_toast(st, "Removed note", slot)
}

undo_arm_vault_item :: proc(st: ^App_State, profile_id: i64, item: model.Offer_Vault_Item) {
	a := st.allocator
	slot := Undo_Slot{
		kind       = .Vault_Item,
		profile_id = profile_id,
		role_id    = item.role_id,
		vault_item = model.Offer_Vault_Item{
			profile_id = profile_id,
			role_id    = item.role_id,
			kind       = item.kind,
			title      = strings.clone(item.title, a) if len(item.title) > 0 else "",
			category   = strings.clone(item.category, a) if len(item.category) > 0 else "",
			meta       = strings.clone(item.meta, a) if len(item.meta) > 0 else "",
			file_path  = strings.clone(item.file_path, a) if len(item.file_path) > 0 else "",
			content    = strings.clone(item.content, a) if len(item.content) > 0 else "",
			ai_learn   = item.ai_learn,
		},
	}
	app_state_show_undo_toast(st, "Removed from Offer Vault", slot)
}

undo_arm_cover_letter_file :: proc(st: ^App_State, profile_id: i64, role_id: i64, file_path: string) {
	if len(file_path) == 0 {
		return
	}
	slot := Undo_Slot{
		kind       = .Cover_Letter_File,
		profile_id = profile_id,
		role_id    = role_id,
		file_path  = strings.clone(file_path, st.allocator),
	}
	app_state_show_undo_toast(st, "Removed cover letter file", slot)
}

undo_arm_base_cover_letter :: proc(st: ^App_State, profile_id: i64, file_path: string) {
	if len(file_path) == 0 {
		return
	}
	slot := Undo_Slot{
		kind       = .Base_Cover_Letter,
		profile_id = profile_id,
		file_path  = strings.clone(file_path, st.allocator),
	}
	app_state_show_undo_toast(st, "Removed base cover letter", slot)
}

undo_arm_blocklist_rule :: proc(st: ^App_State, profile_id: i64, rule: model.Blocklist_Rule) {
	a := st.allocator
	slot := Undo_Slot{
		kind           = .Blocklist_Rule,
		profile_id     = profile_id,
		blocklist_rule = model.Blocklist_Rule{
			profile_id = profile_id,
			scope      = rule.scope,
			pattern    = strings.clone(rule.pattern, a) if len(rule.pattern) > 0 else "",
			note       = strings.clone(rule.note, a) if len(rule.note) > 0 else "",
			enabled    = rule.enabled,
		},
	}
	app_state_show_undo_toast(st, "Removed blocklist rule", slot)
}

undo_arm_job_source :: proc(st: ^App_State, profile_id: i64, src: model.Job_Source) {
	a := st.allocator
	slot := Undo_Slot{
		kind       = .Job_Source,
		profile_id = profile_id,
		job_source = model.Job_Source{
			profile_id      = profile_id,
			kind            = src.kind,
			slug_or_url     = strings.clone(src.slug_or_url, a) if len(src.slug_or_url) > 0 else "",
			label           = strings.clone(src.label, a) if len(src.label) > 0 else "",
			enabled         = src.enabled,
			auto_discovered = src.auto_discovered,
		},
	}
	app_state_show_undo_toast(st, "Removed tracked source", slot)
}

undo_arm_schedule :: proc(st: ^App_State, profile_id: i64, sc: model.Hunt_Schedule) {
	a := st.allocator
	slot := Undo_Slot{
		kind       = .Schedule,
		profile_id = profile_id,
		schedule   = model.Hunt_Schedule{
			id                  = 0,
			profile_id          = profile_id,
			name                = strings.clone(sc.name, a) if len(sc.name) > 0 else "",
			cadence             = sc.cadence,
			interval_hours      = sc.interval_hours,
			weekday             = sc.weekday,
			run_hour            = sc.run_hour,
			run_minute          = sc.run_minute,
			timezone_offset_min = sc.timezone_offset_min,
			include_stale_audit = sc.include_stale_audit,
			custom_queries      = strings.clone(sc.custom_queries, a) if len(sc.custom_queries) > 0 else "",
			enabled             = sc.enabled,
			last_run_at         = sc.last_run_at,
			next_run_at         = sc.next_run_at,
			last_status         = strings.clone(sc.last_status, a) if len(sc.last_status) > 0 else "",
			last_summary        = strings.clone(sc.last_summary, a) if len(sc.last_summary) > 0 else "",
		},
	}
	app_state_show_undo_toast(st, "Removed schedule", slot)
}

undo_arm_api_key :: proc(st: ^App_State, profile_id: i64, account: string, secret_owned: string) {
	slot := Undo_Slot{
		kind            = .API_Key,
		profile_id      = profile_id,
		api_key_account = strings.clone(account, st.allocator),
		api_key_secret  = secret_owned,
	}
	app_state_show_undo_toast(st, "Removed API key", slot)
}

app_state_execute_undo :: proc(st: ^App_State) -> bool {
	if st == nil || !st.undo.active || st.undo.kind == .None {
		return false
	}
	prof, pok := active_profile(st)
	cur_pid := prof.id if pok else i64(0)
	if cur_pid != st.undo.profile_id {
		app_state_clear_undo(st)
		st.toast_visible = false
		return false
	}

	u := st.undo
	restored_ok := false
	restored_msg := "Restored item"

	switch u.kind {
	case .None:
	case .Note:
		if pok && st.db_store != nil {
			if _, err := store.create_note(st.db_store, prof.id, u.role_id, u.note.body, u.note.ai_learn); db.error_ok(err) {
				app_state_reload_selected_role_details(st)
				if u.note.ai_learn {
					app_state_recompute_taste_and_rescore(st)
				}
				restored_ok = true
				restored_msg = "Restored note"
			}
		}
	case .Vault_Item:
		if pok && st.db_store != nil {
			item_in := u.vault_item
			want_learn := item_in.ai_learn
			item_in.ai_learn = false
			new_vid, vok, _ := app_state_add_offer_vault_item(st, prof.id, u.role_id, item_in)
			if vok {
				if want_learn {
					_ = store.set_vault_item_ai_learn(st.db_store, prof.id, new_vid, true)
				}
				app_state_reload_selected_role_details(st)
				app_state_reload_summaries(st)
				app_state_recompute_taste_and_rescore(st)
				restored_ok = true
				restored_msg = "Restored Offer Vault item"
			}
		}
	case .Cover_Letter_File:
		if pok && st.db_store != nil && len(u.file_path) > 0 {
			if db.error_ok(store.set_cover_letter_file_path(st.db_store, prof.id, u.role_id, u.file_path)) {
				app_state_reload_selected_role_details(st)
				app_state_reload_summaries(st)
				restored_ok = true
				restored_msg = "Restored cover letter file"
			}
		}
	case .Base_Cover_Letter:
		if pok && st.db_store != nil && len(u.file_path) > 0 {
			if db.error_ok(store.set_profile_base_cover_letter_path(st.db_store, prof.id, u.file_path)) {
				set_owned_str(&prof.base_cover_letter_path, u.file_path, st.allocator)
				restored_ok = true
				restored_msg = "Restored base cover letter"
			}
		}
	case .Blocklist_Rule:
		if pok && st.db_store != nil {
			if new_id, _, err := store.upsert_blocklist_rule(st.db_store, prof.id, u.blocklist_rule); db.error_ok(err) {
				if !u.blocklist_rule.enabled {
					_ = store.set_blocklist_rule_enabled(st.db_store, prof.id, new_id, false)
				}
				app_state_reload_roles(st)
				restored_ok = true
				restored_msg = "Restored blocklist rule"
			}
		}
	case .Job_Source:
		if pok && st.db_store != nil {
			if new_id, _, err := store.upsert_job_source(st.db_store, prof.id, u.job_source); db.error_ok(err) {
				if !u.job_source.enabled {
					_ = store.set_job_source_enabled(st.db_store, prof.id, new_id, false)
				}
				app_state_reload_roles(st)
				restored_ok = true
				restored_msg = "Restored tracked source"
			}
		}
	case .Schedule:
		if pok && st.db_store != nil {
			sc := u.schedule
			sc.id = 0
			if _, err := store.upsert_schedule(st.db_store, prof.id, sc); db.error_ok(err) {
				app_state_reload_schedules(st)
				restored_ok = true
				restored_msg = "Restored schedule"
			}
		}
	case .API_Key:
		if st.secrets.set != nil && len(u.api_key_account) > 0 && len(u.api_key_secret) > 0 {
			if st.secrets.set(st.secrets.user, sec.SERVICE_NAME, u.api_key_account, u.api_key_secret) == .None {
				app_state_refresh_saved_key_status(st)
				restored_ok = true
				restored_msg = "Restored API key"
			}
		}
	}

	app_state_clear_undo(st)
	if restored_ok {
		show_toast(st, restored_msg, "", .Success)
		return true
	}
	show_toast(st, "Could not undo removal", "", .Warning)
	return false
}

@(private="file")
on_toast_undo_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	_ = app_state_execute_undo(st)
}

build_action_toast :: proc(st: ^App_State, fc: ^ui.Frame_Ctx) -> ui.Node {
	th := cav.use_theme()
	p := th.palette
	fnt_bold := cav.resolve_font_bold(fc.sctx.renderer, th.fonts)

	inner := scene.row(
		ui.text(st.toast_title, st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
		wa_button(cav.Button_Props{
			key        = "toast-undo-btn",
			label      = "Undo",
			variant    = .Primary,
			size       = .Compact,
			a11y_label = "Undo removal",
			on_click   = ui.call(on_toast_undo_click, st),
		}),
		spacing      = 12,
		padding      = scene.pad_xy(14, 10),
		bg           = p.surface,
		radius       = 12,
		border_width = 1.5,
		border_color = control_border_color(p.is_dark),
		cross_align  = .Center,
	)
	return scene.toast(true, inner, .Bottom_Right, 76)
}
