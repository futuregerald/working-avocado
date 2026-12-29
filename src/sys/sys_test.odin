package sys

import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"

@(test)
test_validate_external_url :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	testing.expect(t, validate_external_url("https://jobs.ashbyhq.com/northstar-cloud/runtime"))
	testing.expect(t, validate_external_url("http://localhost:8080/apply"))
	testing.expect(t, validate_external_url("  HTTPS://Example.com/careers  "))

	testing.expect(t, !validate_external_url(""))
	testing.expect(t, !validate_external_url("file:///etc/passwd"))
	testing.expect(t, !validate_external_url("javascript:alert(1)"))
	testing.expect(t, !validate_external_url("data:text/html,<script>alert(1)</script>"))
	testing.expect(t, !validate_external_url("https://example.com/a\nb"))
	testing.expect(t, !validate_external_url("https://example.com/a\rb"))
	testing.expect(t, !validate_external_url("https://example.com/a\x00b"))
	testing.expect(t, !validate_external_url("https://"))
	testing.expect(t, !validate_external_url("https:///no-host"))
}

@(test)
test_ensure_private_dir_and_file_perms :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	base := fmt.tprintf("/tmp/wa-sys-test-%d", time.now()._nsec)
	file_path := fmt.tprintf("%s/private.db", base)
	defer {
		_ = os.remove(file_path)
		_ = os.remove(base)
	}

	testing.expect(t, ensure_private_dir(base))
	err := os.write_entire_file(file_path, transmute([]u8)string("ok"))
	testing.expect(t, err == nil)
	testing.expect(t, ensure_private_file(file_path))

	when ODIN_OS != .Windows {
		dfi, derr := os.lstat(base, context.temp_allocator)
		testing.expect(t, derr == nil)
		defer os.file_info_delete(dfi, context.temp_allocator)
		testing.expect_value(t, dfi.mode, os.perm(0o700))

		ffi, ferr := os.lstat(file_path, context.temp_allocator)
		testing.expect(t, ferr == nil)
		defer os.file_info_delete(ffi, context.temp_allocator)
		testing.expect_value(t, ffi.mode, os.perm(0o600))
	}
}

@(test)
test_mock_platform_ops_and_file_pick_slot :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mock: Mock_Platform_Ops
	mock_platform_init(&mock)
	defer mock_platform_destroy(&mock)

	ops := mock_platform_ops(&mock)
	testing.expect(t, ops.open_url(ops.user, "https://jobs.ashbyhq.com/co/role"))
	testing.expect(t, !ops.open_url(ops.user, "file:///tmp/bad"))
	testing.expect_value(t, len(mock.opened_urls), 1)
	testing.expect_value(t, mock.opened_urls[0], "https://jobs.ashbyhq.com/co/role")

	testing.expect(t, ops.reveal_in_file_manager(ops.user, "~/Documents/Resume.pdf"))
	testing.expect_value(t, len(mock.revealed_paths), 1)
	testing.expect_value(t, mock.revealed_paths[0], "~/Documents/Resume.pdf")

	slot: File_Pick_Slot
	mock_platform_set_next_pick(&mock, "/tmp/picked_resume.pdf")
	file_pick_arm(&slot, .Resume, 7, 42)
	testing.expect(t, ops.pick_file(ops.user, "Choose Resume", "~", file_pick_deliver, &slot))
	testing.expect_value(t, mock.pick_count, 1)

	res, has := file_pick_poll(&slot)
	testing.expect(t, has)
	testing.expect(t, res.ok)
	testing.expect_value(t, res.target_kind, File_Pick_Target_Kind.Resume)
	testing.expect_value(t, res.target_profile_id, i64(7))
	testing.expect_value(t, res.target_role_id, i64(42))
	testing.expect_value(t, res.path, "/tmp/picked_resume.pdf")

	_, has2 := file_pick_poll(&slot)
	testing.expect(t, !has2)
}
