package sec

import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"

Op_Ref :: struct {
	vault:     string,
	item:      string,
	section:   string,
	field:     string,
	canonical: string,
}

Op_Runner_Proc :: #type proc(user: rawptr, uri: string, timeout_ms: i32, allocator: mem.Allocator) -> (stdout: string, exit_code: int, err: Sec_Error)

@(private="package")
g_sec_proc_mu: sync.Mutex

@(private="file")
is_valid_op_segment :: proc(seg: string) -> bool {
	if len(seg) == 0 || seg[0] == '-' || seg == "." || seg == ".." {
		return false
	}
	if strings.contains(seg, "..") {
		return false
	}
	for i in 0 ..< len(seg) {
		ch := seg[i]
		if ch < 0x20 || ch == 0x7f {
			return false
		}
		switch ch {
		case ';', '|', '&', '`', '$', '>', '<', '\\', '\'', '"', '(', ')', '{', '}':
			return false
		}
	}
	return true
}

parse_op_uri :: proc(raw: string, allocator := context.temp_allocator) -> (Op_Ref, Sec_Error) {
	trimmed := strings.trim_space(raw)
	if len(trimmed) == 0 || len(trimmed) > 512 {
		return {}, .Invalid_Input
	}
	if !strings.has_prefix(trimmed, "op://") {
		return {}, .Invalid_Input
	}
	rest := trimmed[5:]
	parts := strings.split(rest, "/", context.temp_allocator)
	if len(parts) != 3 && len(parts) != 4 {
		return {}, .Invalid_Input
	}
	for seg in parts {
		if !is_valid_op_segment(seg) {
			return {}, .Invalid_Input
		}
	}
	if len(parts) == 3 {
		return Op_Ref{
			vault     = strings.clone(parts[0], allocator),
			item      = strings.clone(parts[1], allocator),
			section   = "",
			field     = strings.clone(parts[2], allocator),
			canonical = strings.clone(trimmed, allocator),
		}, .None
	}
	return Op_Ref{
		vault     = strings.clone(parts[0], allocator),
		item      = strings.clone(parts[1], allocator),
		section   = strings.clone(parts[2], allocator),
		field     = strings.clone(parts[3], allocator),
		canonical = strings.clone(trimmed, allocator),
	}, .None
}

@(private="package")
run_child_with_pipes :: proc(
	argv: []string,
	stdin_data: string,
	timeout_ms: i32,
	allocator := context.temp_allocator,
) -> (stdout_buf: []u8, stderr_buf: []u8, exit_code: int, err: Sec_Error) {
	eff_timeout := timeout_ms if timeout_ms > 0 else 10_000

	sync.mutex_lock(&g_sec_proc_mu)
	in_r, in_w, perr1 := os.pipe()
	if perr1 != nil {
		sync.mutex_unlock(&g_sec_proc_mu)
		return nil, nil, -1, .Process_Failed
	}
	out_r, out_w, perr2 := os.pipe()
	if perr2 != nil {
		_ = os.close(in_r)
		_ = os.close(in_w)
		sync.mutex_unlock(&g_sec_proc_mu)
		return nil, nil, -1, .Process_Failed
	}
	err_r, err_w, perr3 := os.pipe()
	if perr3 != nil {
		_ = os.close(in_r)
		_ = os.close(in_w)
		_ = os.close(out_r)
		_ = os.close(out_w)
		sync.mutex_unlock(&g_sec_proc_mu)
		return nil, nil, -1, .Process_Failed
	}

	clear_parent_pipe_inherit(in_w)
	clear_parent_pipe_inherit(out_r)
	clear_parent_pipe_inherit(err_r)

	proc_handle, serr := os.process_start(os.Process_Desc{
		command = argv,
		stdin   = in_r,
		stdout  = out_w,
		stderr  = err_w,
	})
	_ = os.close(in_r)
	_ = os.close(out_w)
	_ = os.close(err_w)
	sync.mutex_unlock(&g_sec_proc_mu)

	if serr != nil {
		_ = os.close(in_w)
		_ = os.close(out_r)
		_ = os.close(err_r)
		if serr == os.General_Error.Not_Exist {
			return nil, nil, -1, .Not_Installed
		}
		return nil, nil, -1, .Process_Failed
	}

	if len(stdin_data) > 0 {
		raw_in := transmute([]u8)stdin_data
		written := 0
		for written < len(raw_in) {
			n, werr := os.write(in_w, raw_in[written:])
			if werr != nil || n <= 0 {
				break
			}
			written += n
		}
	}
	_ = os.close(in_w)

	out_dyn := make([dynamic]u8, 0, 256, allocator)
	err_dyn := make([dynamic]u8, 0, 256, allocator)
	defer {
		_ = os.close(out_r)
		_ = os.close(err_r)
	}

	out_eof := false
	err_eof := false
	timed_out := false
	reaped := false
	state: os.Process_State
	start := time.tick_now()
	tmp: [4096]u8

	for !(out_eof && err_eof) {
		did_read := false
		if !out_eof {
			has, herr := os.pipe_has_data(out_r)
			if herr != nil {
				out_eof = true
			} else if has {
				n, rerr := os.read(out_r, tmp[:])
				if n > 0 {
					did_read = true
					if len(out_dyn) + n <= 64 * 1024 {
						append(&out_dyn, ..tmp[:n])
					}
				}
				if rerr != nil || n == 0 {
					out_eof = true
				}
			}
		}
		if !err_eof {
			has, herr := os.pipe_has_data(err_r)
			if herr != nil {
				err_eof = true
			} else if has {
				n, rerr := os.read(err_r, tmp[:])
				if n > 0 {
					did_read = true
					if len(err_dyn) + n <= 16 * 1024 {
						append(&err_dyn, ..tmp[:n])
					}
				}
				if rerr != nil || n == 0 {
					err_eof = true
				}
			}
		}
		wipe_bytes(tmp[:])

		elapsed_ms := int(time.duration_milliseconds(time.tick_since(start)))
		if elapsed_ms >= int(eff_timeout) {
			timed_out = true
			_ = os.process_kill(proc_handle)
			break
		}
		if !did_read {
			if st, werr := os.process_wait(proc_handle, 0); werr == nil {
				state = st
				reaped = true
				for !out_eof {
					has, herr := os.pipe_has_data(out_r)
					if herr != nil || !has {
						out_eof = true
						break
					}
					n, rerr := os.read(out_r, tmp[:])
					if n > 0 && len(out_dyn) + n <= 64 * 1024 {
						append(&out_dyn, ..tmp[:n])
					}
					if rerr != nil || n == 0 {
						out_eof = true
					}
				}
				for !err_eof {
					has, herr := os.pipe_has_data(err_r)
					if herr != nil || !has {
						err_eof = true
						break
					}
					n, rerr := os.read(err_r, tmp[:])
					if n > 0 && len(err_dyn) + n <= 16 * 1024 {
						append(&err_dyn, ..tmp[:n])
					}
					if rerr != nil || n == 0 {
						err_eof = true
					}
				}
				wipe_bytes(tmp[:])
				break
			}
			time.sleep(2 * time.Millisecond)
		}
	}

	if !reaped {
		st, werr := os.process_wait(proc_handle, 2 * time.Second)
		if werr != nil {
			_ = os.process_kill(proc_handle)
			st, _ = os.process_wait(proc_handle, 2 * time.Second)
		}
		state = st
	}
	if timed_out {
		wipe_bytes(out_dyn[:])
		wipe_bytes(err_dyn[:])
		delete(out_dyn)
		delete(err_dyn)
		return nil, nil, -1, .Timeout
	}
	return out_dyn[:], err_dyn[:], state.exit_code, .None
}

@(private="file")
default_op_runner :: proc(user: rawptr, uri: string, timeout_ms: i32, allocator: mem.Allocator) -> (string, int, Sec_Error) {
	_ = user
	argv := [4]string{"op", "read", "--no-newline", uri}
	stdout_b, stderr_b, exit_code, err := run_child_with_pipes(argv[:], "", timeout_ms, context.temp_allocator)
	defer wipe_bytes(stdout_b)
	defer wipe_bytes(stderr_b)
	if err != .None {
		return "", exit_code, err
	}
	if exit_code != 0 {
		return "", exit_code, .Process_Failed
	}
	return strings.clone(string(stdout_b), allocator), exit_code, .None
}

resolve_op_uri :: proc(
	raw: string,
	runner: Op_Runner_Proc = nil,
	user: rawptr = nil,
	timeout_ms: i32 = 10_000,
	allocator := context.allocator,
) -> (string, Sec_Error) {
	ref, perr := parse_op_uri(raw, context.temp_allocator)
	if perr != .None {
		return "", perr
	}
	eff_runner: Op_Runner_Proc = runner if runner != nil else default_op_runner
	out, exit_code, rerr := eff_runner(user, ref.canonical, timeout_ms, context.temp_allocator)
	if rerr != .None {
		out_mut := out
		wipe_bytes(transmute([]u8)out_mut)
		return "", rerr
	}
	if exit_code != 0 {
		out_mut := out
		wipe_bytes(transmute([]u8)out_mut)
		return "", .Process_Failed
	}
	trimmed := strings.trim_right(out, "\r\n")
	res := strings.clone(trimmed, allocator)
	out_mut := out
	wipe_bytes(transmute([]u8)out_mut)
	return res, .None
}
