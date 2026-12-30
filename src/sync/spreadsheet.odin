package wa_sync

import "core:crypto"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "../model"
import "../sys"

IMPORT_SPREADSHEET_PY      :: #load("../../scripts/import_spreadsheet.py", string)
MAX_SPREADSHEET_FILE_BYTES :: 32 * 1024 * 1024
MAX_INSPECT_STDOUT_BYTES   :: 256 * 1024

@(private="file")
spreadsheet_ext_lower :: proc(path_lower: string) -> (string, bool) {
	if strings.has_suffix(path_lower, ".csv")  { return ".csv", true }
	if strings.has_suffix(path_lower, ".tsv")  { return ".tsv", true }
	if strings.has_suffix(path_lower, ".xlsx") { return ".xlsx", true }
	if strings.has_suffix(path_lower, ".json") { return ".json", true }
	return "", false
}

@(private="file")
has_sensitive_path_component :: proc(path: string) -> bool {
	norm, _ := strings.replace_all(path, "\\", "/", context.temp_allocator)
	low_full := strings.to_lower(norm, context.temp_allocator)
	if strings.has_prefix(low_full, "/etc/") || low_full == "/etc" ||
		strings.has_prefix(low_full, "/private/etc/") || low_full == "/private/etc" ||
		strings.has_prefix(low_full, "/proc/") || low_full == "/proc" ||
		strings.has_prefix(low_full, "/sys/") || low_full == "/sys" ||
		strings.has_prefix(low_full, "/dev/") || low_full == "/dev" ||
		strings.has_prefix(low_full, "c:/windows/") || low_full == "c:/windows" ||
		strings.contains(low_full, "/library/keychains/") || strings.has_suffix(low_full, "/library/keychains") {
		return true
	}
	segs := strings.split(norm, "/", context.temp_allocator)
	for seg in segs {
		t := strings.trim_space(seg)
		if len(t) == 0 {
			continue
		}
		if t[0] == '.' {
			return true
		}
	}
	return false
}

@(private="file")
split_parent_and_leaf :: proc(expanded: string) -> (parent: string, leaf: string, ok: bool) {
	trimmed := strings.trim_right(expanded, "/\\")
	if len(trimmed) == 0 {
		return "", "", false
	}
	slash := strings.last_index_byte(trimmed, '/')
	bslash := strings.last_index_byte(trimmed, '\\')
	cut := max(slash, bslash)
	if cut < 0 {
		return "", "", false
	}
	leaf = trimmed[cut + 1:]
	if len(leaf) == 0 {
		return "", "", false
	}
	if cut == 0 {
		parent = trimmed[:1]
	} else if cut == 2 && trimmed[1] == ':' {
		parent = trimmed[:3]
	} else {
		parent = trimmed[:cut]
	}
	return parent, leaf, true
}

@(private="file")
validate_and_read_spreadsheet :: proc(
	raw_path: string,
	allocator := context.temp_allocator,
) -> (resolved: string, ext: string, raw_bytes: []u8, err_msg: string, ok: bool) {
	trimmed := strings.trim_space(raw_path)
	if len(trimmed) == 0 {
		return "", "", nil, strings.clone("File path is required", allocator), false
	}
	if len(trimmed) > 4096 || sys.has_control_bytes(trimmed) || sys.has_dotdot_segment(trimmed) {
		return "", "", nil, strings.clone("Unsafe or invalid file path", allocator), false
	}
	if strings.has_prefix(trimmed, `\\`) || strings.has_prefix(trimmed, "//") || trimmed[0] == '-' || strings.contains(trimmed, "//") {
		return "", "", nil, strings.clone("Network, double-slash, or flag-like file paths are not allowed", allocator), false
	}
	if has_sensitive_path_component(trimmed) {
		return "", "", nil, strings.clone("Access to hidden or sensitive directories is blocked", allocator), false
	}

	expanded := sys.expand_home_path(trimmed, context.temp_allocator)
	if len(expanded) == 0 || sys.has_control_bytes(expanded) || sys.has_dotdot_segment(expanded) || strings.contains(expanded, "//") {
		return "", "", nil, strings.clone("Resolved file path is invalid", allocator), false
	}
	if has_sensitive_path_component(expanded) {
		return "", "", nil, strings.clone("Access to hidden or sensitive directories is blocked", allocator), false
	}

	parent_dir, leaf, split_ok := split_parent_and_leaf(expanded)
	if !split_ok || !sys.is_safe_single_filename(leaf) || leaf[0] == '.' {
		return "", "", nil, strings.clone("File path must be an absolute path with a safe filename", allocator), false
	}

	low_leaf := strings.to_lower(leaf, context.temp_allocator)
	ext_val, ext_ok := spreadsheet_ext_lower(low_leaf)
	if !ext_ok {
		return "", "", nil, strings.clone("Only .csv, .tsv, .xlsx, and .json files are supported", allocator), false
	}

	safe_dir, dir_ok := sys.validate_backup_folder(parent_dir, context.temp_allocator)
	if !dir_ok || len(safe_dir) == 0 {
		return "", "", nil, strings.clone("Parent directory failed symlink and path safety validation", allocator), false
	}

	canon_path := fmt.tprintf("%s/%s", strings.trim_right(safe_dir, "/\\"), leaf)
	if has_sensitive_path_component(canon_path) {
		return "", "", nil, strings.clone("Access to hidden or sensitive directories is blocked", allocator), false
	}

	if app_dir, has_app_dir := sys.default_app_data_dir(context.temp_allocator); has_app_dir && len(app_dir) > 0 {
		eff_app_dir := app_dir
		if safe_app, app_ok := sys.validate_backup_folder(app_dir, context.temp_allocator); app_ok && len(safe_app) > 0 {
			eff_app_dir = safe_app
		}
		app_norm, _ := strings.replace_all(eff_app_dir, "\\", "/", context.temp_allocator)
		exp_norm, _ := strings.replace_all(canon_path, "\\", "/", context.temp_allocator)
		app_low := strings.to_lower(strings.trim_right(app_norm, "/"), context.temp_allocator)
		exp_low := strings.to_lower(exp_norm, context.temp_allocator)
		if exp_low == app_low || strings.has_prefix(exp_low, strings.concatenate([]string{app_low, "/"}, context.temp_allocator)) {
			return "", "", nil, strings.clone("Importing from application internal data directory is not allowed", allocator), false
		}
	}

	data, read_ok := sys.read_regular_file_bounded(canon_path, MAX_SPREADSHEET_FILE_BYTES, allocator)
	if !read_ok {
		return "", "", nil, strings.clone("File could not be read as a regular non-symlink file under 32 MiB", allocator), false
	}

	return strings.clone(canon_path, allocator), ext_val, data, "", true
}

validate_spreadsheet_import_path :: proc(
	raw_path: string,
	allocator := context.temp_allocator,
) -> (resolved: string, err_msg: string, ok: bool) {
	res, _, raw, err, vok := validate_and_read_spreadsheet(raw_path, context.temp_allocator)
	if len(raw) > 0 {
		delete(raw, context.temp_allocator)
	}
	if !vok {
		return "", strings.clone(err, allocator), false
	}
	return strings.clone(res, allocator), "", true
}

@(private="file")
random_hex_token :: proc(allocator := context.temp_allocator) -> string {
	buf: [12]u8
	crypto.rand_bytes(buf[:])
	hex := "0123456789abcdef"
	out := make([]u8, len(buf) * 2, allocator)
	for b, i in buf {
		out[i * 2] = hex[b >> 4]
		out[i * 2 + 1] = hex[b & 0x0F]
	}
	return string(out)
}

@(private="file")
run_embedded_spreadsheet_py :: proc(
	sub_cmd: string,
	raw_bytes: []u8,
	ext: string,
	extra_args: []string,
	max_stdout: int,
	cancel_flag: ^bool,
	allocator: mem.Allocator,
) -> (stdout: string, err_msg: string, ok: bool) {
	py_bin, has_py := sys.find_executable_in_path([]string{"python3", "python"}, context.temp_allocator)
	if !has_py || len(py_bin) == 0 {
		return "", strings.clone("Python 3 is required to inspect or convert .xlsx/.tsv spreadsheets. Install Python 3 or export as .csv.", allocator), false
	}

	tmp_root, tmp_err := os.temp_dir(context.temp_allocator)
	if tmp_err != nil || len(tmp_root) == 0 {
		tmp_root = "/tmp"
	}
	tmp_root = strings.trim_right(tmp_root, "/\\")
	work_dir := fmt.tprintf("%s/wa-ss-%s", tmp_root, random_hex_token(context.temp_allocator))
	if !sys.ensure_private_dir(work_dir) {
		return "", strings.clone("Failed to create private temporary directory for spreadsheet helper", allocator), false
	}
	defer _ = os.remove(work_dir)

	script_path, wok := sys.write_private_file_atomic(work_dir, "import_spreadsheet.py", transmute([]u8)string(IMPORT_SPREADSHEET_PY), context.temp_allocator)
	if !wok || len(script_path) == 0 {
		return "", strings.clone("Failed to write temporary spreadsheet helper script", allocator), false
	}
	defer _ = os.remove(script_path)

	input_name := fmt.tprintf("input%s", ext)
	input_path, iok := sys.write_private_file_atomic(work_dir, input_name, raw_bytes, context.temp_allocator)
	if !iok || len(input_path) == 0 {
		return "", strings.clone("Failed to stage temporary spreadsheet input", allocator), false
	}
	defer _ = os.remove(input_path)

	argv := make([dynamic]string, 0, len(extra_args) + 6, context.temp_allocator)
	append(&argv, py_bin, "-I", "-B", script_path, sub_cmd, input_path)
	for a in extra_args {
		append(&argv, a)
	}

	out, exit_code, run_ok, run_err := sys.run_subprocess_bounded(argv[:], 30_000, max_stdout, cancel_flag, allocator)
	if !run_ok || exit_code != 0 {
		if len(out) > 0 { delete(out, allocator) }
		msg := run_err if len(run_err) > 0 else strings.clone("Spreadsheet helper exited with an error", allocator)
		return "", msg, false
	}
	if len(run_err) > 0 {
		delete(run_err, allocator)
	}
	return out, "", true
}

inspect_spreadsheet_file :: proc(
	path: string,
	sheet_name: string = "",
	allocator := context.allocator,
	cancel_flag: ^bool = nil,
) -> (json_summary: string, err_msg: string, ok: bool) {
	resolved, ext, raw_bytes, verr, vok := validate_and_read_spreadsheet(path, context.allocator)
	defer if len(resolved) > 0 { delete(resolved, context.allocator) }
	if !vok {
		msg := strings.clone(verr, allocator)
		if len(verr) > 0 { delete(verr, context.allocator) }
		return "", msg, false
	}
	defer delete(raw_bytes, context.allocator)

	extra := make([dynamic]string, 0, 2, context.temp_allocator)
	trimmed_sheet := strings.trim_space(sheet_name)
	if len(trimmed_sheet) > 0 {
		if sys.has_control_bytes(trimmed_sheet) || len(trimmed_sheet) > 128 {
			return "", strings.clone("Invalid sheet name", allocator), false
		}
		append(&extra, "--sheet", trimmed_sheet)
	}
	out, perr, pok := run_embedded_spreadsheet_py("inspect", raw_bytes, ext, extra[:], MAX_INSPECT_STDOUT_BYTES, cancel_flag, allocator)
	if !pok {
		return "", perr, false
	}
	return out, "", true
}

convert_spreadsheet_to_roles :: proc(
	path: string,
	column_map_json: string = "{}",
	sheet_name: string = "",
	allocator := context.allocator,
	cancel_flag: ^bool = nil,
) -> (entries: []model.CSV_Role_Import, skipped_rows: int, err_msg: string, ok: bool) {
	resolved, ext, raw_bytes, verr, vok := validate_and_read_spreadsheet(path, context.allocator)
	defer if len(resolved) > 0 { delete(resolved, context.allocator) }
	if !vok {
		msg := strings.clone(verr, allocator)
		if len(verr) > 0 { delete(verr, context.allocator) }
		return nil, 0, msg, false
	}
	defer delete(raw_bytes, context.allocator)

	eff_map := strings.trim_space(column_map_json)
	if len(eff_map) == 0 {
		eff_map = "{}"
	}
	if len(eff_map) > 8192 || sys.has_control_bytes(eff_map) {
		return nil, 0, strings.clone("Invalid column_map_json parameter", allocator), false
	}

	extra := make([dynamic]string, 0, 4, context.temp_allocator)
	append(&extra, "--map", eff_map)
	trimmed_sheet := strings.trim_space(sheet_name)
	if len(trimmed_sheet) > 0 {
		if sys.has_control_bytes(trimmed_sheet) || len(trimmed_sheet) > 128 {
			return nil, 0, strings.clone("Invalid sheet name", allocator), false
		}
		append(&extra, "--sheet", trimmed_sheet)
	}

	csv_out, perr, pok := run_embedded_spreadsheet_py("convert", raw_bytes, ext, extra[:], MAX_CSV_IMPORT_BYTES, cancel_flag, context.temp_allocator)
	if !pok {
		return nil, 0, strings.clone(perr, allocator), false
	}
	return parse_csv_roles(csv_out, allocator)
}
