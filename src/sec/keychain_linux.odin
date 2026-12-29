#+build linux, freebsd, openbsd, netbsd
package sec

import "core:mem"
import "core:strings"

@(private="file")
linux_get :: proc(user: rawptr, service, account: string, allocator: mem.Allocator) -> (string, Sec_Error) {
	_ = user
	if !validate_secret_label(service) || !validate_secret_label(account) {
		return "", .Invalid_Input
	}
	cmd := [5]string{"secret-tool", "lookup", "service", service, "account"}
	argv := [6]string{cmd[0], cmd[1], cmd[2], cmd[3], cmd[4], account}
	stdout_b, stderr_b, exit_code, err := run_child_with_pipes(argv[:], "", 10_000, context.temp_allocator)
	defer wipe_bytes(stdout_b)
	defer wipe_bytes(stderr_b)
	if err == .Not_Installed {
		return "", .Backend_Unavailable
	}
	if err != .None {
		return "", err
	}
	if exit_code != 0 {
		err_txt := strings.trim_space(string(stderr_b))
		if exit_code == 1 && len(err_txt) == 0 {
			return "", .Not_Found
		}
		return "", .Backend_Unavailable
	}
	trimmed := strings.trim_right(string(stdout_b), "\r\n")
	return strings.clone(trimmed, allocator), .None
}

@(private="file")
linux_set :: proc(user: rawptr, service, account, secret: string) -> Sec_Error {
	_ = user
	if !validate_secret_label(service) || !validate_secret_label(account) {
		return .Invalid_Input
	}
	argv := [8]string{"secret-tool", "store", "--label", "Working Avocado", "service", service, "account", account}
	stdout_b, stderr_b, exit_code, err := run_child_with_pipes(argv[:], secret, 10_000, context.temp_allocator)
	defer wipe_bytes(stdout_b)
	defer wipe_bytes(stderr_b)
	if err == .Not_Installed {
		return .Backend_Unavailable
	}
	if err != .None {
		return err
	}
	if exit_code != 0 {
		return .Backend_Unavailable
	}
	return .None
}

@(private="file")
linux_del :: proc(user: rawptr, service, account: string) -> Sec_Error {
	_ = user
	if !validate_secret_label(service) || !validate_secret_label(account) {
		return .Invalid_Input
	}
	argv := [6]string{"secret-tool", "clear", "service", service, "account", account}
	stdout_b, stderr_b, exit_code, err := run_child_with_pipes(argv[:], "", 10_000, context.temp_allocator)
	defer wipe_bytes(stdout_b)
	defer wipe_bytes(stderr_b)
	if err == .Not_Installed {
		return .Backend_Unavailable
	}
	if err != .None {
		return err
	}
	if exit_code != 0 {
		return .Not_Found
	}
	return .None
}

@(private="file")
linux_backend_name :: proc(user: rawptr) -> string {
	_ = user
	return "System Keychain"
}

@(private="package")
os_secret_store :: proc() -> Secret_Store {
	return Secret_Store{
		user         = nil,
		get          = linux_get,
		set          = linux_set,
		del          = linux_del,
		backend_name = linux_backend_name,
	}
}
