package wa_sync

import "core:crypto"
import "core:crypto/argon2id"
import "core:crypto/chacha20poly1305"
import "core:encoding/endian"
import "core:fmt"
import "core:mem"
import "core:strings"
import "../model"
import "../sec"
import "../sys"

WABAK_MAGIC                :: "WABAK1"
WABAK_HEADER_BYTES         :: 64
WABAK_SALT_BYTES           :: 16
WABAK_NONCE_BYTES          :: 24
WABAK_MAX_BYTES            :: 32 * 1024 * 1024
WABAK_MAX_PASSPHRASE_BYTES :: 1024
WABAK_HKDF_INFO            :: "working-avocado-backup-v1"

WABAK_ARGON2_MIN_MEM_KIB   :: u32(7 * 1024)
WABAK_ARGON2_MAX_MEM_KIB   :: u32(64 * 1024)
WABAK_ARGON2_MIN_PASSES    :: u32(1)
WABAK_ARGON2_MAX_PASSES    :: u32(8)
WABAK_ARGON2_MIN_PARALLEL  :: u32(1)
WABAK_ARGON2_MAX_PARALLEL  :: u32(4)

Backup_Key_Mode :: enum u8 {
	Keychain_Master     = 1,
	Passphrase_Argon2id = 2,
}

backup_bundle_key_mode :: proc(raw: []u8) -> (Backup_Key_Mode, bool) {
	if len(raw) < WABAK_HEADER_BYTES + chacha20poly1305.TAG_SIZE || len(raw) > WABAK_MAX_BYTES {
		return .Keychain_Master, false
	}
	if string(raw[:len(WABAK_MAGIC)]) != WABAK_MAGIC {
		return .Keychain_Master, false
	}
	mode_byte := raw[6]
	if mode_byte == u8(Backup_Key_Mode.Keychain_Master) {
		return .Keychain_Master, true
	}
	if mode_byte == u8(Backup_Key_Mode.Passphrase_Argon2id) {
		return .Passphrase_Argon2id, true
	}
	return .Keychain_Master, false
}

seal_backup_bundle :: proc(
	snap: model.Workspace_Snapshot,
	cipher: ^sec.Cipher,
	passphrase: string = "",
	allocator := context.allocator,
) -> ([]u8, sec.Sec_Error) {
	use_passphrase := len(passphrase) > 0
	if use_passphrase {
		if len(passphrase) > WABAK_MAX_PASSPHRASE_BYTES {
			return nil, .Invalid_Input
		}
	} else {
		if cipher == nil || !cipher.initialized {
			return nil, .Crypto_Failed
		}
	}

	json_str, jok := encode_workspace_json(snap, context.allocator)
	if !jok {
		return nil, .Crypto_Failed
	}
	defer {
		mut_s := json_str
		sec.wipe_string(&mut_s, context.allocator)
	}

	if len(json_str) + WABAK_HEADER_BYTES + chacha20poly1305.TAG_SIZE > WABAK_MAX_BYTES {
		return nil, .Invalid_Input
	}

	header: [WABAK_HEADER_BYTES]u8
	copy(header[:len(WABAK_MAGIC)], WABAK_MAGIC)
	header[6] = u8(Backup_Key_Mode.Passphrase_Argon2id) if use_passphrase else u8(Backup_Key_Mode.Keychain_Master)
	header[7] = 0

	salt := header[24:40]
	nonce := header[40:64]
	crypto.rand_bytes(salt)
	crypto.rand_bytes(nonce)

	derived_key: [chacha20poly1305.KEY_SIZE]u8
	defer crypto.zero_explicit(&derived_key, len(derived_key))

	if use_passphrase {
		params := argon2id.PARAMS_OWASP
		endian.put_u32(header[8:12], .Little, params.memory_size)
		endian.put_u32(header[12:16], .Little, params.passes)
		endian.put_u32(header[16:20], .Little, params.parallelism)
		endian.put_u32(header[20:24], .Little, 0)
		if aerr := argon2id.derive(&params, transmute([]u8)passphrase, salt, derived_key[:], nil, nil, true, context.allocator); aerr != nil {
			return nil, .Crypto_Failed
		}
	} else {
		endian.put_u32(header[8:12], .Little, 0)
		endian.put_u32(header[12:16], .Little, 0)
		endian.put_u32(header[16:20], .Little, 0)
		endian.put_u32(header[20:24], .Little, 0)
		if derr := sec.cipher_derive_subkey(cipher, salt, WABAK_HKDF_INFO, derived_key[:]); derr != .None {
			return nil, derr
		}
	}

	total_len := WABAK_HEADER_BYTES + len(json_str) + chacha20poly1305.TAG_SIZE
	out := make([]u8, total_len, allocator)
	copy(out[:WABAK_HEADER_BYTES], header[:])
	ct_slice := out[WABAK_HEADER_BYTES:WABAK_HEADER_BYTES + len(json_str)]
	tag_slice := out[WABAK_HEADER_BYTES + len(json_str):]

	ctx: chacha20poly1305.Context
	chacha20poly1305.init_xchacha(&ctx, derived_key[:])
	defer chacha20poly1305.reset(&ctx)

	chacha20poly1305.seal(
		&ctx,
		ct_slice,
		tag_slice,
		nonce,
		header[:],
		transmute([]u8)json_str,
	)
	return out, .None
}

open_backup_bundle :: proc(
	raw: []u8,
	cipher: ^sec.Cipher,
	passphrase: string = "",
	allocator := context.allocator,
) -> (model.Workspace_Snapshot, sec.Sec_Error, string) {
	if len(raw) < WABAK_HEADER_BYTES + chacha20poly1305.TAG_SIZE {
		return {}, .Invalid_Input, strings.clone("Backup file is too small or corrupted", allocator)
	}
	if len(raw) > WABAK_MAX_BYTES {
		return {}, .Invalid_Input, strings.clone("Backup file exceeds 32 MiB limit", allocator)
	}
	if string(raw[:len(WABAK_MAGIC)]) != WABAK_MAGIC {
		return {}, .Invalid_Input, strings.clone("Not a valid Working Avocado backup file", allocator)
	}

	mode, mok := backup_bundle_key_mode(raw)
	if !mok {
		return {}, .Invalid_Input, strings.clone("Unsupported backup key mode", allocator)
	}
	if raw[7] != 0 {
		return {}, .Invalid_Input, strings.clone("Unsupported backup header flags", allocator)
	}

	mem_kib, _ := endian.get_u32(raw[8:12], .Little)
	passes, _ := endian.get_u32(raw[12:16], .Little)
	parallel, _ := endian.get_u32(raw[16:20], .Little)
	reserved, _ := endian.get_u32(raw[20:24], .Little)
	if reserved != 0 {
		return {}, .Invalid_Input, strings.clone("Invalid backup header reserved bytes", allocator)
	}

	salt := raw[24:40]
	nonce := raw[40:64]

	derived_key: [chacha20poly1305.KEY_SIZE]u8
	defer crypto.zero_explicit(&derived_key, len(derived_key))

	switch mode {
	case .Keychain_Master:
		if mem_kib != 0 || passes != 0 || parallel != 0 {
			return {}, .Invalid_Input, strings.clone("Invalid KDF header parameters for Keychain backup", allocator)
		}
		if cipher == nil || !cipher.initialized {
			return {}, .Crypto_Failed, strings.clone("System Keychain encryption key is required to restore this backup", allocator)
		}
		if derr := sec.cipher_derive_subkey(cipher, salt, WABAK_HKDF_INFO, derived_key[:]); derr != .None {
			return {}, derr, strings.clone("Failed to derive backup decryption key", allocator)
		}
	case .Passphrase_Argon2id:
		if len(passphrase) == 0 {
			return {}, .Invalid_Input, strings.clone("Passphrase required to restore this backup", allocator)
		}
		if len(passphrase) > WABAK_MAX_PASSPHRASE_BYTES {
			return {}, .Invalid_Input, strings.clone("Backup passphrase exceeds maximum length", allocator)
		}
		if mem_kib < WABAK_ARGON2_MIN_MEM_KIB || mem_kib > WABAK_ARGON2_MAX_MEM_KIB ||
			passes < WABAK_ARGON2_MIN_PASSES || passes > WABAK_ARGON2_MAX_PASSES ||
			parallel < WABAK_ARGON2_MIN_PARALLEL || parallel > WABAK_ARGON2_MAX_PARALLEL {
			return {}, .Invalid_Input, strings.clone("Backup KDF parameters out of safe bounds", allocator)
		}
		params := argon2id.Parameters{
			memory_size = mem_kib,
			passes      = passes,
			parallelism = parallel,
		}
		if aerr := argon2id.derive(&params, transmute([]u8)passphrase, salt, derived_key[:], nil, nil, true, context.allocator); aerr != nil {
			return {}, .Crypto_Failed, strings.clone("Failed to derive passphrase key", allocator)
		}
	}

	ct_len := len(raw) - WABAK_HEADER_BYTES - chacha20poly1305.TAG_SIZE
	ct_slice := raw[WABAK_HEADER_BYTES:WABAK_HEADER_BYTES + ct_len]
	tag_slice := raw[WABAK_HEADER_BYTES + ct_len:]

	pt_buf := make([]u8, ct_len, context.allocator)
	defer {
		sec.wipe_bytes(pt_buf)
		delete(pt_buf, context.allocator)
	}

	ctx: chacha20poly1305.Context
	chacha20poly1305.init_xchacha(&ctx, derived_key[:])
	defer chacha20poly1305.reset(&ctx)

	if !chacha20poly1305.open(&ctx, pt_buf, nonce, raw[:WABAK_HEADER_BYTES], ct_slice, tag_slice) {
		return {}, .Tampered, strings.clone("Backup authentication failed (wrong key/passphrase or corrupted file)", allocator)
	}

	snap, derr, dok := decode_workspace_json(string(pt_buf), allocator)
	if !dok {
		return {}, .Invalid_Input, derr
	}
	return snap, .None, ""
}

@(private="file")
sanitize_slug_part :: proc(raw: string, fallback: string, allocator := context.temp_allocator) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(raw) + 4, allocator)
	for i in 0 ..< len(raw) {
		ch := raw[i]
		if (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '-' || ch == '_' {
			strings.write_byte(&sb, ch)
		} else if ch >= 'A' && ch <= 'Z' {
			strings.write_byte(&sb, ch + 32)
		}
		if strings.builder_len(sb) >= 40 {
			break
		}
	}
	res := strings.to_string(sb)
	if len(res) == 0 {
		return fallback
	}
	return res
}

write_encrypted_backup_to_folder :: proc(
	backup_dir: string,
	profile_slug: string,
	timestamp_tag: string,
	snap: model.Workspace_Snapshot,
	cipher: ^sec.Cipher,
	passphrase: string = "",
	allocator := context.allocator,
) -> (written_path: string, err_msg: string, ok: bool) {
	resolved, dok := sys.validate_backup_folder(backup_dir, context.temp_allocator)
	if !dok {
		return "", strings.clone("Backup folder is invalid, missing, or contains an unsafe symlink", allocator), false
	}

	sealed, serr := seal_backup_bundle(snap, cipher, passphrase, context.allocator)
	if serr != .None {
		msg := "Failed to encrypt backup bundle (unlock System Keychain or enter a passphrase)"
		return "", strings.clone(msg, allocator), false
	}
	defer delete(sealed, context.allocator)

	slug_part := sanitize_slug_part(profile_slug, "workspace", context.temp_allocator)
	ts_part := sanitize_slug_part(timestamp_tag, "latest", context.temp_allocator)
	filename := fmt.tprintf("working-avocado-%s-%s.wabak", slug_part, ts_part)

	final_path, wok := sys.write_private_file_atomic(resolved, filename, sealed, allocator)
	if !wok {
		return "", strings.clone("Failed to write encrypted backup atomically to backup folder", allocator), false
	}
	return final_path, "", true
}

restore_encrypted_backup_from_file :: proc(
	path: string,
	cipher: ^sec.Cipher,
	passphrase: string = "",
	allocator := context.allocator,
) -> (snap: model.Workspace_Snapshot, err_msg: string, ok: bool) {
	raw, rok := sys.read_regular_file_bounded(path, WABAK_MAX_BYTES, context.allocator)
	if !rok {
		return {}, strings.clone("Failed to read backup file (missing, symlink, or exceeds 32 MiB)", allocator), false
	}
	defer delete(raw, context.allocator)

	opened, oerr, omsg := open_backup_bundle(raw, cipher, passphrase, allocator)
	if oerr != .None {
		return {}, omsg, false
	}
	return opened, "", true
}
