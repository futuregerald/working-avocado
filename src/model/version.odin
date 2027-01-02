package model

import "core:fmt"
import "core:strings"

APP_VERSION :: #config(APP_VERSION, "1.1.0")
APP_BUILD_SHA :: #config(APP_BUILD_SHA, "dev")

app_version_display :: proc(allocator := context.temp_allocator) -> string {
	ver := strings.trim_space(APP_VERSION)
	sha := strings.trim_space(APP_BUILD_SHA)
	if len(ver) == 0 {
		ver = "1.1.0"
	}
	if len(sha) == 0 {
		return fmt.aprintf("v%s", ver, allocator = allocator)
	}
	return fmt.aprintf("v%s · %s", ver, sha, allocator = allocator)
}

app_version_cli_line :: proc(allocator := context.temp_allocator) -> string {
	ver := strings.trim_space(APP_VERSION)
	sha := strings.trim_space(APP_BUILD_SHA)
	if len(ver) == 0 {
		ver = "1.1.0"
	}
	if len(sha) == 0 {
		return fmt.aprintf("Working Avocado v%s", ver, allocator = allocator)
	}
	return fmt.aprintf("Working Avocado v%s (%s)", ver, sha, allocator = allocator)
}
