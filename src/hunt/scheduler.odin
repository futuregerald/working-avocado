package hunt

import "core:fmt"
import "core:mem"
import "core:strings"
import "../model"

MAX_SCHEDULE_CUSTOM_QUERIES :: 8

@(private="file")
floor_div_i64 :: proc(a: i64, b: i64) -> i64 {
	q := a / b
	r := a % b
	if r < 0 {
		q -= 1
	}
	return q
}

@(private="file")
weekday_from_days :: proc(days_since_epoch: i64) -> int {
	w := (days_since_epoch + 4) % 7
	if w < 0 {
		w += 7
	}
	return int(w)
}

compute_next_run_unix :: proc(sched: model.Hunt_Schedule, now_unix: i64) -> i64 {
	if sched.cadence == .Interval_Hours {
		step := i64(clamp(sched.interval_hours, 1, 168)) * 3600
		if sched.last_run_at > 0 && sched.last_run_at <= now_unix {
			k := (now_unix - sched.last_run_at) / step + 1
			return sched.last_run_at + k * step
		}
		return now_unix + step
	}

	tz_sec := i64(clamp(sched.timezone_offset_min, -720, 840)) * 60
	hr := i64(clamp(sched.run_hour, 0, 23))
	mn := i64(clamp(sched.run_minute, 0, 59))
	target_wd := clamp(sched.weekday, 0, 6)
	sec_of_day := hr * 3600 + mn * 60

	local_now := now_unix + tz_sec
	base_day := floor_div_i64(local_now, 86400)

	for offset := i64(0); offset <= 14; offset += 1 {
		day := base_day + offset
		cand_utc := day * 86400 + sec_of_day - tz_sec
		if cand_utc <= now_unix {
			continue
		}
		wd := weekday_from_days(day)
		switch sched.cadence {
		case .Daily:
			return cand_utc
		case .Weekdays:
			if wd >= 1 && wd <= 5 {
				return cand_utc
			}
		case .Weekly:
			if wd == target_wd {
				return cand_utc
			}
		case .Interval_Hours:
			return cand_utc
		}
	}
	return now_unix + 86400
}

is_schedule_due :: proc(sched: model.Hunt_Schedule, now_unix: i64) -> bool {
	if !sched.enabled {
		return false
	}
	if sched.next_run_at <= 0 {
		return false
	}
	return sched.next_run_at <= now_unix
}

weekday_short_label :: proc(wd: int) -> string {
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

format_schedule_cadence_summary :: proc(sched: model.Hunt_Schedule, allocator := context.allocator) -> string {
	hr := clamp(sched.run_hour, 0, 23)
	mn := clamp(sched.run_minute, 0, 59)
	switch sched.cadence {
	case .Daily:
		return fmt.aprintf("Daily at %02d:%02d", hr, mn, allocator = allocator)
	case .Weekdays:
		return fmt.aprintf("Weekdays at %02d:%02d", hr, mn, allocator = allocator)
	case .Weekly:
		return fmt.aprintf("Weekly %s at %02d:%02d", weekday_short_label(sched.weekday), hr, mn, allocator = allocator)
	case .Interval_Hours:
		ih := clamp(sched.interval_hours, 1, 168)
		return fmt.aprintf("Every %dh", ih, allocator = allocator)
	}
	return fmt.aprintf("Daily at %02d:%02d", hr, mn, allocator = allocator)
}

format_hour_12h :: proc(hour: int, minute: int, allocator := context.temp_allocator) -> string {
	hr := clamp(hour, 0, 23)
	mn := clamp(minute, 0, 59)
	ampm := "AM" if hr < 12 else "PM"
	h12 := hr % 12
	if h12 == 0 {
		h12 = 12
	}
	return fmt.aprintf("%d:%02d %s", h12, mn, ampm, allocator = allocator)
}

format_schedule_local_summary :: proc(sched: model.Hunt_Schedule, tz_label: string, allocator := context.allocator) -> string {
	if sched.cadence == .Interval_Hours {
		ih := clamp(sched.interval_hours, 1, 168)
		return fmt.aprintf("Every %dh", ih, allocator = allocator)
	}
	t12 := format_hour_12h(sched.run_hour, sched.run_minute, context.temp_allocator)
	tz := strings.trim_space(tz_label)
	tz_suffix := fmt.tprintf(" %s", tz) if len(tz) > 0 else ""
	switch sched.cadence {
	case .Daily:
		return fmt.aprintf("Daily at %s%s", t12, tz_suffix, allocator = allocator)
	case .Weekdays:
		return fmt.aprintf("Weekdays at %s%s", t12, tz_suffix, allocator = allocator)
	case .Weekly:
		return fmt.aprintf("Weekly %s at %s%s", weekday_short_label(sched.weekday), t12, tz_suffix, allocator = allocator)
	case .Interval_Hours:
		return fmt.aprintf("Every %dh", clamp(sched.interval_hours, 1, 168), allocator = allocator)
	}
	return fmt.aprintf("Daily at %s%s", t12, tz_suffix, allocator = allocator)
}

format_next_run_preview :: proc(
	next_unix: i64,
	now_unix: i64,
	offset_min: int,
	tz_label: string,
	allocator := context.allocator,
) -> string {
	tz_sec := i64(clamp(offset_min, -720, 840)) * 60
	next_local := next_unix + tz_sec
	now_local := now_unix + tz_sec
	next_day := floor_div_i64(next_local, 86400)
	now_day := floor_div_i64(now_local, 86400)
	sec_of_day := next_local - next_day * 86400
	hr := int(sec_of_day / 3600)
	mn := int((sec_of_day % 3600) / 60)

	day_lbl: string
	diff := next_day - now_day
	if diff == 0 {
		day_lbl = "Today"
	} else if diff == 1 {
		day_lbl = "Tomorrow"
	} else {
		day_lbl = weekday_short_label(weekday_from_days(next_day))
	}
	t12 := format_hour_12h(hr, mn, context.temp_allocator)
	tz := strings.trim_space(tz_label)
	if len(tz) > 0 {
		return fmt.aprintf("Next run: %s %s %s", day_lbl, t12, tz, allocator = allocator)
	}
	return fmt.aprintf("Next run: %s %s", day_lbl, t12, allocator = allocator)
}

parse_custom_queries :: proc(raw: string, allocator := context.allocator) -> []string {
	trimmed := strings.trim_space(raw)
	if len(trimmed) == 0 {
		return nil
	}
	out := make([dynamic]string, 0, MAX_SCHEDULE_CUSTOM_QUERIES, allocator)
	start := 0
	for i := 0; i <= len(trimmed); i += 1 {
		if i == len(trimmed) || trimmed[i] == ',' || trimmed[i] == '\n' || trimmed[i] == ';' {
			piece := strings.trim_space(trimmed[start:i])
			if len(piece) > 0 && len(out) < MAX_SCHEDULE_CUSTOM_QUERIES {
				append(&out, strings.clone(piece, allocator))
			}
			start = i + 1
		}
	}
	if len(out) == 0 {
		delete(out)
		return nil
	}
	return out[:]
}

destroy_string_slice :: proc(items: []string, alloc: mem.Allocator = context.allocator) {
	for s in items {
		if len(s) > 0 {
			delete(s, alloc)
		}
	}
	if len(items) > 0 {
		delete(items, alloc)
	}
}
