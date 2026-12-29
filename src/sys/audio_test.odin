package sys

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

@(test)
test_mock_audio_capture_cap_and_drain :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	samples := make([]i16, 4000, context.temp_allocator)
	for i in 0 ..< len(samples) {
		samples[i] = 12000 if (i % 2 == 0) else -12000
	}
	mock: Mock_Audio_Capture
	mock_audio_capture_init(&mock, samples)
	defer mock_audio_capture_destroy(&mock)

	ops := mock_audio_capture_as_ops(&mock)
	ok, err := ops.start(ops.user)
	testing.expect(t, ok)
	testing.expect_value(t, err, "")
	testing.expect(t, ops.is_recording(ops.user))

	rms, elapsed, capped := ops.poll_level(ops.user)
	testing.expect(t, rms > 0.2 && rms <= 1.0)
	testing.expect_value(t, elapsed, 100)
	testing.expect(t, !capped)

	drained, dok := ops.stop_and_drain(ops.user, context.allocator)
	testing.expect(t, dok)
	defer delete(drained)
	testing.expect_value(t, len(drained), 4000)
	testing.expect(t, !ops.is_recording(ops.user))

	ok2, _ := ops.start(ops.user)
	testing.expect(t, ok2)
	ops.cancel(ops.user)
	testing.expect(t, !ops.is_recording(ops.user))
}

@(test)
test_secure_wipe_and_bounded_subprocess :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	dir := fmt.tprintf("/tmp/wa-wipe-test-%d", os.get_pid())
	testing.expect(t, ensure_private_dir(dir))
	defer _ = os.remove_all(dir)

	data := transmute([]u8)string("sensitive voice wav payload")
	fpath, wok := write_private_file_atomic(dir, "voice-test.wav", data, context.allocator)
	testing.expect(t, wok)
	defer delete(fpath)
	testing.expect(t, os.exists(fpath))
	testing.expect(t, secure_wipe_and_remove_file(fpath))
	testing.expect(t, !os.exists(fpath))

	when ODIN_OS != .Windows {
		argv := [2]string{"/bin/echo", "hello-voice"}
		stdout, code, ok, err := run_subprocess_bounded(argv[:], 5000, 4096, nil, context.allocator)
		defer if len(stdout) > 0 { delete(stdout) }
		defer if len(err) > 0 { delete(err) }
		testing.expect(t, ok)
		testing.expect_value(t, code, 0)
		testing.expect_value(t, strings.trim_space(stdout), "hello-voice")
	}
}
