package sec

import "core:crypto"
import "core:crypto/chacha20poly1305"
import "core:crypto/hkdf"
import "core:encoding/base64"
import "core:fmt"
import "core:mem"
import "core:strings"

ENC_PREFIX :: "waenc1:"
MASTER_KEY_BYTES :: 32
MASTER_KEY_ACCOUNT :: "db-master-key-v1"

Cipher :: struct {
	key:         [MASTER_KEY_BYTES]u8,
	initialized: bool,
}

cipher_init_from_key :: proc(c: ^Cipher, raw_key: []u8) -> Sec_Error {
	if c == nil || len(raw_key) != MASTER_KEY_BYTES {
		return .Invalid_Input
	}
	copy(c.key[:], raw_key)
	c.initialized = true
	return .None
}

cipher_init_existing :: proc(c: ^Cipher, store: Secret_Store) -> Sec_Error {
	if c == nil {
		return .Invalid_Input
	}
	if store.get == nil {
		return .Backend_Unavailable
	}
	encoded, gerr := store.get(store.user, SERVICE_NAME, MASTER_KEY_ACCOUNT, context.temp_allocator)
	if gerr != .None {
		return gerr
	}
	defer {
		enc_mut := encoded
		wipe_bytes(transmute([]u8)enc_mut)
	}
	decoded, derr := base64.decode(encoded, base64.DEC_URL_TABLE, context.temp_allocator, {.Strict, .No_Padding})
	if derr != nil || len(decoded) != MASTER_KEY_BYTES {
		wipe_bytes(decoded)
		return .Crypto_Failed
	}
	defer wipe_bytes(decoded)
	return cipher_init_from_key(c, decoded)
}

cipher_init_or_create :: proc(c: ^Cipher, store: Secret_Store) -> Sec_Error {
	if c == nil {
		return .Invalid_Input
	}
	if store.get == nil || store.set == nil {
		return .Backend_Unavailable
	}
	gerr := cipher_init_existing(c, store)
	if gerr == .None {
		return .None
	}
	if gerr != .Not_Found {
		return gerr
	}

	raw_key: [MASTER_KEY_BYTES]u8
	defer crypto.zero_explicit(&raw_key, len(raw_key))
	crypto.rand_bytes(raw_key[:])

	enc_new, eerr := base64.encode(raw_key[:], base64.ENC_URL_TABLE, context.temp_allocator, {.No_Padding})
	if eerr != nil {
		return .Crypto_Failed
	}
	defer {
		en_mut := enc_new
		wipe_bytes(transmute([]u8)en_mut)
	}

	if serr := store.set(store.user, SERVICE_NAME, MASTER_KEY_ACCOUNT, enc_new); serr != .None {
		return serr
	}
	return cipher_init_from_key(c, raw_key[:])
}

cipher_destroy :: proc(c: ^Cipher) {
	if c == nil {
		return
	}
	crypto.zero_explicit(&c.key, len(c.key))
	c.initialized = false
}

cipher_derive_subkey :: proc(c: ^Cipher, salt: []u8, info: string, out_key: []u8) -> Sec_Error {
	if c == nil || !c.initialized {
		return .Crypto_Failed
	}
	if len(out_key) == 0 || len(salt) == 0 || len(info) == 0 {
		return .Invalid_Input
	}
	hkdf.extract_and_expand(.SHA256, salt, c.key[:], transmute([]u8)info, out_key)
	return .None
}

is_encrypted_value :: proc(s: string) -> bool {
	return strings.has_prefix(s, ENC_PREFIX)
}

format_aad :: proc(profile_id: i64, table: string, column: string, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("%d|%s|%s", profile_id, table, column, allocator = allocator)
}

cipher_encrypt_field :: proc(
	c: ^Cipher,
	plaintext: string,
	profile_id: i64,
	table: string,
	column: string,
	allocator := context.allocator,
) -> (string, Sec_Error) {
	if len(plaintext) == 0 {
		return "", .None
	}
	if c == nil || !c.initialized {
		return "", .Crypto_Failed
	}

	nonce: [chacha20poly1305.XIV_SIZE]u8
	crypto.rand_bytes(nonce[:])

	aad := format_aad(profile_id, table, column, context.temp_allocator)

	combined := make([]u8, len(plaintext) + chacha20poly1305.TAG_SIZE, context.temp_allocator)
	defer wipe_bytes(combined)

	ct_slice := combined[:len(plaintext)]
	tag_slice := combined[len(plaintext):]

	ctx: chacha20poly1305.Context
	chacha20poly1305.init_xchacha(&ctx, c.key[:])
	defer chacha20poly1305.reset(&ctx)

	chacha20poly1305.seal(
		&ctx,
		ct_slice,
		tag_slice,
		nonce[:],
		transmute([]u8)aad,
		transmute([]u8)plaintext,
	)

	b64_nonce, nerr := base64.encode(nonce[:], base64.ENC_URL_TABLE, context.temp_allocator, {.No_Padding})
	if nerr != nil {
		return "", .Crypto_Failed
	}
	b64_ct, cerr := base64.encode(combined, base64.ENC_URL_TABLE, context.temp_allocator, {.No_Padding})
	if cerr != nil {
		return "", .Crypto_Failed
	}

	out := strings.concatenate({ENC_PREFIX, b64_nonce, ":", b64_ct}, allocator)
	return out, .None
}

cipher_decrypt_field :: proc(
	c: ^Cipher,
	stored: string,
	profile_id: i64,
	table: string,
	column: string,
	allocator := context.allocator,
) -> (string, Sec_Error) {
	if len(stored) == 0 {
		return "", .None
	}
	if !is_encrypted_value(stored) {
		return strings.clone(stored, allocator), .None
	}
	if c == nil || !c.initialized {
		return "", .Crypto_Failed
	}

	rest := stored[len(ENC_PREFIX):]
	colon := strings.index_byte(rest, ':')
	if colon <= 0 || colon + 1 >= len(rest) {
		return "", .Crypto_Failed
	}
	b64_nonce := rest[:colon]
	b64_payload := rest[colon + 1:]

	nonce, nerr := base64.decode(b64_nonce, base64.DEC_URL_TABLE, context.temp_allocator, {.Strict, .No_Padding})
	if nerr != nil || len(nonce) != chacha20poly1305.XIV_SIZE {
		wipe_bytes(nonce)
		return "", .Crypto_Failed
	}
	defer wipe_bytes(nonce)

	payload, perr := base64.decode(b64_payload, base64.DEC_URL_TABLE, context.temp_allocator, {.Strict, .No_Padding})
	if perr != nil || len(payload) < chacha20poly1305.TAG_SIZE {
		wipe_bytes(payload)
		return "", .Crypto_Failed
	}
	defer wipe_bytes(payload)

	ct_len := len(payload) - chacha20poly1305.TAG_SIZE
	ct_slice := payload[:ct_len]
	tag_slice := payload[ct_len:]

	aad := format_aad(profile_id, table, column, context.temp_allocator)
	out_buf := make([]u8, ct_len, allocator)

	ctx: chacha20poly1305.Context
	chacha20poly1305.init_xchacha(&ctx, c.key[:])
	defer chacha20poly1305.reset(&ctx)

	ok := chacha20poly1305.open(
		&ctx,
		out_buf,
		nonce,
		transmute([]u8)aad,
		ct_slice,
		tag_slice,
	)
	if !ok {
		wipe_bytes(out_buf)
		delete(out_buf, allocator)
		return "", .Tampered
	}
	return string(out_buf), .None
}
