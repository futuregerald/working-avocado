package sys

import "core:fmt"
import "core:mem"
import "core:strings"
import "../model"

OS_Scheduler_Kind :: enum u8 {
	Launchd,
	Systemd_User,
	Windows_Task,
}

detect_host_scheduler_kind :: proc() -> OS_Scheduler_Kind {
	when ODIN_OS == .Darwin {
		return .Launchd
	} else when ODIN_OS == .Windows {
		return .Windows_Task
	} else {
		return .Systemd_User
	}
}

validate_scheduler_arg_path :: proc(path: string) -> bool {
	t := strings.trim_space(path)
	if len(t) == 0 || len(t) > 1024 {
		return false
	}
	if has_control_bytes(t) || has_dotdot_segment(t) {
		return false
	}
	for i in 0 ..< len(t) {
		switch t[i] {
		case ';', '|', '&', '`', '>', '<', '$', '"', '\'', '\n', '\r':
			return false
		}
	}
	return true
}

validate_profile_slug :: proc(slug: string) -> bool {
	if len(slug) == 0 || len(slug) > 64 {
		return false
	}
	for i in 0 ..< len(slug) {
		ch := slug[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_' || ch == '-'
		if !ok {
			return false
		}
	}
	return true
}

@(private="file")
xml_escape :: proc(raw: string, allocator := context.temp_allocator) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(raw) + 16, allocator)
	for i in 0 ..< len(raw) {
		switch raw[i] {
		case '&':  strings.write_string(&sb, "&amp;")
		case '<':  strings.write_string(&sb, "&lt;")
		case '>':  strings.write_string(&sb, "&gt;")
		case '"':  strings.write_string(&sb, "&quot;")
		case '\'': strings.write_string(&sb, "&apos;")
		case:      strings.write_byte(&sb, raw[i])
		}
	}
	return strings.to_string(sb)
}

@(private="file")
systemd_quote_arg :: proc(raw: string, allocator := context.temp_allocator) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(raw) + 16, allocator)
	strings.write_byte(&sb, '"')
	for i in 0 ..< len(raw) {
		switch raw[i] {
		case '%':  strings.write_string(&sb, "%%")
		case '\\': strings.write_string(&sb, `\\`)
		case '"':  strings.write_string(&sb, `\"`)
		case:      strings.write_byte(&sb, raw[i])
		}
	}
	strings.write_byte(&sb, '"')
	return strings.to_string(sb)
}

@(private="file")
systemd_weekday_name :: proc(wd: int) -> string {
	switch clamp(wd, 0, 6) {
	case 0: return "Sun"
	case 1: return "Mon"
	case 2: return "Tue"
	case 3: return "Wed"
	case 4: return "Thu"
	case 5: return "Fri"
	case 6: return "Sat"
	}
	return "Mon"
}

@(private="file")
windows_weekday_tag :: proc(wd: int) -> string {
	switch clamp(wd, 0, 6) {
	case 0: return "Sunday"
	case 1: return "Monday"
	case 2: return "Tuesday"
	case 3: return "Wednesday"
	case 4: return "Thursday"
	case 5: return "Friday"
	case 6: return "Saturday"
	}
	return "Monday"
}

render_launchd_plist_xml :: proc(
	bin_path: string,
	db_path: string,
	profile_slug: string,
	sched: model.Hunt_Schedule,
	allocator := context.allocator,
) -> (string, bool) {
	if !validate_scheduler_arg_path(bin_path) || !validate_scheduler_arg_path(db_path) {
		return "", false
	}
	if len(profile_slug) > 0 && !validate_profile_slug(profile_slug) {
		return "", false
	}
	sched_id := sched.id if sched.id > 0 else 1
	label := fmt.tprintf("com.workingavocado.hunt.%s.%d", profile_slug if len(profile_slug) > 0 else "default", sched_id)
	hr := clamp(sched.run_hour, 0, 23)
	mn := clamp(sched.run_minute, 0, 59)
	wd := clamp(sched.weekday, 0, 6)
	ih := clamp(sched.interval_hours, 1, 168)

	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, 1024, allocator)
	strings.write_string(&sb, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n")
	strings.write_string(&sb, "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n")
	strings.write_string(&sb, "<plist version=\"1.0\">\n<dict>\n")
	fmt.sbprintf(&sb, "  <key>Label</key>\n  <string>%s</string>\n", xml_escape(label))
	strings.write_string(&sb, "  <key>ProgramArguments</key>\n  <array>\n")
	fmt.sbprintf(&sb, "    <string>%s</string>\n", xml_escape(strings.trim_space(bin_path)))
	strings.write_string(&sb, "    <string>--run-scheduled</string>\n")
	fmt.sbprintf(&sb, "    <string>--db=%s</string>\n", xml_escape(strings.trim_space(db_path)))
	if len(profile_slug) > 0 {
		fmt.sbprintf(&sb, "    <string>--profile=%s</string>\n", xml_escape(profile_slug))
	}
	strings.write_string(&sb, "  </array>\n")

	switch sched.cadence {
	case .Interval_Hours:
		fmt.sbprintf(&sb, "  <key>StartInterval</key>\n  <integer>%d</integer>\n", ih * 3600)
	case .Daily:
		strings.write_string(&sb, "  <key>StartCalendarInterval</key>\n  <dict>\n")
		fmt.sbprintf(&sb, "    <key>Hour</key>\n    <integer>%d</integer>\n", hr)
		fmt.sbprintf(&sb, "    <key>Minute</key>\n    <integer>%d</integer>\n", mn)
		strings.write_string(&sb, "  </dict>\n")
	case .Weekdays:
		strings.write_string(&sb, "  <key>StartCalendarInterval</key>\n  <array>\n")
		for day in 1 ..= 5 {
			strings.write_string(&sb, "    <dict>\n")
			fmt.sbprintf(&sb, "      <key>Weekday</key>\n      <integer>%d</integer>\n", day)
			fmt.sbprintf(&sb, "      <key>Hour</key>\n      <integer>%d</integer>\n", hr)
			fmt.sbprintf(&sb, "      <key>Minute</key>\n      <integer>%d</integer>\n", mn)
			strings.write_string(&sb, "    </dict>\n")
		}
		strings.write_string(&sb, "  </array>\n")
	case .Weekly:
		strings.write_string(&sb, "  <key>StartCalendarInterval</key>\n  <dict>\n")
		fmt.sbprintf(&sb, "    <key>Weekday</key>\n    <integer>%d</integer>\n", wd)
		fmt.sbprintf(&sb, "    <key>Hour</key>\n    <integer>%d</integer>\n", hr)
		fmt.sbprintf(&sb, "    <key>Minute</key>\n    <integer>%d</integer>\n", mn)
		strings.write_string(&sb, "  </dict>\n")
	}

	strings.write_string(&sb, "  <key>RunAtLoad</key>\n  <false/>\n")
	strings.write_string(&sb, "</dict>\n</plist>\n")
	return strings.to_string(sb), true
}

render_systemd_user_units :: proc(
	bin_path: string,
	db_path: string,
	profile_slug: string,
	sched: model.Hunt_Schedule,
	allocator := context.allocator,
) -> (service_txt: string, timer_txt: string, ok: bool) {
	if !validate_scheduler_arg_path(bin_path) || !validate_scheduler_arg_path(db_path) {
		return "", "", false
	}
	if len(profile_slug) > 0 && !validate_profile_slug(profile_slug) {
		return "", "", false
	}
	hr := clamp(sched.run_hour, 0, 23)
	mn := clamp(sched.run_minute, 0, 59)
	wd := clamp(sched.weekday, 0, 6)
	ih := clamp(sched.interval_hours, 1, 168)

	q_bin := systemd_quote_arg(strings.trim_space(bin_path))
	q_db := systemd_quote_arg(fmt.tprintf("--db=%s", strings.trim_space(db_path)))

	svc: strings.Builder
	strings.builder_init_len_cap(&svc, 0, 512, allocator)
	strings.write_string(&svc, "[Unit]\nDescription=Working Avocado Scheduled Job Hunt\n\n[Service]\nType=oneshot\n")
	if len(profile_slug) > 0 {
		q_prof := systemd_quote_arg(fmt.tprintf("--profile=%s", profile_slug))
		fmt.sbprintf(&svc, "ExecStart=%s --run-scheduled %s %s\n", q_bin, q_db, q_prof)
	} else {
		fmt.sbprintf(&svc, "ExecStart=%s --run-scheduled %s\n", q_bin, q_db)
	}

	tmr: strings.Builder
	strings.builder_init_len_cap(&tmr, 0, 384, allocator)
	strings.write_string(&tmr, "[Unit]\nDescription=Working Avocado Scheduled Job Hunt Timer\n\n[Timer]\n")
	switch sched.cadence {
	case .Daily:
		fmt.sbprintf(&tmr, "OnCalendar=*-*-* %02d:%02d:00\n", hr, mn)
	case .Weekdays:
		fmt.sbprintf(&tmr, "OnCalendar=Mon..Fri *-*-* %02d:%02d:00\n", hr, mn)
	case .Weekly:
		fmt.sbprintf(&tmr, "OnCalendar=%s *-*-* %02d:%02d:00\n", systemd_weekday_name(wd), hr, mn)
	case .Interval_Hours:
		fmt.sbprintf(&tmr, "OnBootSec=5min\nOnUnitActiveSec=%dh\n", ih)
	}
	strings.write_string(&tmr, "Persistent=true\n\n[Install]\nWantedBy=timers.target\n")
	return strings.to_string(svc), strings.to_string(tmr), true
}

render_windows_task_xml :: proc(
	bin_path: string,
	db_path: string,
	profile_slug: string,
	sched: model.Hunt_Schedule,
	allocator := context.allocator,
) -> (string, bool) {
	if !validate_scheduler_arg_path(bin_path) || !validate_scheduler_arg_path(db_path) {
		return "", false
	}
	if len(profile_slug) > 0 && !validate_profile_slug(profile_slug) {
		return "", false
	}
	hr := clamp(sched.run_hour, 0, 23)
	mn := clamp(sched.run_minute, 0, 59)
	wd := clamp(sched.weekday, 0, 6)
	ih := clamp(sched.interval_hours, 1, 168)

	raw_args := fmt.tprintf("--run-scheduled --db=\"%s\"", strings.trim_space(db_path))
	if len(profile_slug) > 0 {
		raw_args = fmt.tprintf("--run-scheduled --db=\"%s\" --profile=%s", strings.trim_space(db_path), profile_slug)
	}

	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, 1280, allocator)
	strings.write_string(&sb, "<?xml version=\"1.0\" encoding=\"UTF-16\"?>\n")
	strings.write_string(&sb, "<Task version=\"1.2\" xmlns=\"http://schemas.microsoft.com/windows/2004/02/mit/task\">\n")
	strings.write_string(&sb, "  <RegistrationInfo>\n")
	desc := fmt.tprintf("Working Avocado Scheduled Hunt (%s)", sched.name if len(sched.name) > 0 else "Hunt")
	fmt.sbprintf(&sb, "    <Description>%s</Description>\n", xml_escape(desc))
	strings.write_string(&sb, "  </RegistrationInfo>\n")
	strings.write_string(&sb, "  <Triggers>\n")
	switch sched.cadence {
	case .Daily:
		strings.write_string(&sb, "    <CalendarTrigger>\n")
		fmt.sbprintf(&sb, "      <StartBoundary>2026-01-01T%02d:%02d:00</StartBoundary>\n", hr, mn)
		strings.write_string(&sb, "      <Enabled>true</Enabled>\n")
		strings.write_string(&sb, "      <ScheduleByDay><DaysInterval>1</DaysInterval></ScheduleByDay>\n")
		strings.write_string(&sb, "    </CalendarTrigger>\n")
	case .Weekdays:
		strings.write_string(&sb, "    <CalendarTrigger>\n")
		fmt.sbprintf(&sb, "      <StartBoundary>2026-01-01T%02d:%02d:00</StartBoundary>\n", hr, mn)
		strings.write_string(&sb, "      <Enabled>true</Enabled>\n")
		strings.write_string(&sb, "      <ScheduleByWeek><DaysOfWeek><Monday/><Tuesday/><Wednesday/><Thursday/><Friday/></DaysOfWeek><WeeksInterval>1</WeeksInterval></ScheduleByWeek>\n")
		strings.write_string(&sb, "    </CalendarTrigger>\n")
	case .Weekly:
		strings.write_string(&sb, "    <CalendarTrigger>\n")
		fmt.sbprintf(&sb, "      <StartBoundary>2026-01-01T%02d:%02d:00</StartBoundary>\n", hr, mn)
		strings.write_string(&sb, "      <Enabled>true</Enabled>\n")
		fmt.sbprintf(&sb, "      <ScheduleByWeek><DaysOfWeek><%s/></DaysOfWeek><WeeksInterval>1</WeeksInterval></ScheduleByWeek>\n", windows_weekday_tag(wd))
		strings.write_string(&sb, "    </CalendarTrigger>\n")
	case .Interval_Hours:
		strings.write_string(&sb, "    <TimeTrigger>\n")
		fmt.sbprintf(&sb, "      <StartBoundary>2026-01-01T%02d:%02d:00</StartBoundary>\n", hr, mn)
		strings.write_string(&sb, "      <Enabled>true</Enabled>\n")
		fmt.sbprintf(&sb, "      <Repetition><Interval>PT%dH</Interval><StopAtDurationEnd>false</StopAtDurationEnd></Repetition>\n", ih)
		strings.write_string(&sb, "    </TimeTrigger>\n")
	}
	strings.write_string(&sb, "  </Triggers>\n")
	strings.write_string(&sb, "  <Actions Context=\"Author\">\n")
	strings.write_string(&sb, "    <Exec>\n")
	fmt.sbprintf(&sb, "      <Command>%s</Command>\n", xml_escape(strings.trim_space(bin_path)))
	fmt.sbprintf(&sb, "      <Arguments>%s</Arguments>\n", xml_escape(raw_args))
	strings.write_string(&sb, "    </Exec>\n")
	strings.write_string(&sb, "  </Actions>\n")
	strings.write_string(&sb, "</Task>\n")
	return strings.to_string(sb), true
}

export_os_schedule_artifacts :: proc(
	out_dir: string,
	bin_path: string,
	db_path: string,
	profile_slug: string,
	sched: model.Hunt_Schedule,
	kind: OS_Scheduler_Kind,
	allocator := context.allocator,
) -> ([]string, bool) {
	if !ensure_private_dir(out_dir) {
		return nil, false
	}
	safe_slug := profile_slug if len(profile_slug) > 0 else "default"
	if !validate_profile_slug(safe_slug) {
		return nil, false
	}
	sched_id := sched.id if sched.id > 0 else 1

	switch kind {
	case .Launchd:
		xml, ok := render_launchd_plist_xml(bin_path, db_path, profile_slug, sched, context.temp_allocator)
		if !ok {
			return nil, false
		}
		fname := fmt.tprintf("com.workingavocado.hunt.%s.%d.plist", safe_slug, sched_id)
		if !is_safe_single_filename(fname) {
			return nil, false
		}
		written, wok := write_private_file_atomic(out_dir, fname, transmute([]u8)xml, allocator)
		if !wok {
			return nil, false
		}
		out := make([]string, 1, allocator)
		out[0] = written
		return out, true

	case .Systemd_User:
		svc, tmr, ok := render_systemd_user_units(bin_path, db_path, profile_slug, sched, context.temp_allocator)
		if !ok {
			return nil, false
		}
		svc_name := fmt.tprintf("working-avocado-hunt-%s-%d.service", safe_slug, sched_id)
		tmr_name := fmt.tprintf("working-avocado-hunt-%s-%d.timer", safe_slug, sched_id)
		if !is_safe_single_filename(svc_name) || !is_safe_single_filename(tmr_name) {
			return nil, false
		}
		p1, ok1 := write_private_file_atomic(out_dir, svc_name, transmute([]u8)svc, allocator)
		if !ok1 {
			return nil, false
		}
		p2, ok2 := write_private_file_atomic(out_dir, tmr_name, transmute([]u8)tmr, allocator)
		if !ok2 {
			delete(p1, allocator)
			return nil, false
		}
		out := make([]string, 2, allocator)
		out[0] = p1
		out[1] = p2
		return out, true

	case .Windows_Task:
		xml, ok := render_windows_task_xml(bin_path, db_path, profile_slug, sched, context.temp_allocator)
		if !ok {
			return nil, false
		}
		fname := fmt.tprintf("working-avocado-hunt-%s-%d.xml", safe_slug, sched_id)
		if !is_safe_single_filename(fname) {
			return nil, false
		}
		written, wok := write_private_file_atomic(out_dir, fname, transmute([]u8)xml, allocator)
		if !wok {
			return nil, false
		}
		out := make([]string, 1, allocator)
		out[0] = written
		return out, true
	}
	return nil, false
}

destroy_exported_paths :: proc(paths: []string, alloc: mem.Allocator = context.allocator) {
	for p in paths {
		if len(p) > 0 {
			delete(p, alloc)
		}
	}
	if len(paths) > 0 {
		delete(paths, alloc)
	}
}
