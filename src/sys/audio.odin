package sys

import "core:math"
import "core:mem"
import "core:sync"

AUDIO_SAMPLE_RATE :: 16000
AUDIO_MAX_SECONDS :: 60
AUDIO_MAX_SAMPLES :: AUDIO_SAMPLE_RATE * AUDIO_MAX_SECONDS
AUDIO_MAX_BYTES :: AUDIO_MAX_SAMPLES * size_of(i16)

Audio_Capture_Ops :: struct {
	user:           rawptr,
	start:          proc(user: rawptr) -> (bool, string),
	poll_level:     proc(user: rawptr) -> (rms: f32, elapsed_ms: int, at_cap: bool),
	stop_and_drain: proc(user: rawptr, allocator: mem.Allocator) -> ([]i16, bool),
	cancel:         proc(user: rawptr),
	is_recording:   proc(user: rawptr) -> bool,
	destroy:        proc(user: rawptr),
}

Mock_Audio_Capture :: struct {
	mu:            sync.Mutex,
	recording:     bool,
	fail_start:    bool,
	fail_message:  string,
	scripted:      [dynamic]i16,
	poll_steps:    int,
	step_ms:       int,
	allocator:     mem.Allocator,
}

mock_audio_capture_init :: proc(m: ^Mock_Audio_Capture, samples: []i16 = nil, allocator := context.allocator) {
	if m == nil {
		return
	}
	m^ = Mock_Audio_Capture{
		step_ms   = 100,
		allocator = allocator,
	}
	if len(samples) > 0 {
		take := min(len(samples), AUDIO_MAX_SAMPLES)
		m.scripted = make([dynamic]i16, take, take, allocator)
		copy(m.scripted[:], samples[:take])
	}
}

mock_audio_capture_set_samples :: proc(m: ^Mock_Audio_Capture, samples: []i16) {
	if m == nil {
		return
	}
	sync.mutex_lock(&m.mu)
	defer sync.mutex_unlock(&m.mu)
	clear(&m.scripted)
	take := min(len(samples), AUDIO_MAX_SAMPLES)
	if take > 0 {
		resize(&m.scripted, take)
		copy(m.scripted[:], samples[:take])
	}
}

mock_audio_capture_destroy :: proc(m: ^Mock_Audio_Capture) {
	if m == nil {
		return
	}
	sync.mutex_lock(&m.mu)
	delete(m.scripted)
	m.scripted = nil
	m.recording = false
	sync.mutex_unlock(&m.mu)
}

@(private="file")
compute_i16_rms :: proc(samples: []i16) -> f32 {
	if len(samples) == 0 {
		return 0
	}
	sum_sq: f64 = 0
	for s in samples {
		v := f64(s) / 32768.0
		sum_sq += v * v
	}
	r := math.sqrt(sum_sq / f64(len(samples)))
	return clamp(f32(r), 0, 1)
}

@(private="file")
mock_audio_start :: proc(user: rawptr) -> (bool, string) {
	m := cast(^Mock_Audio_Capture)user
	if m == nil {
		return false, "Audio capture unavailable"
	}
	sync.mutex_lock(&m.mu)
	defer sync.mutex_unlock(&m.mu)
	if m.fail_start {
		msg := m.fail_message if len(m.fail_message) > 0 else "Microphone unavailable"
		return false, msg
	}
	m.recording = true
	m.poll_steps = 0
	return true, ""
}

@(private="file")
mock_audio_poll_level :: proc(user: rawptr) -> (rms: f32, elapsed_ms: int, at_cap: bool) {
	m := cast(^Mock_Audio_Capture)user
	if m == nil {
		return 0, 0, false
	}
	sync.mutex_lock(&m.mu)
	defer sync.mutex_unlock(&m.mu)
	if !m.recording {
		return 0, 0, false
	}
	m.poll_steps += 1
	step := m.step_ms if m.step_ms > 0 else 100
	elapsed := m.poll_steps * step
	max_ms := AUDIO_MAX_SECONDS * 1000
	capped := elapsed >= max_ms || len(m.scripted) >= AUDIO_MAX_SAMPLES
	if elapsed > max_ms {
		elapsed = max_ms
	}
	lvl := compute_i16_rms(m.scripted[:])
	if lvl <= 0 && len(m.scripted) == 0 {
		lvl = 0.25
	}
	return lvl, elapsed, capped
}

@(private="file")
mock_audio_stop_and_drain :: proc(user: rawptr, allocator: mem.Allocator) -> ([]i16, bool) {
	m := cast(^Mock_Audio_Capture)user
	if m == nil {
		return nil, false
	}
	sync.mutex_lock(&m.mu)
	defer sync.mutex_unlock(&m.mu)
	if !m.recording {
		return nil, false
	}
	m.recording = false
	m.poll_steps = 0
	if len(m.scripted) == 0 {
		return nil, true
	}
	take := min(len(m.scripted), AUDIO_MAX_SAMPLES)
	out := make([]i16, take, allocator)
	copy(out, m.scripted[:take])
	return out, true
}

@(private="file")
mock_audio_cancel :: proc(user: rawptr) {
	m := cast(^Mock_Audio_Capture)user
	if m == nil {
		return
	}
	sync.mutex_lock(&m.mu)
	m.recording = false
	m.poll_steps = 0
	sync.mutex_unlock(&m.mu)
}

@(private="file")
mock_audio_is_recording :: proc(user: rawptr) -> bool {
	m := cast(^Mock_Audio_Capture)user
	if m == nil {
		return false
	}
	sync.mutex_lock(&m.mu)
	rec := m.recording
	sync.mutex_unlock(&m.mu)
	return rec
}

mock_audio_capture_as_ops :: proc(m: ^Mock_Audio_Capture) -> Audio_Capture_Ops {
	return Audio_Capture_Ops{
		user           = m,
		start          = mock_audio_start,
		poll_level     = mock_audio_poll_level,
		stop_and_drain = mock_audio_stop_and_drain,
		cancel         = mock_audio_cancel,
		is_recording   = mock_audio_is_recording,
		destroy        = nil,
	}
}
