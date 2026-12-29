#+build !windows
package sec

import "core:os"

@(private="package")
clear_parent_pipe_inherit :: proc(f: ^os.File) {
	_ = f
}
