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
import llm "jatelo:llm"
import jnet "jatelo:net"
import "jatelo:platform"
import "jatelo:scene"
import "jatelo:ui"
import "../ai"
import "../hunt"
import "../model"
import "../sec"
import store "../store"
import wa_sync "../sync"
import "../sys"
import "../voice"

AI_Run_Purpose :: enum u8 {
	None,
	Ask_Chat,
	Cover_Letter,
	Health_Check,
}

Workspace_View :: enum u8 {
	Workbench,
	Kanban,
	Resumes,
	Offers,
	Trends,
	Home,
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

Restore_Preview :: struct {
	active:            bool,
	target_profile_id: i64,
	source_path:       string,
	roles_to_add:      int,
	roles_existing:    int,
	notes_count:       int,
	offers_count:      int,
	vault_count:       int,
	has_resume:        bool,
	snapshot:          model.Workspace_Snapshot,
}

App_State :: struct {
	db_store:             ^store.Store,
	jit_cipher:           ^sec.Cipher,
	plat:                 sys.Platform_Ops,
	secrets:              sec.Secret_Store,
	ai_transport:         jnet.Transport,
	acp_override_cmd:     []string,
	mcp_server_override_cmd: []string,
	op_runner:            sec.Op_Runner_Proc,
	op_runner_user:       rawptr,
	ai_session:           ai.Async_Session,
	ai_active_purpose:    AI_Run_Purpose,
	ai_last_usage:        llm.Usage,
	mcp_ipc:              sys.IPC_Server,
	mcp_turn:             MCP_Turn_State,
	acp_discovered_options: ai.ACP_Session_Options,
	acp_reset_pending:    bool,
	acp_last_selected_role_id: i64,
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
	add_role_modal_open:  bool,
	find_roles_modal_open: bool,
	palette_open:         bool,
	ask_drawer_open:      bool,
	palette_query:        cav.Drag_Text_Buf,
	drag_state:           cav.Drag_State,

	ask_messages:         [dynamic]ai.Chat_Message,
	ask_action_pills:     [dynamic]string,
	ask_prompt_draft:     string,
	ask_streaming_reply:  string,
	ask_tool_status:      string,
	ask_error_text:       string,
	ask_busy:             bool,
	ask_started_ns:       i64,
	ask_phase_text:       string,
	ask_thought_preview:  string,
	ask_thought_expanded: bool,
	ask_roles_saved_this_turn: int,
	ask_is_job_search:    bool,
	ask_search_target_label: string,
	ask_drawer_anim_p:    f32,
	tool_bridge:          Tool_Dispatch_Bridge,
	ai_turn_profile_id:    i64,
	ai_turn_mutations:     int,
	ai_turn_memory_writes: int,
	pending_profile_switch_id: i64,

	webview:              sys.WebView_Ops,
	webview_last_url:     string,
	webview_visible:      bool,
	webview_pane_rect:    sys.WebView_Rect,
	webview_clip_rect:    sys.WebView_Rect,
	webview_state:        sys.WebView_State,
	hunt_runner:          hunt.Async_Runner,
	hunt_streamed_saved_count: int,
	hunt_active_target_label:  string,
	profile_taste:        model.Profile_Taste,
	has_profile_taste:    bool,
	job_sources:          [dynamic]model.Job_Source,
	blocklist_rules:      [dynamic]model.Blocklist_Rule,

	add_role_url_draft:      string,
	add_role_company_draft:  string,
	add_role_title_draft:    string,
	add_role_comp_draft:     string,
	add_role_location_draft: string,
	add_role_work_mode_idx:  int,
	add_role_stage:          model.Stage,
	add_role_jd_draft:       string,
	add_role_fetch_status:   string,
	add_role_fetch_error:    bool,
	add_role_company_err:    string,
	add_role_title_err:      string,
	add_role_modal_gen:      u64,
	add_role_fetch_gen:      u64,

	find_roles_tab_idx:       int,
	find_roles_query_draft:   string,
	find_roles_ai_notice:     string,
	find_roles_channel_idx:   int,
	find_roles_target_draft:  string,
	find_roles_save_source:   bool,
	find_src_kind_idx:        int,
	find_src_slug_draft:      string,
	find_src_label_draft:     string,
	agent_instructions_draft: string,
	blocklist_scope_idx:      int,
	blocklist_pattern_draft:  string,

	schedules:                  [dynamic]model.Hunt_Schedule,
	schedule_runs:              [dynamic]model.Schedule_Run,
	running_schedule_id:        i64,
	running_schedule_started_at: i64,
	pending_schedule_audit_id:  i64,
	pending_schedule_new_roles: int,
	pending_schedule_new_srcs:  int,
	pending_schedule_checked:   int,
	last_schedule_tick_ns:      i64,
	schedules_checked_once:     bool,
	sched_name_draft:           string,
	sched_cadence_draft:        model.Schedule_Cadence,
	sched_hour_draft:           int,
	sched_minute_draft:         int,
	sched_weekday_draft:        int,
	sched_interval_draft:       int,
	sched_stale_audit_draft:    bool,
	sched_queries_draft:        string,
	sched_tz_offset_min:        int,
	sched_tz_label:             string,
	sched_preset_idx:           int,

	voice_capture:           sys.Audio_Capture_Ops,
	voice_stt:               voice.STT_Engine,
	voice_session:           voice.Voice_Session,
	voice_dl_session:        voice.Voice_Session,
	voice_target:            Voice_Target,
	voice_listening:         bool,
	voice_transcribing:      bool,
	voice_rms_level:         f32,
	voice_elapsed_ms:        int,
	voice_status_text:       string,
	voice_model_downloading: bool,
	voice_model_progress:    f32,

	letter_generating:        bool,
	letter_received_delta:    bool,
	letter_prev_draft:        string,
	letter_target_role_id:    i64,
	letter_target_profile_id: i64,

	settings_api_key_draft:           string,
	settings_has_saved_key:           bool,
	settings_conn_status:             string,
	settings_conn_ok:                 Maybe(bool),
	settings_conn_testing:            bool,
	settings_backup_passphrase_draft: string,
	settings_backup_dir_draft:        string,
	pending_restore_backup_path:      string,
	pending_restore_preview:          Restore_Preview,
	settings_under_hood_open:         bool,
	home_setup_expanded:              bool,
	pending_apply_checkin_role_id:    i64,
	pending_apply_checkin_company:    string,

	open_prep_idx:           int,
	custom_prep_form_open:   bool,
	custom_prep_prompt_draft: string,
	custom_prep_hint_draft:  string,
	new_note_draft:          string,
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
	gs_target_role_draft:     string,
	gs_target_location_draft: string,
	gs_target_min_comp_draft: string,

	toast_visible:        bool,
	toast_title:          string,
	toast_body:           string,
	toast_kind:           ui.Toast_Kind,
	toast_until_ns:       i64,
	toast_duration_ns:    i64,
	undo:                 Undo_Slot,

	focus_search_pending: bool,
	prev_text_area_ids:   [dynamic]scene.Widget_ID,
	curr_text_area_ids:   [dynamic]scene.Widget_ID,
	allocator:            mem.Allocator,
}

@(private="package")
set_owned_str :: proc(dst: ^string, val: string, alloc: mem.Allocator) {
	new_val := strings.clone(val, alloc) if len(val) > 0 else ""
	if len(dst^) > 0 {
		delete(dst^, alloc)
	}
	dst^ = new_val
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
	st.custom_prep_form_open = false
	set_owned_str(&st.custom_prep_prompt_draft, "", a)
	set_owned_str(&st.custom_prep_hint_draft, "", a)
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

@(private="file")
clear_job_sources :: proc(st: ^App_State) {
	for i in 0 ..< len(st.job_sources) {
		model.destroy_job_source(&st.job_sources[i], st.allocator)
	}
	clear(&st.job_sources)
}

@(private="file")
clear_blocklist_rules :: proc(st: ^App_State) {
	for i in 0 ..< len(st.blocklist_rules) {
		model.destroy_blocklist_rule(&st.blocklist_rules[i], st.allocator)
	}
	clear(&st.blocklist_rules)
}

app_state_reset_add_role_drafts :: proc(st: ^App_State) {
	if st == nil { return }
	a := st.allocator
	set_owned_str(&st.add_role_url_draft, "", a)
	set_owned_str(&st.add_role_company_draft, "", a)
	set_owned_str(&st.add_role_title_draft, "", a)
	set_owned_str(&st.add_role_comp_draft, "", a)
	set_owned_str(&st.add_role_location_draft, "", a)
	st.add_role_work_mode_idx = 0
	st.add_role_stage = .Up_Next
	set_owned_str(&st.add_role_jd_draft, "", a)
	set_owned_str(&st.add_role_fetch_status, "", a)
	st.add_role_fetch_error = false
	set_owned_str(&st.add_role_company_err, "", a)
	set_owned_str(&st.add_role_title_err, "", a)
}

app_state_reset_discovery_modals :: proc(st: ^App_State) {
	if st == nil { return }
	a := st.allocator
	st.add_role_modal_open = false
	st.find_roles_modal_open = false
	st.find_roles_tab_idx = 0
	app_state_reset_add_role_drafts(st)
	set_owned_str(&st.find_roles_query_draft, "", a)
	set_owned_str(&st.find_roles_ai_notice, "", a)
	st.find_roles_channel_idx = 0
	set_owned_str(&st.find_roles_target_draft, "", a)
	st.find_roles_save_source = false
	st.find_src_kind_idx = 0
	set_owned_str(&st.find_src_slug_draft, "", a)
	set_owned_str(&st.find_src_label_draft, "", a)
	st.blocklist_scope_idx = 0
	set_owned_str(&st.blocklist_pattern_draft, "", a)
}

@(private="file")
clear_schedules :: proc(st: ^App_State) {
	for i in 0 ..< len(st.schedules) {
		model.destroy_hunt_schedule(&st.schedules[i], st.allocator)
	}
	clear(&st.schedules)
	for i in 0 ..< len(st.schedule_runs) {
		model.destroy_schedule_run(&st.schedule_runs[i], st.allocator)
	}
	clear(&st.schedule_runs)
}

@(private="file")
clear_ask_action_pills :: proc(st: ^App_State) {
	for p in st.ask_action_pills {
		if len(p) > 0 { delete(p, st.allocator) }
	}
	clear(&st.ask_action_pills)
}

app_state_init :: proc(
	st: ^App_State,
	db_store: ^store.Store,
	plat: sys.Platform_Ops,
	init_dark_override: Maybe(bool) = nil,
	allocator := context.allocator,
	secrets: sec.Secret_Store = {},
	ai_transport: jnet.Transport = {},
	acp_override_cmd: []string = nil,
	webview: sys.WebView_Ops = {},
	audio: sys.Audio_Capture_Ops = {},
	stt: voice.STT_Engine = {},
) {
	eff_transport := ai_transport
	if eff_transport.send == nil {
		eff_transport = jnet.default_transport()
	}
	override_copy: []string = nil
	if len(acp_override_cmd) > 0 {
		override_copy = make([]string, len(acp_override_cmd), allocator)
		for a, i in acp_override_cmd {
			override_copy[i] = strings.clone(a, allocator)
		}
	}
	st^ = App_State{
		db_store              = db_store,
		plat                  = plat,
		secrets               = secrets,
		ai_transport          = eff_transport,
		acp_override_cmd      = override_copy,
		webview               = webview,
		voice_capture         = audio,
		voice_stt             = stt,
		profiles              = make([dynamic]model.Profile, 0, 4, allocator),
		roles                 = make([dynamic]model.Role, 0, 16, allocator),
		visible_role_indices  = make([dynamic]int, 0, 16, allocator),
		cover_letter_role_ids = make(map[i64]bool, 16, allocator),
		offer_summaries       = make([dynamic]model.Offer_Summary, 0, 4, allocator),
		notes                 = make([dynamic]model.Role_Note, 0, 8, allocator),
		prep_items            = make([dynamic]model.Prep_Item, 0, 8, allocator),
		vault_items           = make([dynamic]model.Offer_Vault_Item, 0, 8, allocator),
		ask_messages          = make([dynamic]ai.Chat_Message, 0, 8, allocator),
		ask_action_pills      = make([dynamic]string, 0, 8, allocator),
		job_sources           = make([dynamic]model.Job_Source, 0, 8, allocator),
		blocklist_rules       = make([dynamic]model.Blocklist_Rule, 0, 8, allocator),
		schedules             = make([dynamic]model.Hunt_Schedule, 0, 4, allocator),
		schedule_runs         = make([dynamic]model.Schedule_Run, 0, 12, allocator),
		sched_cadence_draft   = .Weekdays,
		sched_hour_draft      = 8,
		sched_minute_draft    = 30,
		sched_weekday_draft   = 1,
		sched_interval_draft  = 6,
		sched_preset_idx      = 0,
		prev_text_area_ids    = make([dynamic]scene.Widget_ID, 0, 16, allocator),
		curr_text_area_ids    = make([dynamic]scene.Widget_ID, 0, 16, allocator),
		allocator             = allocator,
	}
	tz_off, tz_lbl := sys.local_timezone_info(allocator)
	st.sched_tz_offset_min = tz_off
	st.sched_tz_label = tz_lbl
	tool_bridge_init(&st.tool_bridge, allocator)
	ai.session_init(&st.ai_session, allocator)
	hunt.runner_init(&st.hunt_runner, allocator)
	voice.voice_session_init(&st.voice_session, allocator)
	voice.voice_session_init(&st.voice_dl_session, allocator)
	set_owned_str(&st.sched_name_draft, "Morning Hunt", allocator)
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
	set_owned_str(&st.settings_backup_dir_draft, st.settings.backup_dir, allocator)

	app_state_refresh_saved_key_status(st)
	app_state_reload_profiles(st)
}

app_state_destroy :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	a := st.allocator
	ai.session_cancel(&st.ai_session)
	app_mcp_ipc_stop(st)
	tool_bridge_cancel(&st.tool_bridge)
	ai.session_destroy(&st.ai_session)
	ai.destroy_acp_session_options(&st.acp_discovered_options, a)
	tool_bridge_destroy(&st.tool_bridge)
	hunt.runner_destroy(&st.hunt_runner)
	set_owned_str(&st.hunt_active_target_label, "", a)
	voice.voice_session_destroy(&st.voice_session)
	voice.voice_session_destroy(&st.voice_dl_session)
	if st.voice_capture.cancel != nil {
		st.voice_capture.cancel(st.voice_capture.user)
	}
	if st.voice_capture.destroy != nil {
		st.voice_capture.destroy(st.voice_capture.user)
	}
	set_owned_str(&st.voice_status_text, "", a)
	set_owned_str(&st.sched_name_draft, "", a)
	set_owned_str(&st.sched_queries_draft, "", a)
	set_owned_str(&st.sched_tz_label, "", a)
	clear_schedules(st)
	delete(st.schedules)
	delete(st.schedule_runs)
	clear_ask_action_pills(st)
	delete(st.ask_action_pills)
	if st.webview.set_visible != nil {
		st.webview.set_visible(st.webview.user, false)
	}
	if st.webview.destroy != nil {
		st.webview.destroy(st.webview.user)
	}
	set_owned_str(&st.webview_last_url, "", a)
	set_owned_str(&st.webview_state.current_url, "", a)
	set_owned_str(&st.ask_tool_status, "", a)
	set_owned_str(&st.ask_phase_text, "", a)
	set_owned_str(&st.ask_thought_preview, "", a)
	set_owned_str(&st.ask_search_target_label, "", a)
	set_owned_str(&st.gs_target_role_draft, "", a)
	set_owned_str(&st.gs_target_location_draft, "", a)
	set_owned_str(&st.gs_target_min_comp_draft, "", a)
	if len(st.mcp_server_override_cmd) > 0 {
		for s in st.mcp_server_override_cmd {
			if len(s) > 0 { delete(s, a) }
		}
		delete(st.mcp_server_override_cmd, a)
		st.mcp_server_override_cmd = nil
	}
	clear_job_sources(st)
	delete(st.job_sources)
	clear_blocklist_rules(st)
	delete(st.blocklist_rules)
	set_owned_str(&st.add_role_url_draft, "", a)
	set_owned_str(&st.add_role_company_draft, "", a)
	set_owned_str(&st.add_role_title_draft, "", a)
	set_owned_str(&st.add_role_comp_draft, "", a)
	set_owned_str(&st.add_role_location_draft, "", a)
	set_owned_str(&st.add_role_jd_draft, "", a)
	set_owned_str(&st.add_role_fetch_status, "", a)
	set_owned_str(&st.add_role_company_err, "", a)
	set_owned_str(&st.add_role_title_err, "", a)
	set_owned_str(&st.find_roles_query_draft, "", a)
	set_owned_str(&st.find_roles_ai_notice, "", a)
	set_owned_str(&st.find_roles_target_draft, "", a)
	set_owned_str(&st.find_src_slug_draft, "", a)
	set_owned_str(&st.find_src_label_draft, "", a)
	set_owned_str(&st.agent_instructions_draft, "", a)
	set_owned_str(&st.blocklist_pattern_draft, "", a)
	model.destroy_profile_taste(&st.profile_taste, a)
	if len(st.acp_override_cmd) > 0 {
		for s in st.acp_override_cmd {
			if len(s) > 0 { delete(s, a) }
		}
		delete(st.acp_override_cmd, a)
		st.acp_override_cmd = nil
	}
	for i in 0 ..< len(st.ask_messages) {
		ai.destroy_chat_message(&st.ask_messages[i], a)
	}
	delete(st.ask_messages)
	set_owned_str(&st.ask_prompt_draft, "", a)
	set_owned_str(&st.ask_streaming_reply, "", a)
	set_owned_str(&st.ask_error_text, "", a)
	set_owned_str(&st.letter_prev_draft, "", a)
	sec.wipe_string(&st.settings_api_key_draft, a)
	sec.wipe_string(&st.settings_backup_passphrase_draft, a)
	set_owned_str(&st.settings_backup_dir_draft, "", a)
	set_owned_str(&st.pending_restore_backup_path, "", a)
	restore_preview_clear(&st.pending_restore_preview, a)
	app_state_clear_undo(st)
	set_owned_str(&st.pending_apply_checkin_company, "", a)
	set_owned_str(&st.settings_conn_status, "", a)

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
	set_owned_str(&st.custom_prep_prompt_draft, "", a)
	set_owned_str(&st.custom_prep_hint_draft, "", a)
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
	if st.jit_cipher != nil {
		if st.db_store != nil && st.db_store.cipher == st.jit_cipher {
			store.attach_cipher(st.db_store, nil)
		}
		sec.cipher_destroy(st.jit_cipher)
		free(st.jit_cipher, a)
		st.jit_cipher = nil
	}
	st^ = {}
}

app_state_ensure_db_encryption :: proc(st: ^App_State) -> (bool, string) {
	if st == nil || st.db_store == nil {
		return false, "Database unavailable"
	}
	if store.is_encrypted(st.db_store) {
		return true, ""
	}
	if st.secrets.get == nil || st.secrets.set == nil {
		return false, "System Keychain backend unavailable"
	}
	c := new(sec.Cipher, st.allocator)
	cerr := sec.cipher_init_or_create(c, st.secrets)
	if cerr != .None {
		sec.cipher_destroy(c)
		free(c, st.allocator)
		return false, "Unlock System Keychain to enable local encryption"
	}
	store.attach_cipher(st.db_store, c)
	_, merr := store.migrate_encrypt_plaintext(st.db_store)
	if !db.error_ok(merr) {
		has_enc, herr := store.has_encrypted_rows(st.db_store)
		if db.error_ok(herr) && has_enc {
			if st.jit_cipher != nil {
				sec.cipher_destroy(st.jit_cipher)
				free(st.jit_cipher, st.allocator)
			}
			st.jit_cipher = c
			return false, "Local records encrypted, but database cleanup did not finish"
		}
		store.attach_cipher(st.db_store, nil)
		sec.cipher_destroy(c)
		free(c, st.allocator)
		return false, "Failed to encrypt local database records"
	}
	if st.jit_cipher != nil {
		sec.cipher_destroy(st.jit_cipher)
		free(st.jit_cipher, st.allocator)
	}
	st.jit_cipher = c
	return true, ""
}

app_state_add_offer_vault_item :: proc(
	st: ^App_State,
	profile_id: i64,
	role_id: i64,
	item: model.Offer_Vault_Item,
) -> (i64, bool, string) {
	if st == nil || st.db_store == nil {
		return 0, false, "Database unavailable"
	}
	needs_enc := !store.is_encrypted(st.db_store) && (st.db_store.db_path != ":memory:" || (st.secrets.get != nil && st.secrets.set != nil))
	if needs_enc {
		eok, emsg := app_state_ensure_db_encryption(st)
		if !eok {
			return 0, false, emsg
		}
	}
	vid, verr := store.create_vault_item(st.db_store, profile_id, role_id, item)
	if !db.error_ok(verr) {
		return 0, false, "Failed to add offer vault entry"
	}
	return vid, true, ""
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
	app_state_clear_undo(st)
	set_owned_str(&st.toast_title, title, st.allocator)
	set_owned_str(&st.toast_body, body, st.allocator)
	st.toast_kind = kind
	st.toast_visible = true
	st.toast_duration_ns = 2_800_000_000
	fc := ui.current_ctx()
	if fc != nil && fc.sctx.now_ns > 0 {
		st.toast_until_ns = fc.sctx.now_ns + st.toast_duration_ns
	} else {
		st.toast_until_ns = 0
	}
}

app_state_apply_theme_and_motion :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	jatelo.set_theme(resolve_app_tokens(st.settings.dark_theme, st.settings.desk_vibe))
	jatelo.set_reduced_motion(st.settings.reduced_motion)
	jatelo.set_max_fps(60 if st.settings.cap_60hz else 0)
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
		set_owned_str(&st.gs_target_role_draft, "", st.allocator)
		set_owned_str(&st.gs_target_location_draft, "", st.allocator)
		set_owned_str(&st.gs_target_min_comp_draft, "", st.allocator)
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
	sync_target_role_drafts_from_profile(st)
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

	clear_job_sources(st)
	if srcs, serr := store.list_job_sources(st.db_store, prof.id, false, st.allocator); db.error_ok(serr) && len(srcs) > 0 {
		for src in srcs {
			append(&st.job_sources, src)
		}
		delete(srcs, st.allocator)
	}

	clear_blocklist_rules(st)
	if bls, berr := store.list_blocklist_rules(st.db_store, prof.id, false, st.allocator); db.error_ok(berr) && len(bls) > 0 {
		for br in bls {
			append(&st.blocklist_rules, br)
		}
		delete(bls, st.allocator)
	}
	set_owned_str(&st.agent_instructions_draft, prof.agent_instructions, st.allocator)

	model.destroy_profile_taste(&st.profile_taste, st.allocator)
	st.profile_taste = {}
	st.has_profile_taste = false
	if pt, has_pt, terr := store.get_profile_taste(st.db_store, prof.id, st.allocator); db.error_ok(terr) && has_pt {
		st.profile_taste = pt
		st.has_profile_taste = true
	}

	app_state_reload_schedules(st)
	app_state_reload_summaries(st)
	app_state_recompute_visible_roles(st)
	app_state_reload_selected_role_details(st)
}

app_state_reload_schedules :: proc(st: ^App_State) {
	if st == nil || st.db_store == nil {
		return
	}
	clear_schedules(st)
	prof, pok := active_profile(st)
	if !pok {
		return
	}
	if scheds, serr := store.list_schedules(st.db_store, prof.id, st.allocator); db.error_ok(serr) && len(scheds) > 0 {
		for sc in scheds {
			append(&st.schedules, sc)
		}
		delete(scheds, st.allocator)
	}
	if runs, rerr := store.list_schedule_runs(st.db_store, prof.id, 0, 20, st.allocator); db.error_ok(rerr) && len(runs) > 0 {
		for run in runs {
			append(&st.schedule_runs, run)
		}
		delete(runs, st.allocator)
	}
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
			app_state_cancel_ai(st)
			app_state_clear_ask_chat(st)
			app_state_reset_acp_safe(st)
			app_state_cancel_voice(st)
			clear_ask_action_pills(st)
			hunt.runner_cancel(&st.hunt_runner)
			st.hunt_streamed_saved_count = 0
			set_owned_str(&st.hunt_active_target_label, "", st.allocator)
			st.running_schedule_id = 0
			st.pending_schedule_audit_id = 0
			st.schedules_checked_once = false
			st.pending_profile_switch_id = 0
			if st.webview.set_visible != nil {
				st.webview.set_visible(st.webview.user, false)
			}
			st.webview_visible = false
			set_owned_str(&st.webview_last_url, "", st.allocator)
			set_owned_str(&st.webview_state.current_url, "", st.allocator)
			st.overview_sub = .Summary
			st.active_profile_idx = i
			st.settings.active_profile_id = p.id
			st.filter = {}
			set_owned_str(&st.search_query, "", st.allocator)
			st.selected_role_id = 0
			st.filter_popover_open = false
			app_state_reset_discovery_modals(st)
			app_state_clear_undo(st)
			app_state_cancel_staged_restore(st)
			app_state_clear_apply_checkin_for_role(st, 0)
			st.home_setup_expanded = false
			clear_role_composer_drafts(st)
			sync_target_role_drafts_from_profile(st)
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
	if st.palette_open || st.shortcuts_modal_open || st.settings_modal_open || st.add_role_modal_open || st.find_roles_modal_open || st.ask_drawer_open || st.filter_popover_open || st.dock_stage_pop_open {
		return true
	}
	return has_open_select(fc)
}

app_state_clear_apply_checkin_for_role :: proc(st: ^App_State, role_id: i64) {
	if st == nil {
		return
	}
	if role_id == 0 || st.pending_apply_checkin_role_id == role_id {
		st.pending_apply_checkin_role_id = 0
		set_owned_str(&st.pending_apply_checkin_company, "", st.allocator)
	}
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
	if !sys.validate_external_url(role.apply_url) || st.plat.open_url == nil {
		show_toast(st, "No valid application link saved", "Add a public https:// posting URL first.", .Warning)
		return
	}
	if !st.plat.open_url(st.plat.user, role.apply_url) {
		show_toast(st, fmt.tprintf("Could not open %s posting", role.company), "", .Warning)
		return
	}
	if role.stage == .Up_Next {
		st.pending_apply_checkin_role_id = role.id
		set_owned_str(&st.pending_apply_checkin_company, role.company, st.allocator)
	}
	if role.stage == .Up_Next && st.settings.open_resume_folder && st.plat.reveal_in_file_manager != nil && len(st.primary_resume.file_path) > 0 {
		_ = st.plat.reveal_in_file_manager(st.plat.user, st.primary_resume.file_path)
		show_toast(st, fmt.tprintf("Opened %s & resume folder", role.company), "", .Success)
	} else {
		show_toast(st, fmt.tprintf("Opened %s posting", role.company), "", .Success)
	}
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
		eff_body := st.primary_resume.body_text
		lower_path := strings.to_lower(res.path, context.temp_allocator)
		if strings.has_suffix(lower_path, ".txt") || strings.has_suffix(lower_path, ".md") {
			if data, rerr := os.read_entire_file_from_path(res.path, context.temp_allocator); rerr == nil && len(data) > 0 {
				limit := min(len(data), 128 * 1024)
				eff_body = string(data[:limit])
			}
		}
		err := store.upsert_primary_resume(st.db_store, prof.id, .File, res.path, eff_body)
		if db.error_ok(err) {
			app_state_reload_roles(st)
			changed := app_state_recompute_taste_and_rescore(st, true)
			if !changed {
				show_toast(st, "Resume file linked", os.base(res.path), .Success)
			}
		}
	case .Base_Cover_Letter:
		if cerr := store.set_profile_base_cover_letter_path(st.db_store, prof.id, res.path); db.error_ok(cerr) {
			set_owned_str(&prof.base_cover_letter_path, res.path, st.allocator)
			show_toast(st, "Base cover letter linked", sys.portable_basename(res.path), .Success)
		} else {
			show_toast(st, "Could not attach base cover letter", "", .Warning)
		}
	case .Cover_Letter:
		role, rok := selected_role(st)
		if !rok || role.id != res.target_role_id {
			return
		}
		if cerr := store.set_cover_letter_file_path(st.db_store, prof.id, role.id, res.path); db.error_ok(cerr) {
			app_state_reload_selected_role_details(st)
			app_state_reload_summaries(st)
			show_toast(st, "Cover letter file linked", os.base(res.path), .Success)
		} else {
			show_toast(st, "Could not attach cover letter file", "", .Warning)
		}
	case .Offer_Vault:
		role, rok := selected_role(st)
		if !rok || role.id != res.target_role_id {
			return
		}
		base := os.base(res.path)
		_, vok, vmsg := app_state_add_offer_vault_item(st, prof.id, role.id, model.Offer_Vault_Item{
			kind      = .File,
			title     = base,
			category  = "Attached file",
			meta      = "Local file",
			file_path = res.path,
			content   = "",
			ai_learn  = false,
		})
		if vok {
			app_state_reload_selected_role_details(st)
			app_state_reload_summaries(st)
			show_toast(st, "Added file to Offer Vault (AI learning OFF)", base, .Success)
		} else {
			show_toast(st, "Could not add file to Offer Vault", vmsg, .Warning)
		}
	case .Import_CSV:
		_ = app_state_import_csv_from_path(st, res.path)
	case .Import_Spreadsheet:
		_ = app_state_import_spreadsheet_from_path(st, res.path)
	case .Import_JSON:
		_ = app_state_import_json_from_path(st, res.path)
	case .Export_CSV:
		_ = app_state_export_csv_to_path(st, res.path)
	case .Export_JSON:
		_ = app_state_export_json_to_path(st, res.path)
	case .Backup_Folder:
		resolved, ok := sys.validate_backup_folder(res.path, context.temp_allocator)
		if !ok {
			show_toast(st, "Invalid backup folder", "Choose an existing local folder without symlinks.", .Warning)
			return
		}
		set_owned_str(&st.settings.backup_dir, resolved, st.allocator)
		set_owned_str(&st.settings_backup_dir_draft, resolved, st.allocator)
		app_state_persist_settings(st)
		show_toast(st, "Backup folder updated", os.base(resolved), .Success)
	case .Restore_Backup:
		_ = app_state_stage_restore_preview(st, res.path)
	}
}

close_settings_modal :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	st.settings_modal_open = false
	if st.acp_reset_pending {
		st.acp_reset_pending = false
		app_state_reset_acp_safe(st)
	}
	if st.undo.active && st.undo.kind == .API_Key {
		st.toast_visible = false
	}
	app_state_clear_undo(st)
	app_state_cancel_staged_restore(st)
	sec.wipe_string(&st.settings_api_key_draft, st.allocator)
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
			st.add_role_modal_open = false
			st.find_roles_modal_open = false
			close_settings_modal(st)
			st.ask_drawer_open = false
			st.filter_popover_open = false
			st.dock_stage_pop_open = false
		}
		if fc.sctx.widgets != nil {
			scene.widget_request_frame_at(&fc.sctx, 1)
		}
		return
	}

	if cmd_or_ctrl && (.Shift in inp.modifiers) && (.V in inp.keys_pressed) {
		if !st.settings_modal_open && !st.palette_open && !st.shortcuts_modal_open && !st.add_role_modal_open && !st.find_roles_modal_open {
			target := Voice_Target.Queue_Search
			if st.ask_drawer_open {
				target = .Ask_Composer
			} else if st.view == .Workbench && st.detail_tab == .Notes {
				target = .Notes_Composer
			}
			app_state_toggle_voice(st, target)
			if fc.sctx.widgets != nil {
				scene.widget_request_frame_at(&fc.sctx, 1)
			}
		}
		return
	}

	if .Escape in inp.keys_pressed {
		if st.voice_listening || st.voice_transcribing {
			app_state_cancel_voice(st)
			return
		}
		if has_open_select(fc) {
			return
		}
		if st.palette_open {
			st.palette_open = false
		} else if st.shortcuts_modal_open {
			st.shortcuts_modal_open = false
		} else if st.add_role_modal_open {
			app_state_close_add_role_modal(st)
		} else if st.find_roles_modal_open {
			st.find_roles_modal_open = false
		} else if st.settings_modal_open {
			close_settings_modal(st)
		} else if st.ask_drawer_open {
			st.ask_drawer_open = false
			if fc.sctx.widgets != nil && fc.sctx.widgets.focused_id != 0 {
				scene.widget_focus(&fc.sctx, 0)
			}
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

ui_provider_display_name :: proc(p: ai.Provider_Kind) -> string {
	switch p {
	case .ACP_Claude:       return "Claude Code"
	case .ACP_Antigravity:  return "Antigravity"
	case .ACP_Custom:       return "Custom Local Tool"
	case .Direct_Anthropic: return "Anthropic"
	case .Direct_OpenAI:    return "OpenAI / Local"
	case .Direct_Gemini:    return "Google Gemini"
	}
	return "Claude Code"
}

app_state_active_provider :: proc(st: ^App_State) -> ai.Provider_Kind {
	if st == nil {
		return .ACP_Claude
	}
	eng := strings.trim_space(st.settings.ai_engine)
	mode := strings.trim_space(st.settings.provider_mode)

	switch eng {
	case "acp-claude", "Claude Code", "Claude Code (local)", "Claude Code (ACP)":
		if mode != "direct" { return .ACP_Claude }
	case "acp-antigravity", "Antigravity", "Antigravity (local)", "Antigravity (ACP)":
		if mode != "direct" { return .ACP_Antigravity }
	case "acp-custom", "Custom Local Tool", "Custom ACP":
		if mode != "direct" { return .ACP_Custom }
	case "api-anthropic", "Anthropic":
		return .Direct_Anthropic
	case "api-openai", "OpenAI / Local":
		return .Direct_OpenAI
	case "api-gemini", "Google Gemini":
		return .Direct_Gemini
	}
	if mode == "direct" {
		return .Direct_Anthropic
	}
	return .ACP_Claude
}

app_state_refresh_saved_key_status :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	prov := app_state_active_provider(st)
	if ai.provider_is_acp(prov) || st.settings.vault_mode == "1password" || st.secrets.get == nil {
		st.settings_has_saved_key = false
		return
	}
	acct := ai.provider_keychain_account(prov)
	if len(acct) == 0 {
		st.settings_has_saved_key = false
		return
	}
	val, err := st.secrets.get(st.secrets.user, sec.SERVICE_NAME, acct, context.temp_allocator)
	if err == .None {
		st.settings_has_saved_key = len(val) > 0
		val_mut := val
		sec.wipe_bytes(transmute([]u8)val_mut)
		return
	}
	st.settings_has_saved_key = false
}

app_state_save_api_key :: proc(st: ^App_State) -> (bool, string) {
	if st == nil {
		return false, "State unavailable"
	}
	prov := app_state_active_provider(st)
	acct := ai.provider_keychain_account(prov)
	if len(acct) == 0 {
		return false, "Selected provider does not use an API key"
	}
	trimmed := strings.trim_space(st.settings_api_key_draft)
	if len(trimmed) == 0 {
		return false, "Enter an API key first"
	}
	if st.secrets.set == nil {
		return false, "System Keychain backend unavailable"
	}
	serr := st.secrets.set(st.secrets.user, sec.SERVICE_NAME, acct, trimmed)
	sec.wipe_string(&st.settings_api_key_draft, st.allocator)
	if serr != .None {
		return false, "Failed to save key in System Keychain"
	}
	st.settings_has_saved_key = true
	if st.db_store != nil && !store.is_encrypted(st.db_store) {
		eok, _ := app_state_ensure_db_encryption(st)
		if !eok {
			return true, "API key saved, but local encryption could not be enabled"
		}
	}
	return true, "Saved in System Keychain"
}

app_state_clear_api_key :: proc(st: ^App_State) -> (bool, string) {
	if st == nil {
		return false, "State unavailable"
	}
	prov := app_state_active_provider(st)
	acct := ai.provider_keychain_account(prov)
	sec.wipe_string(&st.settings_api_key_draft, st.allocator)
	if len(acct) == 0 || st.secrets.del == nil {
		st.settings_has_saved_key = false
		return false, "No saved key to remove"
	}
	prev_secret := ""
	has_prev := false
	if st.secrets.get != nil {
		if s, gerr := st.secrets.get(st.secrets.user, sec.SERVICE_NAME, acct, st.allocator); gerr == .None && len(s) > 0 {
			prev_secret = s
			has_prev = true
		}
	}
	derr := st.secrets.del(st.secrets.user, sec.SERVICE_NAME, acct)
	if derr != .None && derr != .Not_Found {
		sec.wipe_string(&prev_secret, st.allocator)
		app_state_refresh_saved_key_status(st)
		return false, "Could not remove key from System Keychain"
	}
	st.settings_has_saved_key = false
	if has_prev {
		prof, pok := active_profile(st)
		pid := prof.id if pok else i64(0)
		undo_arm_api_key(st, pid, acct, prev_secret)
	}
	return true, "Removed key from System Keychain"
}

effective_profile_target_role :: proc(prof: model.Profile) -> string {
	tr := strings.trim_space(prof.target_role)
	if len(tr) > 0 {
		return tr
	}
	sub := strings.trim_space(prof.subtitle)
	if sep := strings.index(sub, "·"); sep >= 0 {
		return strings.trim_space(sub[:sep])
	}
	return sub
}

@(private="package")
sync_target_role_drafts_from_profile :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	prof, pok := active_profile(st)
	if !pok {
		set_owned_str(&st.gs_target_role_draft, "", st.allocator)
		set_owned_str(&st.gs_target_location_draft, "", st.allocator)
		set_owned_str(&st.gs_target_min_comp_draft, "", st.allocator)
		return
	}
	eff_role := effective_profile_target_role(prof^)
	set_owned_str(&st.gs_target_role_draft, eff_role, st.allocator)
	set_owned_str(&st.gs_target_location_draft, prof.target_location, st.allocator)
	set_owned_str(&st.gs_target_min_comp_draft, prof.target_min_comp, st.allocator)
}

app_state_save_target_role :: proc(st: ^App_State) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	tr := strings.trim_space(st.gs_target_role_draft)
	tl := strings.trim_space(st.gs_target_location_draft)
	tc := strings.trim_space(st.gs_target_min_comp_draft)
	if err := store.update_profile_search_prefs(st.db_store, prof.id, tr, tl, tc); !db.error_ok(err) {
		show_toast(st, "Could not save target role", "Check field length and characters.", .Warning)
		return false
	}
	set_owned_str(&prof.target_role, tr, st.allocator)
	set_owned_str(&prof.target_location, tl, st.allocator)
	set_owned_str(&prof.target_min_comp, tc, st.allocator)
	set_owned_str(&st.gs_target_role_draft, tr, st.allocator)
	set_owned_str(&st.gs_target_location_draft, tl, st.allocator)
	set_owned_str(&st.gs_target_min_comp_draft, tc, st.allocator)
	_ = app_state_recompute_taste_and_rescore(st, false)
	show_toast(st, "Saved target role", tr if len(tr) > 0 else "Preferences updated", .Success)
	return true
}

app_state_pick_base_cover_letter :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	prof, pok := active_profile(st)
	if !pok {
		return
	}
	_ = sys.pick_file_for_slot(st.plat, &st.file_pick, .Base_Cover_Letter, prof.id, 0, "Choose Base Cover Letter", "~")
}

app_state_clear_base_cover_letter :: proc(st: ^App_State) {
	if st == nil || st.db_store == nil {
		return
	}
	prof, pok := active_profile(st)
	if !pok {
		return
	}
	prev_path := strings.clone(prof.base_cover_letter_path, context.temp_allocator)
	if db.error_ok(store.set_profile_base_cover_letter_path(st.db_store, prof.id, "")) {
		set_owned_str(&prof.base_cover_letter_path, "", st.allocator)
		if len(prev_path) > 0 {
			undo_arm_base_cover_letter(st, prof.id, prev_path)
		} else {
			show_toast(st, "Removed base cover letter", "", .Info)
		}
	}
}

app_state_reset_acp_safe :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	mcp_turn_mark_inactive(st)
	tool_bridge_cancel(&st.tool_bridge)
	ai.session_reset_acp(&st.ai_session)
	ai.destroy_acp_session_options(&st.acp_discovered_options, st.allocator)
	st.acp_last_selected_role_id = 0
	st.acp_reset_pending = false
}

app_state_resolve_ai_config_for_activity :: proc(
	st: ^App_State,
	activity: ai.AI_Activity_Kind,
	allocator := context.temp_allocator,
) -> (ai.Inference_Config, sec.Sec_Error, string) {
	if st == nil {
		return {}, .Invalid_Input, "App state unavailable"
	}
	prov := app_state_active_provider(st)

	chat_model := strings.trim_space(st.settings.ai_model)
	chat_think := strings.trim_space(st.settings.ai_thinking_level)
	eff_model := chat_model
	eff_think := chat_think
	switch activity {
	case .Chat:
	case .Job_Search:
		sm := strings.trim_space(st.settings.search_model)
		sth := strings.trim_space(st.settings.search_thinking_level)
		if len(sm) > 0 { eff_model = sm }
		if len(sth) > 0 { eff_think = sth }
	case .Cover_Letter:
		wm := strings.trim_space(st.settings.writing_model)
		wth := strings.trim_space(st.settings.writing_thinking_level)
		if len(wm) > 0 { eff_model = wm }
		if len(wth) > 0 { eff_think = wth }
	}

	if len(eff_model) > 0 && !ai.validate_model_id(eff_model) {
		return {}, .Invalid_Input, "Model identifier contains unsupported characters"
	}
	if len(eff_think) > 0 && !ai.validate_thinking_level(eff_think) {
		return {}, .Invalid_Input, "Thinking level is not supported"
	}

	cfg := ai.Inference_Config{
		provider             = prov,
		model                = strings.clone(eff_model, allocator),
		thinking_level       = strings.clone(eff_think, allocator),
		base_url             = strings.clone(strings.trim_space(st.settings.custom_base_url), allocator),
		allow_local_loopback = st.settings.allow_local_endpoint,
		custom_acp_cmd       = strings.clone(strings.trim_space(st.settings.custom_acp_cmd), allocator),
		timeout_ms           = 90_000,
	}

	if ai.provider_is_acp(prov) {
		if len(st.acp_override_cmd) == 0 {
			if _, ok := ai.acp_build_command(cfg, context.temp_allocator); !ok {
				ai.destroy_inference_config(&cfg, allocator)
				return {}, .Invalid_Input, "Enter a valid local ACP command in Private & Local settings"
			}
		}
		return cfg, .None, ""
	}

	allow_empty_key := false
	if prov == .Direct_OpenAI && len(cfg.base_url) > 0 {
		ge, gm := ai.validate_endpoint_url(
			cfg.base_url,
			cfg.allow_local_loopback,
			st.ai_session.dns_resolver,
			st.ai_session.dns_resolver_user,
		)
		if ge != .None {
			ai.destroy_inference_config(&cfg, allocator)
			return {}, .Invalid_Input, gm
		}
		if cfg.allow_local_loopback && ai.is_loopback_endpoint_url(
			cfg.base_url,
			st.ai_session.dns_resolver,
			st.ai_session.dns_resolver_user,
		) {
			allow_empty_key = true
		}
	}

	if st.settings.vault_mode == "1password" {
		op_ref := strings.trim_space(st.settings.op_secret_ref)
		if len(op_ref) == 0 {
			if allow_empty_key {
				return cfg, .None, ""
			}
			ai.destroy_inference_config(&cfg, allocator)
			return {}, .Not_Found, "Enter a 1Password op://Vault/Item/field reference in Private & Local settings"
		}
		resolved, rerr := sec.resolve_op_uri(op_ref, st.op_runner, st.op_runner_user, 10_000, allocator)
		if rerr != .None {
			ai.destroy_inference_config(&cfg, allocator)
			msg := "Unable to resolve 1Password reference"
			switch rerr {
			case .Invalid_Input:  msg = "Invalid 1Password reference; expected op://Vault/Item/field"
			case .Not_Installed:  msg = "1Password CLI (op) is not installed on PATH"
			case .Timeout:        msg = "1Password CLI timed out waiting for authentication"
			case .Process_Failed: msg = "1Password CLI failed to read the secret reference"
			case .None, .Not_Found, .Access_Denied, .Backend_Unavailable, .Crypto_Failed, .Tampered:
			}
			return {}, rerr, msg
		}
		cfg.api_key = resolved
		return cfg, .None, ""
	}

	acct := ai.provider_keychain_account(prov)
	if st.secrets.get == nil {
		if allow_empty_key {
			return cfg, .None, ""
		}
		ai.destroy_inference_config(&cfg, allocator)
		return {}, .Backend_Unavailable, "System Keychain backend is unavailable"
	}
	key_val, gerr := st.secrets.get(st.secrets.user, sec.SERVICE_NAME, acct, allocator)
	if gerr != .None {
		if allow_empty_key && gerr == .Not_Found {
			return cfg, .None, ""
		}
		ai.destroy_inference_config(&cfg, allocator)
		if gerr == .Not_Found {
			return {}, .Not_Found, fmt.tprintf("Save your %s API key in Private & Local settings", ui_provider_display_name(prov))
		}
		return {}, gerr, "Unable to read API key from System Keychain"
	}
	cfg.api_key = key_val
	return cfg, .None, ""
}

app_state_resolve_ai_config :: proc(st: ^App_State, allocator := context.temp_allocator) -> (ai.Inference_Config, sec.Sec_Error, string) {
	return app_state_resolve_ai_config_for_activity(st, .Chat, allocator)
}

app_state_build_role_context :: proc(st: ^App_State, mode: ai.Prompt_Mode, allocator := context.temp_allocator) -> ai.Built_Context {
	prof, pok := active_profile(st)
	role, rok := selected_role(st)
	taste_txt := ""
	if st.has_profile_taste {
		taste_txt = hunt.format_taste_summary_for_ai(st.profile_taste, context.temp_allocator)
	}
	res_base := sys.portable_basename(st.primary_resume.file_path) if (st.has_primary_resume && len(strings.trim_space(st.primary_resume.file_path)) > 0) else ""
	base_cl_base := sys.portable_basename(prof.base_cover_letter_path) if (pok && len(strings.trim_space(prof.base_cover_letter_path)) > 0) else ""
	cl_base := sys.portable_basename(st.cover_letter.file_path) if (st.has_cover_letter && len(strings.trim_space(st.cover_letter.file_path)) > 0) else ""
	ctx := ai.Role_Prompt_Context{
		profile                     = prof^ if pok else model.Profile{},
		agent_instructions          = prof.agent_instructions if pok else "",
		blocklist_rules             = st.blocklist_rules[:],
		job_sources                 = st.job_sources[:],
		role                        = role^ if rok else model.Role{},
		has_role                    = rok,
		resume                      = st.primary_resume,
		has_resume                  = st.has_primary_resume,
		resume_file_name            = res_base,
		base_cover_letter_file_name = base_cl_base,
		cover_letter                = st.cover_letter,
		has_cover_letter            = st.has_cover_letter,
		cover_letter_file_name      = cl_base,
		notes                       = st.notes[:],
		vault_items                 = st.vault_items[:],
		taste_summary               = taste_txt,
	}
	return ai.build_role_prompt_context(ctx, mode, allocator)
}

app_state_clear_ask_chat :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	if st.ai_active_purpose == .Ask_Chat {
		app_state_cancel_ai(st)
	}
	app_state_reset_acp_safe(st)
	for i in 0 ..< len(st.ask_messages) {
		ai.destroy_chat_message(&st.ask_messages[i], st.allocator)
	}
	clear(&st.ask_messages)
	clear_ask_action_pills(st)
	set_owned_str(&st.ask_streaming_reply, "", st.allocator)
	set_owned_str(&st.ask_phase_text, "", st.allocator)
	set_owned_str(&st.ask_thought_preview, "", st.allocator)
	st.ask_thought_expanded = false
	st.ask_roles_saved_this_turn = 0
	st.ask_is_job_search = false
	st.ai_last_usage = {}
	set_owned_str(&st.ask_search_target_label, "", st.allocator)
	set_owned_str(&st.ask_error_text, "", st.allocator)
}

app_state_cancel_ai :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	mcp_turn_mark_inactive(st)
	tool_bridge_cancel(&st.tool_bridge)
	ai.session_cancel(&st.ai_session)
	st.ai_turn_profile_id = 0
	st.ai_turn_mutations = 0
	st.ai_turn_memory_writes = 0
	st.pending_profile_switch_id = 0
	st.ask_busy = false
	st.ask_started_ns = 0
	st.ask_is_job_search = false
	set_owned_str(&st.ask_phase_text, "", st.allocator)
	set_owned_str(&st.ask_tool_status, "", st.allocator)
	if st.letter_generating {
		prof, pok := active_profile(st)
		role, rok := selected_role(st)
		still_matches := pok && rok && prof.id == st.letter_target_profile_id && role.id == st.letter_target_role_id
		if still_matches && !st.letter_received_delta && len(st.letter_prev_draft) > 0 {
			set_owned_str(&st.cover_letter_draft, st.letter_prev_draft, st.allocator)
		}
		st.letter_generating = false
		st.letter_received_delta = false
		st.letter_target_role_id = 0
		st.letter_target_profile_id = 0
		set_owned_str(&st.letter_prev_draft, "", st.allocator)
	}
	if st.settings_conn_testing {
		st.settings_conn_testing = false
		st.settings_conn_ok = false
		set_owned_str(&st.settings_conn_status, "Connection test cancelled", st.allocator)
	}
	st.ai_active_purpose = .None
}

app_state_send_ask_prompt_with_mode :: proc(st: ^App_State, prompt: string, prompt_mode: ai.Prompt_Mode) {
	if st == nil {
		return
	}
	trimmed := strings.trim_space(prompt)
	if len(trimmed) == 0 {
		return
	}
	if st.ai_active_purpose != .None {
		app_state_cancel_ai(st)
	}
	if st.acp_reset_pending {
		app_state_reset_acp_safe(st)
	}

	activity := ai.AI_Activity_Kind.Job_Search if prompt_mode == .Job_Search else .Chat
	cfg, cerr, cmsg := app_state_resolve_ai_config_for_activity(st, activity, context.temp_allocator)
	if cerr != .None {
		set_owned_str(&st.ask_error_text, cmsg, st.allocator)
		return
	}
	defer ai.destroy_inference_config(&cfg, context.temp_allocator)

	built := app_state_build_role_context(st, prompt_mode, context.temp_allocator)

	append(&st.ask_messages, ai.Chat_Message{
		role    = .User,
		content = strings.clone(trimmed, st.allocator),
	})
	clear_ask_action_pills(st)
	set_owned_str(&st.ask_prompt_draft, "", st.allocator)
	set_owned_str(&st.ask_streaming_reply, "", st.allocator)
	set_owned_str(&st.ask_tool_status, "", st.allocator)
	set_owned_str(&st.ask_phase_text, "Starting session...", st.allocator)
	set_owned_str(&st.ask_thought_preview, "", st.allocator)
	st.ask_thought_expanded = false
	st.ask_roles_saved_this_turn = 0
	st.ask_is_job_search = prompt_mode == .Job_Search
	set_owned_str(&st.ask_error_text, "", st.allocator)
	fc := ui.current_ctx()
	st.ask_started_ns = fc.sctx.now_ns if (fc != nil && fc.sctx.now_ns > 0) else time.now()._nsec
	st.ask_busy = true
	st.ai_active_purpose = .Ask_Chat
	st.ai_last_usage = {}

	prof, has_prof := active_profile(st)
	role, has_role := selected_role(st)
	st.ai_turn_profile_id = prof.id if has_prof else 0
	st.ai_turn_mutations = 0
	st.ai_turn_memory_writes = 0
	st.pending_profile_switch_id = 0
	mcp_turn_mark_inactive(st)
	tool_bridge_cancel(&st.tool_bridge)
	ai.session_wait_idle(&st.ai_session)
	tool_bridge_reset_for_turn(&st.tool_bridge)

	taste_txt := hunt.format_taste_summary_for_ai(st.profile_taste, context.temp_allocator) if st.has_profile_taste else ""
	eff_target := effective_profile_target_role(prof^) if has_prof else ""
	tctx := new(hunt.Discovery_Tool_Ctx, st.allocator)
	tctx^ = hunt.Discovery_Tool_Ctx{
		transport         = st.ai_transport,
		dns_resolver      = st.ai_session.dns_resolver,
		dns_resolver_user = st.ai_session.dns_resolver_user,
		taste_summary     = strings.clone(taste_txt, st.allocator) if len(taste_txt) > 0 else "",
		profile_subtitle  = strings.clone(eff_target, st.allocator) if len(eff_target) > 0 else "",
	}

	if ai.provider_is_acp(cfg.provider) {
		spec, spec_ok := app_mcp_ipc_build_server_spec(st, context.temp_allocator)
		mcp_servers: []ai.ACP_MCP_Server_Spec = nil
		spec_arr: [1]ai.ACP_MCP_Server_Spec
		if spec_ok {
			spec_arr[0] = spec
			mcp_servers = spec_arr[:]
		}
		mcp_turn_begin(st, .Ask_Chat, prof.id if has_prof else 0, tctx, &st.ai_session.cancel_flag)

		sel_delta := ""
		cur_rid := role.id if has_role else 0
		if has_role && cur_rid != st.acp_last_selected_role_id && st.acp_last_selected_role_id != 0 {
			sel_delta = fmt.tprintf(
				"Selected role changed to #%d: %s - %s (%s, %s).",
				role.id,
				ai.neutralize_web_data_tags(role.company, context.temp_allocator),
				ai.neutralize_web_data_tags(role.title, context.temp_allocator),
				model.stage_label(role.stage),
				ai.neutralize_web_data_tags(role.comp_display, context.temp_allocator),
			)
		}
		st.acp_last_selected_role_id = cur_rid

		ai.session_start_prompt(
			&st.ai_session,
			cfg,
			ai.Prompt_Request{
				system_prompt = built.system_prompt,
				messages      = st.ask_messages[:],
				max_tokens    = 1500,
			},
			st.ai_transport,
			st.acp_override_cmd,
			{},
			ai.DEFAULT_MAX_TOOL_ROUNDS,
			true,
			mcp_servers,
			sel_delta,
		)
		return
	}

	tool_exec := make_hybrid_app_tool_executor(st, tctx)
	tools := ai.all_app_tool_defs(context.temp_allocator)
	cache_key := llm.cache_key_hash_hex(
		fmt.tprintf("wa:p%d:m%d", prof.id if has_prof else i64(0), int(prompt_mode)),
		32,
		context.temp_allocator,
	)

	ai.session_start_prompt(
		&st.ai_session,
		cfg,
		ai.Prompt_Request{
			system_prompt          = built.system_prompt,
			static_system_prompt   = built.static_system_prompt,
			volatile_system_prompt = built.volatile_system_prompt,
			cache_key              = cache_key,
			cache_enabled          = true,
			messages               = st.ask_messages[:],
			tools                  = tools,
			max_tokens             = 1500,
		},
		st.ai_transport,
		st.acp_override_cmd,
		tool_exec,
		ai.DEFAULT_MAX_TOOL_ROUNDS,
	)
}

app_state_send_ask_prompt :: proc(st: ^App_State, prompt: string) {
	if st == nil {
		return
	}
	prompt_mode := ai.Prompt_Mode.Interview_Prep if (st.view == .Workbench && st.detail_tab == .Prep) else ai.Prompt_Mode.Ask_Avocado
	app_state_send_ask_prompt_with_mode(st, prompt, prompt_mode)
}

app_state_close_add_role_modal :: proc(st: ^App_State) {
	if st == nil { return }
	st.add_role_modal_open = false
	st.add_role_modal_gen += 1
	if hunt.runner_status(&st.hunt_runner) == .Importing_URL {
		hunt.runner_cancel(&st.hunt_runner)
	}
}

app_state_open_add_role_modal :: proc(st: ^App_State) {
	if st == nil { return }
	close_settings_modal(st)
	st.shortcuts_modal_open = false
	st.find_roles_modal_open = false
	st.palette_open = false
	st.ask_drawer_open = false
	st.filter_popover_open = false
	st.dock_stage_pop_open = false
	st.add_role_modal_gen += 1
	if hunt.runner_status(&st.hunt_runner) == .Importing_URL {
		hunt.runner_cancel(&st.hunt_runner)
	}
	app_state_reset_add_role_drafts(st)
	st.add_role_modal_open = true
}

app_state_open_find_roles_modal :: proc(st: ^App_State, tab_idx := 0) {
	if st == nil { return }
	close_settings_modal(st)
	st.shortcuts_modal_open = false
	if st.add_role_modal_open {
		app_state_close_add_role_modal(st)
	}
	st.palette_open = false
	st.ask_drawer_open = false
	st.filter_popover_open = false
	st.dock_stage_pop_open = false
	st.find_roles_tab_idx = clamp(tab_idx, 0, 2)
	set_owned_str(&st.find_roles_ai_notice, "", st.allocator)
	if prof, pok := active_profile(st); pok {
		set_owned_str(&st.agent_instructions_draft, prof.agent_instructions, st.allocator)
		if len(strings.trim_space(st.find_roles_query_draft)) == 0 {
			eff := effective_profile_target_role(prof^)
			if len(eff) > 0 {
				set_owned_str(&st.find_roles_query_draft, eff, st.allocator)
			}
		}
	}
	st.find_roles_modal_open = true
}

app_state_start_agent_search :: proc(st: ^App_State, query: string) -> bool {
	if st == nil {
		return false
	}
	cfg, cerr, cmsg := app_state_resolve_ai_config_for_activity(st, .Job_Search, context.temp_allocator)
	if cerr != .None {
		set_owned_str(&st.find_roles_ai_notice, cmsg, st.allocator)
		return false
	}
	defer ai.destroy_inference_config(&cfg, context.temp_allocator)

	if ai.provider_is_acp(cfg.provider) && len(st.acp_override_cmd) == 0 && !ai.acp_command_available(cfg) {
		argv, aok := ai.acp_build_command(cfg, context.temp_allocator)
		bin_name := argv[0] if (aok && len(argv) > 0) else "agy"
		msg := ai.acp_missing_binary_message(bin_name, context.temp_allocator)
		set_owned_str(&st.find_roles_ai_notice, msg, st.allocator)
		return false
	}

	q := strings.trim_space(query)
	if len(q) == 0 {
		if prof, pok := active_profile(st); pok {
			q = effective_profile_target_role(prof^)
		}
	}
	set_owned_str(&st.ask_search_target_label, q if len(q) > 0 else "matching roles", st.allocator)
	prompt := "Run a multi-channel job search grounded in my resume, saved target role, custom agent instructions, and blocklist. Follow the Job-Search Playbook and save qualifying roles incrementally as you verify them."
	if len(q) > 0 {
		prompt = fmt.tprintf("Run a multi-channel job search focused on: %s. Follow the Job-Search Playbook, respect my custom instructions and blocklist, and save qualifying roles incrementally as you verify them.", q)
	}

	set_owned_str(&st.find_roles_ai_notice, "", st.allocator)
	st.find_roles_modal_open = false
	st.ask_drawer_open = true
	app_state_send_ask_prompt_with_mode(st, prompt, .Job_Search)
	return true
}

app_state_start_url_import :: proc(st: ^App_State, raw_url: string) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	u := strings.trim_space(raw_url)
	if len(u) == 0 || !sys.validate_external_url(u) {
		st.add_role_fetch_error = true
		set_owned_str(&st.add_role_fetch_status, "Enter a valid public https:// job posting URL.", st.allocator)
		return false
	}
	opts := hunt.Fetch_Options{
		transport         = st.ai_transport,
		dns_resolver      = st.ai_session.dns_resolver,
		dns_resolver_user = st.ai_session.dns_resolver_user,
	}
	if hunt.runner_start_import_url(&st.hunt_runner, prof.id, u, opts) {
		st.add_role_fetch_gen = st.add_role_modal_gen
		st.add_role_fetch_error = false
		set_owned_str(&st.add_role_fetch_status, "Fetching posting details...", st.allocator)
		return true
	}
	st.add_role_fetch_error = true
	set_owned_str(&st.add_role_fetch_status, "Could not start URL fetch.", st.allocator)
	return false
}

app_state_save_add_role_modal :: proc(st: ^App_State) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	comp := strings.trim_space(st.add_role_company_draft)
	title := strings.trim_space(st.add_role_title_draft)
	set_owned_str(&st.add_role_company_err, "", st.allocator)
	set_owned_str(&st.add_role_title_err, "", st.allocator)
	if len(comp) == 0 || len(title) == 0 {
		if len(comp) == 0 {
			set_owned_str(&st.add_role_company_err, "Company name is required", st.allocator)
		}
		if len(title) == 0 {
			set_owned_str(&st.add_role_title_err, "Role title is required", st.allocator)
		}
		st.add_role_fetch_error = true
		set_owned_str(&st.add_role_fetch_status, "Company and Title are required.", st.allocator)
		return false
	}
	raw_url := strings.trim_space(st.add_role_url_draft)
	canon_url := ""
	if len(raw_url) > 0 {
		if !sys.validate_external_url(raw_url) {
			st.add_role_fetch_error = true
			set_owned_str(&st.add_role_fetch_status, "URL must be a valid http:// or https:// link.", st.allocator)
			return false
		}
		canon_url = model.canonicalize_job_url(raw_url, context.temp_allocator)
	}
	if blocked, pat := model.role_matches_blocklist(comp, title, canon_url, st.blocklist_rules[:]); blocked {
		st.add_role_fetch_error = true
		msg := fmt.tprintf("Blocked by wildcard rule %q.", pat)
		set_owned_str(&st.add_role_fetch_status, msg, st.allocator)
		show_toast(st, "Role blocked by blocklist", msg, .Warning)
		return false
	}
	if dup_id, is_dup, derr := store.find_duplicate_role_id(st.db_store, prof.id, comp, title, canon_url); db.error_ok(derr) && is_dup {
		st.add_role_fetch_error = true
		msg := fmt.tprintf("Duplicate role already exists (#%d).", dup_id)
		set_owned_str(&st.add_role_fetch_status, msg, st.allocator)
		show_toast(st, "Role already in workspace", msg, .Info)
		return false
	}

	wm := model.Work_Mode.Remote
	if st.add_role_work_mode_idx == 1 { wm = .Hybrid } else if st.add_role_work_mode_idx == 2 { wm = .Onsite }
	comp_disp := strings.trim_space(st.add_role_comp_draft)
	_, pay_k := hunt.parse_comp_from_text(comp_disp, context.temp_allocator)
	jd_text := strings.trim_space(st.add_role_jd_draft)
	extracted := hunt.extract_readable_jd(jd_text, canon_url, context.temp_allocator) if len(jd_text) > 0 else hunt.Extracted_JD{}
	if pay_k == 0 && extracted.pay_max_k > 0 {
		pay_k = extracted.pay_max_k
		if len(comp_disp) == 0 { comp_disp = extracted.comp_display }
	}

	cand := model.Role{
		profile_id               = prof.id,
		company                  = comp,
		title                    = title,
		comp_display             = comp_disp,
		pay_max_k                = pay_k,
		location                 = strings.trim_space(st.add_role_location_draft),
		work_mode                = wm,
		age_label                = "Today",
		stage                    = st.add_role_stage,
		source                   = "URL Import" if len(canon_url) > 0 else "Manual",
		apply_url                = canon_url,
		full_jd_mandate          = extracted.mandate if len(extracted.mandate) > 0 else jd_text,
		full_jd_responsibilities = extracted.responsibilities,
		full_jd_requirements     = extracted.requirements,
		full_jd_benefits         = extracted.benefits,
		is_new                   = true,
	}

	eff_target := effective_profile_target_role(prof^)
	taste := st.profile_taste if st.has_profile_taste else model.Profile_Taste{
		profile_id          = prof.id,
		target_titles       = eff_target,
		preferred_work_mode = .Remote,
	}
	sctx: hunt.Scorer_Context
	hunt.scorer_context_init(&sctx, effective_resume_scoring_text(st), eff_target, taste, context.temp_allocator)
	defer hunt.scorer_context_destroy(&sctx)
	scored := hunt.score_role_with_ctx(cand, &sctx, context.temp_allocator)
	cand.fit_score = scored.fit_score
	cand.fit_tier = scored.fit_tier
	cand.why_fits = scored.fit_summary
	cand.stretch_note = scored.stretch_reason

	rid, cerr := store.create_role(st.db_store, prof.id, cand)
	if !db.error_ok(cerr) {
		st.add_role_fetch_error = true
		set_owned_str(&st.add_role_fetch_status, "Could not save role to database.", st.allocator)
		return false
	}

	app_state_reload_roles(st)
	app_state_select_role(st, rid)
	st.add_role_modal_open = false
	app_state_reset_add_role_drafts(st)
	show_toast(st, fmt.tprintf("Added %s", comp), title, .Success)
	return true
}

app_state_save_agent_instructions :: proc(st: ^App_State) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	trimmed := strings.trim_space(st.agent_instructions_draft)
	if err := store.update_profile_agent_instructions(st.db_store, prof.id, trimmed); !db.error_ok(err) {
		show_toast(st, "Could not save custom instructions", "Instructions must be under 8 KB.", .Warning)
		return false
	}
	set_owned_str(&prof.agent_instructions, trimmed, st.allocator)
	set_owned_str(&st.agent_instructions_draft, trimmed, st.allocator)
	show_toast(st, "Saved custom agent instructions", "", .Success)
	return true
}

app_state_add_blocklist_rule :: proc(st: ^App_State, scope: model.Blocklist_Scope, pattern: string, note := "") -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	pat := strings.trim_space(pattern)
	if len(pat) == 0 {
		show_toast(st, "Enter a wildcard pattern first", "Examples: *.staffing.com, *Recruiting*, *Intern*", .Info)
		return false
	}
	_, _, err := store.upsert_blocklist_rule(st.db_store, prof.id, model.Blocklist_Rule{
		scope   = scope,
		pattern = pat,
		note    = strings.trim_space(note),
		enabled = true,
	})
	if !db.error_ok(err) {
		show_toast(st, "Invalid blocklist pattern", "", .Warning)
		return false
	}
	set_owned_str(&st.blocklist_pattern_draft, "", st.allocator)
	app_state_reload_roles(st)
	show_toast(st, "Added blocklist rule", pat, .Success)
	return true
}

app_state_toggle_blocklist_rule :: proc(st: ^App_State, rule_id: i64, enabled: bool) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	if err := store.set_blocklist_rule_enabled(st.db_store, prof.id, rule_id, enabled); !db.error_ok(err) {
		return false
	}
	app_state_reload_roles(st)
	return true
}

app_state_delete_blocklist_rule :: proc(st: ^App_State, rule_id: i64) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	saved_rule: model.Blocklist_Rule
	has_saved := false
	for br in st.blocklist_rules {
		if br.id == rule_id {
			saved_rule = model.Blocklist_Rule{
				scope   = br.scope,
				pattern = strings.clone(br.pattern, context.temp_allocator),
				note    = strings.clone(br.note, context.temp_allocator),
				enabled = br.enabled,
			}
			has_saved = true
			break
		}
	}
	if err := store.delete_blocklist_rule(st.db_store, prof.id, rule_id); !db.error_ok(err) {
		return false
	}
	app_state_reload_roles(st)
	if has_saved {
		undo_arm_blocklist_rule(st, prof.id, saved_rule)
	} else {
		show_toast(st, "Removed blocklist rule", "", .Info)
	}
	return true
}

app_state_run_adhoc_native_search :: proc(st: ^App_State) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	target := strings.trim_space(st.find_roles_target_draft)
	if len(target) == 0 {
		show_toast(st, "Enter a search term, board name, or HTTPS URL", "", .Info)
		return false
	}
	kind := find_roles_channel_kind(st.find_roles_channel_idx)
	if vmsg, vok := validate_job_source_input(kind, target); !vok {
		show_toast(st, vmsg, "", .Warning)
		return false
	}
	src := model.Job_Source{
		profile_id  = prof.id,
		kind        = kind,
		slug_or_url = target,
		label       = target,
		enabled     = true,
	}
	if st.find_roles_save_source {
		if sid, _, serr := store.upsert_job_source(st.db_store, prof.id, src); db.error_ok(serr) {
			src.id = sid
		}
		app_state_reload_roles(st)
	}
	srcs := [1]model.Job_Source{src}
	existing_urls := make([dynamic]string, 0, len(st.roles), context.temp_allocator)
	existing_keys := make([dynamic]string, 0, len(st.roles), context.temp_allocator)
	for r in st.roles {
		if len(r.apply_url) > 0 { append(&existing_urls, r.apply_url) }
		append(&existing_keys, fmt.tprintf("%s|%s", r.company, r.title))
	}
	sup_urls, sup_keys, _ := store.list_active_suppressed_memory(st.db_store, prof.id, context.temp_allocator)
	eff_target := effective_profile_target_role(prof^)
	taste := st.profile_taste if st.has_profile_taste else model.Profile_Taste{
		profile_id          = prof.id,
		target_titles       = eff_target,
		preferred_work_mode = .Remote,
	}
	opts := hunt.Fetch_Options{
		transport         = st.ai_transport,
		dns_resolver      = st.ai_session.dns_resolver,
		dns_resolver_user = st.ai_session.dns_resolver_user,
	}
	if hunt.runner_start_hunt(
		&st.hunt_runner,
		prof.id,
		eff_target,
		effective_resume_scoring_text(st),
		taste,
		srcs[:],
		existing_urls[:],
		existing_keys[:],
		opts,
		nil,
		0,
		st.blocklist_rules[:],
		sup_urls,
		sup_keys,
	) {
		st.hunt_streamed_saved_count = 0
		set_owned_str(&st.hunt_active_target_label, target, st.allocator)
		st.find_roles_modal_open = false
		show_toast(st, "Searching native source...", target, .Info)
		return true
	}
	return false
}

app_state_import_spreadsheet_from_path :: proc(st: ^App_State, source_path: string) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	low := strings.to_lower(strings.trim_space(source_path), context.temp_allocator)
	if strings.has_suffix(low, ".json") {
		raw, rok := sys.read_regular_file_bounded(source_path, wa_sync.MAX_JSON_IMPORT_BYTES, context.temp_allocator)
		if rok && strings.contains(string(raw), wa_sync.EXPORT_JSON_VERSION) {
			return app_state_import_json_from_path(st, source_path)
		}
	}
	if strings.has_suffix(low, ".csv") {
		raw, rok := sys.read_regular_file_bounded(source_path, wa_sync.MAX_CSV_IMPORT_BYTES, context.allocator)
		if rok {
			defer delete(raw, context.allocator)
			entries, parse_skipped, perr, pok_csv := wa_sync.parse_csv_roles(string(raw), context.allocator)
			defer {
				for i in 0 ..< len(entries) { model.destroy_csv_role_import(&entries[i], context.allocator) }
				delete(entries, context.allocator)
				if len(perr) > 0 { delete(perr, context.allocator) }
			}
			if pok_csv {
				imp, dup_s, blk_s, berr := store.import_csv_roles_batch_detailed(st.db_store, prof.id, entries)
				if !db.error_ok(berr) {
					show_toast(st, "Could not save imported roles", "", .Warning)
					return false
				}
				app_state_reload_roles(st)
				show_toast(st, fmt.tprintf("Imported %d roles", imp), fmt.tprintf("%d duplicate/skipped · %d blocked · AI learning OFF", parse_skipped + dup_s, blk_s), .Success)
				return true
			}
		}
	}

	entries, parse_skipped, err_msg, ok := wa_sync.convert_spreadsheet_to_roles(source_path, "{}", "", context.allocator)
	defer {
		for i in 0 ..< len(entries) { model.destroy_csv_role_import(&entries[i], context.allocator) }
		delete(entries, context.allocator)
		if len(err_msg) > 0 { delete(err_msg, context.allocator) }
	}
	if !ok {
		show_toast(st, "Spreadsheet import failed", err_msg, .Warning)
		return false
	}
	imp, dup_s, blk_s, berr := store.import_csv_roles_batch_detailed(st.db_store, prof.id, entries)
	if !db.error_ok(berr) {
		show_toast(st, "Could not save imported spreadsheet roles", "", .Warning)
		return false
	}
	app_state_reload_roles(st)
	show_toast(st, fmt.tprintf("Imported %d roles", imp), fmt.tprintf("%d duplicate/skipped · %d blocked · AI learning OFF", parse_skipped + dup_s, blk_s), .Success)
	return true
}

app_state_draft_cover_letter_ai :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	prof, pok := active_profile(st)
	role, rok := selected_role(st)
	if !pok || !rok {
		return
	}
	if st.ai_active_purpose != .None {
		app_state_cancel_ai(st)
	}
	cfg, cerr, cmsg := app_state_resolve_ai_config_for_activity(st, .Cover_Letter, context.temp_allocator)
	if cerr != .None {
		show_toast(st, "Configure AI in Private & Local", cmsg, .Warning)
		return
	}
	defer ai.destroy_inference_config(&cfg, context.temp_allocator)

	built := app_state_build_role_context(st, .Cover_Letter, context.temp_allocator)
	user_msg := "Draft a tailored, concise cover letter for the role described inside the untrusted_role_data block."
	msgs := [1]ai.Chat_Message{{role = .User, content = user_msg}}

	set_owned_str(&st.letter_prev_draft, st.cover_letter_draft, st.allocator)
	set_owned_str(&st.cover_letter_draft, "", st.allocator)
	st.letter_generating = true
	st.letter_received_delta = false
	st.letter_target_profile_id = prof.id
	st.letter_target_role_id = role.id
	st.ai_active_purpose = .Cover_Letter
	st.ai_last_usage = {}

	is_direct := !ai.provider_is_acp(cfg.provider)
	cl_cache_key := llm.cache_key_hash_hex(
		fmt.tprintf("wa:p%d:m%d", prof.id, int(ai.Prompt_Mode.Cover_Letter)),
		32,
		context.temp_allocator,
	) if is_direct else ""

	ai.session_start_prompt(
		&st.ai_session,
		cfg,
		ai.Prompt_Request{
			system_prompt          = built.system_prompt,
			static_system_prompt   = built.static_system_prompt if is_direct else "",
			volatile_system_prompt = built.volatile_system_prompt if is_direct else "",
			cache_key              = cl_cache_key,
			cache_enabled          = is_direct,
			messages               = msgs[:],
			max_tokens             = 1200,
		},
		st.ai_transport,
		st.acp_override_cmd,
	)
}

app_state_test_ai_connection :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	if st.ai_active_purpose != .None {
		app_state_cancel_ai(st)
	}
	cfg, cerr, cmsg := app_state_resolve_ai_config(st, context.temp_allocator)
	if cerr != .None {
		st.settings_conn_testing = false
		st.settings_conn_ok = false
		set_owned_str(&st.settings_conn_status, cmsg, st.allocator)
		return
	}
	defer ai.destroy_inference_config(&cfg, context.temp_allocator)

	st.settings_conn_testing = true
	st.settings_conn_ok = nil
	set_owned_str(&st.settings_conn_status, "Testing connection...", st.allocator)
	st.ai_active_purpose = .Health_Check

	ai.session_start_health_check(&st.ai_session, cfg, st.ai_transport, st.acp_override_cmd)
}

app_state_poll_ai :: proc(st: ^App_State, fc: ^ui.Frame_Ctx) {
	if st == nil {
		return
	}
	serviced_rpc := tool_bridge_service_main_thread(st)
	if st.ask_busy {
		mcp_saved := mcp_turn_roles_saved(st)
		if mcp_saved > st.ask_roles_saved_this_turn {
			st.ask_roles_saved_this_turn = mcp_saved
		}
	}
	if st.ai_active_purpose == .None {
		if serviced_rpc && fc != nil && fc.sctx.widgets != nil {
			scene.widget_request_frame_at(&fc.sctx, 1)
		}
		return
	}
	evs := make([dynamic]ai.Stream_Event, 0, 8, context.temp_allocator)
	count, _ := ai.session_poll_events(&st.ai_session, &evs, context.temp_allocator)
	if count == 0 {
		if fc != nil && fc.sctx.widgets != nil {
			if serviced_rpc {
				scene.widget_request_frame_at(&fc.sctx, 1)
			} else if st.ask_busy {
				now_ns := fc.sctx.now_ns if fc.sctx.now_ns > 0 else time.now()._nsec
				if st.ask_started_ns == 0 {
					st.ask_started_ns = now_ns
				}
				scene.widget_request_frame_at(&fc.sctx, now_ns + 500_000_000)
			}
		}
		return
	}

	for ev in evs {
		switch st.ai_active_purpose {
		case .None:
		case .Ask_Chat:
			switch ev.kind {
			case .Delta:
				set_owned_str(&st.ask_tool_status, "", st.allocator)
				set_owned_str(&st.ask_phase_text, "Writing reply...", st.allocator)
				joined := strings.concatenate({st.ask_streaming_reply, ev.text}, context.temp_allocator)
				set_owned_str(&st.ask_streaming_reply, joined, st.allocator)
			case .Tool_Use:
				if len(ev.action_summary) > 0 {
					set_owned_str(&st.ask_tool_status, ev.action_summary, st.allocator)
				} else if len(ev.tool_call.name) > 0 {
					set_owned_str(&st.ask_tool_status, fmt.tprintf("Running %s...", ev.tool_call.name), st.allocator)
				}
			case .Progress:
				if len(ev.phase_text) > 0 {
					set_owned_str(&st.ask_tool_status, "", st.allocator)
					set_owned_str(&st.ask_phase_text, ev.phase_text, st.allocator)
				}
				if len(ev.thought_delta) > 0 && len(st.ask_thought_preview) < 2048 {
					joined_th := strings.concatenate({st.ask_thought_preview, ev.thought_delta}, context.temp_allocator)
					if len(joined_th) > 2048 {
						cut := 2048
						for cut > 0 && (joined_th[cut] & 0xC0) == 0x80 {
							cut -= 1
						}
						joined_th = joined_th[:cut]
					}
					set_owned_str(&st.ask_thought_preview, joined_th, st.allocator)
				}
			case .Session_Options:
				ai.destroy_acp_session_options(&st.acp_discovered_options, st.allocator)
				st.acp_discovered_options = ai.clone_acp_session_options(ev.session_options, st.allocator)
			case .Usage:
				llm.usage_add(&st.ai_last_usage, ev.usage)
			case .Done:
				mcp_turn_mark_inactive(st)
				if len(strings.trim_space(st.ask_streaming_reply)) > 0 {
					append(&st.ask_messages, ai.Chat_Message{
						role    = .Assistant,
						content = strings.clone(st.ask_streaming_reply, st.allocator),
					})
				}
				set_owned_str(&st.ask_streaming_reply, "", st.allocator)
				set_owned_str(&st.ask_tool_status, "", st.allocator)
				set_owned_str(&st.ask_phase_text, "", st.allocator)
				st.ask_busy = false
				st.ask_started_ns = 0
				st.ask_is_job_search = false
				st.ai_active_purpose = .None
				st.ai_turn_profile_id = 0
				st.ai_turn_mutations = 0
				st.ai_turn_memory_writes = 0
				if st.pending_profile_switch_id > 0 {
					next_pid := st.pending_profile_switch_id
					st.pending_profile_switch_id = 0
					app_state_select_profile(st, next_pid)
				}
			case .Error:
				mcp_turn_mark_inactive(st)
				set_owned_str(&st.ask_error_text, ev.err_msg, st.allocator)
				set_owned_str(&st.ask_streaming_reply, "", st.allocator)
				set_owned_str(&st.ask_tool_status, "", st.allocator)
				set_owned_str(&st.ask_phase_text, "", st.allocator)
				st.ask_busy = false
				st.ask_started_ns = 0
				st.ask_is_job_search = false
				st.ai_active_purpose = .None
				st.ai_turn_profile_id = 0
				st.ai_turn_mutations = 0
				st.ai_turn_memory_writes = 0
				st.pending_profile_switch_id = 0
			}
		case .Cover_Letter:
			prof, pok := active_profile(st)
			role, rok := selected_role(st)
			still_matches := pok && rok && prof.id == st.letter_target_profile_id && role.id == st.letter_target_role_id
			switch ev.kind {
			case .Delta:
				if still_matches {
					joined := strings.concatenate({st.cover_letter_draft, ev.text}, context.temp_allocator)
					set_owned_str(&st.cover_letter_draft, joined, st.allocator)
					st.letter_received_delta = true
				}
			case .Tool_Use:
			case .Progress, .Session_Options:
			case .Usage:
				llm.usage_add(&st.ai_last_usage, ev.usage)
			case .Done:
				st.letter_generating = false
				st.ai_active_purpose = .None
				if still_matches && len(strings.trim_space(st.cover_letter_draft)) > 0 {
					if st.db_store != nil {
						if serr := store.upsert_cover_letter(st.db_store, prof.id, role.id, st.cover_letter_draft, true); db.error_ok(serr) {
							app_state_reload_selected_role_details(st)
							app_state_reload_summaries(st)
						}
					}
					if fc != nil {
						scene.clipboard_set(&fc.sctx, st.cover_letter_draft)
					}
					show_toast(st, "Tailored cover letter saved & copied", role.company, .Success)
				} else if still_matches && !st.letter_received_delta && len(st.letter_prev_draft) > 0 {
					set_owned_str(&st.cover_letter_draft, st.letter_prev_draft, st.allocator)
				}
				st.letter_received_delta = false
				set_owned_str(&st.letter_prev_draft, "", st.allocator)
			case .Error:
				if still_matches && !st.letter_received_delta {
					set_owned_str(&st.cover_letter_draft, st.letter_prev_draft, st.allocator)
				}
				st.letter_generating = false
				st.letter_received_delta = false
				set_owned_str(&st.letter_prev_draft, "", st.allocator)
				st.ai_active_purpose = .None
				show_toast(st, "Cover letter generation failed", ev.err_msg, .Warning)
			}
		case .Health_Check:
			switch ev.kind {
			case .Delta:
				set_owned_str(&st.settings_conn_status, ev.text, st.allocator)
			case .Tool_Use:
			case .Progress, .Session_Options, .Usage:
			case .Done:
				st.settings_conn_testing = false
				st.settings_conn_ok = true
				if len(st.settings_conn_status) == 0 {
					set_owned_str(&st.settings_conn_status, "Connection verified", st.allocator)
				}
				st.ai_active_purpose = .None
			case .Error:
				st.settings_conn_testing = false
				st.settings_conn_ok = false
				set_owned_str(&st.settings_conn_status, ev.err_msg, st.allocator)
				st.ai_active_purpose = .None
			}
		}
	}

	if fc != nil && fc.sctx.widgets != nil {
		scene.widget_request_frame_at(&fc.sctx, 1)
	}
}

app_state_attach_window :: proc(st: ^App_State, win: platform.Window_Handle) -> bool {
	if st == nil || st.webview.attach_window == nil {
		return false
	}
	ok := st.webview.attach_window(st.webview.user, win)
	if st.webview.poll_state != nil {
		if len(st.webview_state.current_url) > 0 {
			delete(st.webview_state.current_url, st.allocator)
			st.webview_state.current_url = ""
		}
		st.webview_state = st.webview.poll_state(st.webview.user, st.allocator)
	}
	return ok
}

@(private="package")
effective_resume_scoring_text :: proc(st: ^App_State) -> string {
	if st == nil || !st.has_primary_resume {
		return ""
	}
	return st.primary_resume.body_text
}

@(private="file")
effective_resume_fingerprint :: proc(st: ^App_State, allocator := context.temp_allocator) -> string {
	if st == nil || !st.has_primary_resume {
		return ""
	}
	if st.primary_resume.mode == .File && len(st.primary_resume.file_path) > 0 {
		fp := strings.trim_space(st.primary_resume.file_path)
		safe_stat := len(fp) > 0 &&
			!strings.has_prefix(fp, `\\`) &&
			!strings.has_prefix(fp, "//") &&
			!sys.has_control_bytes(fp) &&
			!sys.has_dotdot_segment(fp)
		if safe_stat {
			fi, serr := os.stat(fp, context.temp_allocator)
			if serr == nil {
				return fmt.aprintf("%s\n%s|%d|%d", st.primary_resume.body_text, fp, fi.size, fi.modification_time._nsec, allocator = allocator)
			}
		}
		return fmt.aprintf("%s\n%s", st.primary_resume.body_text, fp, allocator = allocator)
	}
	return strings.clone(st.primary_resume.body_text, allocator)
}

app_state_recompute_taste_and_rescore :: proc(st: ^App_State, show_resume_toast := false) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	resume_txt := effective_resume_scoring_text(st)
	resume_fp := effective_resume_fingerprint(st, context.temp_allocator)
	fb_sigs, ferr := store.list_feedback_signals(st.db_store, prof.id, context.temp_allocator)
	if !db.error_ok(ferr) {
		return false
	}
	opted_texts, oerr := store.list_opted_in_learning_texts(st.db_store, prof.id, context.temp_allocator)
	if !db.error_ok(oerr) {
		return false
	}

	eff_target := effective_profile_target_role(prof^)
	db_taste, has_db_taste, db_terr := store.get_profile_taste(st.db_store, prof.id, context.temp_allocator)
	base_taste: model.Profile_Taste
	if db.error_ok(db_terr) && has_db_taste {
		base_taste = db_taste
	} else if st.has_profile_taste {
		base_taste = st.profile_taste
	} else {
		base_taste = model.Profile_Taste{
			profile_id          = prof.id,
			target_titles       = eff_target,
			preferred_work_mode = .Remote,
		}
	}
	new_taste, resume_changed := hunt.rebuild_taste_profile(
		base_taste,
		resume_txt,
		eff_target,
		fb_sigs,
		opted_texts,
		context.temp_allocator,
		resume_fp,
	)
	_ = store.upsert_profile_taste(st.db_store, prof.id, new_taste)

	sctx: hunt.Scorer_Context
	hunt.scorer_context_init(&sctx, resume_txt, eff_target, new_taste, context.temp_allocator)
	defer hunt.scorer_context_destroy(&sctx)

	updates := make([dynamic]model.Role_Fit_Update, 0, len(st.roles), context.temp_allocator)
	for r in st.roles {
		sc := hunt.score_role_with_ctx(r, &sctx, context.temp_allocator)
		append(&updates, model.Role_Fit_Update{
			role_id      = r.id,
			fit_score    = sc.fit_score,
			fit_tier     = sc.fit_tier,
			why_fits     = sc.fit_summary,
			stretch_note = sc.stretch_reason,
		})
	}
	if len(updates) > 0 {
		_ = store.update_role_fit_scores(st.db_store, prof.id, updates[:])
	}
	app_state_reload_roles(st)
	if show_resume_toast && resume_changed {
		show_toast(st, fmt.tprintf("Resume updated - re-scored %d roles", len(updates)), "", .Info)
	}
	return resume_changed
}

app_state_start_hunt :: proc(st: ^App_State) {
	if st == nil || st.db_store == nil {
		return
	}
	prof, pok := active_profile(st)
	if !pok {
		return
	}
	enabled_count := 0
	for s in st.job_sources {
		if s.enabled { enabled_count += 1 }
	}
	if enabled_count == 0 {
		show_toast(st, "No enabled job sources for this profile", "", .Info)
		return
	}
	existing_urls := make([dynamic]string, 0, len(st.roles), context.temp_allocator)
	existing_keys := make([dynamic]string, 0, len(st.roles), context.temp_allocator)
	for r in st.roles {
		if len(r.apply_url) > 0 {
			append(&existing_urls, r.apply_url)
		}
		append(&existing_keys, fmt.tprintf("%s|%s", r.company, r.title))
	}
	sup_urls, sup_keys, _ := store.list_active_suppressed_memory(st.db_store, prof.id, context.temp_allocator)
	resume_txt := effective_resume_scoring_text(st)
	eff_target := effective_profile_target_role(prof^)
	taste := st.profile_taste if st.has_profile_taste else model.Profile_Taste{
		profile_id          = prof.id,
		target_titles       = eff_target,
		preferred_work_mode = .Remote,
	}
	opts := hunt.Fetch_Options{
		transport         = st.ai_transport,
		dns_resolver      = st.ai_session.dns_resolver,
		dns_resolver_user = st.ai_session.dns_resolver_user,
	}
	if hunt.runner_start_hunt(
		&st.hunt_runner,
		prof.id,
		eff_target,
		resume_txt,
		taste,
		st.job_sources[:],
		existing_urls[:],
		existing_keys[:],
		opts,
		nil,
		0,
		st.blocklist_rules[:],
		sup_urls,
		sup_keys,
	) {
		st.hunt_streamed_saved_count = 0
		set_owned_str(&st.hunt_active_target_label, eff_target if len(eff_target) > 0 else "saved sources", st.allocator)
		show_toast(st, fmt.tprintf("Checking %d %s...", enabled_count, "source" if enabled_count == 1 else "sources"), "", .Info)
	}
}

app_state_refresh_selected_jd :: proc(st: ^App_State) {
	if st == nil || st.db_store == nil {
		return
	}
	prof, pok := active_profile(st)
	role, rok := selected_role(st)
	if !pok || !rok || len(strings.trim_space(role.apply_url)) == 0 {
		show_toast(st, "No application URL saved for this role", "", .Warning)
		return
	}
	opts := hunt.Fetch_Options{
		transport         = st.ai_transport,
		dns_resolver      = st.ai_session.dns_resolver,
		dns_resolver_user = st.ai_session.dns_resolver_user,
	}
	if hunt.runner_start_fetch_jd(&st.hunt_runner, prof.id, role.id, role.apply_url, opts) {
		show_toast(st, "Refreshing job description...", role.company, .Info)
	}
}

app_state_start_prep_research :: proc(st: ^App_State) {
	if st == nil || st.db_store == nil {
		return
	}
	prof, pok := active_profile(st)
	role, rok := selected_role(st)
	if !pok || !rok {
		return
	}
	opts := hunt.Fetch_Options{
		transport         = st.ai_transport,
		dns_resolver      = st.ai_session.dns_resolver,
		dns_resolver_user = st.ai_session.dns_resolver_user,
	}
	if hunt.runner_start_prep_research(
		&st.hunt_runner,
		prof.id,
		role^,
		effective_resume_scoring_text(st),
		st.notes[:],
		opts,
	) {
		show_toast(st, "Researching interview prep...", role.company, .Info)
	}
}

app_state_start_stale_audit :: proc(st: ^App_State) {
	if st == nil || st.db_store == nil {
		return
	}
	prof, pok := active_profile(st)
	if !pok || len(st.roles) == 0 {
		show_toast(st, "No active roles to check", "", .Info)
		return
	}
	opts := hunt.Fetch_Options{
		transport         = st.ai_transport,
		dns_resolver      = st.ai_session.dns_resolver,
		dns_resolver_user = st.ai_session.dns_resolver_user,
	}
	if hunt.runner_start_stale_audit(&st.hunt_runner, prof.id, st.roles[:], opts) {
		show_toast(st, fmt.tprintf("Checking %d postings for closed links...", len(st.roles)), "", .Info)
	}
}

app_state_archive_stale_roles :: proc(st: ^App_State) {
	if st == nil || st.db_store == nil {
		return
	}
	prof, pok := active_profile(st)
	if !pok {
		return
	}
	archived, err := store.archive_stale_roles(st.db_store, prof.id)
	if !db.error_ok(err) {
		show_toast(st, "Could not archive stale postings", "", .Warning)
		return
	}
	app_state_reload_roles(st)
	if archived > 0 {
		show_toast(st, fmt.tprintf("Archived %d closed %s", archived, "posting" if archived == 1 else "postings"), "All private notes and offers preserved", .Success)
	} else {
		show_toast(st, "No flagged closed postings to archive", "", .Info)
	}
}

@(private="file")
utc_timestamp_tags :: proc(allocator := context.temp_allocator) -> (iso: string, slug: string) {
	now := time.now()
	y, mon, d := time.date(now)
	h, m, s := time.clock_from_time(now)
	iso = fmt.aprintf("%04d-%02d-%02d %02d:%02d UTC", y, int(mon), d, h, m, allocator = allocator)
	slug = fmt.aprintf("%04d%02d%02d-%02d%02d%02d", y, int(mon), d, h, m, s, allocator = allocator)
	return iso, slug
}

app_state_export_csv_to_path :: proc(st: ^App_State, target_path: string) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	dir := os.dir(target_path)
	base := os.base(target_path)
	if len(dir) == 0 || len(base) == 0 {
		show_toast(st, "Invalid CSV export path", "", .Warning)
		return false
	}
	notes_by_role, nerr := store.list_notes_by_profile(st.db_store, prof.id, context.temp_allocator)
	if !db.error_ok(nerr) {
		show_toast(st, "Could not load notes for CSV export", "Verify System Keychain is unlocked.", .Warning)
		return false
	}
	csv_str := wa_sync.export_roles_csv(st.roles[:], notes_by_role, context.allocator)
	defer {
		mut_s := csv_str
		sec.wipe_string(&mut_s, context.allocator)
	}
	final_path, wok := sys.write_private_file_atomic(dir, base, transmute([]u8)csv_str, context.temp_allocator)
	if !wok {
		show_toast(st, "Could not save CSV export", "Check destination folder permissions.", .Warning)
		return false
	}
	show_toast(st, fmt.tprintf("Exported %d roles to CSV", len(st.roles)), os.base(final_path), .Success)
	return true
}

app_state_import_csv_from_path :: proc(st: ^App_State, source_path: string) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	raw, rok := sys.read_regular_file_bounded(source_path, wa_sync.MAX_CSV_IMPORT_BYTES, context.allocator)
	if !rok {
		show_toast(st, "Could not read CSV file", "Check that it is a regular file under 16 MiB.", .Warning)
		return false
	}
	defer delete(raw, context.allocator)

	entries, parse_skipped, err_msg, pok_csv := wa_sync.parse_csv_roles(string(raw), context.allocator)
	defer {
		for i in 0 ..< len(entries) { model.destroy_csv_role_import(&entries[i], context.allocator) }
		delete(entries, context.allocator)
		if len(err_msg) > 0 { delete(err_msg, context.allocator) }
	}
	if !pok_csv {
		show_toast(st, "CSV import failed", err_msg, .Warning)
		return false
	}
	imported, dup_skipped, berr := store.import_csv_roles_batch(st.db_store, prof.id, entries)
	if !db.error_ok(berr) {
		show_toast(st, "Could not save imported CSV roles", "", .Warning)
		return false
	}
	app_state_reload_roles(st)
	total_skipped := parse_skipped + dup_skipped
	show_toast(st, fmt.tprintf("Imported %d roles from CSV", imported), fmt.tprintf("%d skipped/duplicate · AI learning OFF", total_skipped), .Success)
	return true
}

app_state_export_json_to_path :: proc(st: ^App_State, target_path: string) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	dir := os.dir(target_path)
	base := os.base(target_path)
	if len(dir) == 0 || len(base) == 0 {
		show_toast(st, "Invalid JSON export path", "", .Warning)
		return false
	}
	snap, serr := store.export_profile_snapshot(st.db_store, prof.id, context.allocator)
	if !db.error_ok(serr) {
		show_toast(st, "Could not export workspace snapshot", "", .Warning)
		return false
	}
	defer model.destroy_workspace_snapshot(&snap, context.allocator)

	json_str, jok := wa_sync.encode_workspace_json(snap, context.allocator)
	if !jok {
		show_toast(st, "Could not encode workspace JSON", "", .Warning)
		return false
	}
	defer {
		mut_s := json_str
		sec.wipe_string(&mut_s, context.allocator)
	}
	final_path, wok := sys.write_private_file_atomic(dir, base, transmute([]u8)json_str, context.temp_allocator)
	if !wok {
		show_toast(st, "Could not save JSON export", "Check destination folder permissions.", .Warning)
		return false
	}
	show_toast(st, fmt.tprintf("Exported workspace (%d roles)", len(snap.roles)), os.base(final_path), .Success)
	return true
}

app_state_import_json_from_path :: proc(st: ^App_State, source_path: string) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	raw, rok := sys.read_regular_file_bounded(source_path, wa_sync.MAX_JSON_IMPORT_BYTES, context.allocator)
	if !rok {
		show_toast(st, "Could not read JSON file", "Check that it is a regular file under 32 MiB.", .Warning)
		return false
	}
	defer delete(raw, context.allocator)

	snap, derr, dok := wa_sync.decode_workspace_json(string(raw), context.allocator)
	defer {
		model.destroy_workspace_snapshot(&snap, context.allocator)
		if len(derr) > 0 { delete(derr, context.allocator) }
	}
	if !dok {
		show_toast(st, "JSON import rejected", derr, .Warning)
		return false
	}
	has_vault := false
	for r in snap.roles {
		if len(r.vault_items) > 0 {
			has_vault = true
			break
		}
	}
	if has_vault && !store.is_encrypted(st.db_store) && (st.db_store.db_path != ":memory:" || (st.secrets.get != nil && st.secrets.set != nil)) {
		eok, emsg := app_state_ensure_db_encryption(st)
		if !eok {
			show_toast(st, "Encryption key required for Offer Vault import", emsg, .Warning)
			return false
		}
	}
	imported, skipped, ierr := store.import_profile_snapshot(st.db_store, prof.id, snap, preserve_ai_learn = false)
	if !db.error_ok(ierr) {
		show_toast(st, "Could not save imported workspace JSON", "", .Warning)
		return false
	}
	app_state_reload_profiles(st)
	show_toast(st, fmt.tprintf("Imported %d roles from JSON", imported), fmt.tprintf("%d skipped/duplicate · AI learning OFF", skipped), .Success)
	return true
}

app_state_backup_now :: proc(st: ^App_State) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	defer sec.wipe_string(&st.settings_backup_passphrase_draft, st.allocator)

	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	draft_dir := strings.trim_space(st.settings_backup_dir_draft)
	saved_dir := strings.trim_space(st.settings.backup_dir)
	dir_src := draft_dir if (st.settings_modal_open || len(saved_dir) == 0) else saved_dir
	if len(dir_src) == 0 {
		show_toast(st, "Choose a backup folder first", "Set your local backup folder in Private & Local.", .Warning)
		return false
	}
	dir_raw := strings.clone(dir_src, context.temp_allocator)
	pass := st.settings_backup_passphrase_draft
	if len(pass) == 0 && !store.is_encrypted(st.db_store) {
		_, _ = app_state_ensure_db_encryption(st)
	}
	cipher := st.db_store.cipher
	if (cipher == nil || !cipher.initialized) && len(pass) == 0 {
		show_toast(st, "Encryption key required for backup", "Unlock System Keychain or enter a backup passphrase.", .Warning)
		return false
	}

	snap, serr := store.export_profile_snapshot(st.db_store, prof.id, context.allocator)
	if !db.error_ok(serr) {
		show_toast(st, "Could not prepare workspace snapshot", "", .Warning)
		return false
	}
	defer model.destroy_workspace_snapshot(&snap, context.allocator)

	iso_ts, slug_ts := utc_timestamp_tags(context.temp_allocator)
	written_path, err_msg, ok := wa_sync.write_encrypted_backup_to_folder(
		dir_raw,
		prof.slug,
		slug_ts,
		snap,
		cipher,
		pass,
		context.allocator,
	)
	defer {
		if len(written_path) > 0 { delete(written_path, context.allocator) }
		if len(err_msg) > 0 { delete(err_msg, context.allocator) }
	}
	if !ok {
		show_toast(st, "Encrypted backup failed", err_msg, .Warning)
		return false
	}
	canonical_dir := os.dir(written_path)
	set_owned_str(&st.settings.backup_dir, canonical_dir, st.allocator)
	set_owned_str(&st.settings_backup_dir_draft, canonical_dir, st.allocator)
	set_owned_str(&st.settings.last_backup_at, iso_ts, st.allocator)
	app_state_persist_settings(st)
	show_toast(st, "Encrypted backup saved", os.base(written_path), .Success)
	return true
}

app_state_restore_backup_from_path :: proc(st: ^App_State, source_path: string) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	wipe_pass := true
	defer if wipe_pass {
		sec.wipe_string(&st.settings_backup_passphrase_draft, st.allocator)
	}

	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	raw, rok := sys.read_regular_file_bounded(source_path, wa_sync.WABAK_MAX_BYTES, context.allocator)
	if !rok {
		show_toast(st, "Could not read backup file", "Verify it is a regular .wabak file under 32 MiB.", .Warning)
		return false
	}
	defer delete(raw, context.allocator)

	mode, mok := wa_sync.backup_bundle_key_mode(raw)
	if !mok {
		show_toast(st, "Not a valid .wabak backup file", "", .Warning)
		return false
	}
	if mode == .Passphrase_Argon2id && len(st.settings_backup_passphrase_draft) == 0 {
		wipe_pass = false
		set_owned_str(&st.pending_restore_backup_path, source_path, st.allocator)
		st.settings_modal_open = true
		st.ask_drawer_open = false
		st.shortcuts_modal_open = false
		set_owned_str(&st.settings_backup_dir_draft, st.settings.backup_dir, st.allocator)
		app_state_refresh_saved_key_status(st)
		show_toast(st, "Passphrase required to restore backup", "Enter the backup passphrase and click Complete passphrase restore.", .Info)
		return false
	}
	if mode == .Keychain_Master && !store.is_encrypted(st.db_store) {
		eok, emsg := app_state_ensure_db_encryption(st)
		if !eok {
			show_toast(st, "Encryption key required to restore backup", emsg, .Warning)
			return false
		}
	}

	snap, oerr, omsg := wa_sync.open_backup_bundle(raw, st.db_store.cipher, st.settings_backup_passphrase_draft, context.allocator)
	defer {
		model.destroy_workspace_snapshot(&snap, context.allocator)
		if len(omsg) > 0 { delete(omsg, context.allocator) }
	}
	if oerr != .None {
		show_toast(st, "Could not decrypt backup", omsg, .Warning)
		return false
	}
	set_owned_str(&st.pending_restore_backup_path, "", st.allocator)

	if !store.is_encrypted(st.db_store) && (st.db_store.db_path != ":memory:" || (st.secrets.get != nil && st.secrets.set != nil)) {
		eok, emsg := app_state_ensure_db_encryption(st)
		if !eok {
			show_toast(st, "Encryption key required to restore backup", emsg, .Warning)
			return false
		}
	}

	imported, skipped, ierr := store.import_profile_snapshot(st.db_store, prof.id, snap, preserve_ai_learn = true)
	if !db.error_ok(ierr) {
		show_toast(st, "Could not restore decrypted backup", "", .Warning)
		return false
	}
	app_state_reload_profiles(st)
	show_toast(st, fmt.tprintf("Restored %d roles from encrypted backup", imported), fmt.tprintf("%d already present", skipped), .Success)
	return true
}

restore_preview_clear :: proc(rp: ^Restore_Preview, alloc: mem.Allocator) {
	if rp == nil {
		return
	}
	if len(rp.source_path) > 0 {
		delete(rp.source_path, alloc)
		rp.source_path = ""
	}
	model.destroy_workspace_snapshot(&rp.snapshot, alloc)
	rp^ = {}
}

app_state_cancel_staged_restore :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	restore_preview_clear(&st.pending_restore_preview, st.allocator)
	set_owned_str(&st.pending_restore_backup_path, "", st.allocator)
	sec.wipe_string(&st.settings_backup_passphrase_draft, st.allocator)
}

app_state_stage_restore_preview :: proc(st: ^App_State, source_path: string) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	restore_preview_clear(&st.pending_restore_preview, st.allocator)

	wipe_pass := true
	defer if wipe_pass {
		sec.wipe_string(&st.settings_backup_passphrase_draft, st.allocator)
	}

	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	raw, rok := sys.read_regular_file_bounded(source_path, wa_sync.WABAK_MAX_BYTES, context.allocator)
	if !rok {
		show_toast(st, "Could not read backup file", "Verify it is a regular .wabak file under 32 MiB.", .Warning)
		return false
	}
	defer delete(raw, context.allocator)

	mode, mok := wa_sync.backup_bundle_key_mode(raw)
	if !mok {
		show_toast(st, "Not a valid .wabak backup file", "", .Warning)
		return false
	}
	if mode == .Passphrase_Argon2id && len(st.settings_backup_passphrase_draft) == 0 {
		wipe_pass = false
		set_owned_str(&st.pending_restore_backup_path, source_path, st.allocator)
		st.settings_modal_open = true
		st.ask_drawer_open = false
		st.shortcuts_modal_open = false
		set_owned_str(&st.settings_backup_dir_draft, st.settings.backup_dir, st.allocator)
		app_state_refresh_saved_key_status(st)
		show_toast(st, "Passphrase required to restore backup", "Enter the backup passphrase and click Complete passphrase restore.", .Info)
		return false
	}

	tmp_cipher: sec.Cipher
	has_tmp_cipher := false
	defer if has_tmp_cipher {
		sec.cipher_destroy(&tmp_cipher)
	}
	eff_cipher: ^sec.Cipher = st.db_store.cipher
	if mode == .Keychain_Master && eff_cipher == nil {
		if st.secrets.get == nil {
			show_toast(st, "Encryption key required to preview backup", "System Keychain backend unavailable", .Warning)
			return false
		}
		if sec.cipher_init_existing(&tmp_cipher, st.secrets) != .None {
			show_toast(st, "Encryption key required to preview backup", "Unlock System Keychain to preview this backup.", .Warning)
			return false
		}
		has_tmp_cipher = true
		eff_cipher = &tmp_cipher
	}

	snap, oerr, omsg := wa_sync.open_backup_bundle(raw, eff_cipher, st.settings_backup_passphrase_draft, st.allocator)
	defer if len(omsg) > 0 { delete(omsg, st.allocator) }
	if oerr != .None {
		model.destroy_workspace_snapshot(&snap, st.allocator)
		if mode == .Passphrase_Argon2id {
			set_owned_str(&st.pending_restore_backup_path, source_path, st.allocator)
		}
		show_toast(st, "Could not decrypt backup", omsg, .Warning)
		return false
	}
	set_owned_str(&st.pending_restore_backup_path, "", st.allocator)

	seen_urls := make(map[string]bool, len(snap.roles), context.temp_allocator)
	seen_ct := make(map[string]bool, len(snap.roles), context.temp_allocator)
	roles_add := 0
	roles_keep := 0
	notes_cnt := 0
	offers_cnt := 0
	vault_cnt := 0
	for entry in snap.roles {
		r := entry.role
		company := strings.trim_space(r.company)
		title := strings.trim_space(r.title)
		if len(company) == 0 || len(title) == 0 {
			roles_keep += 1
			continue
		}
		canon := model.canonicalize_job_url(r.apply_url, context.temp_allocator)
		ct_key := fmt.tprintf("%s|%s", strings.to_lower(company, context.temp_allocator), strings.to_lower(title, context.temp_allocator))
		dup := (len(canon) > 0 && seen_urls[canon]) || seen_ct[ct_key]
		if !dup {
			if _, is_dup, derr := store.find_duplicate_role_id(st.db_store, prof.id, company, title, canon); db.error_ok(derr) && is_dup {
				dup = true
			}
		}
		if dup {
			roles_keep += 1
		} else {
			roles_add += 1
			if len(canon) > 0 { seen_urls[canon] = true }
			seen_ct[ct_key] = true
			notes_cnt += len(entry.notes)
			if entry.has_offer { offers_cnt += 1 }
			vault_cnt += len(entry.vault_items)
		}
	}

	st.pending_restore_preview = Restore_Preview{
		active            = true,
		target_profile_id = prof.id,
		source_path       = strings.clone(source_path, st.allocator),
		roles_to_add      = roles_add,
		roles_existing    = roles_keep,
		notes_count       = notes_cnt,
		offers_count      = offers_cnt,
		vault_count       = vault_cnt,
		has_resume        = len(snap.resumes) > 0,
		snapshot          = snap,
	}
	st.settings_modal_open = true
	st.ask_drawer_open = false
	st.shortcuts_modal_open = false
	set_owned_str(&st.settings_backup_dir_draft, st.settings.backup_dir, st.allocator)
	app_state_refresh_saved_key_status(st)
	return true
}

app_state_confirm_staged_restore :: proc(st: ^App_State) -> bool {
	if st == nil || st.db_store == nil || !st.pending_restore_preview.active {
		return false
	}
	prof, pok := active_profile(st)
	if !pok || prof.id != st.pending_restore_preview.target_profile_id {
		app_state_cancel_staged_restore(st)
		show_toast(st, "Restore cancelled", "Active workspace changed before confirmation.", .Warning)
		return false
	}
	if !store.is_encrypted(st.db_store) && (st.db_store.db_path != ":memory:" || (st.secrets.get != nil && st.secrets.set != nil)) {
		eok, emsg := app_state_ensure_db_encryption(st)
		if !eok {
			show_toast(st, "Encryption key required to restore backup", emsg, .Warning)
			return false
		}
	}
	imported, skipped, ierr := store.import_profile_snapshot(
		st.db_store,
		prof.id,
		st.pending_restore_preview.snapshot,
		preserve_ai_learn = true,
	)
	app_state_cancel_staged_restore(st)
	if !db.error_ok(ierr) {
		show_toast(st, "Could not restore decrypted backup", "", .Warning)
		return false
	}
	app_state_reload_profiles(st)
	show_toast(st, fmt.tprintf("Restored %d roles from encrypted backup", imported), fmt.tprintf("%d already present", skipped), .Success)
	return true
}

app_state_poll_hunt :: proc(st: ^App_State, fc: ^ui.Frame_Ctx) {
	if st == nil || st.db_store == nil {
		return
	}
	prof, pok := active_profile(st)
	changed := false

	if pok {
		streamed := make([dynamic]model.Role, 0, 8, context.temp_allocator)
		if scnt := hunt.runner_poll_streamed_roles(&st.hunt_runner, &streamed, prof.id, context.temp_allocator); scnt > 0 {
			saved_any := false
			for sr in streamed {
				if blk, _ := model.role_matches_blocklist(sr.company, sr.title, sr.apply_url, st.blocklist_rules[:]); blk {
					continue
				}
				if _, inserted, uerr := store.upsert_discovered_role(st.db_store, prof.id, sr); db.error_ok(uerr) && inserted {
					st.hunt_streamed_saved_count += 1
					saved_any = true
				}
			}
			if saved_any {
				app_state_reload_roles(st)
				changed = true
			}
		}
	}

	if batch, ok := hunt.runner_poll_hunt(&st.hunt_runner); ok {
		defer hunt.destroy_hunt_batch_result(&batch, st.allocator)
		if pok && batch.profile_id == prof.id {
			src_updates := make([]store.Source_Status_Update, len(batch.source_outcomes), context.temp_allocator)
			for so, i in batch.source_outcomes {
				src_updates[i] = store.Source_Status_Update{
					source_id     = so.source_id,
					last_error    = so.err_msg,
					posting_count = so.posting_count,
				}
			}
			new_roles, new_sources, berr := store.apply_hunt_batch(
				st.db_store,
				prof.id,
				src_updates,
				batch.discovered_sources,
				batch.roles,
			)
			total_new_roles := new_roles + st.hunt_streamed_saved_count
			st.hunt_streamed_saved_count = 0
			set_owned_str(&st.hunt_active_target_label, "", st.allocator)
			app_state_reload_roles(st)
			if batch.schedule_id > 0 && batch.schedule_id == st.running_schedule_id {
				sched, sfound, _ := store.get_schedule(st.db_store, prof.id, batch.schedule_id, context.temp_allocator)
				if sfound && sched.include_stale_audit && db.error_ok(berr) && len(st.roles) > 0 {
					st.pending_schedule_audit_id = batch.schedule_id
					st.pending_schedule_new_roles = total_new_roles
					st.pending_schedule_new_srcs = new_sources
					st.pending_schedule_checked = batch.checked_count
					opts := hunt.Fetch_Options{
						transport         = st.ai_transport,
						dns_resolver      = st.ai_session.dns_resolver,
						dns_resolver_user = st.ai_session.dns_resolver_user,
					}
					if !hunt.runner_start_stale_audit(&st.hunt_runner, prof.id, st.roles[:], opts) {
						finish_scheduled_run(st, prof.id, batch.schedule_id, batch.checked_count, total_new_roles, new_sources, 0, berr)
					}
				} else {
					finish_scheduled_run(st, prof.id, batch.schedule_id, batch.checked_count, total_new_roles, new_sources, 0, berr)
				}
			} else if !db.error_ok(berr) {
				show_toast(st, "Could not save discovered roles", "", .Warning)
			} else if total_new_roles > 0 {
				sub := fmt.tprintf("Discovered %d new %s", new_sources, "source" if new_sources == 1 else "sources") if new_sources > 0 else ""
				show_toast(st, fmt.tprintf("Found %d new %s", total_new_roles, "role" if total_new_roles == 1 else "roles"), sub, .Success)
			} else {
				show_toast(st, fmt.tprintf("Checked %d %s - no new roles", batch.checked_count, "source" if batch.checked_count == 1 else "sources"), "", .Info)
			}
			changed = true
		}
	}

	if outcome, ok := hunt.runner_poll_jd(&st.hunt_runner); ok {
		defer hunt.destroy_jd_fetch_outcome(&outcome, st.allocator)
		if pok && outcome.profile_id == prof.id {
			if outcome.ok {
				if jerr := store.apply_jd_refresh_batch(
					st.db_store,
					prof.id,
					outcome.role_id,
					outcome.jd.mandate,
					outcome.jd.responsibilities,
					outcome.jd.requirements,
					outcome.jd.benefits,
					outcome.discovered_sources,
				); db.error_ok(jerr) {
					app_state_reload_roles(st)
					show_toast(st, "Job description refreshed", "", .Success)
				} else {
					show_toast(st, "Could not save refreshed job description", "", .Warning)
				}
			} else {
				show_toast(st, "Could not refresh job description", outcome.err_msg, .Warning)
			}
			changed = true
		}
	}

	if outcome, ok := hunt.runner_poll_prep_research(&st.hunt_runner); ok {
		defer hunt.destroy_prep_research_outcome(&outcome, st.allocator)
		if pok && outcome.profile_id == prof.id {
			inserted, uerr := store.upsert_generated_prep_items(st.db_store, prof.id, outcome.role_id, outcome.items)
			if db.error_ok(uerr) {
				if outcome.role_id == st.selected_role_id {
					app_state_reload_selected_role_details(st)
				}
				if inserted > 0 {
					sub := "Offline JD & gap analysis" if outcome.used_offline_fallback else "Includes public company interview signals"
					show_toast(st, fmt.tprintf("Added %d new interview prep %s", inserted, "item" if inserted == 1 else "items"), sub, .Success)
				} else {
					show_toast(st, "Interview prep is already up to date", "", .Info)
				}
			} else {
				show_toast(st, "Could not save generated interview prep", "", .Warning)
			}
			changed = true
		}
	}

	if outcome, ok := hunt.runner_poll_stale_audit(&st.hunt_runner); ok {
		defer hunt.destroy_stale_audit_outcome(&outcome, st.allocator)
		if pok && outcome.profile_id == prof.id {
			uerr := store.update_roles_stale_status(st.db_store, prof.id, outcome.updates)
			if db.error_ok(uerr) {
				app_state_reload_roles(st)
			}
			if st.pending_schedule_audit_id > 0 {
				sid := st.pending_schedule_audit_id
				nr := st.pending_schedule_new_roles
				ns := st.pending_schedule_new_srcs
				ck := st.pending_schedule_checked
				st.pending_schedule_audit_id = 0
				finish_scheduled_run(st, prof.id, sid, ck, nr, ns, outcome.stale_count, uerr)
			} else if db.error_ok(uerr) {
				if outcome.checked_count == 0 && outcome.manual_check_count > 0 {
					show_toast(st, "Verification gates blocked automatic checks", fmt.tprintf("%d %s require manual review in browser.", outcome.manual_check_count, "link" if outcome.manual_check_count == 1 else "links"), .Warning)
				} else if outcome.checked_count == 0 {
					show_toast(st, "Could not verify links (offline or blocked)", "Try again when connected to the network.", .Warning)
				} else if outcome.stale_count > 0 {
					title_s := fmt.tprintf("Checked %d links - %d closed/stale (%d manual check)", outcome.checked_count, outcome.stale_count, outcome.manual_check_count) if outcome.manual_check_count > 0 else fmt.tprintf("Checked %d links - %d closed/stale", outcome.checked_count, outcome.stale_count)
					show_toast(st, title_s, "Review and archive safely in Insights", .Warning)
				} else if outcome.manual_check_count > 0 {
					show_toast(st, fmt.tprintf("Checked %d links - %d need manual check", outcome.checked_count, outcome.manual_check_count), "Open flagged sites in browser to verify.", .Info)
				} else {
					show_toast(st, fmt.tprintf("Checked %d links - all active", outcome.checked_count), "", .Success)
				}
			} else {
				show_toast(st, "Could not save stale-link audit results", "", .Warning)
			}
			changed = true
		}
	}

	if outcome, ok := hunt.runner_poll_import_url(&st.hunt_runner); ok {
		defer hunt.destroy_url_import_outcome(&outcome, st.allocator)
		if pok && outcome.profile_id == prof.id && st.add_role_modal_open && st.add_role_fetch_gen == st.add_role_modal_gen {
			if outcome.role.captcha_detected {
				st.add_role_fetch_error = true
				set_owned_str(&st.add_role_fetch_status, "This site showed a verification gate; enter fields manually below.", st.allocator)
			} else if outcome.role.is_closed {
				st.add_role_fetch_error = true
				set_owned_str(&st.add_role_fetch_status, "This posting appears closed; confirm on the company site or enter details manually.", st.allocator)
			} else if outcome.role.needs_browser {
				st.add_role_fetch_error = true
				set_owned_str(&st.add_role_fetch_status, "This page requires a browser to load; enter fields manually below.", st.allocator)
			} else if outcome.ok {
				if len(outcome.role.company) > 0 { set_owned_str(&st.add_role_company_draft, outcome.role.company, st.allocator) }
				if len(outcome.role.title) > 0 { set_owned_str(&st.add_role_title_draft, outcome.role.title, st.allocator) }
				if len(outcome.role.comp_display) > 0 { set_owned_str(&st.add_role_comp_draft, outcome.role.comp_display, st.allocator) }
				if len(outcome.role.location) > 0 { set_owned_str(&st.add_role_location_draft, outcome.role.location, st.allocator) }
				if outcome.role.work_mode == .Hybrid { st.add_role_work_mode_idx = 1 } else if outcome.role.work_mode == .Onsite { st.add_role_work_mode_idx = 2 } else { st.add_role_work_mode_idx = 0 }
				jd_parts := make([dynamic]string, 0, 4, context.temp_allocator)
				if len(outcome.role.full_jd_mandate) > 0 { append(&jd_parts, outcome.role.full_jd_mandate) }
				if len(outcome.role.full_jd_responsibilities) > 0 { append(&jd_parts, outcome.role.full_jd_responsibilities) }
				if len(outcome.role.full_jd_requirements) > 0 { append(&jd_parts, outcome.role.full_jd_requirements) }
				if len(outcome.role.full_jd_benefits) > 0 { append(&jd_parts, outcome.role.full_jd_benefits) }
				if len(jd_parts) > 0 {
					set_owned_str(&st.add_role_jd_draft, strings.join(jd_parts[:], "\n\n", context.temp_allocator), st.allocator)
				}
				if len(strings.trim_space(outcome.role.hybrid_warnings)) > 0 {
					st.add_role_fetch_error = false
					set_owned_str(&st.add_role_fetch_status, fmt.tprintf("Prefilled from URL — check work-mode wording (%s).", outcome.role.hybrid_warnings), st.allocator)
				} else {
					st.add_role_fetch_error = false
					set_owned_str(&st.add_role_fetch_status, "Prefilled from URL. Review fields and click Save Role.", st.allocator)
				}
			} else {
				st.add_role_fetch_error = true
				msg := outcome.err_msg if len(outcome.err_msg) > 0 else "Could not extract details from URL. You can enter them manually below."
				set_owned_str(&st.add_role_fetch_status, msg, st.allocator)
			}
			changed = true
		}
	}

	if (changed || hunt.runner_status(&st.hunt_runner) != .Idle) && fc != nil && fc.sctx.widgets != nil {
		scene.widget_request_frame_at(&fc.sctx, 1)
	}
}

@(private="file")
finish_scheduled_run :: proc(
	st: ^App_State,
	profile_id: i64,
	schedule_id: i64,
	checked: int,
	new_roles: int,
	new_sources: int,
	stale_flagged: int,
	err: db.Error,
) {
	now_unix := time.to_unix_seconds(time.now())
	started := st.running_schedule_started_at if st.running_schedule_started_at > 0 else now_unix
	st.running_schedule_id = 0
	st.running_schedule_started_at = 0
	st.pending_schedule_audit_id = 0

	sched, found, _ := store.get_schedule(st.db_store, profile_id, schedule_id, context.temp_allocator)
	next_ts := hunt.compute_next_run_unix(sched, now_unix) if found else (now_unix + 86400)
	status_str := "ok" if db.error_ok(err) else "error"
	summary := fmt.tprintf("Checked %d sources, %d new roles, %d stale flagged", checked, new_roles, stale_flagged)
	_, _ = store.record_schedule_run(st.db_store, profile_id, model.Schedule_Run{
		schedule_id     = schedule_id,
		started_at      = started,
		finished_at     = now_unix,
		status          = status_str,
		sources_checked = checked,
		new_roles       = new_roles,
		new_sources     = new_sources,
		stale_flagged   = stale_flagged,
		summary         = summary,
	}, next_ts)
	app_state_reload_schedules(st)
	if db.error_ok(err) {
		show_toast(st, fmt.tprintf("Scheduled hunt found %d new %s", new_roles, "role" if new_roles == 1 else "roles"), summary, .Success if new_roles > 0 else .Info)
	} else {
		show_toast(st, "Scheduled hunt finished with an error", "", .Warning)
	}
}

app_state_run_schedule_now :: proc(st: ^App_State, schedule_id: i64) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	if hunt.runner_status(&st.hunt_runner) != .Idle {
		return false
	}
	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	sched, found, gerr := store.get_schedule(st.db_store, prof.id, schedule_id, context.temp_allocator)
	if !db.error_ok(gerr) || !found {
		return false
	}
	queries := hunt.parse_custom_queries(sched.custom_queries, context.temp_allocator)
	existing_urls := make([dynamic]string, 0, len(st.roles), context.temp_allocator)
	existing_keys := make([dynamic]string, 0, len(st.roles), context.temp_allocator)
	for r in st.roles {
		if len(r.apply_url) > 0 {
			append(&existing_urls, r.apply_url)
		}
		append(&existing_keys, fmt.tprintf("%s|%s", r.company, r.title))
	}
	sup_urls, sup_keys, _ := store.list_active_suppressed_memory(st.db_store, prof.id, context.temp_allocator)
	resume_txt := effective_resume_scoring_text(st)
	eff_target := effective_profile_target_role(prof^)
	taste := st.profile_taste if st.has_profile_taste else model.Profile_Taste{
		profile_id          = prof.id,
		target_titles       = eff_target,
		preferred_work_mode = .Remote,
	}
	opts := hunt.Fetch_Options{
		transport         = st.ai_transport,
		dns_resolver      = st.ai_session.dns_resolver,
		dns_resolver_user = st.ai_session.dns_resolver_user,
	}
	if hunt.runner_start_hunt(
		&st.hunt_runner,
		prof.id,
		eff_target,
		resume_txt,
		taste,
		st.job_sources[:],
		existing_urls[:],
		existing_keys[:],
		opts,
		queries,
		sched.id,
		st.blocklist_rules[:],
		sup_urls,
		sup_keys,
	) {
		st.hunt_streamed_saved_count = 0
		set_owned_str(&st.hunt_active_target_label, sched.name, st.allocator)
		st.running_schedule_id = sched.id
		st.running_schedule_started_at = time.to_unix_seconds(time.now())
		return true
	}
	return false
}

@(private="package")
next_schedule_wake_ns :: proc(schedules: []model.Hunt_Schedule, now_unix: i64, now_ns: i64) -> (wake_ns: i64, has_due: bool) {
	has_min := false
	min_next: i64 = 0
	for sc in schedules {
		if !sc.enabled || sc.next_run_at <= 0 {
			continue
		}
		if !has_min || sc.next_run_at < min_next {
			min_next = sc.next_run_at
			has_min = true
		}
	}
	if !has_min {
		return 0, false
	}
	if min_next <= now_unix {
		return now_ns, true
	}
	delta_s: i64
	if now_unix >= 0 {
		delta_s = min(min_next - now_unix, i64(3600))
	} else if min_next < now_unix + 3600 {
		delta_s = min_next - now_unix
	} else {
		delta_s = 3600
	}
	offset_ns := delta_s * 1_000_000_000
	if now_ns > max(i64) - offset_ns {
		return max(i64), false
	}
	return now_ns + offset_ns, false
}

app_state_tick_schedules :: proc(st: ^App_State, fc: ^ui.Frame_Ctx) {
	if st == nil || st.db_store == nil || len(st.schedules) == 0 {
		return
	}
	if hunt.runner_status(&st.hunt_runner) != .Idle {
		return
	}
	now_ns := fc.sctx.now_ns if (fc != nil && fc.sctx.now_ns > 0) else time.now()._nsec
	now_unix := time.to_unix_seconds(time.now())
	wake_ns, has_due := next_schedule_wake_ns(st.schedules[:], now_unix, now_ns)
	if has_due {
		if st.schedules_checked_once && now_ns >= st.last_schedule_tick_ns && now_ns - st.last_schedule_tick_ns < 15_000_000_000 {
			if fc != nil && fc.sctx.widgets != nil {
				scene.widget_request_frame_at(&fc.sctx, st.last_schedule_tick_ns + 15_000_000_000)
			}
			return
		}
		st.schedules_checked_once = true
		st.last_schedule_tick_ns = now_ns
		for sc in st.schedules {
			if hunt.is_schedule_due(sc, now_unix) {
				if app_state_run_schedule_now(st, sc.id) {
					return
				}
			}
		}
		if fc != nil && fc.sctx.widgets != nil {
			scene.widget_request_frame_at(&fc.sctx, now_ns + 15_000_000_000)
		}
		return
	}
	if wake_ns > 0 && fc != nil && fc.sctx.widgets != nil {
		scene.widget_request_frame_at(&fc.sctx, wake_ns)
	}
}

app_state_export_schedule_for_device :: proc(st: ^App_State, schedule_id: i64) -> bool {
	if st == nil || st.db_store == nil {
		return false
	}
	if st.db_store.db_path == ":memory:" || len(st.db_store.db_path) == 0 {
		show_toast(st, "Background schedule export requires a saved database file", "Open a non-demo workspace first.", .Warning)
		return false
	}
	prof, pok := active_profile(st)
	if !pok {
		return false
	}
	sched, found, gerr := store.get_schedule(st.db_store, prof.id, schedule_id, context.temp_allocator)
	if !db.error_ok(gerr) || !found {
		return false
	}
	data_dir := app_state_voice_data_dir(st, context.temp_allocator)
	if len(data_dir) == 0 {
		show_toast(st, "Could not resolve private data directory for schedule export", "", .Warning)
		return false
	}
	out_dir, jerr := os.join_path([]string{data_dir, "schedules"}, context.temp_allocator)
	if jerr != nil {
		return false
	}
	bin_path := os.args[0] if len(os.args) > 0 else "/opt/working-avocado/working-avocado"
	paths, ok := sys.export_os_schedule_artifacts(out_dir, bin_path, st.db_store.db_path, prof.slug, sched, sys.detect_host_scheduler_kind(), context.allocator)
	defer sys.destroy_exported_paths(paths)
	if !ok || len(paths) == 0 {
		show_toast(st, "Could not export background schedule config", "", .Warning)
		return false
	}
	show_toast(st, "Exported background schedule for this device", os.base(paths[0]), .Success)
	return true
}

sync_embedded_webview :: proc(st: ^App_State, fc: ^ui.Frame_Ctx) {
	if st == nil || fc == nil {
		return
	}
	if st.webview.set_visible == nil {
		st.webview_visible = false
		return
	}

	overlay_blocking := has_open_overlay(st, fc) || st.ask_drawer_anim_p > 0.01 || st.toast_visible
	role, has_role := selected_role(st)
	has_valid_url := has_role && sys.validate_webview_url(role.apply_url)
	should_show := len(st.profiles) > 0 &&
		st.view == .Workbench &&
		st.detail_tab == .Overview &&
		st.overview_sub == .In_App_Browser &&
		has_valid_url &&
		!overlay_blocking

	if !should_show {
		st.webview.set_visible(st.webview.user, false)
		st.webview_visible = false
		if !has_valid_url {
			set_owned_str(&st.webview_last_url, "", st.allocator)
			set_owned_str(&st.webview_state.current_url, "", st.allocator)
		}
		return
	}

	vp_id := ui.scoped_id("in-app-browser-viewport") | scene.WIDGET_ID_EXPLICIT_BIT
	scroll_id := ui.scoped_id("detail-sheet-scroll-zone") | scene.WIDGET_ID_EXPLICIT_BIT
	vp_rect := scene.widget_last_rect(&fc.sctx, vp_id)
	scroll_rect := scene.widget_last_rect(&fc.sctx, scroll_id)

	if vp_rect.w <= 0 || vp_rect.h <= 0 {
		if fc.sctx.widgets != nil {
			scene.widget_request_frame_at(&fc.sctx, 1)
		}
		st.webview.set_visible(st.webview.user, false)
		st.webview_visible = false
		return
	}

	x0 := vp_rect.x
	y0 := vp_rect.y
	x1 := vp_rect.x + vp_rect.w
	y1 := vp_rect.y + vp_rect.h

	if scroll_rect.w > 0 && scroll_rect.h > 0 {
		x0 = max(x0, scroll_rect.x)
		y0 = max(y0, scroll_rect.y)
		x1 = min(x1, scroll_rect.x + scroll_rect.w)
		y1 = min(y1, scroll_rect.y + scroll_rect.h)
		st.webview_clip_rect = sys.WebView_Rect{x = scroll_rect.x, y = scroll_rect.y, w = scroll_rect.w, h = scroll_rect.h}
	}

	clipped := sys.WebView_Rect{
		x = x0,
		y = y0,
		w = max(f32(0), x1 - x0),
		h = max(f32(0), y1 - y0),
	}

	if clipped.w < 80 || clipped.h < 80 {
		was_visible := st.webview_visible
		st.webview.set_visible(st.webview.user, false)
		st.webview_visible = false
		if was_visible && fc.sctx.widgets != nil {
			scene.widget_request_frame_at(&fc.sctx, 1)
		}
		return
	}

	if !st.webview_visible && fc.sctx.widgets != nil {
		scene.widget_request_frame_at(&fc.sctx, 1)
	}

	if role.apply_url != st.webview_last_url {
		set_owned_str(&st.webview_state.current_url, "", st.allocator)
		if st.webview.navigate != nil && st.webview.navigate(st.webview.user, role.apply_url) {
			set_owned_str(&st.webview_last_url, role.apply_url, st.allocator)
		} else {
			set_owned_str(&st.webview_last_url, "", st.allocator)
		}
	}

	if st.webview.sync_rect != nil {
		st.webview.sync_rect(st.webview.user, clipped)
	}
	st.webview.set_visible(st.webview.user, true)
	st.webview_pane_rect = clipped
	st.webview_visible = true

	if st.webview.poll_state != nil {
		if len(st.webview_state.current_url) > 0 {
			delete(st.webview_state.current_url, st.allocator)
			st.webview_state.current_url = ""
		}
		st.webview_state = st.webview.poll_state(st.webview.user, st.allocator)
	}
}
