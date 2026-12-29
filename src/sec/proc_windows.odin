#+build windows
package sec

import "core:os"
import "core:sys/windows"

@(private="package")
clear_parent_pipe_inherit :: proc(f: ^os.File) {
	if f == nil {
		return
	}
	h := windows.HANDLE(os.fd(f))
	_ = windows.SetHandleInformation(h, windows.HANDLE_FLAG_INHERIT, 0)
}
