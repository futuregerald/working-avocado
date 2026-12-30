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
is_allowed_spreadsheet_ext :: proc(path_lower: string) -> bool {
	return strings.has_suffix(path_lower, ".csv") ||
		strings.has_suffix(path_lower, ".tsv") ||
		strings.has_suffix(path_lower, ".xlsx") ||
		strings.has_suffix(path_lower, ".json")
}

@(private="file")
has_sensitive_path_component :: proc(path: string) -> bool {
	norm, _ := strings.replace_all(path, "\\", "/", context.temp_allocator)
	segs := strings.split(norm, "/", context.temp_allocator)
	for seg in segs {
		low := strings.to_lower(strings.trim_space(seg), context.temp_allocator)
		if low == ".ssh" || low == ".aws" || low == ".gnupg" || low == ".config" {
			return true
		}
		if strings.has_prefix(low, ".env") {
			return true
		}
	}
	return false
}

validate_spreadsheet_import_path :: proc(
	raw_path: string,
	allocator := context.temp_allocator,
) -> (resolved: string, err_msg: string, ok: bool) {
	trimmed := strings.trim_space(raw_path)
	if len(trimmed) == 0 {
		return "", strings.clone("File path is required", allocator), false
	}
	if len(trimmed) > 4096 || sys.has_control_bytes(trimmed) || sys.has_dotdot_segment(trimmed) {
		return "", strings.clone("Unsafe or invalid file path", allocator), false
	}
	if strings.has_prefix(trimmed, `\\`) || strings.has_prefix(trimmed, "//") || trimmed[0] == '-' {
		return "", strings.clone("Network or flag-like file paths are not allowed", allocator), false
	}
	if has_sensitive_path_component(trimmed) {
		return "", strings.clone("Access to sensitive configuration directories is blocked", allocator), false
	}

	expanded := sys.expand_home_path(trimmed, context.temp_allocator)
	if len(expanded) == 0 || sys.has_control_bytes(expanded) || sys.has_dotdot_segment(expanded) {
		return "", strings.clone("Resolved file path is invalid", allocator), false
	}
	if has_sensitive_path_component(expanded) {
		return "", strings.clone("Access to sensitive configuration directories is blocked", allocator), false
	}

	if app_dir, has_app_dir := sys.default_app_data_dir(context.temp_allocator); has_app_dir && len(app_dir) > 0 {
		app_norm, _ := strings.replace_all(app_dir, "\\", "/", context.temp_allocator)
		exp_norm, _ := strings.replace_all(expanded, "\\", "/", context.temp_allocator)
		app_low := strings.to_lower(strings.trim_right(app_norm, "/"), context.temp_allocator)
		exp_low := strings.to_lower(exp_norm, context.temp_allocator)
		if exp_low == app_low || strings.has_prefix(exp_low, strings.concatenate([]string{app_low, "/"}, context.temp_allocator)) {
			return "", strings.clone("Importing from application internal data directory is not allowed", allocator), false
		}
	}

	low_path := strings.to_lower(expanded, context.temp_allocator)
	if !is_allowed_spreadsheet_ext(low_path) {
		return "", strings.clone("Only .csv, .tsv, .xlsx, and .json files are supported", allocator), false
	}

	raw_bytes, read_ok := sys.read_regular_file_bounded(expanded, MAX_SPREADSHEET_FILE_BYTES, context.temp_allocator)
	if !read_ok {
		return "", strings.clone("File could not be read as a regular non-symlink file under 32 MiB", allocator), false
	}
	_ = raw_bytes

	return strings.clone(expanded, allocator), "", true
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
	sub_args: []string,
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

	argv := make([dynamic]string, 0, len(sub_args) + 4, context.temp_allocator)
	append(&argv, py_bin, "-I", "-B", script_path)
	for a in sub_args {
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
	resolved, verr, vok := validate_spreadsheet_import_path(path, context.temp_allocator)
	if !vok {
		return "", strings.clone(verr, allocator), false
	}
	args := make([dynamic]string, 0, 4, context.temp_allocator)
	append(&args, "inspect", resolved)
	trimmed_sheet := strings.trim_space(sheet_name)
	if len(trimmed_sheet) > 0 {
		if sys.has_control_bytes(trimmed_sheet) || len(trimmed_sheet) > 128 {
			return "", strings.clone("Invalid sheet name", allocator), false
		}
		append(&args, "--sheet", trimmed_sheet)
	}
	out, perr, pok := run_embedded_spreadsheet_py(args[:], MAX_INSPECT_STDOUT_BYTES, cancel_flag, allocator)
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
	resolved, verr, vok := validate_spreadsheet_import_path(path, context.temp_allocator)
	if !vok {
		return nil, 0, strings.clone(verr, allocator), false
	}
	eff_map := strings.trim_space(column_map_json)
	if len(eff_map) == 0 {
		eff_map = "{}"
	}
	if len(eff_map) > 8192 || sys.has_control_bytes(eff_map) {
		return nil, 0, strings.clone("Invalid column_map_json parameter", allocator), false
	}

	args := make([dynamic]string, 0, 6, context.temp_allocator)
	append(&args, "convert", resolved, "--map", eff_map)
	trimmed_sheet := strings.trim_space(sheet_name)
	if len(trimmed_sheet) > 0 {
		if sys.has_control_bytes(trimmed_sheet) || len(trimmed_sheet) > 128 {
			return nil, 0, strings.clone("Invalid sheet name", allocator), false
		}
		append(&args, "--sheet", trimmed_sheet)
	}

	csv_out, perr, pok := run_embedded_spreadsheet_py(args[:], MAX_CSV_IMPORT_BYTES, cancel_flag, context.temp_allocator)
	if !pok {
		return nil, 0, strings.clone(perr, allocator), false
	}
	return parse_csv_roles(csv_out, allocator)
}
