#+build windows
package ai

import "core:os"
import "core:strings"
import "core:sys/windows"
import "core:time"

@(private="package")
clear_parent_pipe_inherit :: proc(f: ^os.File) {
	if f == nil {
		return
	}
	h := windows.HANDLE(os.fd(f))
	_ = windows.SetHandleInformation(h, windows.HANDLE_FLAG_INHERIT, 0)
}

@(private="package")
stop_child_process :: proc(p: os.Process) {
	_ = os.process_kill(p)
	_, _ = os.process_wait(p, 1 * time.Second)
}

@(private="package")
acp_path_list_sep :: proc() -> string {
	return ";"
}

@(private="package")
acp_exe_suffixes :: proc(allocator := context.temp_allocator) -> []string {
	out := make([]string, 3, allocator)
	out[0] = ".exe"
	out[1] = ".cmd"
	out[2] = ".bat"
	return out
}

@(private="package")
acp_is_executable_file :: proc(path: string) -> bool {
	if len(path) == 0 {
		return false
	}
	fi, err := os.stat(path, context.temp_allocator)
	if err != nil {
		return false
	}
	defer os.file_info_delete(fi, context.temp_allocator)
	return fi.type == .Regular
}

@(private="package")
acp_extra_bin_dirs :: proc(allocator := context.temp_allocator) -> []string {
	out := make([dynamic]string, 0, 6, allocator)
	local_app := strings.trim_right(strings.trim_space(os.get_env("LOCALAPPDATA", context.temp_allocator)), "\\/")
	user_prof := strings.trim_right(strings.trim_space(os.get_env("USERPROFILE", context.temp_allocator)), "\\/")
	app_data := strings.trim_right(strings.trim_space(os.get_env("APPDATA", context.temp_allocator)), "\\/")
	if len(local_app) > 0 {
		append(&out, strings.concatenate([]string{local_app, `\agy\bin`}, allocator))
		append(&out, strings.concatenate([]string{local_app, `\Programs\antigravity\bin`}, allocator))
	}
	if len(user_prof) > 0 {
		append(&out, strings.concatenate([]string{user_prof, `\.local\bin`}, allocator))
		append(&out, strings.concatenate([]string{user_prof, `\.cargo\bin`}, allocator))
		append(&out, strings.concatenate([]string{user_prof, `\.bun\bin`}, allocator))
	}
	if len(app_data) > 0 {
		append(&out, strings.concatenate([]string{app_data, `\npm`}, allocator))
	}
	return out[:]
}
