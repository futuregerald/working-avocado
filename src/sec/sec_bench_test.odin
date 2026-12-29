package sec

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"

@(test)
test_bench_aead_1000_records :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	raw_key: [MASTER_KEY_BYTES]u8
	for i in 0 ..< len(raw_key) {
		raw_key[i] = u8(0x30 + i)
	}
	c: Cipher
	testing.expect_value(t, cipher_init_from_key(&c, raw_key[:]), Sec_Error.None)
	defer cipher_destroy(&c)

	sample := strings.repeat("Confidential role note with detailed interview feedback and comp. ", 8, context.temp_allocator)

	start := time.tick_now()
	for i in 0 ..< 1000 {
		ct, e1 := cipher_encrypt_field(&c, sample, i64(i % 5 + 1), "role_notes", "body", context.temp_allocator)
		testing.expect_value(t, e1, Sec_Error.None)
		pt, e2 := cipher_decrypt_field(&c, ct, i64(i % 5 + 1), "role_notes", "body", context.temp_allocator)
		testing.expect_value(t, e2, Sec_Error.None)
		testing.expect_value(t, len(pt), len(sample))
		if i % 64 == 63 {
			free_all(context.temp_allocator)
			sample = strings.repeat("Confidential role note with detailed interview feedback and comp. ", 8, context.temp_allocator)
		}
	}
	elapsed_ms := time.duration_milliseconds(time.tick_since(start))
	budget_ms := f64(10.0) if ODIN_OPTIMIZATION_MODE >= .Speed else f64(80.0)
	fmt.printf("AEAD 1000 encrypt+decrypt: %.3f ms (budget %.1f ms)\n", elapsed_ms, budget_ms)
	testing.expectf(t, elapsed_ms < budget_ms, "AEAD 1000 encrypt+decrypt took %.3f ms (budget %.1f ms)", elapsed_ms, budget_ms)
}
