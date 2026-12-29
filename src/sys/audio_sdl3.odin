package sys

import "core:c"
import "core:math"
import "core:mem"
import "core:sync"
import "core:time"
import "vendor:sdl3"

@(private="file")
SDL3_Audio_Capture :: struct {
	mu:              sync.Mutex,
	stream:          ^sdl3.AudioStream,
	recording:       bool,
	we_inited_audio: bool,
	started_tick:    time.Tick,
	last_rms:        f32,
	samples:         [dynamic]i16,
	allocator:       mem.Allocator,
}

@(private="file")
sdl3_compute_rms :: proc(samples: []i16) -> f32 {
	if len(samples) == 0 {
		return 0
	}
	sum_sq: f64 = 0
	for s in samples {
		v := f64(s) / 32768.0
		sum_sq += v * v
	}
	return clamp(f32(math.sqrt(sum_sq / f64(len(samples)))), 0, 1)
}

@(private="file")
sdl3_drain_locked :: proc(cap: ^SDL3_Audio_Capture) -> int {
	if cap.stream == nil {
		return 0
	}
	avail := int(sdl3.GetAudioStreamAvailable(cap.stream))
	if avail < size_of(i16) {
		return 0
	}
	room_samples := AUDIO_MAX_SAMPLES - len(cap.samples)
	if room_samples <= 0 {
		return 0
	}
	max_bytes := min(avail, room_samples * size_of(i16))
	aligned_bytes := max_bytes & ~int(size_of(i16) - 1)
	if aligned_bytes < size_of(i16) {
		return 0
	}
	n_samples := aligned_bytes / size_of(i16)
	old_len := len(cap.samples)
	resize(&cap.samples, old_len + n_samples)
	got := int(sdl3.GetAudioStreamData(cap.stream, raw_data(cap.samples[old_len:]), c.int(aligned_bytes)))
	if got < size_of(i16) {
		resize(&cap.samples, old_len)
		return 0
	}
	actual_samples := (got & ~int(size_of(i16) - 1)) / size_of(i16)
	resize(&cap.samples, old_len + actual_samples)
	if actual_samples > 0 {
		cap.last_rms = sdl3_compute_rms(cap.samples[old_len:old_len + actual_samples])
	}
	return actual_samples
}

@(private="file")
sdl3_close_stream_locked :: proc(cap: ^SDL3_Audio_Capture) {
	if cap.stream != nil {
		_ = sdl3.PauseAudioStreamDevice(cap.stream)
		sdl3.DestroyAudioStream(cap.stream)
		cap.stream = nil
	}
	cap.recording = false
}

@(private="file")
sdl3_audio_start :: proc(user: rawptr) -> (bool, string) {
	cap := cast(^SDL3_Audio_Capture)user
	if cap == nil {
		return false, "Audio capture unavailable"
	}
	sync.mutex_lock(&cap.mu)
	defer sync.mutex_unlock(&cap.mu)

	sdl3_close_stream_locked(cap)
	clear(&cap.samples)
	cap.last_rms = 0

	if .AUDIO not_in sdl3.WasInit(sdl3.INIT_AUDIO) {
		if !sdl3.InitSubSystem(sdl3.INIT_AUDIO) {
			return false, "Audio input subsystem could not be initialized on this device"
		}
		cap.we_inited_audio = true
	}

	spec := sdl3.AudioSpec{
		format   = .S16,
		channels = 1,
		freq     = AUDIO_SAMPLE_RATE,
	}
	stream := sdl3.OpenAudioDeviceStream(sdl3.AUDIO_DEVICE_DEFAULT_RECORDING, &spec, nil, nil)
	if stream == nil {
		return false, "No default microphone device available on this device"
	}
	if !sdl3.ResumeAudioStreamDevice(stream) {
		sdl3.DestroyAudioStream(stream)
		return false, "Could not start microphone capture stream"
	}

	cap.stream = stream
	cap.recording = true
	cap.started_tick = time.tick_now()
	return true, ""
}

@(private="file")
sdl3_audio_poll_level :: proc(user: rawptr) -> (rms: f32, elapsed_ms: int, at_cap: bool) {
	cap := cast(^SDL3_Audio_Capture)user
	if cap == nil {
		return 0, 0, false
	}
	sync.mutex_lock(&cap.mu)
	defer sync.mutex_unlock(&cap.mu)
	if !cap.recording || cap.stream == nil {
		return 0, 0, false
	}
	got := sdl3_drain_locked(cap)
	if got == 0 {
		cap.last_rms *= 0.72
		if cap.last_rms < 0.005 {
			cap.last_rms = 0
		}
	}
	elapsed := int(time.duration_milliseconds(time.tick_since(cap.started_tick)))
	max_ms := AUDIO_MAX_SECONDS * 1000
	capped := elapsed >= max_ms || len(cap.samples) >= AUDIO_MAX_SAMPLES
	if elapsed > max_ms {
		elapsed = max_ms
	}
	return cap.last_rms, elapsed, capped
}

@(private="file")
sdl3_audio_stop_and_drain :: proc(user: rawptr, allocator: mem.Allocator) -> ([]i16, bool) {
	cap := cast(^SDL3_Audio_Capture)user
	if cap == nil {
		return nil, false
	}
	sync.mutex_lock(&cap.mu)
	defer sync.mutex_unlock(&cap.mu)
	if !cap.recording {
		return nil, false
	}
	_ = sdl3_drain_locked(cap)
	sdl3_close_stream_locked(cap)
	cap.last_rms = 0
	if len(cap.samples) == 0 {
		return nil, true
	}
	out := make([]i16, len(cap.samples), allocator)
	copy(out, cap.samples[:])
	clear(&cap.samples)
	return out, true
}

@(private="file")
sdl3_audio_cancel :: proc(user: rawptr) {
	cap := cast(^SDL3_Audio_Capture)user
	if cap == nil {
		return
	}
	sync.mutex_lock(&cap.mu)
	sdl3_close_stream_locked(cap)
	clear(&cap.samples)
	cap.last_rms = 0
	sync.mutex_unlock(&cap.mu)
}

@(private="file")
sdl3_audio_is_recording :: proc(user: rawptr) -> bool {
	cap := cast(^SDL3_Audio_Capture)user
	if cap == nil {
		return false
	}
	sync.mutex_lock(&cap.mu)
	rec := cap.recording
	sync.mutex_unlock(&cap.mu)
	return rec
}

@(private="file")
sdl3_audio_destroy :: proc(user: rawptr) {
	cap := cast(^SDL3_Audio_Capture)user
	if cap == nil {
		return
	}
	alloc := cap.allocator
	sync.mutex_lock(&cap.mu)
	sdl3_close_stream_locked(cap)
	delete(cap.samples)
	cap.samples = nil
	quit_sub := cap.we_inited_audio
	cap.we_inited_audio = false
	sync.mutex_unlock(&cap.mu)
	if quit_sub {
		sdl3.QuitSubSystem(sdl3.INIT_AUDIO)
	}
	free(cap, alloc)
}

production_audio_capture_ops :: proc(allocator := context.allocator) -> Audio_Capture_Ops {
	cap := new(SDL3_Audio_Capture, allocator)
	cap^ = SDL3_Audio_Capture{
		samples   = make([dynamic]i16, 0, AUDIO_SAMPLE_RATE * 2, allocator),
		allocator = allocator,
	}
	return Audio_Capture_Ops{
		user           = cap,
		start          = sdl3_audio_start,
		poll_level     = sdl3_audio_poll_level,
		stop_and_drain = sdl3_audio_stop_and_drain,
		cancel         = sdl3_audio_cancel,
		is_recording   = sdl3_audio_is_recording,
		destroy        = sdl3_audio_destroy,
	}
}
