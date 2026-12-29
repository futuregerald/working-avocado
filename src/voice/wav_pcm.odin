package voice

import "core:encoding/endian"
import "core:math"
import "core:mem"

DEFAULT_SAMPLE_RATE :: 16000
WAV_HEADER_BYTES :: 44

encode_wav_pcm16 :: proc(
	samples: []i16,
	sample_rate: int = DEFAULT_SAMPLE_RATE,
	allocator := context.allocator,
) -> []u8 {
	rate := u32(sample_rate if sample_rate > 0 else DEFAULT_SAMPLE_RATE)
	data_size := u32(len(samples) * size_of(i16))
	riff_size := u32(36) + data_size
	byte_rate := rate * 2

	buf := make([]u8, WAV_HEADER_BYTES + int(data_size), allocator)
	copy(buf[0:4], "RIFF")
	endian.put_u32(buf[4:8], .Little, riff_size)
	copy(buf[8:12], "WAVE")
	copy(buf[12:16], "fmt ")
	endian.put_u32(buf[16:20], .Little, 16)
	endian.put_u16(buf[20:22], .Little, 1)
	endian.put_u16(buf[22:24], .Little, 1)
	endian.put_u32(buf[24:28], .Little, rate)
	endian.put_u32(buf[28:32], .Little, byte_rate)
	endian.put_u16(buf[32:34], .Little, 2)
	endian.put_u16(buf[34:36], .Little, 16)
	copy(buf[36:40], "data")
	endian.put_u32(buf[40:44], .Little, data_size)

	off := WAV_HEADER_BYTES
	for s in samples {
		endian.put_u16(buf[off:off + 2], .Little, u16(s))
		off += 2
	}
	return buf
}

compute_rms_level :: proc(samples: []i16) -> f32 {
	if len(samples) == 0 {
		return 0
	}
	sum_sq: f64 = 0
	for s in samples {
		v := f64(s) / 32768.0
		sum_sq += v * v
	}
	rms := math.sqrt(sum_sq / f64(len(samples)))
	return clamp(f32(rms), 0, 1)
}

trim_silence_pcm16 :: proc(
	samples: []i16,
	threshold: i16 = 320,
	pad_samples: int = 1600,
) -> []i16 {
	if len(samples) == 0 {
		return samples
	}
	thr := int(threshold if threshold >= 0 else -threshold)
	first := -1
	last := -1
	for s, i in samples {
		a := int(s)
		if a < 0 {
			a = -a
		}
		if a >= thr {
			if first < 0 {
				first = i
			}
			last = i
		}
	}
	if first < 0 {
		return samples[:0]
	}
	pad := pad_samples if pad_samples > 0 else 0
	start := max(0, first - pad)
	end := min(len(samples), last + 1 + pad)
	return samples[start:end]
}
