package wa_sync

import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:time"
import jnet "jatelo:net"
import "../model"
import "../sys"

EXPORT_JSON_VERSION     :: "wa_export_v1"
MAX_CSV_IMPORT_BYTES    :: 16 * 1024 * 1024
MAX_CSV_IMPORT_ROWS     :: 10_000
MAX_JSON_IMPORT_BYTES   :: 32 * 1024 * 1024
MAX_JSON_IMPORT_ROLES   :: 10_000
MAX_JSON_IMPORT_RESUMES :: 256
MAX_JSON_IMPORT_SOURCES         :: 2_000
MAX_JSON_IMPORT_BLOCKLIST_RULES :: 500
MAX_JSON_ITEMS_PER_ROLE         :: 2_000
MAX_JSON_IMPORT_LEADS           :: 2_000
MAX_JSON_IMPORT_MEMORY          :: 5_000

@(private="file")
strip_utf8_bom :: proc(s: string) -> string {
	out := s
	for len(out) >= 3 && out[0] == 0xEF && out[1] == 0xBB && out[2] == 0xBF {
		out = out[3:]
	}
	return out
}

@(private="file")
is_formula_trigger :: proc(ch: u8) -> bool {
	return ch == '=' || ch == '+' || ch == '-' || ch == '@'
}

sanitize_csv_cell :: proc(raw: string, allocator := context.temp_allocator) -> string {
	if len(raw) == 0 {
		return ""
	}
	s := strip_utf8_bom(raw)
	if len(s) == 0 {
		return ""
	}
	needs_prefix := false
	b0 := s[0]
	if is_formula_trigger(b0) || b0 < 0x20 {
		needs_prefix = true
	} else {
		for i in 0 ..< len(s) {
			ch := s[i]
			if ch <= 0x20 {
				continue
			}
			if is_formula_trigger(ch) {
				needs_prefix = true
			}
			break
		}
	}
	if !needs_prefix {
		return strings.clone(s, allocator)
	}
	return strings.concatenate([]string{"'", s}, allocator)
}

@(private="file")
write_csv_cell :: proc(sb: ^strings.Builder, raw: string) {
	san := sanitize_csv_cell(raw, context.temp_allocator)
	needs_quote := false
	for i in 0 ..< len(san) {
		ch := san[i]
		if ch == ',' || ch == '"' || ch == '\n' || ch == '\r' {
			needs_quote = true
			break
		}
	}
	if !needs_quote {
		strings.write_string(sb, san)
		return
	}
	strings.write_byte(sb, '"')
	for i in 0 ..< len(san) {
		ch := san[i]
		if ch == '"' {
			strings.write_string(sb, `""`)
		} else {
			strings.write_byte(sb, ch)
		}
	}
	strings.write_byte(sb, '"')
}

export_roles_csv :: proc(
	roles: []model.Role,
	notes_by_role: map[i64][]model.Role_Note,
	allocator := context.allocator,
) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(roles) * 220 + 256, allocator)
	strings.write_string(&sb, "Company,Title,Compensation,Fit Score,Fit,Stage,Work Mode,Location,Source,Apply URL,Age,Feedback,Why It Fits,Notes\n")

	notes_sb: strings.Builder
	strings.builder_init_len_cap(&notes_sb, 0, 256, context.temp_allocator)

	for r in roles {
		write_csv_cell(&sb, r.company); strings.write_byte(&sb, ',')
		write_csv_cell(&sb, r.title); strings.write_byte(&sb, ',')
		write_csv_cell(&sb, r.comp_display); strings.write_byte(&sb, ',')
		write_csv_cell(&sb, fmt.tprintf("%d", r.fit_score)); strings.write_byte(&sb, ',')
		write_csv_cell(&sb, model.fit_tier_label(r.fit_tier)); strings.write_byte(&sb, ',')
		stage_txt := "Archived" if r.is_archived else model.stage_label(r.stage)
		write_csv_cell(&sb, stage_txt); strings.write_byte(&sb, ',')
		write_csv_cell(&sb, model.work_mode_label(r.work_mode)); strings.write_byte(&sb, ',')
		write_csv_cell(&sb, r.location); strings.write_byte(&sb, ',')
		write_csv_cell(&sb, r.source); strings.write_byte(&sb, ',')
		write_csv_cell(&sb, r.apply_url); strings.write_byte(&sb, ',')
		write_csv_cell(&sb, r.age_label); strings.write_byte(&sb, ',')
		write_csv_cell(&sb, model.feedback_label(r.feedback)); strings.write_byte(&sb, ',')
		write_csv_cell(&sb, r.why_fits); strings.write_byte(&sb, ',')

		strings.builder_reset(&notes_sb)
		if rnotes, has := notes_by_role[r.id]; has {
			for n, idx in rnotes {
				trimmed := strings.trim_space(n.body)
				if len(trimmed) == 0 {
					continue
				}
				if idx > 0 && strings.builder_len(notes_sb) > 0 {
					strings.write_string(&notes_sb, "\n---\n")
				}
				strings.write_string(&notes_sb, trimmed)
			}
		}
		write_csv_cell(&sb, strings.to_string(notes_sb))
		strings.write_byte(&sb, '\n')
	}
	return strings.to_string(sb)
}

@(private="file")
parse_rfc4180_rows :: proc(data: string, allocator := context.temp_allocator) -> ([][]string, bool) {
	rows := make([dynamic][]string, 0, 64, allocator)
	row := make([dynamic]string, 0, 16, allocator)
	field_sb: strings.Builder
	strings.builder_init_len_cap(&field_sb, 0, 128, context.temp_allocator)

	i := 0
	n := len(data)
	in_quotes := false
	at_field_start := true

	for i < n {
		ch := data[i]
		if in_quotes {
			if ch == '"' {
				if i + 1 < n && data[i + 1] == '"' {
					strings.write_byte(&field_sb, '"')
					i += 2
				} else {
					in_quotes = false
					i += 1
				}
			} else if ch == '\r' && i + 1 < n && data[i + 1] == '\n' {
				strings.write_byte(&field_sb, '\n')
				i += 2
			} else {
				strings.write_byte(&field_sb, ch)
				i += 1
			}
			continue
		}

		if at_field_start && ch == '"' {
			in_quotes = true
			at_field_start = false
			i += 1
			continue
		}

		if ch == ',' {
			append(&row, strings.clone(strings.to_string(field_sb), allocator))
			strings.builder_reset(&field_sb)
			at_field_start = true
			i += 1
			continue
		}

		if ch == '\r' || ch == '\n' {
			append(&row, strings.clone(strings.to_string(field_sb), allocator))
			strings.builder_reset(&field_sb)
			append(&rows, row[:])
			if len(rows) > MAX_CSV_IMPORT_ROWS + 16 {
				return nil, false
			}
			row = make([dynamic]string, 0, 16, allocator)
			at_field_start = true
			if ch == '\r' && i + 1 < n && data[i + 1] == '\n' {
				i += 2
			} else {
				i += 1
			}
			continue
		}

		strings.write_byte(&field_sb, ch)
		at_field_start = false
		i += 1
	}

	if in_quotes {
		return nil, false
	}
	if !at_field_start || len(row) > 0 || strings.builder_len(field_sb) > 0 {
		append(&row, strings.clone(strings.to_string(field_sb), allocator))
		append(&rows, row[:])
	}
	return rows[:], true
}

@(private="file")
CSV_Col_Map :: struct {
	company:   int,
	title:     int,
	comp:      int,
	fit_score: int,
	fit_tier:  int,
	stage:     int,
	work_mode: int,
	location:  int,
	source:    int,
	apply_url: int,
	age:       int,
	feedback:  int,
	why_fits:  int,
	notes:     int,
}

@(private="file")
init_col_map :: proc() -> CSV_Col_Map {
	return CSV_Col_Map{
		company   = -1,
		title     = -1,
		comp      = -1,
		fit_score = -1,
		fit_tier  = -1,
		stage     = -1,
		work_mode = -1,
		location  = -1,
		source    = -1,
		apply_url = -1,
		age       = -1,
		feedback  = -1,
		why_fits  = -1,
		notes     = -1,
	}
}

@(private="file")
detect_csv_header :: proc(rows: [][]string) -> (header_idx: int, cols: CSV_Col_Map, found: bool) {
	limit := min(len(rows), 10)
	for r_idx in 0 ..< limit {
		cm := init_col_map()
		for raw_cell, c_idx in rows[r_idx] {
			key := strings.to_lower(strings.trim_space(raw_cell), context.temp_allocator)
			switch key {
			case "company", "organization", "org":
				cm.company = c_idx
			case "title", "role", "job title", "position":
				cm.title = c_idx
			case "compensation", "salary", "comp", "salary range", "pay":
				cm.comp = c_idx
			case "fit score", "score", "match score":
				cm.fit_score = c_idx
			case "fit", "stretch", "role tier", "tier":
				cm.fit_tier = c_idx
			case "stage", "status", "application status":
				cm.stage = c_idx
			case "work mode", "work arrangement", "remote", "arrangement":
				cm.work_mode = c_idx
			case "location", "city":
				cm.location = c_idx
			case "source", "discovery source", "channel":
				cm.source = c_idx
			case "apply url", "link", "job posting url", "url", "posting url":
				cm.apply_url = c_idx
			case "age", "date added", "posted", "listing age":
				cm.age = c_idx
			case "feedback":
				cm.feedback = c_idx
			case "why it fits", "key alignment / fit notes", "alignment", "fit notes":
				cm.why_fits = c_idx
			case "notes", "personal notes":
				cm.notes = c_idx
			}
		}
		if cm.company >= 0 && cm.title >= 0 {
			return r_idx, cm, true
		}
	}
	return -1, init_col_map(), false
}

@(private="file")
cell_at :: proc(row: []string, idx: int) -> string {
	if idx < 0 || idx >= len(row) {
		return ""
	}
	return strings.trim_space(row[idx])
}

@(private="file")
extract_markdown_url :: proc(raw: string) -> string {
	t := strings.trim_space(raw)
	if strings.has_prefix(t, "[") {
		if mid := strings.index(t, "]("); mid > 0 {
			rest := t[mid + 2:]
			if close := strings.index_byte(rest, ')'); close > 0 {
				return strings.trim_space(rest[:close])
			}
		}
	}
	return t
}

@(private="file")
sanitize_import_apply_url :: proc(raw: string, allocator := context.allocator) -> string {
	extracted := extract_markdown_url(raw)
	if len(extracted) == 0 || !sys.validate_external_url(extracted) {
		return ""
	}
	return model.canonicalize_job_url(extracted, allocator)
}

@(private="file")
parse_pay_max_k :: proc(comp: string) -> int {
	if len(comp) == 0 {
		return 0
	}
	best := 0
	i := 0
	n := len(comp)
	for i < n {
		if comp[i] < '0' || comp[i] > '9' {
			i += 1
			continue
		}
		val := 0
		digits := 0
		for i < n && ((comp[i] >= '0' && comp[i] <= '9') || comp[i] == ',') {
			if comp[i] != ',' {
				if val < 10_000_000 {
					val = val * 10 + int(comp[i] - '0')
				}
				digits += 1
			}
			i += 1
		}
		is_k := i < n && (comp[i] == 'k' || comp[i] == 'K')
		if is_k {
			i += 1
			if val >= 20 && val <= 5000 && val > best {
				best = val
			}
		} else if val >= 20_000 && val <= 5_000_000 {
			k := val / 1000
			if k > best {
				best = k
			}
		}
		_ = digits
	}
	return best
}

@(private="file")
days_from_civil :: proc(y: int, m: int, d: int) -> int {
	yr := y - (1 if m <= 2 else 0)
	era := (yr if yr >= 0 else yr - 399) / 400
	yoe := yr - era * 400
	mp := m + (9 if m <= 2 else -3)
	doy := (153 * mp + 2) / 5 + d - 1
	doe := yoe * 365 + yoe / 4 - yoe / 100 + doy
	return era * 146097 + doe - 719468
}

@(private="file")
parse_age_days :: proc(raw: string) -> int {
	t := strings.to_lower(strings.trim_space(raw), context.temp_allocator)
	if len(t) == 0 || strings.contains(t, "today") || strings.contains(t, "just") {
		return 0
	}
	if strings.contains(t, "yesterday") {
		return 1
	}
	if len(t) >= 10 && t[4] == '-' && t[7] == '-' {
		y, yok := strconv.parse_int(t[0:4])
		m, mok := strconv.parse_int(t[5:7])
		d, dok := strconv.parse_int(t[8:10])
		if yok && mok && dok && y >= 1970 && y <= 2100 && m >= 1 && m <= 12 && d >= 1 && d <= 31 {
			now_y, now_mon, now_d := time.date(time.now())
			diff := days_from_civil(now_y, int(now_mon), now_d) - days_from_civil(y, m, d)
			return clamp(diff, 0, 3650)
		}
	}
	num := 0
	found := false
	unit_start := len(t)
	for i in 0 ..< len(t) {
		if t[i] >= '0' && t[i] <= '9' {
			num = num * 10 + int(t[i] - '0')
			found = true
			if num > 3650 {
				num = 3650
			}
		} else if found {
			unit_start = i
			break
		}
	}
	if !found {
		return 0
	}
	unit := strings.trim_space(t[unit_start:])
	if strings.has_prefix(unit, "mo") || strings.has_prefix(unit, "month") {
		return min(num * 30, 3650)
	}
	if strings.has_prefix(unit, "w") {
		return min(num * 7, 3650)
	}
	if strings.has_prefix(unit, "m") || strings.has_prefix(unit, "h") || strings.has_prefix(unit, "s") {
		return 0
	}
	return num
}

@(private="file")
parse_work_mode_fuzzy :: proc(raw: string) -> model.Work_Mode {
	low := strings.to_lower(strings.trim_space(raw), context.temp_allocator)
	if strings.contains(low, "hybrid") {
		return .Hybrid
	}
	if strings.contains(low, "on-site") || strings.contains(low, "onsite") || strings.contains(low, "in-office") {
		return .Onsite
	}
	return .Remote
}

parse_csv_roles :: proc(
	csv_data: string,
	allocator := context.allocator,
) -> (entries: []model.CSV_Role_Import, skipped_rows: int, err_msg: string, ok: bool) {
	if len(csv_data) == 0 {
		return nil, 0, strings.clone("CSV file is empty", allocator), false
	}
	if len(csv_data) > MAX_CSV_IMPORT_BYTES {
		return nil, 0, strings.clone("CSV file exceeds 16 MiB limit", allocator), false
	}
	cleaned := strip_utf8_bom(csv_data)
	rows, pok := parse_rfc4180_rows(cleaned, context.temp_allocator)
	if !pok {
		return nil, 0, strings.clone("Malformed CSV syntax or exceeds 10,000-row limit", allocator), false
	}
	header_idx, cols, found := detect_csv_header(rows)
	if !found {
		return nil, 0, strings.clone("Could not locate Company and Title/Role columns in CSV header", allocator), false
	}

	out := make([dynamic]model.CSV_Role_Import, 0, max(0, len(rows) - header_idx - 1), allocator)
	for r_idx := header_idx + 1; r_idx < len(rows); r_idx += 1 {
		row := rows[r_idx]
		if len(out) >= MAX_CSV_IMPORT_ROWS {
			for i in 0 ..< len(out) { model.destroy_csv_role_import(&out[i], allocator) }
			delete(out)
			return nil, 0, strings.clone("CSV exceeds 10,000 role rows limit", allocator), false
		}
		company := cell_at(row, cols.company)
		title := cell_at(row, cols.title)
		if len(company) == 0 && len(title) == 0 {
			continue
		}
		if len(company) == 0 || len(title) == 0 {
			skipped_rows += 1
			continue
		}

		comp_disp := cell_at(row, cols.comp)
		pay_k := parse_pay_max_k(comp_disp)

		fit_score := 80
		if fs_str := cell_at(row, cols.fit_score); len(fs_str) > 0 {
			fs_clean := strings.trim_right(fs_str, "%")
			if v, vok := strconv.parse_int(fs_clean); vok {
				fit_score = clamp(v, 0, 100)
			}
		}

		fit_tier := model.Fit_Tier.Solid_Fit
		if ft_str := strings.to_lower(cell_at(row, cols.fit_tier), context.temp_allocator); len(ft_str) > 0 {
			if strings.contains(ft_str, "stretch") || strings.contains(ft_str, "reach") {
				fit_tier = .Stretch
			}
		}

		stage := model.Stage.Up_Next
		stage_note := ""
		is_archived := false
		if st_raw := cell_at(row, cols.stage); len(st_raw) > 0 {
			st_low := strings.to_lower(st_raw, context.temp_allocator)
			if strings.contains(st_low, "offer") {
				stage = .Offer
			} else if strings.contains(st_low, "interview") {
				stage = .Interviewing
			} else if strings.contains(st_low, "applied") && !strings.contains(st_low, "not applied") {
				stage = .Applied
			} else if strings.contains(st_low, "reject") || strings.contains(st_low, "closed") || strings.contains(st_low, "archived") || strings.contains(st_low, "pass") {
				is_archived = true
				stage_note = st_raw
			} else {
				stage = .Up_Next
			}
		}

		wm_raw := cell_at(row, cols.work_mode)
		loc_raw := cell_at(row, cols.location)
		if len(loc_raw) == 0 && len(wm_raw) > 0 {
			loc_raw = wm_raw
		}
		work_mode := parse_work_mode_fuzzy(wm_raw if len(wm_raw) > 0 else loc_raw)

		age_lbl := cell_at(row, cols.age)
		age_days := parse_age_days(age_lbl)
		if len(age_lbl) == 0 {
			age_lbl = "Today"
		}

		fb := model.feedback_from_label(strings.to_lower(cell_at(row, cols.feedback), context.temp_allocator))
		src_lbl := cell_at(row, cols.source)
		if len(src_lbl) == 0 {
			src_lbl = "CSV Import"
		}
		url_clean := sanitize_import_apply_url(cell_at(row, cols.apply_url), allocator)
		why_txt := cell_at(row, cols.why_fits)
		note_txt := cell_at(row, cols.notes)

		append(&out, model.CSV_Role_Import{
			role = model.Role{
				company      = strings.clone(company, allocator),
				title        = strings.clone(title, allocator),
				comp_display = strings.clone(comp_disp, allocator) if len(comp_disp) > 0 else "",
				pay_max_k    = pay_k,
				location     = strings.clone(loc_raw, allocator) if len(loc_raw) > 0 else "",
				work_mode    = work_mode,
				fit_score    = fit_score,
				fit_tier     = fit_tier,
				age_label    = strings.clone(age_lbl, allocator),
				age_days     = age_days,
				stage        = stage,
				stage_note   = strings.clone(stage_note, allocator) if len(stage_note) > 0 else "",
				source       = strings.clone(src_lbl, allocator),
				apply_url    = url_clean,
				why_fits     = strings.clone(why_txt, allocator) if len(why_txt) > 0 else "",
				feedback     = fb,
				is_archived  = is_archived,
			},
			note_body = strings.clone(note_txt, allocator) if len(note_txt) > 0 else "",
		})
	}
	return out[:], skipped_rows, "", true
}

@(private="file")
is_safe_import_file_path :: proc(path: string) -> bool {
	if len(path) == 0 {
		return true
	}
	t := strings.trim_space(path)
	if len(t) == 0 || len(t) > 4096 || sys.has_control_bytes(t) || sys.has_dotdot_segment(t) {
		return false
	}
	if strings.has_prefix(t, `\\`) || strings.has_prefix(t, "//") || t[0] == '-' {
		return false
	}
	for i in 0 ..< len(t) {
		if t[i] == '"' || t[i] == ',' {
			return false
		}
	}
	if strings.has_prefix(t, "~/") || strings.has_prefix(t, `~\`) {
		return true
	}
	if t[0] == '/' {
		return true
	}
	return sys.validate_windows_local_path(t)
}

@(private="file")
is_valid_dns_label :: proc(s: string) -> bool {
	if len(s) == 0 || len(s) > 63 {
		return false
	}
	for i in 0 ..< len(s) {
		ch := s[i]
		is_alnum := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9')
		if i == 0 || i == len(s) - 1 {
			if !is_alnum {
				return false
			}
		} else {
			if !is_alnum && ch != '-' {
				return false
			}
		}
	}
	return true
}

@(private="file")
is_valid_board_slug_import :: proc(s: string) -> bool {
	if len(s) == 0 || len(s) > 80 {
		return false
	}
	if s == "." || s[0] == '.' || s[len(s) - 1] == '.' || strings.contains(s, "..") {
		return false
	}
	for i in 0 ..< len(s) {
		ch := s[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '.' || ch == '_' || ch == '-'
		if !ok {
			return false
		}
	}
	return true
}

@(private="file")
has_non_newline_control_bytes :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		ch := s[i]
		if ch == 0x7F || (ch < 0x20 && ch != '\n' && ch != '\r' && ch != '\t') {
			return true
		}
	}
	return false
}

@(private="file")
is_safe_import_job_source :: proc(kind: model.Job_Source_Kind, raw: string) -> bool {
	t := strings.trim_space(raw)
	if len(t) == 0 || len(t) > 1024 || sys.has_control_bytes(t) {
		return false
	}
	switch kind {
	case .Careers_URL, .RSS_Blog:
		return sys.validate_external_url(t)
	case .Ashby, .Greenhouse, .Lever, .SmartRecruiters, .Workable:
		return is_valid_board_slug_import(t)
	case .Recruitee, .Pinpoint:
		return is_valid_dns_label(t)
	case .HN_Algolia:
		return len(t) <= 256
	}
	return false
}

encode_workspace_json :: proc(
	snap: model.Workspace_Snapshot,
	allocator := context.allocator,
) -> (string, bool) {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(snap.roles) * 512 + 1024, allocator)
	strings.write_byte(&sb, '{')
	jnet.json_write_string_field(&sb, "format", EXPORT_JSON_VERSION, false)
	jnet.json_write_int_field(&sb, "schema_version", i64(snap.schema_version if snap.schema_version > 0 else 7), true)
	jnet.json_write_string_field(&sb, "exported_at", snap.exported_at, true)

	strings.write_string(&sb, `,"profile":{`)
	jnet.json_write_string_field(&sb, "slug", snap.profile.slug, false)
	jnet.json_write_string_field(&sb, "display_name", snap.profile.display_name, true)
	jnet.json_write_string_field(&sb, "first_name", snap.profile.first_name, true)
	jnet.json_write_string_field(&sb, "email", snap.profile.email, true)
	jnet.json_write_string_field(&sb, "monogram", snap.profile.monogram, true)
	jnet.json_write_string_field(&sb, "subtitle", snap.profile.subtitle, true)
	jnet.json_write_string_field(&sb, "agent_instructions", snap.profile.agent_instructions, true)
	jnet.json_write_string_field(&sb, "target_role", snap.profile.target_role, true)
	jnet.json_write_string_field(&sb, "target_location", snap.profile.target_location, true)
	jnet.json_write_string_field(&sb, "target_min_comp", snap.profile.target_min_comp, true)
	jnet.json_write_string_field(&sb, "base_cover_letter_path", snap.profile.base_cover_letter_path, true)
	jnet.json_write_int_field(&sb, "quote_idx", i64(snap.profile.quote_idx), true)
	strings.write_byte(&sb, '}')

	strings.write_string(&sb, `,"resumes":[`)
	for res, i in snap.resumes {
		if i > 0 { strings.write_byte(&sb, ',') }
		strings.write_byte(&sb, '{')
		jnet.json_write_string_field(&sb, "label", res.label, false)
		jnet.json_write_string_field(&sb, "mode", model.resume_mode_label(res.mode), true)
		jnet.json_write_string_field(&sb, "file_path", res.file_path, true)
		jnet.json_write_string_field(&sb, "body_text", res.body_text, true)
		jnet.json_write_bool_field(&sb, "is_primary", res.is_primary, true)
		strings.write_byte(&sb, '}')
	}
	strings.write_byte(&sb, ']')

	strings.write_string(&sb, `,"job_sources":[`)
	for src, i in snap.job_sources {
		if i > 0 { strings.write_byte(&sb, ',') }
		strings.write_byte(&sb, '{')
		jnet.json_write_string_field(&sb, "kind", model.job_source_kind_label(src.kind), false)
		jnet.json_write_string_field(&sb, "slug_or_url", src.slug_or_url, true)
		jnet.json_write_string_field(&sb, "label", src.label, true)
		jnet.json_write_bool_field(&sb, "enabled", src.enabled, true)
		jnet.json_write_bool_field(&sb, "auto_discovered", src.auto_discovered, true)
		strings.write_byte(&sb, '}')
	}
	strings.write_byte(&sb, ']')

	strings.write_string(&sb, `,"blocklist_rules":[`)
	for rule, i in snap.blocklist_rules {
		if i > 0 { strings.write_byte(&sb, ',') }
		strings.write_byte(&sb, '{')
		jnet.json_write_string_field(&sb, "scope", model.blocklist_scope_label(rule.scope), false)
		jnet.json_write_string_field(&sb, "pattern", rule.pattern, true)
		jnet.json_write_string_field(&sb, "note", rule.note, true)
		jnet.json_write_bool_field(&sb, "enabled", rule.enabled, true)
		strings.write_byte(&sb, '}')
	}
	strings.write_byte(&sb, ']')

	if snap.has_taste {
		t := snap.taste
		strings.write_string(&sb, `,"taste":{`)
		jnet.json_write_string_field(&sb, "target_titles", t.target_titles, false)
		jnet.json_write_string_field(&sb, "target_keywords", t.target_keywords, true)
		jnet.json_write_string_field(&sb, "avoid_keywords", t.avoid_keywords, true)
		jnet.json_write_string_field(&sb, "preferred_industries", t.preferred_industries, true)
		jnet.json_write_string_field(&sb, "avoided_industries", t.avoided_industries, true)
		jnet.json_write_string_field(&sb, "preferred_work_mode", model.work_mode_label(t.preferred_work_mode), true)
		jnet.json_write_int_field(&sb, "min_comp_k", i64(t.min_comp_k), true)
		jnet.json_write_string_field(&sb, "learned_boosts", t.learned_boosts, true)
		jnet.json_write_string_field(&sb, "learned_penalties", t.learned_penalties, true)
		jnet.json_write_string_field(&sb, "resume_hash", t.resume_hash, true)
		strings.write_byte(&sb, '}')
	}

	strings.write_string(&sb, `,"roles":[`)
	for entry, idx in snap.roles {
		if idx > 0 { strings.write_byte(&sb, ',') }
		r := entry.role
		strings.write_byte(&sb, '{')
		jnet.json_write_string_field(&sb, "slug", r.slug, false)
		jnet.json_write_string_field(&sb, "company", r.company, true)
		jnet.json_write_string_field(&sb, "title", r.title, true)
		jnet.json_write_string_field(&sb, "comp_display", r.comp_display, true)
		jnet.json_write_int_field(&sb, "pay_max_k", i64(r.pay_max_k), true)
		jnet.json_write_string_field(&sb, "location", r.location, true)
		jnet.json_write_string_field(&sb, "work_mode", model.work_mode_label(r.work_mode), true)
		jnet.json_write_int_field(&sb, "fit_score", i64(r.fit_score), true)
		jnet.json_write_string_field(&sb, "fit_tier", model.fit_tier_label(r.fit_tier), true)
		jnet.json_write_string_field(&sb, "age_label", r.age_label, true)
		jnet.json_write_int_field(&sb, "age_days", i64(r.age_days), true)
		jnet.json_write_string_field(&sb, "stage", model.stage_label(r.stage), true)
		jnet.json_write_string_field(&sb, "stage_note", r.stage_note, true)
		jnet.json_write_string_field(&sb, "source", r.source, true)
		jnet.json_write_string_field(&sb, "org_note", r.org_note, true)
		jnet.json_write_string_field(&sb, "apply_url", r.apply_url, true)
		jnet.json_write_string_field(&sb, "why_fits", r.why_fits, true)
		jnet.json_write_string_field(&sb, "vibe_source", r.vibe_source, true)
		jnet.json_write_string_field(&sb, "vibe_text", r.vibe_text, true)
		jnet.json_write_string_field(&sb, "stretch_note", r.stretch_note, true)
		jnet.json_write_string_field(&sb, "full_jd_mandate", r.full_jd_mandate, true)
		jnet.json_write_string_field(&sb, "full_jd_responsibilities", r.full_jd_responsibilities, true)
		jnet.json_write_string_field(&sb, "full_jd_requirements", r.full_jd_requirements, true)
		jnet.json_write_string_field(&sb, "full_jd_benefits", r.full_jd_benefits, true)
		jnet.json_write_string_field(&sb, "feedback", model.feedback_label(r.feedback), true)
		jnet.json_write_bool_field(&sb, "is_new", r.is_new, true)
		jnet.json_write_int_field(&sb, "sort_order", i64(r.sort_order), true)
		jnet.json_write_bool_field(&sb, "is_stale", r.is_stale, true)
		jnet.json_write_string_field(&sb, "last_checked_at", r.last_checked_at, true)
		jnet.json_write_string_field(&sb, "stale_reason", r.stale_reason, true)
		jnet.json_write_bool_field(&sb, "is_archived", r.is_archived, true)

		strings.write_string(&sb, `,"notes":[`)
		for nt, ni in entry.notes {
			if ni > 0 { strings.write_byte(&sb, ',') }
			strings.write_byte(&sb, '{')
			jnet.json_write_string_field(&sb, "body", nt.body, false)
			jnet.json_write_bool_field(&sb, "ai_learn", nt.ai_learn, true)
			jnet.json_write_string_field(&sb, "created_at", nt.created_at, true)
			strings.write_byte(&sb, '}')
		}
		strings.write_byte(&sb, ']')

		if entry.has_cover_letter {
			strings.write_string(&sb, `,"cover_letter":{`)
			jnet.json_write_string_field(&sb, "body", entry.cover_letter.body, false)
			jnet.json_write_string_field(&sb, "file_path", entry.cover_letter.file_path, true)
			jnet.json_write_bool_field(&sb, "saved", entry.cover_letter.saved, true)
			strings.write_byte(&sb, '}')
		}

		if entry.has_offer {
			o := entry.offer
			strings.write_string(&sb, `,"offer":{`)
			jnet.json_write_int_field(&sb, "base_salary", o.base_salary, false)
			jnet.json_write_int_field(&sb, "annual_bonus", o.annual_bonus, true)
			jnet.json_write_string_field(&sb, "equity", o.equity, true)
			jnet.json_write_int_field(&sb, "sign_on", o.sign_on, true)
			jnet.json_write_string_field(&sb, "deadline", o.deadline, true)
			jnet.json_write_string_field(&sb, "benefits", o.benefits, true)
			jnet.json_write_string_field(&sb, "notes", o.notes, true)
			strings.write_byte(&sb, '}')
		}

		strings.write_string(&sb, `,"vault_items":[`)
		for vt, vi in entry.vault_items {
			if vi > 0 { strings.write_byte(&sb, ',') }
			strings.write_byte(&sb, '{')
			jnet.json_write_string_field(&sb, "kind", model.vault_kind_label(vt.kind), false)
			jnet.json_write_string_field(&sb, "title", vt.title, true)
			jnet.json_write_string_field(&sb, "category", vt.category, true)
			jnet.json_write_string_field(&sb, "meta", vt.meta, true)
			jnet.json_write_string_field(&sb, "file_path", vt.file_path, true)
			jnet.json_write_string_field(&sb, "content", vt.content, true)
			jnet.json_write_bool_field(&sb, "ai_learn", vt.ai_learn, true)
			jnet.json_write_string_field(&sb, "created_at", vt.created_at, true)
			strings.write_byte(&sb, '}')
		}
		strings.write_byte(&sb, ']')

		strings.write_string(&sb, `,"prep_items":[`)
		for pr, pi in entry.prep_items {
			if pi > 0 { strings.write_byte(&sb, ',') }
			strings.write_byte(&sb, '{')
			jnet.json_write_string_field(&sb, "kind", model.prep_kind_label(pr.kind), false)
			jnet.json_write_string_field(&sb, "prompt", pr.prompt, true)
			jnet.json_write_string_field(&sb, "hint", pr.hint, true)
			jnet.json_write_string_field(&sb, "user_notes", pr.user_notes, true)
			jnet.json_write_string_field(&sb, "source", pr.source, true)
			jnet.json_write_bool_field(&sb, "done", pr.done, true)
			jnet.json_write_int_field(&sb, "sort_order", i64(pr.sort_order), true)
			strings.write_byte(&sb, '}')
		}
		strings.write_byte(&sb, ']')
		strings.write_byte(&sb, '}')
	}
	strings.write_byte(&sb, ']')

	strings.write_string(&sb, `,"discovery_leads":[`)
	for dl, di in snap.discovery_leads {
		if di > 0 { strings.write_byte(&sb, ',') }
		strings.write_byte(&sb, '{')
		jnet.json_write_string_field(&sb, "lead_key", dl.lead_key, false)
		jnet.json_write_string_field(&sb, "channel", dl.channel, true)
		jnet.json_write_string_field(&sb, "source", dl.source, true)
		jnet.json_write_string_field(&sb, "title", dl.title, true)
		jnet.json_write_string_field(&sb, "url", dl.url, true)
		jnet.json_write_string_field(&sb, "summary", dl.summary, true)
		jnet.json_write_string_field(&sb, "companies_mentioned", dl.companies_mentioned, true)
		jnet.json_write_string_field(&sb, "checked_at", dl.checked_at, true)
		strings.write_byte(&sb, '}')
	}
	strings.write_byte(&sb, ']')

	strings.write_string(&sb, `,"discovery_memory":[`)
	for dm, mi in snap.discovery_memory {
		if mi > 0 { strings.write_byte(&sb, ',') }
		strings.write_byte(&sb, '{')
		jnet.json_write_string_field(&sb, "canonical_key", dm.canonical_key, false)
		jnet.json_write_string_field(&sb, "company", dm.company, true)
		jnet.json_write_string_field(&sb, "title", dm.title, true)
		jnet.json_write_string_field(&sb, "url", dm.url, true)
		jnet.json_write_string_field(&sb, "status", model.discovery_memory_status_label(dm.status), true)
		jnet.json_write_string_field(&sb, "reason", dm.reason, true)
		jnet.json_write_string_field(&sb, "recheck_after", dm.recheck_after, true)
		jnet.json_write_string_field(&sb, "evaluated_at", dm.evaluated_at, true)
		jnet.json_write_string_field(&sb, "created_at", dm.created_at, true)
		strings.write_byte(&sb, '}')
	}
	strings.write_string(&sb, "]}")
	return strings.to_string(sb), true
}

@(private="file")
read_owned_str_field :: proc(sc: ^jnet.JSON_Scanner, dst: ^string, alloc: mem.Allocator) -> bool {
	s, ok := jnet.json_read_string(sc, context.temp_allocator)
	if !ok {
		return false
	}
	if len(dst^) > 0 {
		delete(dst^, alloc)
		dst^ = ""
	}
	if len(s) > 0 {
		dst^ = strings.clone(s, alloc)
	}
	return true
}

@(private="file")
parse_role_entry_json :: proc(sc: ^jnet.JSON_Scanner, alloc: mem.Allocator) -> (model.Role_Snapshot_Entry, string, bool) {
	if !jnet.json_expect_byte(sc, '{') {
		return {}, strings.clone("Expected role object", alloc), false
	}
	entry: model.Role_Snapshot_Entry
	notes := make([dynamic]model.Role_Note, 0, 0, alloc)
	vault := make([dynamic]model.Offer_Vault_Item, 0, 0, alloc)
	preps := make([dynamic]model.Prep_Item, 0, 0, alloc)

	cleanup := true
	defer if cleanup {
		for i in 0 ..< len(notes) { model.destroy_role_note(&notes[i], alloc) }
		delete(notes)
		for i in 0 ..< len(vault) { model.destroy_offer_vault_item(&vault[i], alloc) }
		delete(vault)
		for i in 0 ..< len(preps) { model.destroy_prep_item(&preps[i], alloc) }
		delete(preps)
		entry.notes = nil
		entry.vault_items = nil
		entry.prep_items = nil
		model.destroy_role_snapshot_entry(&entry, alloc)
	}

	first := true
	for key, has := jnet.json_object_next(sc, &first, context.temp_allocator); has; key, has = jnet.json_object_next(sc, &first, context.temp_allocator) {
		switch key {
		case "slug":                     if !read_owned_str_field(sc, &entry.role.slug, alloc) { return {}, strings.clone("Invalid role slug", alloc), false }
		case "company":                  if !read_owned_str_field(sc, &entry.role.company, alloc) { return {}, strings.clone("Invalid company", alloc), false }
		case "title":                    if !read_owned_str_field(sc, &entry.role.title, alloc) { return {}, strings.clone("Invalid title", alloc), false }
		case "comp_display":             if !read_owned_str_field(sc, &entry.role.comp_display, alloc) { return {}, strings.clone("Invalid comp_display", alloc), false }
		case "pay_max_k":
			if v, vok := jnet.json_read_i64(sc); vok { entry.role.pay_max_k = int(v) } else { return {}, strings.clone("Invalid pay_max_k", alloc), false }
		case "location":                 if !read_owned_str_field(sc, &entry.role.location, alloc) { return {}, strings.clone("Invalid location", alloc), false }
		case "work_mode":
			if s, sok := jnet.json_read_string(sc, context.temp_allocator); sok { entry.role.work_mode = model.work_mode_from_label(s) } else { return {}, strings.clone("Invalid work_mode", alloc), false }
		case "fit_score":
			if v, vok := jnet.json_read_i64(sc); vok { entry.role.fit_score = clamp(int(v), 0, 100) } else { return {}, strings.clone("Invalid fit_score", alloc), false }
		case "fit_tier":
			if s, sok := jnet.json_read_string(sc, context.temp_allocator); sok { entry.role.fit_tier = model.fit_tier_from_label(s) } else { return {}, strings.clone("Invalid fit_tier", alloc), false }
		case "age_label":                if !read_owned_str_field(sc, &entry.role.age_label, alloc) { return {}, strings.clone("Invalid age_label", alloc), false }
		case "age_days":
			if v, vok := jnet.json_read_i64(sc); vok { entry.role.age_days = max(0, int(v)) } else { return {}, strings.clone("Invalid age_days", alloc), false }
		case "stage":
			if s, sok := jnet.json_read_string(sc, context.temp_allocator); sok {
				st, _ := model.stage_from_label(s)
				entry.role.stage = st
			} else { return {}, strings.clone("Invalid stage", alloc), false }
		case "stage_note":               if !read_owned_str_field(sc, &entry.role.stage_note, alloc) { return {}, strings.clone("Invalid stage_note", alloc), false }
		case "source":                   if !read_owned_str_field(sc, &entry.role.source, alloc) { return {}, strings.clone("Invalid source", alloc), false }
		case "org_note":                 if !read_owned_str_field(sc, &entry.role.org_note, alloc) { return {}, strings.clone("Invalid org_note", alloc), false }
		case "apply_url":
			if s, sok := jnet.json_read_string(sc, context.temp_allocator); sok {
				if len(entry.role.apply_url) > 0 { delete(entry.role.apply_url, alloc) }
				entry.role.apply_url = sanitize_import_apply_url(s, alloc)
			} else { return {}, strings.clone("Invalid apply_url", alloc), false }
		case "why_fits":                 if !read_owned_str_field(sc, &entry.role.why_fits, alloc) { return {}, strings.clone("Invalid why_fits", alloc), false }
		case "vibe_source":              if !read_owned_str_field(sc, &entry.role.vibe_source, alloc) { return {}, strings.clone("Invalid vibe_source", alloc), false }
		case "vibe_text":                if !read_owned_str_field(sc, &entry.role.vibe_text, alloc) { return {}, strings.clone("Invalid vibe_text", alloc), false }
		case "stretch_note":             if !read_owned_str_field(sc, &entry.role.stretch_note, alloc) { return {}, strings.clone("Invalid stretch_note", alloc), false }
		case "full_jd_mandate":          if !read_owned_str_field(sc, &entry.role.full_jd_mandate, alloc) { return {}, strings.clone("Invalid mandate", alloc), false }
		case "full_jd_responsibilities": if !read_owned_str_field(sc, &entry.role.full_jd_responsibilities, alloc) { return {}, strings.clone("Invalid responsibilities", alloc), false }
		case "full_jd_requirements":     if !read_owned_str_field(sc, &entry.role.full_jd_requirements, alloc) { return {}, strings.clone("Invalid requirements", alloc), false }
		case "full_jd_benefits":         if !read_owned_str_field(sc, &entry.role.full_jd_benefits, alloc) { return {}, strings.clone("Invalid benefits", alloc), false }
		case "feedback":
			if s, sok := jnet.json_read_string(sc, context.temp_allocator); sok { entry.role.feedback = model.feedback_from_label(s) } else { return {}, strings.clone("Invalid feedback", alloc), false }
		case "is_new":
			if b, bok := jnet.json_read_bool(sc); bok { entry.role.is_new = b } else { return {}, strings.clone("Invalid is_new", alloc), false }
		case "sort_order":
			if v, vok := jnet.json_read_i64(sc); vok { entry.role.sort_order = int(v) } else { return {}, strings.clone("Invalid sort_order", alloc), false }
		case "is_stale":
			if b, bok := jnet.json_read_bool(sc); bok { entry.role.is_stale = b } else { return {}, strings.clone("Invalid is_stale", alloc), false }
		case "last_checked_at":          if !read_owned_str_field(sc, &entry.role.last_checked_at, alloc) { return {}, strings.clone("Invalid last_checked_at", alloc), false }
		case "stale_reason":             if !read_owned_str_field(sc, &entry.role.stale_reason, alloc) { return {}, strings.clone("Invalid stale_reason", alloc), false }
		case "is_archived":
			if b, bok := jnet.json_read_bool(sc); bok { entry.role.is_archived = b } else { return {}, strings.clone("Invalid is_archived", alloc), false }
		case "notes":
			if !jnet.json_expect_byte(sc, '[') { return {}, strings.clone("Invalid notes array", alloc), false }
			fa := true
			for jnet.json_array_next(sc, &fa) {
				if len(notes) >= MAX_JSON_ITEMS_PER_ROLE {
					return {}, strings.clone("Role notes exceed maximum allowed count", alloc), false
				}
				if !jnet.json_expect_byte(sc, '{') { return {}, strings.clone("Invalid note object", alloc), false }
				nt: model.Role_Note
				fn := true
				for nk, nh := jnet.json_object_next(sc, &fn, context.temp_allocator); nh; nk, nh = jnet.json_object_next(sc, &fn, context.temp_allocator) {
					switch nk {
					case "body":       if !read_owned_str_field(sc, &nt.body, alloc) { model.destroy_role_note(&nt, alloc); return {}, strings.clone("Invalid note body", alloc), false }
					case "ai_learn":   if b, bok := jnet.json_read_bool(sc); bok { nt.ai_learn = b } else { model.destroy_role_note(&nt, alloc); return {}, strings.clone("Invalid note ai_learn", alloc), false }
					case "created_at": if !read_owned_str_field(sc, &nt.created_at, alloc) { model.destroy_role_note(&nt, alloc); return {}, strings.clone("Invalid note created_at", alloc), false }
					case:              if !jnet.json_skip_value(sc) { model.destroy_role_note(&nt, alloc); return {}, strings.clone("Malformed note field", alloc), false }
					}
				}
				append(&notes, nt)
			}
		case "cover_letter":
			if !jnet.json_expect_byte(sc, '{') { return {}, strings.clone("Invalid cover_letter object", alloc), false }
			entry.has_cover_letter = true
			fc := true
			for ck, ch := jnet.json_object_next(sc, &fc, context.temp_allocator); ch; ck, ch = jnet.json_object_next(sc, &fc, context.temp_allocator) {
				switch ck {
				case "body":  if !read_owned_str_field(sc, &entry.cover_letter.body, alloc) { return {}, strings.clone("Invalid cover_letter body", alloc), false }
				case "file_path":
					if !read_owned_str_field(sc, &entry.cover_letter.file_path, alloc) { return {}, strings.clone("Invalid cover_letter file_path", alloc), false }
					if !is_safe_import_file_path(entry.cover_letter.file_path) {
						return {}, strings.clone("Unsafe path traversal in cover_letter file_path", alloc), false
					}
				case "saved": if b, bok := jnet.json_read_bool(sc); bok { entry.cover_letter.saved = b } else { return {}, strings.clone("Invalid cover_letter saved", alloc), false }
				case:         if !jnet.json_skip_value(sc) { return {}, strings.clone("Malformed cover_letter field", alloc), false }
				}
			}
		case "offer":
			if !jnet.json_expect_byte(sc, '{') { return {}, strings.clone("Invalid offer object", alloc), false }
			entry.has_offer = true
			fo := true
			for ok_k, oh := jnet.json_object_next(sc, &fo, context.temp_allocator); oh; ok_k, oh = jnet.json_object_next(sc, &fo, context.temp_allocator) {
				switch ok_k {
				case "base_salary":  if v, vok := jnet.json_read_i64(sc); vok { entry.offer.base_salary = v } else { return {}, strings.clone("Invalid base_salary", alloc), false }
				case "annual_bonus": if v, vok := jnet.json_read_i64(sc); vok { entry.offer.annual_bonus = v } else { return {}, strings.clone("Invalid annual_bonus", alloc), false }
				case "equity":       if !read_owned_str_field(sc, &entry.offer.equity, alloc) { return {}, strings.clone("Invalid equity", alloc), false }
				case "sign_on":      if v, vok := jnet.json_read_i64(sc); vok { entry.offer.sign_on = v } else { return {}, strings.clone("Invalid sign_on", alloc), false }
				case "deadline":     if !read_owned_str_field(sc, &entry.offer.deadline, alloc) { return {}, strings.clone("Invalid deadline", alloc), false }
				case "benefits":     if !read_owned_str_field(sc, &entry.offer.benefits, alloc) { return {}, strings.clone("Invalid benefits", alloc), false }
				case "notes":        if !read_owned_str_field(sc, &entry.offer.notes, alloc) { return {}, strings.clone("Invalid offer notes", alloc), false }
				case:                if !jnet.json_skip_value(sc) { return {}, strings.clone("Malformed offer field", alloc), false }
				}
			}
		case "vault_items":
			if !jnet.json_expect_byte(sc, '[') { return {}, strings.clone("Invalid vault_items array", alloc), false }
			fv := true
			for jnet.json_array_next(sc, &fv) {
				if len(vault) >= MAX_JSON_ITEMS_PER_ROLE {
					return {}, strings.clone("Role vault items exceed maximum allowed count", alloc), false
				}
				if !jnet.json_expect_byte(sc, '{') { return {}, strings.clone("Invalid vault item object", alloc), false }
				vt: model.Offer_Vault_Item
				fvo := true
				for vk, vh := jnet.json_object_next(sc, &fvo, context.temp_allocator); vh; vk, vh = jnet.json_object_next(sc, &fvo, context.temp_allocator) {
					switch vk {
					case "kind":
						if s, sok := jnet.json_read_string(sc, context.temp_allocator); sok { vt.kind = model.vault_kind_from_label(s) } else { model.destroy_offer_vault_item(&vt, alloc); return {}, strings.clone("Invalid vault kind", alloc), false }
					case "title":      if !read_owned_str_field(sc, &vt.title, alloc) { model.destroy_offer_vault_item(&vt, alloc); return {}, strings.clone("Invalid vault title", alloc), false }
					case "category":   if !read_owned_str_field(sc, &vt.category, alloc) { model.destroy_offer_vault_item(&vt, alloc); return {}, strings.clone("Invalid vault category", alloc), false }
					case "meta":       if !read_owned_str_field(sc, &vt.meta, alloc) { model.destroy_offer_vault_item(&vt, alloc); return {}, strings.clone("Invalid vault meta", alloc), false }
					case "file_path":
						if !read_owned_str_field(sc, &vt.file_path, alloc) { model.destroy_offer_vault_item(&vt, alloc); return {}, strings.clone("Invalid vault file_path", alloc), false }
						if !is_safe_import_file_path(vt.file_path) {
							model.destroy_offer_vault_item(&vt, alloc)
							return {}, strings.clone("Unsafe path traversal in vault file_path", alloc), false
						}
					case "content":    if !read_owned_str_field(sc, &vt.content, alloc) { model.destroy_offer_vault_item(&vt, alloc); return {}, strings.clone("Invalid vault content", alloc), false }
					case "ai_learn":   if b, bok := jnet.json_read_bool(sc); bok { vt.ai_learn = b } else { model.destroy_offer_vault_item(&vt, alloc); return {}, strings.clone("Invalid vault ai_learn", alloc), false }
					case "created_at": if !read_owned_str_field(sc, &vt.created_at, alloc) { model.destroy_offer_vault_item(&vt, alloc); return {}, strings.clone("Invalid vault created_at", alloc), false }
					case:              if !jnet.json_skip_value(sc) { model.destroy_offer_vault_item(&vt, alloc); return {}, strings.clone("Malformed vault field", alloc), false }
					}
				}
				append(&vault, vt)
			}
		case "prep_items":
			if !jnet.json_expect_byte(sc, '[') { return {}, strings.clone("Invalid prep_items array", alloc), false }
			fp := true
			for jnet.json_array_next(sc, &fp) {
				if len(preps) >= MAX_JSON_ITEMS_PER_ROLE {
					return {}, strings.clone("Role prep items exceed maximum allowed count", alloc), false
				}
				if !jnet.json_expect_byte(sc, '{') { return {}, strings.clone("Invalid prep item object", alloc), false }
				pr: model.Prep_Item
				fpo := true
				for pk, ph := jnet.json_object_next(sc, &fpo, context.temp_allocator); ph; pk, ph = jnet.json_object_next(sc, &fpo, context.temp_allocator) {
					switch pk {
					case "kind":
						if s, sok := jnet.json_read_string(sc, context.temp_allocator); sok { pr.kind = model.prep_kind_from_label(s) } else { model.destroy_prep_item(&pr, alloc); return {}, strings.clone("Invalid prep kind", alloc), false }
					case "prompt":     if !read_owned_str_field(sc, &pr.prompt, alloc) { model.destroy_prep_item(&pr, alloc); return {}, strings.clone("Invalid prep prompt", alloc), false }
					case "hint":       if !read_owned_str_field(sc, &pr.hint, alloc) { model.destroy_prep_item(&pr, alloc); return {}, strings.clone("Invalid prep hint", alloc), false }
					case "user_notes": if !read_owned_str_field(sc, &pr.user_notes, alloc) { model.destroy_prep_item(&pr, alloc); return {}, strings.clone("Invalid prep user_notes", alloc), false }
					case "source":     if !read_owned_str_field(sc, &pr.source, alloc) { model.destroy_prep_item(&pr, alloc); return {}, strings.clone("Invalid prep source", alloc), false }
					case "done":       if b, bok := jnet.json_read_bool(sc); bok { pr.done = b } else { model.destroy_prep_item(&pr, alloc); return {}, strings.clone("Invalid prep done", alloc), false }
					case "sort_order": if v, vok := jnet.json_read_i64(sc); vok { pr.sort_order = int(v) } else { model.destroy_prep_item(&pr, alloc); return {}, strings.clone("Invalid prep sort_order", alloc), false }
					case:              if !jnet.json_skip_value(sc) { model.destroy_prep_item(&pr, alloc); return {}, strings.clone("Malformed prep field", alloc), false }
					}
				}
				append(&preps, pr)
			}
		case:
			if !jnet.json_skip_value(sc) {
				return {}, strings.clone("Malformed role JSON field", alloc), false
			}
		}
	}

	if sc.err {
		return {}, strings.clone("Malformed role JSON", alloc), false
	}
	if len(notes) > 0 { entry.notes = notes[:] } else { delete(notes) }
	if len(vault) > 0 { entry.vault_items = vault[:] } else { delete(vault) }
	if len(preps) > 0 { entry.prep_items = preps[:] } else { delete(preps) }
	cleanup = false
	return entry, "", true
}

decode_workspace_json :: proc(
	raw: string,
	allocator := context.allocator,
) -> (model.Workspace_Snapshot, string, bool) {
	if len(raw) == 0 {
		return {}, strings.clone("JSON export is empty", allocator), false
	}
	if len(raw) > MAX_JSON_IMPORT_BYTES {
		return {}, strings.clone("JSON export exceeds 32 MiB size limit", allocator), false
	}

	sc := jnet.json_scanner_init(strip_utf8_bom(raw))
	if !jnet.json_expect_byte(&sc, '{') {
		return {}, strings.clone("Expected JSON object at root", allocator), false
	}

	snap: model.Workspace_Snapshot
	resumes := make([dynamic]model.Resume_Record, 0, 0, allocator)
	sources := make([dynamic]model.Job_Source, 0, 0, allocator)
	blocklist := make([dynamic]model.Blocklist_Rule, 0, 0, allocator)
	roles := make([dynamic]model.Role_Snapshot_Entry, 0, 0, allocator)
	discovery_leads := make([dynamic]model.Discovery_Lead, 0, 0, allocator)
	discovery_memory := make([dynamic]model.Discovery_Memory_Entry, 0, 0, allocator)

	cleanup := true
	defer if cleanup {
		for i in 0 ..< len(resumes) { model.destroy_resume_record(&resumes[i], allocator) }
		delete(resumes)
		for i in 0 ..< len(sources) { model.destroy_job_source(&sources[i], allocator) }
		delete(sources)
		for i in 0 ..< len(blocklist) { model.destroy_blocklist_rule(&blocklist[i], allocator) }
		delete(blocklist)
		for i in 0 ..< len(roles) { model.destroy_role_snapshot_entry(&roles[i], allocator) }
		delete(roles)
		for i in 0 ..< len(discovery_leads) { model.destroy_discovery_lead(&discovery_leads[i], allocator) }
		delete(discovery_leads)
		for i in 0 ..< len(discovery_memory) { model.destroy_discovery_memory_entry(&discovery_memory[i], allocator) }
		delete(discovery_memory)
		snap.resumes = nil
		snap.job_sources = nil
		snap.blocklist_rules = nil
		snap.roles = nil
		snap.discovery_leads = nil
		snap.discovery_memory = nil
		model.destroy_workspace_snapshot(&snap, allocator)
	}

	format_val := ""
	first := true
	for key, has := jnet.json_object_next(&sc, &first, context.temp_allocator); has; key, has = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		switch key {
		case "format":
			if s, sok := jnet.json_read_string(&sc, context.temp_allocator); sok {
				format_val = s
			} else {
				return {}, strings.clone("Invalid format field", allocator), false
			}
		case "schema_version":
			if v, vok := jnet.json_read_i64(&sc); vok {
				snap.schema_version = int(v)
			} else {
				return {}, strings.clone("Invalid schema_version field", allocator), false
			}
		case "exported_at":
			if !read_owned_str_field(&sc, &snap.exported_at, allocator) {
				return {}, strings.clone("Invalid exported_at field", allocator), false
			}
		case "profile":
			if !jnet.json_expect_byte(&sc, '{') { return {}, strings.clone("Invalid profile object", allocator), false }
			fp := true
			for pk, ph := jnet.json_object_next(&sc, &fp, context.temp_allocator); ph; pk, ph = jnet.json_object_next(&sc, &fp, context.temp_allocator) {
				switch pk {
				case "slug":         if !read_owned_str_field(&sc, &snap.profile.slug, allocator) { return {}, strings.clone("Invalid profile slug", allocator), false }
				case "display_name": if !read_owned_str_field(&sc, &snap.profile.display_name, allocator) { return {}, strings.clone("Invalid display_name", allocator), false }
				case "first_name":   if !read_owned_str_field(&sc, &snap.profile.first_name, allocator) { return {}, strings.clone("Invalid first_name", allocator), false }
				case "email":        if !read_owned_str_field(&sc, &snap.profile.email, allocator) { return {}, strings.clone("Invalid email", allocator), false }
				case "monogram":     if !read_owned_str_field(&sc, &snap.profile.monogram, allocator) { return {}, strings.clone("Invalid monogram", allocator), false }
				case "subtitle":           if !read_owned_str_field(&sc, &snap.profile.subtitle, allocator) { return {}, strings.clone("Invalid subtitle", allocator), false }
				case "agent_instructions":
					if !read_owned_str_field(&sc, &snap.profile.agent_instructions, allocator) { return {}, strings.clone("Invalid agent_instructions", allocator), false }
					if len(snap.profile.agent_instructions) > 8192 {
						return {}, strings.clone("agent_instructions exceeds 8192 byte limit", allocator), false
					}
				case "target_role":
					if !read_owned_str_field(&sc, &snap.profile.target_role, allocator) { return {}, strings.clone("Invalid target_role", allocator), false }
					if len(snap.profile.target_role) > 256 || sys.has_control_bytes(snap.profile.target_role) {
						return {}, strings.clone("Invalid target_role length or characters", allocator), false
					}
				case "target_location":
					if !read_owned_str_field(&sc, &snap.profile.target_location, allocator) { return {}, strings.clone("Invalid target_location", allocator), false }
					if len(snap.profile.target_location) > 256 || sys.has_control_bytes(snap.profile.target_location) {
						return {}, strings.clone("Invalid target_location length or characters", allocator), false
					}
				case "target_min_comp":
					if !read_owned_str_field(&sc, &snap.profile.target_min_comp, allocator) { return {}, strings.clone("Invalid target_min_comp", allocator), false }
					if len(snap.profile.target_min_comp) > 256 || sys.has_control_bytes(snap.profile.target_min_comp) {
						return {}, strings.clone("Invalid target_min_comp length or characters", allocator), false
					}
				case "base_cover_letter_path":
					if !read_owned_str_field(&sc, &snap.profile.base_cover_letter_path, allocator) { return {}, strings.clone("Invalid base_cover_letter_path", allocator), false }
					if !is_safe_import_file_path(snap.profile.base_cover_letter_path) {
						return {}, strings.clone("Unsafe path traversal in profile base_cover_letter_path", allocator), false
					}
				case "quote_idx":          if v, vok := jnet.json_read_i64(&sc); vok { snap.profile.quote_idx = int(v) } else { return {}, strings.clone("Invalid quote_idx", allocator), false }
				case:                if !jnet.json_skip_value(&sc) { return {}, strings.clone("Malformed profile field", allocator), false }
				}
			}
		case "resumes":
			if !jnet.json_expect_byte(&sc, '[') { return {}, strings.clone("Invalid resumes array", allocator), false }
			fr := true
			for jnet.json_array_next(&sc, &fr) {
				if len(resumes) >= MAX_JSON_IMPORT_RESUMES {
					return {}, strings.clone("JSON export exceeds maximum resume count", allocator), false
				}
				if !jnet.json_expect_byte(&sc, '{') { return {}, strings.clone("Invalid resume object", allocator), false }
				rec: model.Resume_Record
				fro := true
				for rk, rh := jnet.json_object_next(&sc, &fro, context.temp_allocator); rh; rk, rh = jnet.json_object_next(&sc, &fro, context.temp_allocator) {
					switch rk {
					case "label":      if !read_owned_str_field(&sc, &rec.label, allocator) { model.destroy_resume_record(&rec, allocator); return {}, strings.clone("Invalid resume label", allocator), false }
					case "mode":       if s, sok := jnet.json_read_string(&sc, context.temp_allocator); sok { rec.mode = model.resume_mode_from_label(s) } else { model.destroy_resume_record(&rec, allocator); return {}, strings.clone("Invalid resume mode", allocator), false }
					case "file_path":
						if !read_owned_str_field(&sc, &rec.file_path, allocator) { model.destroy_resume_record(&rec, allocator); return {}, strings.clone("Invalid resume file_path", allocator), false }
						if !is_safe_import_file_path(rec.file_path) {
							model.destroy_resume_record(&rec, allocator)
							return {}, strings.clone("Unsafe path traversal in resume file_path", allocator), false
						}
					case "body_text":  if !read_owned_str_field(&sc, &rec.body_text, allocator) { model.destroy_resume_record(&rec, allocator); return {}, strings.clone("Invalid resume body_text", allocator), false }
					case "is_primary": if b, bok := jnet.json_read_bool(&sc); bok { rec.is_primary = b } else { model.destroy_resume_record(&rec, allocator); return {}, strings.clone("Invalid resume is_primary", allocator), false }
					case:              if !jnet.json_skip_value(&sc) { model.destroy_resume_record(&rec, allocator); return {}, strings.clone("Malformed resume field", allocator), false }
					}
				}
				append(&resumes, rec)
			}
		case "job_sources":
			if !jnet.json_expect_byte(&sc, '[') { return {}, strings.clone("Invalid job_sources array", allocator), false }
			fs := true
			for jnet.json_array_next(&sc, &fs) {
				if len(sources) >= MAX_JSON_IMPORT_SOURCES {
					return {}, strings.clone("JSON export exceeds maximum job sources count", allocator), false
				}
				if !jnet.json_expect_byte(&sc, '{') { return {}, strings.clone("Invalid job_source object", allocator), false }
				js: model.Job_Source
				fso := true
				for sk, sh := jnet.json_object_next(&sc, &fso, context.temp_allocator); sh; sk, sh = jnet.json_object_next(&sc, &fso, context.temp_allocator) {
					switch sk {
					case "kind":            if s, sok := jnet.json_read_string(&sc, context.temp_allocator); sok { js.kind = model.job_source_kind_from_label(s) } else { model.destroy_job_source(&js, allocator); return {}, strings.clone("Invalid job source kind", allocator), false }
					case "slug_or_url":     if !read_owned_str_field(&sc, &js.slug_or_url, allocator) { model.destroy_job_source(&js, allocator); return {}, strings.clone("Invalid slug_or_url", allocator), false }
					case "label":           if !read_owned_str_field(&sc, &js.label, allocator) { model.destroy_job_source(&js, allocator); return {}, strings.clone("Invalid source label", allocator), false }
					case "enabled":         if b, bok := jnet.json_read_bool(&sc); bok { js.enabled = b } else { model.destroy_job_source(&js, allocator); return {}, strings.clone("Invalid source enabled", allocator), false }
					case "auto_discovered": if b, bok := jnet.json_read_bool(&sc); bok { js.auto_discovered = b } else { model.destroy_job_source(&js, allocator); return {}, strings.clone("Invalid source auto_discovered", allocator), false }
					case:                   if !jnet.json_skip_value(&sc) { model.destroy_job_source(&js, allocator); return {}, strings.clone("Malformed source field", allocator), false }
					}
				}
				if !is_safe_import_job_source(js.kind, js.slug_or_url) {
					model.destroy_job_source(&js, allocator)
					return {}, strings.clone("Invalid job source slug or URL in JSON export", allocator), false
				}
				append(&sources, js)
			}
		case "blocklist_rules":
			if !jnet.json_expect_byte(&sc, '[') { return {}, strings.clone("Invalid blocklist_rules array", allocator), false }
			fbl := true
			for jnet.json_array_next(&sc, &fbl) {
				if len(blocklist) >= MAX_JSON_IMPORT_BLOCKLIST_RULES {
					return {}, strings.clone("JSON export exceeds maximum blocklist rules count", allocator), false
				}
				if !jnet.json_expect_byte(&sc, '{') { return {}, strings.clone("Invalid blocklist rule object", allocator), false }
				rule := model.Blocklist_Rule{enabled = true}
				fblo := true
				for bk, bh := jnet.json_object_next(&sc, &fblo, context.temp_allocator); bh; bk, bh = jnet.json_object_next(&sc, &fblo, context.temp_allocator) {
					switch bk {
					case "scope":
						if s, sok := jnet.json_read_string(&sc, context.temp_allocator); sok {
							parsed_sc, sc_ok := model.blocklist_scope_from_label(s)
							if !sc_ok {
								model.destroy_blocklist_rule(&rule, allocator)
								return {}, strings.clone("Invalid blocklist rule scope", allocator), false
							}
							rule.scope = parsed_sc
						} else {
							model.destroy_blocklist_rule(&rule, allocator)
							return {}, strings.clone("Invalid blocklist rule scope", allocator), false
						}
					case "pattern":
						if !read_owned_str_field(&sc, &rule.pattern, allocator) {
							model.destroy_blocklist_rule(&rule, allocator)
							return {}, strings.clone("Invalid blocklist rule pattern", allocator), false
						}
					case "note":
						if !read_owned_str_field(&sc, &rule.note, allocator) {
							model.destroy_blocklist_rule(&rule, allocator)
							return {}, strings.clone("Invalid blocklist rule note", allocator), false
						}
					case "enabled":
						if b, bok := jnet.json_read_bool(&sc); bok {
							rule.enabled = b
						} else {
							model.destroy_blocklist_rule(&rule, allocator)
							return {}, strings.clone("Invalid blocklist rule enabled", allocator), false
						}
					case:
						if !jnet.json_skip_value(&sc) {
							model.destroy_blocklist_rule(&rule, allocator)
							return {}, strings.clone("Malformed blocklist rule field", allocator), false
						}
					}
				}
				pat_t := strings.trim_space(rule.pattern)
				if len(pat_t) == 0 || len(pat_t) > 256 || sys.has_control_bytes(pat_t) || len(rule.note) > 256 || sys.has_control_bytes(rule.note) {
					model.destroy_blocklist_rule(&rule, allocator)
					return {}, strings.clone("Invalid blocklist pattern in JSON export", allocator), false
				}
				append(&blocklist, rule)
			}
		case "taste":
			if !jnet.json_expect_byte(&sc, '{') { return {}, strings.clone("Invalid taste object", allocator), false }
			snap.has_taste = true
			ft := true
			for tk, th := jnet.json_object_next(&sc, &ft, context.temp_allocator); th; tk, th = jnet.json_object_next(&sc, &ft, context.temp_allocator) {
				switch tk {
				case "target_titles":        if !read_owned_str_field(&sc, &snap.taste.target_titles, allocator) { return {}, strings.clone("Invalid target_titles", allocator), false }
				case "target_keywords":      if !read_owned_str_field(&sc, &snap.taste.target_keywords, allocator) { return {}, strings.clone("Invalid target_keywords", allocator), false }
				case "avoid_keywords":       if !read_owned_str_field(&sc, &snap.taste.avoid_keywords, allocator) { return {}, strings.clone("Invalid avoid_keywords", allocator), false }
				case "preferred_industries": if !read_owned_str_field(&sc, &snap.taste.preferred_industries, allocator) { return {}, strings.clone("Invalid preferred_industries", allocator), false }
				case "avoided_industries":   if !read_owned_str_field(&sc, &snap.taste.avoided_industries, allocator) { return {}, strings.clone("Invalid avoided_industries", allocator), false }
				case "preferred_work_mode":  if s, sok := jnet.json_read_string(&sc, context.temp_allocator); sok { snap.taste.preferred_work_mode = model.work_mode_from_label(s) } else { return {}, strings.clone("Invalid preferred_work_mode", allocator), false }
				case "min_comp_k":           if v, vok := jnet.json_read_i64(&sc); vok { snap.taste.min_comp_k = int(v) } else { return {}, strings.clone("Invalid min_comp_k", allocator), false }
				case "learned_boosts":       if !read_owned_str_field(&sc, &snap.taste.learned_boosts, allocator) { return {}, strings.clone("Invalid learned_boosts", allocator), false }
				case "learned_penalties":    if !read_owned_str_field(&sc, &snap.taste.learned_penalties, allocator) { return {}, strings.clone("Invalid learned_penalties", allocator), false }
				case "resume_hash":          if !read_owned_str_field(&sc, &snap.taste.resume_hash, allocator) { return {}, strings.clone("Invalid resume_hash", allocator), false }
				case:                        if !jnet.json_skip_value(&sc) { return {}, strings.clone("Malformed taste field", allocator), false }
				}
			}
		case "roles":
			if !jnet.json_expect_byte(&sc, '[') { return {}, strings.clone("Invalid roles array", allocator), false }
			frl := true
			for jnet.json_array_next(&sc, &frl) {
				if len(roles) >= MAX_JSON_IMPORT_ROLES {
					return {}, strings.clone("JSON export exceeds maximum role count", allocator), false
				}
				entry, rerr, rok := parse_role_entry_json(&sc, allocator)
				if !rok {
					return {}, rerr, false
				}
				append(&roles, entry)
			}
		case "discovery_leads":
			if !jnet.json_expect_byte(&sc, '[') { return {}, strings.clone("Invalid discovery_leads array", allocator), false }
			fdl := true
			for jnet.json_array_next(&sc, &fdl) {
				if len(discovery_leads) >= MAX_JSON_IMPORT_LEADS {
					return {}, strings.clone("JSON export exceeds maximum discovery leads count", allocator), false
				}
				if !jnet.json_expect_byte(&sc, '{') { return {}, strings.clone("Invalid discovery lead object", allocator), false }
				dl: model.Discovery_Lead
				fdlo := true
				for dk, dh := jnet.json_object_next(&sc, &fdlo, context.temp_allocator); dh; dk, dh = jnet.json_object_next(&sc, &fdlo, context.temp_allocator) {
					switch dk {
					case "lead_key":            if !read_owned_str_field(&sc, &dl.lead_key, allocator) { model.destroy_discovery_lead(&dl, allocator); return {}, strings.clone("Invalid discovery lead_key", allocator), false }
					case "channel":             if !read_owned_str_field(&sc, &dl.channel, allocator) { model.destroy_discovery_lead(&dl, allocator); return {}, strings.clone("Invalid discovery lead channel", allocator), false }
					case "source":              if !read_owned_str_field(&sc, &dl.source, allocator) { model.destroy_discovery_lead(&dl, allocator); return {}, strings.clone("Invalid discovery lead source", allocator), false }
					case "title":               if !read_owned_str_field(&sc, &dl.title, allocator) { model.destroy_discovery_lead(&dl, allocator); return {}, strings.clone("Invalid discovery lead title", allocator), false }
					case "url":                 if !read_owned_str_field(&sc, &dl.url, allocator) { model.destroy_discovery_lead(&dl, allocator); return {}, strings.clone("Invalid discovery lead url", allocator), false }
					case "summary":             if !read_owned_str_field(&sc, &dl.summary, allocator) { model.destroy_discovery_lead(&dl, allocator); return {}, strings.clone("Invalid discovery lead summary", allocator), false }
					case "companies_mentioned": if !read_owned_str_field(&sc, &dl.companies_mentioned, allocator) { model.destroy_discovery_lead(&dl, allocator); return {}, strings.clone("Invalid discovery lead companies_mentioned", allocator), false }
					case "checked_at":          if !read_owned_str_field(&sc, &dl.checked_at, allocator) { model.destroy_discovery_lead(&dl, allocator); return {}, strings.clone("Invalid discovery lead checked_at", allocator), false }
					case:                       if !jnet.json_skip_value(&sc) { model.destroy_discovery_lead(&dl, allocator); return {}, strings.clone("Malformed discovery lead field", allocator), false }
					}
				}
				if len(dl.lead_key) > 1024 || len(dl.channel) > 128 || len(dl.source) > 256 || len(dl.title) > 512 || len(dl.url) > 2048 || len(dl.summary) > 4096 || len(dl.companies_mentioned) > 2048 || len(dl.checked_at) > 64 {
					model.destroy_discovery_lead(&dl, allocator)
					return {}, strings.clone("Discovery lead field exceeds maximum length", allocator), false
				}
				if sys.has_control_bytes(dl.lead_key) || sys.has_control_bytes(dl.channel) || sys.has_control_bytes(dl.source) || sys.has_control_bytes(dl.title) || sys.has_control_bytes(dl.url) || sys.has_control_bytes(dl.checked_at) || has_non_newline_control_bytes(dl.summary) || has_non_newline_control_bytes(dl.companies_mentioned) {
					model.destroy_discovery_lead(&dl, allocator)
					return {}, strings.clone("Invalid control characters in discovery lead", allocator), false
				}
				if len(strings.trim_space(dl.url)) > 0 {
					if !sys.validate_external_url(strings.trim_space(dl.url)) {
						model.destroy_discovery_lead(&dl, allocator)
						return {}, strings.clone("Invalid URL in discovery lead", allocator), false
					}
					canon := model.canonicalize_job_url(dl.url, allocator)
					delete(dl.url, allocator)
					dl.url = canon
				}
				append(&discovery_leads, dl)
			}
		case "discovery_memory":
			if !jnet.json_expect_byte(&sc, '[') { return {}, strings.clone("Invalid discovery_memory array", allocator), false }
			fdm := true
			for jnet.json_array_next(&sc, &fdm) {
				if len(discovery_memory) >= MAX_JSON_IMPORT_MEMORY {
					return {}, strings.clone("JSON export exceeds maximum discovery memory count", allocator), false
				}
				if !jnet.json_expect_byte(&sc, '{') { return {}, strings.clone("Invalid discovery memory object", allocator), false }
				dm: model.Discovery_Memory_Entry
				has_status := false
				fdmo := true
				for mk, mh := jnet.json_object_next(&sc, &fdmo, context.temp_allocator); mh; mk, mh = jnet.json_object_next(&sc, &fdmo, context.temp_allocator) {
					switch mk {
					case "canonical_key": if !read_owned_str_field(&sc, &dm.canonical_key, allocator) { model.destroy_discovery_memory_entry(&dm, allocator); return {}, strings.clone("Invalid discovery memory canonical_key", allocator), false }
					case "company":       if !read_owned_str_field(&sc, &dm.company, allocator) { model.destroy_discovery_memory_entry(&dm, allocator); return {}, strings.clone("Invalid discovery memory company", allocator), false }
					case "title":         if !read_owned_str_field(&sc, &dm.title, allocator) { model.destroy_discovery_memory_entry(&dm, allocator); return {}, strings.clone("Invalid discovery memory title", allocator), false }
					case "url":           if !read_owned_str_field(&sc, &dm.url, allocator) { model.destroy_discovery_memory_entry(&dm, allocator); return {}, strings.clone("Invalid discovery memory url", allocator), false }
					case "status":
						if s, sok := jnet.json_read_string(&sc, context.temp_allocator); sok {
							parsed_st, st_ok := model.discovery_memory_status_from_label(s)
							if !st_ok {
								model.destroy_discovery_memory_entry(&dm, allocator)
								return {}, strings.clone("Invalid discovery memory status", allocator), false
							}
							dm.status = parsed_st
							has_status = true
						} else {
							model.destroy_discovery_memory_entry(&dm, allocator)
							return {}, strings.clone("Invalid discovery memory status", allocator), false
						}
					case "reason":        if !read_owned_str_field(&sc, &dm.reason, allocator) { model.destroy_discovery_memory_entry(&dm, allocator); return {}, strings.clone("Invalid discovery memory reason", allocator), false }
					case "recheck_after": if !read_owned_str_field(&sc, &dm.recheck_after, allocator) { model.destroy_discovery_memory_entry(&dm, allocator); return {}, strings.clone("Invalid discovery memory recheck_after", allocator), false }
					case "evaluated_at":  if !read_owned_str_field(&sc, &dm.evaluated_at, allocator) { model.destroy_discovery_memory_entry(&dm, allocator); return {}, strings.clone("Invalid discovery memory evaluated_at", allocator), false }
					case "created_at":    if !read_owned_str_field(&sc, &dm.created_at, allocator) { model.destroy_discovery_memory_entry(&dm, allocator); return {}, strings.clone("Invalid discovery memory created_at", allocator), false }
					case:                 if !jnet.json_skip_value(&sc) { model.destroy_discovery_memory_entry(&dm, allocator); return {}, strings.clone("Malformed discovery memory field", allocator), false }
					}
				}
				if !has_status {
					model.destroy_discovery_memory_entry(&dm, allocator)
					return {}, strings.clone("Discovery memory entry missing status", allocator), false
				}
				if len(dm.canonical_key) > 1024 || len(dm.company) > 256 || len(dm.title) > 512 || len(dm.url) > 2048 || len(dm.reason) > 2048 || len(dm.recheck_after) > 64 || len(dm.evaluated_at) > 64 || len(dm.created_at) > 64 {
					model.destroy_discovery_memory_entry(&dm, allocator)
					return {}, strings.clone("Discovery memory field exceeds maximum length", allocator), false
				}
				if sys.has_control_bytes(dm.canonical_key) || sys.has_control_bytes(dm.company) || sys.has_control_bytes(dm.title) || sys.has_control_bytes(dm.url) || sys.has_control_bytes(dm.recheck_after) || sys.has_control_bytes(dm.evaluated_at) || sys.has_control_bytes(dm.created_at) || has_non_newline_control_bytes(dm.reason) {
					model.destroy_discovery_memory_entry(&dm, allocator)
					return {}, strings.clone("Invalid control characters in discovery memory entry", allocator), false
				}
				if len(strings.trim_space(dm.url)) > 0 {
					if !sys.validate_external_url(strings.trim_space(dm.url)) {
						model.destroy_discovery_memory_entry(&dm, allocator)
						return {}, strings.clone("Invalid URL in discovery memory entry", allocator), false
					}
					canon := model.canonicalize_job_url(dm.url, allocator)
					delete(dm.url, allocator)
					dm.url = canon
				}
				append(&discovery_memory, dm)
			}
		case:
			if !jnet.json_skip_value(&sc) {
				return {}, strings.clone("Malformed root JSON field", allocator), false
			}
		}
	}

	if sc.err || !jnet.json_at_end(&sc) {
		return {}, strings.clone("Malformed JSON syntax", allocator), false
	}
	if format_val != EXPORT_JSON_VERSION {
		return {}, strings.clone("Unsupported workspace export format version", allocator), false
	}

	if len(resumes) > 0 { snap.resumes = resumes[:] } else { delete(resumes) }
	if len(sources) > 0 { snap.job_sources = sources[:] } else { delete(sources) }
	if len(blocklist) > 0 { snap.blocklist_rules = blocklist[:] } else { delete(blocklist) }
	if len(roles) > 0 { snap.roles = roles[:] } else { delete(roles) }
	if len(discovery_leads) > 0 { snap.discovery_leads = discovery_leads[:] } else { delete(discovery_leads) }
	if len(discovery_memory) > 0 { snap.discovery_memory = discovery_memory[:] } else { delete(discovery_memory) }
	cleanup = false
	return snap, "", true
}
