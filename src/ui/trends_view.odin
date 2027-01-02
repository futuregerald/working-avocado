package wa_ui

import "core:fmt"
import "core:strings"
import "core:time"
import cav "jatelo:cavendish"
import "jatelo:db"
import "jatelo:render"
import "jatelo:scene"
import "jatelo:ui"
import "../hunt"
import "../model"
import store "../store"

@(private="file")
on_trends_audit_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_start_stale_audit(st)
}

@(private="file")
on_trends_archive_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	app_state_archive_stale_roles(st)
}

@(private="file")
Trends_Open_Role_Ctx :: struct {
	st:      ^App_State,
	role_id: i64,
}

@(private="file")
on_trends_open_role :: proc(user: rawptr) {
	c := cast(^Trends_Open_Role_Ctx)user
	app_state_jump_to_role(c.st, c.role_id, .Workbench, .Overview)
}

@(private="file")
Sched_Action_Ctx :: struct {
	st:          ^App_State,
	schedule_id: i64,
}

@(private="file")
on_sched_name_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.sched_name_draft, val, st.allocator)
}

@(private="file")
on_sched_queries_change :: proc(val: string, user: rawptr) {
	st := cast(^App_State)user
	set_owned_str(&st.sched_queries_draft, val, st.allocator)
}

@(private="file")
on_sched_cadence_seg :: proc(idx: int, user: rawptr) {
	st := cast(^App_State)user
	st.sched_preset_idx = 3
	switch idx {
	case 0: st.sched_cadence_draft = .Daily
	case 1: st.sched_cadence_draft = .Weekdays
	case 2: st.sched_cadence_draft = .Weekly
	case 3: st.sched_cadence_draft = .Interval_Hours
	}
}

@(private="file")
on_sched_preset_weekdays :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.sched_preset_idx = 0
	st.sched_cadence_draft = .Weekdays
	st.sched_hour_draft = 8
	st.sched_minute_draft = 30
}

@(private="file")
on_sched_preset_daily :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.sched_preset_idx = 1
	st.sched_cadence_draft = .Daily
	st.sched_hour_draft = 9
	st.sched_minute_draft = 0
}

@(private="file")
on_sched_preset_6h :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.sched_preset_idx = 2
	st.sched_cadence_draft = .Interval_Hours
	st.sched_interval_draft = 6
}

@(private="file")
on_sched_preset_custom :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.sched_preset_idx = 3
}

@(private="file")
on_sched_stale_sw :: proc(on: bool, user: rawptr) {
	st := cast(^App_State)user
	st.sched_stale_audit_draft = on
}

@(private="file")
on_sched_hour_dec :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.sched_preset_idx = 3
	st.sched_hour_draft = (st.sched_hour_draft + 23) % 24
}

@(private="file")
on_sched_hour_inc :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.sched_preset_idx = 3
	st.sched_hour_draft = (st.sched_hour_draft + 1) % 24
}

@(private="file")
on_sched_min_dec :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.sched_preset_idx = 3
	q := (clamp(st.sched_minute_draft, 0, 59) / 15) * 15
	st.sched_minute_draft = (q + 45) % 60
}

@(private="file")
on_sched_min_inc :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.sched_preset_idx = 3
	q := (clamp(st.sched_minute_draft, 0, 59) / 15) * 15
	st.sched_minute_draft = (q + 15) % 60
}

@(private="file")
on_sched_weekday_dec :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.sched_preset_idx = 3
	st.sched_weekday_draft = (st.sched_weekday_draft + 6) % 7
}

@(private="file")
on_sched_weekday_inc :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.sched_preset_idx = 3
	st.sched_weekday_draft = (st.sched_weekday_draft + 1) % 7
}

@(private="file")
on_sched_interval_dec :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.sched_preset_idx = 3
	switch st.sched_interval_draft {
	case 48: st.sched_interval_draft = 24
	case 24: st.sched_interval_draft = 12
	case 12: st.sched_interval_draft = 6
	case 6:  st.sched_interval_draft = 4
	case:    st.sched_interval_draft = 48
	}
}

@(private="file")
on_sched_interval_inc :: proc(user: rawptr) {
	st := cast(^App_State)user
	st.sched_preset_idx = 3
	switch st.sched_interval_draft {
	case 4:  st.sched_interval_draft = 6
	case 6:  st.sched_interval_draft = 12
	case 12: st.sched_interval_draft = 24
	case 24: st.sched_interval_draft = 48
	case:    st.sched_interval_draft = 4
	}
}

@(private="file")
tz_label_for_offset :: proc(offset_min: int, host_off: int, host_lbl: string) -> string {
	clamped := clamp(offset_min, -720, 840)
	if clamped == clamp(host_off, -720, 840) && len(strings.trim_space(host_lbl)) > 0 {
		return host_lbl
	}
	if clamped == 0 {
		return "UTC"
	}
	sign := "+" if clamped > 0 else "-"
	abs_m := clamped if clamped >= 0 else -clamped
	h := abs_m / 60
	m := abs_m % 60
	if m == 0 {
		return fmt.tprintf("UTC%s%d", sign, h)
	}
	return fmt.tprintf("UTC%s%d:%02d", sign, h, m)
}

@(private="file")
on_sched_create_click :: proc(user: rawptr) {
	st := cast(^App_State)user
	if st == nil || st.db_store == nil { return }
	prof, pok := active_profile(st)
	if !pok { return }
	name := strings.trim_space(st.sched_name_draft)
	if len(name) == 0 { name = "Morning Hunt" }
	now_unix := time.to_unix_seconds(time.now())
	tz_off := clamp(st.sched_tz_offset_min, -720, 840)
	tz_lbl := tz_label_for_offset(tz_off, st.sched_tz_offset_min, st.sched_tz_label)
	sc := model.Hunt_Schedule{
		name                = name,
		cadence             = st.sched_cadence_draft,
		interval_hours      = clamp(st.sched_interval_draft, 1, 168),
		weekday             = clamp(st.sched_weekday_draft, 0, 6),
		run_hour            = clamp(st.sched_hour_draft, 0, 23),
		run_minute          = clamp(st.sched_minute_draft, 0, 59),
		timezone_offset_min = tz_off,
		include_stale_audit = st.sched_stale_audit_draft,
		custom_queries      = strings.trim_space(st.sched_queries_draft),
		enabled             = true,
	}
	sc.next_run_at = hunt.compute_next_run_unix(sc, now_unix)
	if _, err := store.upsert_schedule(st.db_store, prof.id, sc); db.error_ok(err) {
		app_state_reload_schedules(st)
		show_toast(st, "Schedule saved", hunt.format_schedule_local_summary(sc, tz_lbl, context.temp_allocator), .Success)
	} else {
		show_toast(st, "Could not save schedule", "", .Warning)
	}
}

@(private="file")
on_sched_toggle_enabled :: proc(on: bool, user: rawptr) {
	c := cast(^Sched_Action_Ctx)user
	if c == nil || c.st == nil || c.st.db_store == nil { return }
	prof, pok := active_profile(c.st)
	if !pok { return }
	if db.error_ok(store.set_schedule_enabled(c.st.db_store, prof.id, c.schedule_id, on)) {
		app_state_reload_schedules(c.st)
	}
}

@(private="file")
on_sched_run_now :: proc(user: rawptr) {
	c := cast(^Sched_Action_Ctx)user
	if c == nil || c.st == nil { return }
	if app_state_run_schedule_now(c.st, c.schedule_id) {
		show_toast(c.st, "Running scheduled hunt...", "", .Info)
	} else {
		show_toast(c.st, "Hunt runner is busy", "Wait for the current run to finish.", .Info)
	}
}

@(private="file")
on_sched_export :: proc(user: rawptr) {
	c := cast(^Sched_Action_Ctx)user
	if c == nil || c.st == nil { return }
	_ = app_state_export_schedule_for_device(c.st, c.schedule_id)
}

@(private="file")
on_sched_delete :: proc(user: rawptr) {
	c := cast(^Sched_Action_Ctx)user
	if c == nil || c.st == nil || c.st.db_store == nil { return }
	prof, pok := active_profile(c.st)
	if !pok { return }
	saved_sc: model.Hunt_Schedule
	has_saved := false
	for sc in c.st.schedules {
		if sc.id == c.schedule_id {
			saved_sc = model.Hunt_Schedule{
				name                = strings.clone(sc.name, context.temp_allocator),
				cadence             = sc.cadence,
				interval_hours      = sc.interval_hours,
				weekday             = sc.weekday,
				run_hour            = sc.run_hour,
				run_minute          = sc.run_minute,
				timezone_offset_min = sc.timezone_offset_min,
				include_stale_audit = sc.include_stale_audit,
				custom_queries      = strings.clone(sc.custom_queries, context.temp_allocator),
				enabled             = sc.enabled,
				last_run_at         = sc.last_run_at,
				next_run_at         = sc.next_run_at,
				last_status         = strings.clone(sc.last_status, context.temp_allocator),
				last_summary        = strings.clone(sc.last_summary, context.temp_allocator),
			}
			has_saved = true
			break
		}
	}
	if db.error_ok(store.delete_schedule(c.st.db_store, prof.id, c.schedule_id)) {
		app_state_reload_schedules(c.st)
		if has_saved {
			undo_arm_schedule(c.st, prof.id, saved_sc)
		} else {
			show_toast(c.st, "Schedule deleted", "", .Info)
		}
	}
}

friendly_run_status :: proc(raw: string) -> string {
	switch strings.to_lower(strings.trim_space(raw), context.temp_allocator) {
	case "ok", "completed", "success": return "Completed"
	case "error", "failed":            return "Failed"
	case "cancelled", "canceled":      return "Cancelled"
	}
	return raw
}

@(private="file")
schedule_preset_chip :: proc(key, label: string, selected: bool, on_click: ui.Handler) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	ty := th.typography
	r := fc.sctx.renderer
	fnt := cav.resolve_font_bold(r, th.fonts) if selected else cav.resolve_font_semibold(r, th.fonts)
	bg := p.yellow_soft if selected else (p.bg_muted if p.is_dark else p.surface)
	hover_bg := bg if selected else (render.color_tint(p.bg_muted, 0.06) if p.is_dark else p.bg_subtle)
	bdr := (p.yellow if p.is_dark else p.ink) if selected else control_border_color(p.is_dark)
	return ui.pressable(
		ui.text(label, st = ui.Style{font_size = ty.compact_button_label, font_id = fnt, color = p.fg}),
		on_click       = on_click,
		direction      = .Row,
		st             = ui.Style{
			height        = f32(30),
			padding_x     = f32(11),
			align_items   = .Center,
			background    = bg,
			border_radius = f32(9),
			border_width  = f32(1.5),
			border_color  = bdr,
		},
		hover_style    = ui.Style{background = hover_bg},
		a11y_role      = .Button,
		a11y_label     = label,
		key            = key,
		burst_on_click = true,
	)
}

@(private="file")
build_schedules_card :: proc(st: ^App_State) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	fnt_bold := cav.resolve_font_bold(fc.sctx.renderer, th.fonts)

	cad_opts := [4]cav.Segmented_Tab_Option{
		{label = "Daily"},
		{label = "Weekdays"},
		{label = "Weekly"},
		{label = "Interval"},
	}
	cad_idx := 0
	switch st.sched_cadence_draft {
	case .Daily:          cad_idx = 0
	case .Weekdays:       cad_idx = 1
	case .Weekly:         cad_idx = 2
	case .Interval_Hours: cad_idx = 3
	}

	active_sched_cnt := 0
	for sc in st.schedules {
		if sc.enabled { active_sched_cnt += 1 }
	}

	nodes := make([dynamic]ui.Node, 0, len(st.schedules) + len(st.schedule_runs) + 8, context.temp_allocator)
	append(&nodes, ui.row(
		ui.col(
			ui.text("Scheduled Job Searches", st = ui.Style{font_size = 14.0, font_id = fnt_bold, color = p.fg}),
			ui.text("Run recurring multi-channel hunts automatically while open, or export a background schedule for this device.", wrap = true, st = ui.Style{font_size = 12.0, color = p.fg2}),
			st = ui.Style{gap = f32(2), flex = f32(1)},
		),
		cav.pill(cav.Pill_Props{
			label   = fmt.tprintf("%d active", active_sched_cnt),
			tone    = .Green if active_sched_cnt > 0 else .Neutral,
			compact = true,
		}),
		st = ui.Style{gap = f32(8), align_items = .Center},
	))

	win_w := fc.window_size.x if (fc != nil && fc.window_size.x > 0) else f32(1440)
	is_compact := win_w < 1160
	name_input_w: f32 = 148 if is_compact else 200
	queries_input_w: f32 = 200 if is_compact else 280
	tz_off := clamp(st.sched_tz_offset_min, -720, 840)
	tz_lbl := tz_label_for_offset(tz_off, st.sched_tz_offset_min, st.sched_tz_label)

	preset_row := ui.row(
		schedule_preset_chip("sched-preset-weekdays", "Weekdays 8:30 AM", st.sched_preset_idx == 0, ui.call(on_sched_preset_weekdays, st)),
		schedule_preset_chip("sched-preset-daily", "Daily 9:00 AM", st.sched_preset_idx == 1, ui.call(on_sched_preset_daily, st)),
		schedule_preset_chip("sched-preset-6h", "Every 6h", st.sched_preset_idx == 2, ui.call(on_sched_preset_6h, st)),
		schedule_preset_chip("sched-preset-custom", "Custom", st.sched_preset_idx == 3, ui.call(on_sched_preset_custom, st)),
		ui.flex_spacer(),
		ui.text(fmt.tprintf("Local time (%s)", tz_lbl), st = ui.Style{font_size = 11.5, font_id = fnt_bold, color = p.fg2}),
		st = ui.Style{gap = f32(6), align_items = .Center},
	)

	time_items := make([dynamic]ui.Node, 0, 12, context.temp_allocator)
	if st.sched_cadence_draft == .Interval_Hours {
		append(&time_items, ui.row(
			wa_button(cav.Button_Props{
				key        = "sched-interval-dec",
				label      = "−",
				variant    = .Secondary,
				size       = .Compact,
				width      = 30,
				min_width  = 30,
				a11y_label = "Decrease interval hours",
				on_click   = ui.call(on_sched_interval_dec, st),
			}),
			ui.text(fmt.tprintf("Every %dh", clamp(st.sched_interval_draft, 1, 168)), st = ui.Style{font_size = 12.5, font_id = fnt_bold, color = p.fg}),
			wa_button(cav.Button_Props{
				key        = "sched-interval-inc",
				label      = "+",
				variant    = .Secondary,
				size       = .Compact,
				width      = 30,
				min_width  = 30,
				a11y_label = "Increase interval hours",
				on_click   = ui.call(on_sched_interval_inc, st),
			}),
			st = ui.Style{gap = f32(5), align_items = .Center},
		))
	} else {
		if st.sched_cadence_draft == .Weekly {
			append(&time_items, ui.row(
				wa_button(cav.Button_Props{
					key        = "sched-weekday-dec",
					label      = "−",
					variant    = .Secondary,
					size       = .Compact,
					width      = 30,
					min_width  = 30,
					a11y_label = "Previous weekday",
					on_click   = ui.call(on_sched_weekday_dec, st),
				}),
				ui.text(hunt.weekday_short_label(st.sched_weekday_draft), st = ui.Style{font_size = 12.5, font_id = fnt_bold, color = p.fg}),
				wa_button(cav.Button_Props{
					key        = "sched-weekday-inc",
					label      = "+",
					variant    = .Secondary,
					size       = .Compact,
					width      = 30,
					min_width  = 30,
					a11y_label = "Next weekday",
					on_click   = ui.call(on_sched_weekday_inc, st),
				}),
				st = ui.Style{gap = f32(4), align_items = .Center},
			))
		}
		sched_h := clamp(st.sched_hour_draft, 0, 23)
		sched_h12 := sched_h % 12
		if sched_h12 == 0 {
			sched_h12 = 12
		}
		sched_ampm := "PM" if sched_h >= 12 else "AM"
		append(&time_items, ui.row(
			wa_button(cav.Button_Props{
				key        = "sched-hour-dec",
				label      = "−",
				variant    = .Secondary,
				size       = .Compact,
				width      = 30,
				min_width  = 30,
				a11y_label = "Decrease schedule hour",
				on_click   = ui.call(on_sched_hour_dec, st),
			}),
			ui.text(fmt.tprintf("%d %s", sched_h12, sched_ampm), st = ui.Style{font_size = 12.5, font_id = fnt_bold, color = p.fg}),
			wa_button(cav.Button_Props{
				key        = "sched-hour-inc",
				label      = "+",
				variant    = .Secondary,
				size       = .Compact,
				width      = 30,
				min_width  = 30,
				a11y_label = "Increase schedule hour",
				on_click   = ui.call(on_sched_hour_inc, st),
			}),
			st = ui.Style{gap = f32(5), align_items = .Center},
		))
		append(&time_items, scene.spacer(4))
		append(&time_items, ui.row(
			wa_button(cav.Button_Props{
				key        = "sched-min-dec",
				label      = "−",
				variant    = .Secondary,
				size       = .Compact,
				width      = 30,
				min_width  = 30,
				a11y_label = "Decrease schedule minutes",
				on_click   = ui.call(on_sched_min_dec, st),
			}),
			ui.text(fmt.tprintf(":%02d", clamp(st.sched_minute_draft, 0, 59)), st = ui.Style{font_size = 12.5, font_id = fnt_bold, color = p.fg}),
			wa_button(cav.Button_Props{
				key        = "sched-min-inc",
				label      = "+",
				variant    = .Secondary,
				size       = .Compact,
				width      = 30,
				min_width  = 30,
				a11y_label = "Increase schedule minutes",
				on_click   = ui.call(on_sched_min_inc, st),
			}),
			st = ui.Style{gap = f32(5), align_items = .Center},
		))
		append(&time_items, ui.text(tz_lbl, st = ui.Style{font_size = 11.5, color = p.fg_mute}))
	}

	now_unix := time.to_unix_seconds(time.now())
	preview_sched := model.Hunt_Schedule{
		cadence             = st.sched_cadence_draft,
		interval_hours      = clamp(st.sched_interval_draft, 1, 168),
		weekday             = clamp(st.sched_weekday_draft, 0, 6),
		run_hour            = clamp(st.sched_hour_draft, 0, 23),
		run_minute          = clamp(st.sched_minute_draft, 0, 59),
		timezone_offset_min = tz_off,
		enabled             = true,
	}
	preview_next := hunt.compute_next_run_unix(preview_sched, now_unix)
	next_run_txt := hunt.format_next_run_preview(preview_next, now_unix, tz_off, tz_lbl, context.temp_allocator)

	top_creator_items := make([dynamic]ui.Node, 0, 6, context.temp_allocator)
	append(&top_creator_items, ui.col(
		ui.text("Schedule Name", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg2}),
		ui.input(
			st.sched_name_draft,
			on_change   = ui.String_Binding{on_change = on_sched_name_change, user = st},
			placeholder = "e.g. Morning Hunt",
			width       = name_input_w,
			height      = 32,
			key         = "sched-name-input",
			a11y_label  = "Schedule name",
		),
		st = ui.Style{gap = f32(3), align_items = .Start},
	))
	append(&top_creator_items, ui.col(
		ui.text("Cadence", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg2}),
		cav.segmented_tabs(cav.Segmented_Tabs_Props{
			key       = "sched-cadence-seg",
			options   = cad_opts[:],
			active    = cad_idx,
			on_change = ui.Int_Binding{on_change = on_sched_cadence_seg, user = st},
			height    = 32,
			min_tab_w = 66,
		}),
		st = ui.Style{gap = f32(3), align_items = .Start},
	))

	append(&time_items, ui.flex_spacer())
	append(&time_items, ui.text(next_run_txt, st = ui.Style{font_size = 12.0, font_id = fnt_bold, color = p.green_text}))

	creator_rows := make([dynamic]ui.Node, 0, 5, context.temp_allocator)
	append(&creator_rows, preset_row)
	append(&creator_rows, ui.row(..top_creator_items[:], st = ui.Style{gap = f32(8), align_items = .End}))
	append(&creator_rows, ui.row(
		..time_items[:],
		st = ui.Style{gap = f32(8), align_items = .Center},
	))
	append(&creator_rows, ui.row(
		ui.col(
			ui.text("Extra Search Queries (optional)", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg2}),
			ui.input(
				st.sched_queries_draft,
				on_change   = ui.String_Binding{on_change = on_sched_queries_change, user = st},
				placeholder = "Comma-separated terms",
				width       = queries_input_w,
				height      = 32,
				key         = "sched-queries-input",
				a11y_label  = "Extra search queries",
			),
			st = ui.Style{gap = f32(3), align_items = .Start},
		),
		ui.row(
			cav.toggle_switch(cav.Switch_Props{
				key       = "sched-stale-sw",
				on        = st.sched_stale_audit_draft,
				label     = "Include stale-link audit",
				compact   = true,
				on_change = ui.Bool_Binding{on_change = on_sched_stale_sw, user = st},
			}),
			st = ui.Style{height = f32(32), align_items = .Center},
		),
		ui.flex_spacer(),
		wa_button(cav.Button_Props{
			key      = "sched-create-btn",
			label    = "Add Schedule",
			icon     = .Plus,
			variant  = .Primary,
			size     = .Compact,
			on_click = ui.call(on_sched_create_click, st),
		}),
		st = ui.Style{gap = f32(8), align_items = .End},
	))

	creator := scene.col(
		..creator_rows[:],
		spacing      = 8,
		padding      = scene.pad(10),
		bg           = p.bg_subtle,
		radius       = 10,
		border_width = 1,
		border_color = p.line,
		cross_align  = .Stretch,
	)
	append(&nodes, creator)

	if len(st.schedules) == 0 {
		append(&nodes, ui.text("No automated schedules yet. Add a daily or weekday cadence above, or ask Avocado to create one.", wrap = true, st = ui.Style{font_size = 12.5, color = p.fg_mute}))
	} else {
		for sc in st.schedules {
			sctx := new(Sched_Action_Ctx, context.temp_allocator)
			sctx^ = Sched_Action_Ctx{st = st, schedule_id = sc.id}
			row_tz := tz_label_for_offset(sc.timezone_offset_min, st.sched_tz_offset_min, st.sched_tz_label)
			cad_str := hunt.format_schedule_local_summary(sc, row_tz, context.temp_allocator)
			sub_str := fmt.tprintf("%s · %s", cad_str, sc.last_summary if len(sc.last_summary) > 0 else "Ready to run")
			append(&nodes, scene.row(
				ui.col(
					ui.row(
						ui.text(sc.name, st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
						cav.pill(cav.Pill_Props{
							label   = "Running" if st.running_schedule_id == sc.id else ("Active" if sc.enabled else "Paused"),
							tone    = .Yellow if st.running_schedule_id == sc.id else (.Green if sc.enabled else .Neutral),
							compact = true,
						}),
						st = ui.Style{gap = f32(6), align_items = .Center},
					),
					ui.text(sub_str, wrap = true, st = ui.Style{font_size = 11.5, color = p.fg2}),
					st = ui.Style{gap = f32(2), flex = f32(1)},
				),
				cav.toggle_switch(cav.Switch_Props{
					key       = fmt.tprintf("sched-en-%d", sc.id),
					on        = sc.enabled,
					compact   = true,
					on_change = ui.Bool_Binding{on_change = on_sched_toggle_enabled, user = sctx},
				}),
				wa_button(cav.Button_Props{
					key      = fmt.tprintf("sched-run-%d", sc.id),
					label    = "Run now",
					variant  = .Secondary,
					size     = .Compact,
					on_click = ui.call(on_sched_run_now, sctx),
				}),
				wa_button(cav.Button_Props{
					key        = fmt.tprintf("sched-export-%d", sc.id),
					label      = "Export",
					icon       = .External_Link,
					variant    = .Secondary,
					size       = .Compact,
					a11y_label = "Export background schedule",
					on_click   = ui.call(on_sched_export, sctx),
				}),
				wa_button(cav.Button_Props{
					key        = fmt.tprintf("sched-del-%d", sc.id),
					icon       = .Close,
					variant    = .Ghost,
					size       = .Compact,
					a11y_label = fmt.tprintf("Delete schedule %s", sc.name),
					on_click   = ui.call(on_sched_delete, sctx),
				}),
				spacing      = 8,
				padding      = scene.pad(10),
				bg           = p.bg_subtle,
				radius       = 10,
				border_width = 1,
				border_color = p.line,
				cross_align  = .Center,
			))
		}
	}

	if len(st.schedule_runs) > 0 {
		append(&nodes, ui.text("RECENT SCHEDULED RUNS", st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute, padding_top = f32(4)}))
		for run, idx in st.schedule_runs {
			if idx >= 5 { break }
			append(&nodes, ui.row(
				cav.pill(cav.Pill_Props{
					label   = friendly_run_status(run.status),
					tone    = .Green if run.status == "ok" else .Coral,
					compact = true,
				}),
				ui.text(run.summary, wrap = true, st = ui.Style{font_size = 12.0, color = p.fg2, flex = f32(1)}),
				st = ui.Style{gap = f32(8), align_items = .Center},
			))
		}
	}

	return cav.card(cav.Card_Props{key = "trends-schedules-card", tier = .Hairline, padding = 14, gap = 10}, ..nodes[:])
}

@(private="file")
trends_metric_card :: proc(
	key: string,
	eyebrow: string,
	value: string,
	sub: string,
	value_color: render.Color,
) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)

	return ui.box(
		cav.card(
			cav.Card_Props{key = key, tier = .Hairline, padding = 14, gap = 4},
			ui.text(eyebrow, st = ui.Style{font_size = 11.0, font_id = fnt_bold, color = p.fg_mute}),
			wa_tabular_text(value, 22.0, value_color, fnt_bold),
			ui.text(sub, wrap = true, st = ui.Style{font_size = 11.5, color = p.fg2}),
		),
		st = ui.Style{flex = f32(1), align_items = .Stretch},
	)
}

@(private="file")
trends_bar_row :: proc(
	label: string,
	count: int,
	max_count: int,
	fill_color: render.Color,
	bar_max_w: f32,
) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	r := fc.sctx.renderer
	fnt_semi := cav.resolve_font_semibold(r, th.fonts)
	fnt_bold := cav.resolve_font_bold(r, th.fonts)

	frac := f32(count) / f32(max(1, max_count))
	fill_w := max(f32(4), bar_max_w * frac) if count > 0 else f32(0)

	track := scene.row(
		scene.rect({fill_w, 8}, fill_color, radius = 4) if fill_w > 0 else scene.spacer(0),
		width        = bar_max_w,
		height       = 8,
		bg           = p.bg_muted,
		radius       = 4,
		cross_align  = .Center,
	)

	return ui.row(
		ui.box(ui.text(label, max_width = 138, overflow = .Ellipsis, st = ui.Style{font_size = 12.5, font_id = fnt_semi, color = p.fg}), st = ui.Style{width = f32(138)}),
		track,
		ui.flex_spacer(),
		ui.text(fmt.tprintf("%d", count), st = ui.Style{font_size = 12.5, font_id = fnt_bold, color = p.fg}),
		st = ui.Style{gap = f32(10), align_items = .Center},
	)
}

build_trends_view :: proc(st: ^App_State) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	ty := th.typography
	r := fc.sctx.renderer
	fnt_bold := cav.resolve_font_bold(r, th.fonts)
	fnt_semi := cav.resolve_font_semibold(r, th.fonts)

	mt := hunt.compute_market_trends(st.roles[:], effective_resume_scoring_text(st), context.temp_allocator)
	is_auditing := hunt.runner_status(&st.hunt_runner) == .Auditing_Links
	checked_n, total_n := hunt.runner_audit_progress(&st.hunt_runner)
	audit_lbl := fmt.tprintf("Checking %d / %d...", checked_n, total_n) if is_auditing else "Check for closed links"

	header_row := ui.row(
		ui.col(
			ui.text("Market Trends & Pulse", st = ui.Style{font_size = ty.screen_title, font_id = fnt_bold, color = p.fg}),
			ui.text("Calm snapshot of compensation bands, pipeline conversion, skill demand, and listing health.", wrap = true, st = ui.Style{font_size = 13.0, color = p.fg2}),
			st = ui.Style{gap = f32(3), flex = f32(1)},
		),
		wa_button(cav.Button_Props{
			key      = "trends-audit-btn",
			label    = audit_lbl,
			icon     = .Clock,
			variant  = .Secondary if mt.stale_count > 0 else .Primary,
			size     = .Compact,
			disabled = is_auditing || len(st.roles) == 0,
			on_click = ui.call(on_trends_audit_click, st),
		}),
		wa_button(cav.Button_Props{
			key      = "trends-archive-stale-btn",
			label    = fmt.tprintf("Archive stale (%d)", mt.stale_count) if mt.stale_count > 0 else "Archive stale",
			icon     = .Archive,
			variant  = .Primary if mt.stale_count > 0 else .Secondary,
			size     = .Compact,
			disabled = mt.stale_count == 0,
			on_click = ui.call(on_trends_archive_click, st),
		}),
		st = ui.Style{gap = f32(8), align_items = .Center},
	)

	salary_val := fmt.tprintf("$%dk", mt.comp_median_k) if mt.comp_listed_count > 0 else "Unlisted"
	salary_sub := fmt.tprintf("$%dk-$%dk range · %d unlisted", mt.comp_min_k, mt.comp_max_k, mt.comp_unlisted_count) if mt.comp_listed_count > 0 else fmt.tprintf("%d roles without listed pay", mt.comp_unlisted_count)
	fit_val := fmt.tprintf("%d / %d", mt.solid_fit_count, mt.stretch_count)
	fit_sub := fmt.tprintf("Solid Fit vs. Stretch · Avg %d%%", mt.avg_fit_score)
	fit_kpi_col := p.green_text if mt.solid_fit_count > 0 else p.fg
	stale_col := p.coral_text if mt.stale_count > 0 else p.green_text
	stale_sub := "Ready to archive safely" if mt.stale_count > 0 else "No closed postings flagged"

	metric_strip := ui.row(
		trends_metric_card("trends-m-active", "ACTIVE ROLES", fmt.tprintf("%d", mt.total_roles), fmt.tprintf("%d listed with salary", mt.comp_listed_count), p.fg),
		trends_metric_card("trends-m-salary", "MEDIAN LISTED PAY", salary_val, salary_sub, p.fg),
		trends_metric_card("trends-m-fit", "SOLID FIT / STRETCH", fit_val, fit_sub, fit_kpi_col),
		trends_metric_card("trends-m-stale", "CLOSED / STALE LINKS", fmt.tprintf("%d", mt.stale_count), stale_sub, stale_col),
		st = ui.Style{gap = f32(10), align_items = .Stretch},
	)

	win_w := fc.window_size.x if (fc != nil && fc.window_size.x > 0) else f32(1440)
	bar_w := clamp((win_w - 640) * 0.34, f32(120), f32(220))

	stage_max := max(1, max(max(mt.stage_up_next, mt.stage_applied), max(mt.stage_interviewing, mt.stage_offer)))
	funnel_card := cav.card(
		cav.Card_Props{key = "trends-funnel-card", tier = .Hairline, padding = 14, gap = 8},
		ui.text("Stage Conversion Funnel", st = ui.Style{font_size = 14.0, font_id = fnt_bold, color = p.fg}),
		trends_bar_row("Up Next", mt.stage_up_next, stage_max, stage_dot_color(p, .Up_Next), bar_w),
		trends_bar_row("Applied", mt.stage_applied, stage_max, stage_dot_color(p, .Applied), bar_w),
		trends_bar_row("Interviewing", mt.stage_interviewing, stage_max, stage_dot_color(p, .Interviewing), bar_w),
		trends_bar_row("Offer", mt.stage_offer, stage_max, stage_dot_color(p, .Offer), bar_w),
	)

	age_max := max(1, max(mt.age_fresh_3d, max(mt.age_aging_4_14d, mt.age_stale_15d_plus)))
	age_card := cav.card(
		cav.Card_Props{key = "trends-age-card", tier = .Hairline, padding = 14, gap = 8},
		ui.text("Listing Age Distribution", st = ui.Style{font_size = 14.0, font_id = fnt_bold, color = p.fg}),
		trends_bar_row("Fresh (0-3d)", mt.age_fresh_3d, age_max, p.green, bar_w),
		trends_bar_row("Aging (4-14d)", mt.age_aging_4_14d, age_max, p.ochre, bar_w),
		trends_bar_row("Older (15d+)", mt.age_stale_15d_plus, age_max, p.coral, bar_w),
	)

	chan_rows := make([dynamic]ui.Node, 0, len(mt.top_channels) + 1, context.temp_allocator)
	append(&chan_rows, ui.text("Top Discovery Channels", st = ui.Style{font_size = 14.0, font_id = fnt_bold, color = p.fg}))
	if len(mt.top_channels) == 0 {
		append(&chan_rows, ui.text("No discovery sources recorded yet.", st = ui.Style{font_size = 12.5, color = p.fg_mute}))
	} else {
		ch_max := max(1, mt.top_channels[0].count)
		for ch in mt.top_channels {
			append(&chan_rows, trends_bar_row(ch.source, ch.count, ch_max, p.fg if !p.is_dark else p.yellow, bar_w))
		}
	}
	channels_card := cav.card(cav.Card_Props{key = "trends-channels-card", tier = .Hairline, padding = 14, gap = 8}, ..chan_rows[:])

	skill_rows := make([dynamic]ui.Node, 0, len(mt.top_skills) + 1, context.temp_allocator)
	append(&skill_rows, ui.text("Top Recurring Skills vs. Resume Coverage", st = ui.Style{font_size = 14.0, font_id = fnt_bold, color = p.fg}))
	if len(mt.top_skills) == 0 {
		append(&skill_rows, ui.text("Add roles with job descriptions to see skill demand vs. your resume.", st = ui.Style{font_size = 12.5, color = p.fg_mute}))
	} else {
		for sk in mt.top_skills {
			append(&skill_rows, ui.row(
				ui.text(sk.skill, st = ui.Style{font_size = 12.5, font_id = fnt_semi, color = p.fg}),
				ui.flex_spacer(),
				ui.text(fmt.tprintf("%d %s", sk.count, "role" if sk.count == 1 else "roles"), st = ui.Style{font_size = 11.5, color = p.fg_mute}),
				ui.row(
					ui.flex_spacer(),
					cav.pill(cav.Pill_Props{
						label   = "Covered" if sk.covered_in_resume else "Gap",
						tone    = .Green if sk.covered_in_resume else .Coral,
						compact = true,
					}),
					st = ui.Style{width = f32(74), align_items = .Center},
				),
				st = ui.Style{gap = f32(8), align_items = .Center},
			))
		}
	}
	is_wide := win_w >= 920
	left_col := ui.col(
		funnel_card,
		age_card,
		channels_card,
		st = ui.Style{flex = f32(1) if is_wide else f32(0), gap = f32(12), align_items = .Stretch},
	)
	skills_card := ui.box(
		cav.card(cav.Card_Props{key = "trends-skills-card", tier = .Hairline, padding = 14, gap = 8}, ..skill_rows[:]),
		st = ui.Style{flex = f32(1) if is_wide else f32(0), align_items = .Stretch},
	)

	stale_nodes := make([dynamic]ui.Node, 0, 8, context.temp_allocator)
	append(&stale_nodes, ui.row(
		avocado_stale_counter(22),
		ui.text("Flagged Closed / Stale Postings", st = ui.Style{font_size = 14.0, font_id = fnt_bold, color = p.fg}),
		ui.flex_spacer(),
		cav.pill(cav.Pill_Props{
			label   = fmt.tprintf("%d flagged", mt.stale_count),
			tone    = .Coral if mt.stale_count > 0 else .Green,
			compact = true,
		}),
		st = ui.Style{gap = f32(8), align_items = .Center},
	))
	if mt.age_stale_15d_plus > 0 || mt.stale_count > 0 {
		counter_cnt := max(mt.age_stale_15d_plus, mt.stale_count)
		role_word := "role has" if counter_cnt == 1 else "roles have"
		append(&stale_nodes, ui.text(
			fmt.tprintf("%d %s been sitting on the counter for 14+ days — still fresh?", counter_cnt, role_word),
			wrap = true,
			st   = ui.Style{font_size = 12.5, font_id = fnt_semi, color = p.fg},
		))
	}
	append(&stale_nodes, ui.text("Archiving hides closed roles from your active queue while preserving 100% of your private notes, cover letters, and offers.", wrap = true, st = ui.Style{font_size = 12.0, color = p.fg2}))

	flagged_found := 0
	for role in st.roles {
		if role.is_archived || !role.is_stale {
			continue
		}
		flagged_found += 1
		octx := new(Trends_Open_Role_Ctx, context.temp_allocator)
		octx^ = Trends_Open_Role_Ctx{st = st, role_id = role.id}
		reason := role.stale_reason if len(role.stale_reason) > 0 else "Posting closed"
		append(&stale_nodes, scene.row(
			ui.col(
				ui.text(fmt.tprintf("%s - %s", role.company, role.title), st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
				ui.text(reason, st = ui.Style{font_size = 11.5, color = p.coral_text}),
				st = ui.Style{gap = f32(2), flex = f32(1)},
			),
			wa_button(cav.Button_Props{
				key      = fmt.tprintf("trends-open-stale-%d", role.id),
				label    = "Open",
				variant  = .Secondary,
				size     = .Compact,
				on_click = ui.call(on_trends_open_role, octx),
			}),
			padding      = scene.pad(10),
			bg           = p.bg_subtle,
			radius       = 10,
			border_width = 1,
			border_color = p.line,
			cross_align  = .Center,
		))
	}
	if flagged_found == 0 {
		append(&stale_nodes, scene.row(
			ui.col(
				ui.text("All checked postings look active", st = ui.Style{font_size = 13.0, font_id = fnt_bold, color = p.fg}),
				ui.text("Run a live link check any time to spot closed listings before investing prep time.", wrap = true, st = ui.Style{font_size = 12.0, color = p.fg2}),
				st = ui.Style{flex = f32(1), gap = f32(2)},
			),
			wa_button(cav.Button_Props{
				key      = "trends-stale-empty-audit-btn",
				label    = "Check for closed links",
				icon     = .Clock,
				variant  = .Primary,
				size     = .Compact,
				disabled = is_auditing || len(st.roles) == 0,
				on_click = ui.call(on_trends_audit_click, st),
			}),
			spacing     = 10,
			padding     = scene.pad(12),
			bg          = p.bg_subtle,
			radius      = 10,
			cross_align = .Center,
		))
	}

	stale_card := cav.card(cav.Card_Props{key = "trends-stale-card", tier = .Hairline, padding = 14, gap = 8}, ..stale_nodes[:])

	charts_section := ui.row(
		left_col,
		skills_card,
		st = ui.Style{gap = f32(12), align_items = .Stretch},
	) if is_wide else ui.col(
		left_col,
		skills_card,
		st = ui.Style{gap = f32(12), align_items = .Stretch},
	)

	content := ui.col(
		header_row,
		metric_strip,
		build_schedules_card(st),
		charts_section,
		stale_card,
		st = ui.Style{gap = f32(14), padding = f32(22), max_width = f32(1060), align_items = .Stretch},
	)
	return ui.box(
		ui.scroll(content, key = "trends-view-scroll", st = ui.Style{flex = f32(1)}),
		st = ui.Style{flex = f32(1), background = p.bg, align_items = .Stretch},
	)
}
