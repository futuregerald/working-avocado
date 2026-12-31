package sec

import "core:strings"
import "core:testing"
import jnet "jatelo:net"

@(test)
test_cipher_init_or_create_and_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mock: Mock_Secret_Store
	mock_secret_store_init(&mock)
	defer mock_secret_store_destroy(&mock)
	st := mock_secret_store_as_store(&mock)

	c_empty: Cipher
	defer cipher_destroy(&c_empty)
	testing.expect_value(t, cipher_init_existing(&c_empty, st), Sec_Error.Not_Found)
	testing.expect(t, !c_empty.initialized)

	c1: Cipher
	testing.expect_value(t, cipher_init_or_create(&c1, st), Sec_Error.None)
	defer cipher_destroy(&c1)
	testing.expect(t, c1.initialized)

	c_ex: Cipher
	testing.expect_value(t, cipher_init_existing(&c_ex, st), Sec_Error.None)
	defer cipher_destroy(&c_ex)
	testing.expect(t, c_ex.initialized && c_ex.key == c1.key)

	c2: Cipher
	testing.expect_value(t, cipher_init_or_create(&c2, st), Sec_Error.None)
	defer cipher_destroy(&c2)
	testing.expect(t, c2.key == c1.key)

	cases := [?]string{
		"short note",
		"Unicode check: cafe resume 2026 - salary $280,000 + equity",
		strings.repeat("Resume achievement line with metrics and impact.\n", 1300, context.temp_allocator),
	}
	for pt in cases {
		ct1, e1 := cipher_encrypt_field(&c1, pt, 7, "resumes", "body_text", context.allocator)
		testing.expect_value(t, e1, Sec_Error.None)
		defer delete(ct1)
		testing.expect(t, is_encrypted_value(ct1))
		testing.expect(t, !strings.contains(ct1, pt))

		ct2, e2 := cipher_encrypt_field(&c1, pt, 7, "resumes", "body_text", context.allocator)
		testing.expect_value(t, e2, Sec_Error.None)
		defer delete(ct2)
		testing.expect(t, ct1 != ct2)

		dec, d1 := cipher_decrypt_field(&c2, ct1, 7, "resumes", "body_text", context.allocator)
		testing.expect_value(t, d1, Sec_Error.None)
		defer delete(dec)
		testing.expect_value(t, dec, pt)
	}

	empty_ct, ee := cipher_encrypt_field(&c1, "", 7, "resumes", "body_text", context.allocator)
	testing.expect_value(t, ee, Sec_Error.None)
	testing.expect_value(t, empty_ct, "")

	empty_pt, de := cipher_decrypt_field(&c1, "", 7, "resumes", "body_text", context.allocator)
	testing.expect_value(t, de, Sec_Error.None)
	testing.expect_value(t, empty_pt, "")

	legacy, dl := cipher_decrypt_field(&c1, "legacy plaintext row", 7, "role_notes", "body", context.allocator)
	testing.expect_value(t, dl, Sec_Error.None)
	defer delete(legacy)
	testing.expect_value(t, legacy, "legacy plaintext row")
}

@(test)
test_cipher_tamper_and_aad_rejection :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	raw_key: [MASTER_KEY_BYTES]u8
	for i in 0 ..< len(raw_key) {
		raw_key[i] = u8(i + 1)
	}
	c: Cipher
	testing.expect_value(t, cipher_init_from_key(&c, raw_key[:]), Sec_Error.None)
	defer cipher_destroy(&c)

	ct, err := cipher_encrypt_field(&c, "confidential offer terms", 42, "offer_details", "notes", context.allocator)
	testing.expect_value(t, err, Sec_Error.None)
	defer delete(ct)

	_, err_pid := cipher_decrypt_field(&c, ct, 99, "offer_details", "notes", context.allocator)
	testing.expect_value(t, err_pid, Sec_Error.Tampered)

	_, err_tbl := cipher_decrypt_field(&c, ct, 42, "role_notes", "notes", context.allocator)
	testing.expect_value(t, err_tbl, Sec_Error.Tampered)

	_, err_col := cipher_decrypt_field(&c, ct, 42, "offer_details", "body", context.allocator)
	testing.expect_value(t, err_col, Sec_Error.Tampered)

	tampered := make([]u8, len(ct), context.temp_allocator)
	copy(tampered, ct)
	last := len(tampered) - 1
	tampered[last] = 'A' if tampered[last] != 'A' else 'B'
	_, err_bit := cipher_decrypt_field(&c, string(tampered), 42, "offer_details", "notes", context.allocator)
	testing.expect(t, err_bit == .Tampered || err_bit == .Crypto_Failed)

	_, err_trunc := cipher_decrypt_field(&c, "waenc1:short:bad", 42, "offer_details", "notes", context.allocator)
	testing.expect(t, err_trunc == .Crypto_Failed || err_trunc == .Tampered)
}

@(test)
test_redactor_headers_and_tokens :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	tok_ant := strings.concatenate({"sk-", "ant-", "api03-1234567890abcdefXYZ"}, context.temp_allocator)
	tok_oai := strings.concatenate({"sk-", "proj-", "abcdef1234567890ghijkl"}, context.temp_allocator)
	tok_gem := strings.concatenate({"AIza", "Sy", "DemoKey1234567890ABCDEFGH"}, context.temp_allocator)
	op_secret := "my-custom-op-resolved-secret-9988"

	hdrs := [?]jnet.Header{
		{name = "Content-Type", value = "application/json"},
		{name = "Authorization", value = strings.concatenate({"Bearer ", tok_oai}, context.temp_allocator)},
		{name = "x-api-key", value = tok_ant},
		{name = "X-Goog-Api-Key", value = tok_gem},
		{name = "api-key", value = op_secret},
		{name = "Cookie", value = "session=secretcookie"},
	}
	red_hdrs := redact_headers(hdrs[:], context.temp_allocator)
	testing.expect(t, strings.contains(red_hdrs, "Content-Type: application/json"))
	testing.expect(t, strings.contains(red_hdrs, "[REDACTED]"))
	testing.expect(t, !strings.contains(red_hdrs, tok_ant))
	testing.expect(t, !strings.contains(red_hdrs, tok_oai))
	testing.expect(t, !strings.contains(red_hdrs, tok_gem))
	testing.expect(t, !strings.contains(red_hdrs, op_secret))
	testing.expect(t, !strings.contains(red_hdrs, "secretcookie"))

	raw_log := strings.concatenate({
		"HTTP 401 failed. Authorization: Bearer ", tok_oai,
		"\nx-api-key: ", tok_ant,
		"\n\"x-goog-api-key\": \"", tok_gem, "\"",
		"\nResolved secret: ", op_secret,
		"\nNormal status: request_id=req_12345",
	}, context.temp_allocator)
	extras := [1]string{op_secret}
	red := redact_text(raw_log, extras[:], context.allocator)
	defer delete(red)

	testing.expect(t, !strings.contains(red, tok_ant))
	testing.expect(t, !strings.contains(red, tok_oai))
	testing.expect(t, !strings.contains(red, tok_gem))
	testing.expect(t, !strings.contains(red, op_secret))
	testing.expect(t, strings.contains(red, "[REDACTED]"))
	testing.expect(t, strings.contains(red, "request_id=req_12345"))

	multi_cookie := "Cookie: a=1; session=supersecretcookie99; theme=dark\nAuthorization: Bearer abc+/def==:tail99\nSafe: ok"
	red_mc := redact_text(multi_cookie, nil, context.allocator)
	defer delete(red_mc)
	testing.expect(t, !strings.contains(red_mc, "supersecretcookie99"))
	testing.expect(t, !strings.contains(red_mc, "tail99"))
	testing.expect(t, !strings.contains(red_mc, "abc+/def"))
	testing.expect(t, strings.contains(red_mc, "Safe: ok"))
}
