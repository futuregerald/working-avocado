#+build !windows
package ai

import "core:os"
import "core:strings"
import "core:time"

@(private="package")
clear_parent_pipe_inherit :: proc(f: ^os.File) {
	_ = f
}

@(private="package")
stop_child_process :: proc(p: os.Process) {
	_ = os.process_terminate(p)
	if _, err := os.process_wait(p, 250 * time.Millisecond); err == nil {
		return
	}
	_ = os.process_kill(p)
	_, _ = os.process_wait(p, 1 * time.Second)
}

@(private="package")
acp_path_list_sep :: proc() -> string {
	return ":"
}

@(private="package")
acp_exe_suffixes :: proc(allocator := context.temp_allocator) -> []string {
	_ = allocator
	return nil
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
	if fi.type != .Regular {
		return false
	}
	return (.Execute_User in fi.mode) || (.Execute_Group in fi.mode) || (.Execute_Other in fi.mode)
}

@(private="package")
acp_extra_bin_dirs :: proc(allocator := context.temp_allocator) -> []string {
	home := strings.trim_right(strings.trim_space(os.get_env("HOME", context.temp_allocator)), "/")
	out := make([dynamic]string, 0, 8, allocator)
	if len(home) > 0 {
		append(&out, strings.concatenate([]string{home, "/.local/bin"}, allocator))
		append(&out, strings.concatenate([]string{home, "/.antigravity/antigravity/bin"}, allocator))
		append(&out, strings.concatenate([]string{home, "/.bun/bin"}, allocator))
		append(&out, strings.concatenate([]string{home, "/.cargo/bin"}, allocator))
		append(&out, strings.concatenate([]string{home, "/bin"}, allocator))
	}
	append(&out, strings.clone("/opt/homebrew/bin", allocator))
	append(&out, strings.clone("/usr/local/bin", allocator))
	return out[:]
}
