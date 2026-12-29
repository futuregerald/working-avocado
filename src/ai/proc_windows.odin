#+build windows
package ai

import "core:os"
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
