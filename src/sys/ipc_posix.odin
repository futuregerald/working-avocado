#+build darwin, linux, freebsd, netbsd, openbsd
package sys

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"

IPC_Platform_Server :: struct {
	listen_fd: posix.FD,
	wake_pipe: [2]posix.FD,
}

when ODIN_OS == .Darwin {
	@(private="file")
	DARWIN_SO_NOSIGPIPE :: 0x1022

	foreign import libc "system:System.framework"
	@(default_calling_convention="c")
	foreign libc {
		getpeereid :: proc(s: posix.FD, euid: ^posix.uid_t, egid: ^posix.gid_t) -> c.int ---
		_NSGetExecutablePath :: proc(buf: [^]u8, bufsize: ^u32) -> c.int ---
	}
} else when ODIN_OS == .FreeBSD || ODIN_OS == .NetBSD || ODIN_OS == .OpenBSD {
	foreign import libc "system:c"
	@(default_calling_convention="c")
	foreign libc {
		getpeereid :: proc(s: posix.FD, euid: ^posix.uid_t, egid: ^posix.gid_t) -> c.int ---
	}
}

@(private="file")
ipc_posix_set_cloexec :: proc(fd: posix.FD) {
	if fd < 0 {
		return
	}
	_ = posix.fcntl(fd, .SETFD, c.int(posix.FD_CLOEXEC))
}

@(private="file")
ipc_posix_set_nosigpipe :: proc(fd: posix.FD) {
	if fd < 0 {
		return
	}
	when ODIN_OS == .Darwin {
		one := c.int(1)
		_ = posix.setsockopt(fd, posix.SOL_SOCKET, posix.Sock_Option(DARWIN_SO_NOSIGPIPE), &one, size_of(c.int))
	}
}

when ODIN_OS == .Linux {
	@(private="file")
	LINUX_SO_PEERCRED :: 17

	@(private="file")
	Linux_Ucred :: struct {
		pid: c.int,
		uid: c.uint,
		gid: c.uint,
	}
}

@(private="file")
ipc_posix_verify_peer_uid :: proc(fd: posix.FD) -> bool {
	my_uid := posix.geteuid()
	when ODIN_OS == .Darwin || ODIN_OS == .FreeBSD || ODIN_OS == .NetBSD || ODIN_OS == .OpenBSD {
		euid: posix.uid_t
		egid: posix.gid_t
		if getpeereid(fd, &euid, &egid) != 0 {
			return false
		}
		return euid == my_uid
	} else when ODIN_OS == .Linux {
		cred: Linux_Ucred
		clen := posix.socklen_t(size_of(Linux_Ucred))
		if posix.getsockopt(fd, posix.SOL_SOCKET, posix.Sock_Option(LINUX_SO_PEERCRED), &cred, &clen) != .OK {
			return false
		}
		return posix.uid_t(cred.uid) == my_uid
	} else {
		return false
	}
}

@(private="file")
ipc_posix_fill_sockaddr :: proc(addr: ^posix.sockaddr_un, path: string) -> (posix.socklen_t, bool) {
	if len(path) == 0 || len(path) >= len(addr.sun_path) {
		return 0, false
	}
	addr^ = {}
	addr.sun_family = .UNIX
	for i in 0 ..< len(path) {
		addr.sun_path[i] = c.char(path[i])
	}
	addr.sun_path[len(path)] = 0
	when ODIN_OS == .Darwin || ODIN_OS == .FreeBSD || ODIN_OS == .NetBSD || ODIN_OS == .OpenBSD {
		addr.sun_len = c.uchar(size_of(posix.sockaddr_un))
	}
	return posix.socklen_t(size_of(posix.sockaddr_un)), true
}

@(private="file")
ipc_posix_is_cancelled :: proc(stop_flag: ^bool, cancel_flag: ^bool) -> bool {
	if stop_flag != nil && sync.atomic_load(stop_flag) {
		return true
	}
	if cancel_flag != nil && sync.atomic_load(cancel_flag) {
		return true
	}
	return false
}

@(private="file")
ipc_posix_wait_fd :: proc(
	fd: posix.FD,
	want_write: bool,
	deadline: time.Tick,
	stop_flag: ^bool,
	cancel_flag: ^bool,
) -> bool {
	for {
		if ipc_posix_is_cancelled(stop_flag, cancel_flag) {
			return false
		}
		rem := time.tick_diff(time.tick_now(), deadline)
		if rem <= 0 {
			return false
		}
		slice_ms := int(time.duration_milliseconds(rem))
		if slice_ms > 100 {
			slice_ms = 100
		}
		if slice_ms < 1 {
			slice_ms = 1
		}
		pfd := posix.pollfd{
			fd     = fd,
			events = {.OUT} if want_write else {.IN},
		}
		rc := posix.poll(&pfd, 1, c.int(slice_ms))
		if rc > 0 {
			return true
		}
		if rc < 0 {
			if posix.errno() == .EINTR {
				continue
			}
			return false
		}
	}
}

@(private="file")
ipc_posix_write_all :: proc(
	fd: posix.FD,
	data: []u8,
	deadline: time.Tick,
	stop_flag: ^bool,
	cancel_flag: ^bool,
) -> bool {
	off := 0
	for off < len(data) {
		if !ipc_posix_wait_fd(fd, true, deadline, stop_flag, cancel_flag) {
			return false
		}
		rem := len(data) - off
		n: int
		when ODIN_OS == .Linux {
			n = int(posix.send(fd, raw_data(data[off:]), c.size_t(rem), {.NOSIGNAL}))
		} else {
			n = int(posix.send(fd, raw_data(data[off:]), c.size_t(rem), {}))
		}
		if n > 0 {
			off += n
			continue
		}
		if n < 0 && posix.errno() == .EINTR {
			continue
		}
		return false
	}
	return true
}

@(private="file")
ipc_posix_read_line :: proc(
	fd: posix.FD,
	deadline: time.Tick,
	stop_flag: ^bool,
	cancel_flag: ^bool,
	allocator: mem.Allocator,
) -> (string, bool) {
	buf := make([dynamic]u8, 0, 1024, allocator)
	tmp: [4096]u8
	for {
		if !ipc_posix_wait_fd(fd, false, deadline, stop_flag, cancel_flag) {
			delete(buf)
			return "", false
		}
		n := posix.read(fd, raw_data(tmp[:]), c.size_t(len(tmp)))
		if n < 0 {
			if posix.errno() == .EINTR {
				continue
			}
			delete(buf)
			return "", false
		}
		if n == 0 {
			if len(buf) == 0 {
				delete(buf)
				return "", false
			}
			return string(buf[:]), true
		}
		chunk := tmp[:int(n)]
		for b in chunk {
			if b == '\n' {
				return string(buf[:]), true
			}
			if b == '\r' {
				continue
			}
			if len(buf) >= IPC_MAX_LINE_BYTES {
				delete(buf)
				return "", false
			}
			append(&buf, b)
		}
	}
}

@(private="file")
ipc_posix_worker_proc :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	srv := cast(^IPC_Server)t.data
	if srv == nil {
		return
	}
	for !sync.atomic_load(&srv.stop_flag) {
		pfds := [2]posix.pollfd{
			{fd = srv.platform.listen_fd, events = {.IN}},
			{fd = srv.platform.wake_pipe[0], events = {.IN}},
		}
		rc := posix.poll(raw_data(pfds[:]), 2, 250)
		if rc < 0 {
			if posix.errno() == .EINTR {
				continue
			}
			break
		}
		if rc == 0 {
			continue
		}
		if .IN in pfds[1].revents || sync.atomic_load(&srv.stop_flag) {
			break
		}
		if !(.IN in pfds[0].revents) {
			continue
		}
		client_fd := posix.accept(srv.platform.listen_fd, nil, nil)
		if client_fd < 0 {
			continue
		}
		ipc_posix_set_cloexec(client_fd)
		ipc_posix_set_nosigpipe(client_fd)
		if !ipc_posix_verify_peer_uid(client_fd) {
			_ = posix.close(client_fd)
			continue
		}
		deadline := time.tick_add(time.tick_now(), time.Duration(IPC_DEFAULT_TIMEOUT_MS) * time.Millisecond)
		line, rok := ipc_posix_read_line(client_fd, deadline, &srv.stop_flag, srv.cancel_flag, context.temp_allocator)
		if rok && len(line) > 0 && srv.handler != nil {
			reply := srv.handler(srv.handler_user, line, context.temp_allocator)
			if len(reply) > 0 && len(reply) <= IPC_MAX_LINE_BYTES {
				out := strings.concatenate([]string{reply, "\n"}, context.temp_allocator)
				_ = ipc_posix_write_all(client_fd, transmute([]u8)out, deadline, &srv.stop_flag, srv.cancel_flag)
			}
		}
		_ = posix.close(client_fd)
		free_all(context.temp_allocator)
	}
}

@(private="package")
ipc_platform_server_start :: proc(srv: ^IPC_Server) -> bool {
	pid := os.get_pid()
	dir_path := ""
	created_dir := false
	mode_700 := posix.mode_t{.IRUSR, .IWUSR, .IXUSR}
	for _ in 0 ..< 16 {
		rand_hex, rok := ipc_generate_hex(8, context.temp_allocator)
		if !rok {
			return false
		}
		cand := fmt.tprintf("/tmp/wa-ipc-%d-%s", pid, rand_hex)
		cand_c, cerr := strings.clone_to_cstring(cand, context.temp_allocator)
		if cerr != nil {
			return false
		}
		if posix.mkdir(cand_c, mode_700) == .OK {
			dir_path = cand
			created_dir = true
			break
		}
		if posix.errno() != .EEXIST {
			return false
		}
	}
	if !created_dir {
		return false
	}

	dir_c, _ := strings.clone_to_cstring(dir_path, context.temp_allocator)
	dir_fd := posix.open(dir_c, {.NOFOLLOW})
	if dir_fd < 0 {
		_ = posix.rmdir(dir_c)
		return false
	}
	st: posix.stat_t
	stat_ok := posix.fstat(dir_fd, &st) == .OK
	_ = posix.close(dir_fd)
	if !stat_ok || !posix.S_ISDIR(st.st_mode) || st.st_uid != posix.geteuid() {
		_ = posix.rmdir(dir_c)
		return false
	}
	perm_mask := posix.mode_t{.IRUSR, .IWUSR, .IXUSR, .IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH}
	if (st.st_mode & perm_mask) != mode_700 {
		_ = posix.chmod(dir_c, mode_700)
		dir_fd2 := posix.open(dir_c, {.NOFOLLOW})
		if dir_fd2 < 0 {
			_ = posix.rmdir(dir_c)
			return false
		}
		st2: posix.stat_t
		ok2 := posix.fstat(dir_fd2, &st2) == .OK
		_ = posix.close(dir_fd2)
		if !ok2 || (st2.st_mode & perm_mask) != mode_700 {
			_ = posix.rmdir(dir_c)
			return false
		}
	}

	sock_path := fmt.tprintf("%s/s.sock", dir_path)
	sock_c, _ := strings.clone_to_cstring(sock_path, context.temp_allocator)

	lfd := posix.socket(.UNIX, .STREAM, .IP)
	if lfd < 0 {
		_ = posix.rmdir(dir_c)
		return false
	}
	ipc_posix_set_cloexec(lfd)
	ipc_posix_set_nosigpipe(lfd)

	addr: posix.sockaddr_un
	alen, aok := ipc_posix_fill_sockaddr(&addr, sock_path)
	if !aok || posix.bind(lfd, cast(^posix.sockaddr)&addr, alen) != .OK {
		_ = posix.close(lfd)
		_ = posix.rmdir(dir_c)
		return false
	}
	mode_600 := posix.mode_t{.IRUSR, .IWUSR}
	if posix.chmod(sock_c, mode_600) != .OK || posix.listen(lfd, 16) != .OK {
		_ = posix.close(lfd)
		_ = posix.unlink(sock_c)
		_ = posix.rmdir(dir_c)
		return false
	}

	wpipe: [2]posix.FD
	if posix.pipe(&wpipe) != .OK {
		_ = posix.close(lfd)
		_ = posix.unlink(sock_c)
		_ = posix.rmdir(dir_c)
		return false
	}
	ipc_posix_set_cloexec(wpipe[0])
	ipc_posix_set_cloexec(wpipe[1])

	srv.platform.listen_fd = lfd
	srv.platform.wake_pipe = wpipe
	srv.dir_path = strings.clone(dir_path, srv.allocator)
	srv.address = strings.clone(sock_path, srv.allocator)
	sync.atomic_store(&srv.stop_flag, false)

	w := thread.create(ipc_posix_worker_proc)
	if w == nil {
		_ = posix.close(wpipe[0])
		_ = posix.close(wpipe[1])
		_ = posix.close(lfd)
		_ = posix.unlink(sock_c)
		_ = posix.rmdir(dir_c)
		return false
	}
	w.data = srv
	srv.worker = w
	thread.start(w)
	return true
}

@(private="package")
ipc_platform_server_stop :: proc(srv: ^IPC_Server) {
	sync.atomic_store(&srv.stop_flag, true)
	b: [1]u8 = {'x'}
	_ = posix.write(srv.platform.wake_pipe[1], raw_data(b[:]), 1)
	if srv.worker != nil {
		thread.join(srv.worker)
		thread.destroy(srv.worker)
		srv.worker = nil
	}
	if srv.platform.listen_fd >= 0 {
		_ = posix.close(srv.platform.listen_fd)
		srv.platform.listen_fd = -1
	}
	if srv.platform.wake_pipe[0] >= 0 {
		_ = posix.close(srv.platform.wake_pipe[0])
		srv.platform.wake_pipe[0] = -1
	}
	if srv.platform.wake_pipe[1] >= 0 {
		_ = posix.close(srv.platform.wake_pipe[1])
		srv.platform.wake_pipe[1] = -1
	}
	if len(srv.address) > 0 {
		if sc, err := strings.clone_to_cstring(srv.address, context.temp_allocator); err == nil {
			_ = posix.unlink(sc)
		}
	}
	if len(srv.dir_path) > 0 {
		if dc, err := strings.clone_to_cstring(srv.dir_path, context.temp_allocator); err == nil {
			_ = posix.rmdir(dc)
		}
	}
}

@(private="package")
ipc_platform_client_call :: proc(
	address: string,
	request_line: string,
	timeout_ms: int,
	cancel_flag: ^bool,
	allocator: mem.Allocator,
) -> (string, bool) {
	fd := posix.socket(.UNIX, .STREAM, .IP)
	if fd < 0 {
		return "", false
	}
	defer _ = posix.close(fd)
	ipc_posix_set_cloexec(fd)
	ipc_posix_set_nosigpipe(fd)

	addr: posix.sockaddr_un
	alen, aok := ipc_posix_fill_sockaddr(&addr, address)
	if !aok {
		return "", false
	}
	if posix.connect(fd, cast(^posix.sockaddr)&addr, alen) != .OK {
		return "", false
	}
	if !ipc_posix_verify_peer_uid(fd) {
		return "", false
	}

	deadline := time.tick_add(time.tick_now(), time.Duration(timeout_ms) * time.Millisecond)
	payload := strings.concatenate([]string{request_line, "\n"}, context.temp_allocator)
	if !ipc_posix_write_all(fd, transmute([]u8)payload, deadline, nil, cancel_flag) {
		return "", false
	}
	return ipc_posix_read_line(fd, deadline, nil, cancel_flag, allocator)
}

@(private="package")
ipc_platform_current_executable_path :: proc(allocator: mem.Allocator) -> (string, bool) {
	when ODIN_OS == .Darwin {
		buf: [4096]u8
		sz := u32(len(buf))
		if _NSGetExecutablePath(raw_data(buf[:]), &sz) == 0 {
			end := 0
			for end < len(buf) && buf[end] != 0 {
				end += 1
			}
			if end > 0 {
				return strings.clone(string(buf[:end]), allocator), true
			}
		}
	} else when ODIN_OS == .Linux {
		buf: [4096]u8
		n := posix.readlink("/proc/self/exe", raw_data(buf[:]), c.size_t(len(buf) - 1))
		if n > 0 {
			return strings.clone(string(buf[:int(n)]), allocator), true
		}
	}
	if len(os.args) > 0 && len(os.args[0]) > 0 {
		return strings.clone(os.args[0], allocator), true
	}
	return "", false
}

@(private="package")
ipc_platform_verify_private_perms :: proc(dir_path: string, addr_path: string) -> bool {
	perm_mask := posix.mode_t{.IRUSR, .IWUSR, .IXUSR, .IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH}
	mode_600 := posix.mode_t{.IRUSR, .IWUSR}
	mode_700 := posix.mode_t{.IRUSR, .IWUSR, .IXUSR}
	addr_c, err1 := strings.clone_to_cstring(addr_path, context.temp_allocator)
	if err1 != nil {
		return false
	}
	st: posix.stat_t
	if posix.lstat(addr_c, &st) != .OK {
		return false
	}
	if (st.st_mode & perm_mask) != mode_600 {
		return false
	}
	dir_c, err2 := strings.clone_to_cstring(dir_path, context.temp_allocator)
	if err2 != nil {
		return false
	}
	dst: posix.stat_t
	if posix.lstat(dir_c, &dst) != .OK {
		return false
	}
	return (dst.st_mode & perm_mask) == mode_700
}
