#+build !windows
package ai

import "core:os"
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
