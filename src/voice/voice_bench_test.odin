package voice

import "core:fmt"
import "core:math"
import "core:testing"
import "core:time"

@(test)
test_bench_voice_wav_and_rms_10s :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	samples := make([]i16, 160_000, context.temp_allocator)
	for i in 0 ..< len(samples) {
		samples[i] = i16(math.sin(f64(i) * 0.17) * 14000.0)
	}

	start := time.now()
	rms := compute_rms_level(samples)
	wav := encode_wav_pcm16(samples, DEFAULT_SAMPLE_RATE, context.temp_allocator)
	elapsed_ms := time.duration_milliseconds(time.since(start))

	fmt.printf("voice_wav_and_rms_10s: %.3f ms (bytes=%d, rms=%.3f, budget 2.0 ms)\n", elapsed_ms, len(wav), rms)
	testing.expect_value(t, len(wav), WAV_HEADER_BYTES + 160_000 * 2)
	testing.expect(t, rms > 0.2)
	when ODIN_OPTIMIZATION_MODE >= .Speed {
		testing.expectf(t, elapsed_ms < 2.0, "10s WAV+RMS exceeded 2.0 ms budget: %.3f ms", elapsed_ms)
	}
}
