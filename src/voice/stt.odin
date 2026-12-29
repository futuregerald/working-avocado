package voice

import "core:crypto"
import "core:crypto/hash"
import "core:encoding/base64"
import "core:encoding/hex"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import jnet "jatelo:net"
import "../ai"
import "../model"
import "../sec"
import "../sys"

TINY_EN_MODEL_FILENAME :: "ggml-tiny.en.bin"
BASE_EN_MODEL_FILENAME :: "ggml-base.en.bin"
TINY_EN_MODEL_URL :: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.en.bin"
TINY_EN_MODEL_SHA256 :: "be07e048e1e599ad46341c8d2a135645097a538221678b7acdd1b1919c6e1b21"
MODEL_URL_PREFIX :: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/"
MAX_MODEL_DOWNLOAD_BYTES :: 100 * 1024 * 1024
MAX_MODEL_REDIRECT_HOPS :: 3

Subprocess_Run_Proc :: #type proc(
	argv: []string,
	timeout_ms: i32,
	max_stdout: int,
	cancel_flag: ^bool,
	allocator: mem.Allocator,
) -> (stdout: string, exit_code: int, ok: bool, err_msg: string)

STT_Config :: struct {
	mode:              model.Voice_STT_Mode,
	model_preset:      model.Voice_Model_Preset,
	cloud_opt_in:      bool,
	cloud_provider:    string,
	whisper_bin:       string,
	data_dir:          string,
	api_key:           string,
	transport:         jnet.Transport,
	dns_resolver:      ai.DNS_Resolver_Proc,
	dns_resolver_user: rawptr,
	subprocess_runner: Subprocess_Run_Proc,
}

STT_Result :: struct {
	ok:         bool,
	transcript: string,
	err_msg:    string,
	used_cloud: bool,
}

Model_Download_Result :: struct {
	ok:         bool,
	final_path: string,
	err_msg:    string,
}

STT_Engine :: struct {
	user:       rawptr,
	transcribe: proc(user: rawptr, samples: []i16, cfg: STT_Config, cancel_flag: ^bool, allocator: mem.Allocator) -> STT_Result,
}

destroy_stt_result :: proc(r: ^STT_Result, alloc := context.allocator) {
	if r == nil {
		return
	}
	if len(r.transcript) > 0 {
		delete(r.transcript, alloc)
	}
	if len(r.err_msg) > 0 {
		delete(r.err_msg, alloc)
	}
	r^ = {}
}

destroy_model_download_result :: proc(r: ^Model_Download_Result, alloc := context.allocator) {
	if r == nil {
		return
	}
	if len(r.final_path) > 0 {
		delete(r.final_path, alloc)
	}
	if len(r.err_msg) > 0 {
		delete(r.err_msg, alloc)
	}
	r^ = {}
}

destroy_stt_config :: proc(cfg: ^STT_Config, alloc := context.allocator) {
	if cfg == nil {
		return
	}
	if len(cfg.cloud_provider) > 0 { delete(cfg.cloud_provider, alloc) }
	if len(cfg.whisper_bin) > 0 { delete(cfg.whisper_bin, alloc) }
	if len(cfg.data_dir) > 0 { delete(cfg.data_dir, alloc) }
	sec.wipe_string(&cfg.api_key, alloc)
	cfg^ = {}
}

clone_stt_config :: proc(cfg: STT_Config, alloc: mem.Allocator) -> STT_Config {
	return STT_Config{
		mode              = cfg.mode,
		model_preset      = cfg.model_preset,
		cloud_opt_in      = cfg.cloud_opt_in,
		cloud_provider    = strings.clone(cfg.cloud_provider, alloc) if len(cfg.cloud_provider) > 0 else "",
		whisper_bin       = strings.clone(cfg.whisper_bin, alloc) if len(cfg.whisper_bin) > 0 else "",
		data_dir          = strings.clone(cfg.data_dir, alloc) if len(cfg.data_dir) > 0 else "",
		api_key           = strings.clone(cfg.api_key, alloc) if len(cfg.api_key) > 0 else "",
		transport         = cfg.transport,
		dns_resolver      = cfg.dns_resolver,
		dns_resolver_user = cfg.dns_resolver_user,
		subprocess_runner = cfg.subprocess_runner,
	}
}

model_filename_for_preset :: proc(preset: model.Voice_Model_Preset) -> string {
	return BASE_EN_MODEL_FILENAME if preset == .Base_En else TINY_EN_MODEL_FILENAME
}

local_model_path :: proc(data_dir: string, preset: model.Voice_Model_Preset, allocator := context.allocator) -> (string, bool) {
	if len(strings.trim_space(data_dir)) == 0 {
		return "", false
	}
	joined, jerr := os.join_path([]string{strings.trim_space(data_dir), "models", model_filename_for_preset(preset)}, allocator)
	if jerr != nil {
		return "", false
	}
	return joined, true
}

detect_local_voice_readiness :: proc(data_dir: string, whisper_bin_override: string, preset: model.Voice_Model_Preset) -> (has_bin: bool, has_model: bool) {
	cands: [2]string
	n_cands := 0
	if len(strings.trim_space(whisper_bin_override)) > 0 {
		cands[0] = strings.trim_space(whisper_bin_override)
		n_cands = 1
	} else {
		cands[0] = "whisper-cli"
		cands[1] = "whisper-cpp"
		n_cands = 2
	}
	if resolved, ok := sys.find_executable_in_path(cands[:n_cands], context.temp_allocator); ok && len(resolved) > 0 {
		has_bin = true
	}
	if mpath, mok := local_model_path(data_dir, preset, context.temp_allocator); mok && len(mpath) > 0 {
		has_model = os.exists(mpath)
	}
	return has_bin, has_model
}

@(private="file")
is_valid_sha256_hex :: proc(s: string) -> bool {
	if len(s) != 64 {
		return false
	}
	for i in 0 ..< len(s) {
		ch := s[i]
		ok := (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f') || (ch >= 'A' && ch <= 'F')
		if !ok {
			return false
		}
	}
	return true
}

@(private="file")
resolve_redirect_url :: proc(base_url: string, location: string, allocator := context.temp_allocator) -> (string, bool) {
	loc := strings.trim_space(location)
	if len(loc) == 0 {
		return "", false
	}
	lower := strings.to_lower(loc, context.temp_allocator)
	if strings.has_prefix(lower, "https://") {
		return strings.clone(loc, allocator), true
	}
	if strings.has_prefix(loc, "//") {
		return strings.concatenate([]string{"https:", loc}, allocator), true
	}
	if strings.contains(loc, "://") {
		return "", false
	}
	scheme_sep := strings.index(base_url, "://")
	if scheme_sep < 0 {
		return "", false
	}
	rest := base_url[scheme_sep + 3:]
	origin := base_url
	path_part := "/"
	if slash := strings.index_byte(rest, '/'); slash >= 0 {
		origin = base_url[:scheme_sep + 3 + slash]
		path_part = rest[slash:]
	}
	if strings.has_prefix(loc, "/") {
		return strings.concatenate([]string{origin, loc}, allocator), true
	}
	if q := strings.index_byte(path_part, '?'); q >= 0 {
		path_part = path_part[:q]
	}
	dir := "/"
	if last_sl := strings.last_index_byte(path_part, '/'); last_sl >= 0 {
		dir = path_part[:last_sl + 1]
	}
	return strings.concatenate([]string{origin, dir, loc}, allocator), true
}

download_stt_model :: proc(
	url: string,
	expected_sha256: string,
	dest_dir: string,
	filename: string,
	transport: jnet.Transport,
	cancel_flag: ^bool = nil,
	progress_cb: proc(user: rawptr, progress: f32) = nil,
	progress_user: rawptr = nil,
	dns_resolver: ai.DNS_Resolver_Proc = nil,
	dns_resolver_user: rawptr = nil,
	allocator := context.allocator,
	max_bytes: int = MAX_MODEL_DOWNLOAD_BYTES,
) -> (final_path: string, ok: bool, err_msg: string) {
	trimmed_url := strings.trim_space(url)
	if trimmed_url != TINY_EN_MODEL_URL || sys.has_dotdot_segment(trimmed_url) {
		return "", false, strings.clone("Model download URL is not in the pinned Hugging Face allowlist", allocator)
	}
	eff_max_bytes := clamp(max_bytes, 1, MAX_MODEL_DOWNLOAD_BYTES)
	if !is_valid_sha256_hex(strings.trim_space(expected_sha256)) {
		return "", false, strings.clone("Model download requires a valid 64-character SHA-256 checksum", allocator)
	}
	if !sys.is_safe_single_filename(filename) {
		return "", false, strings.clone("Invalid model destination filename", allocator)
	}
	eff_transport := transport
	if eff_transport.send == nil {
		eff_transport = jnet.default_transport()
	}

	cur_url := strings.clone(trimmed_url, context.temp_allocator)
	resp: jnet.Response
	got_resp := false

	for hop := 0; hop <= MAX_MODEL_REDIRECT_HOPS; hop += 1 {
		if cancel_flag != nil && sync.atomic_load(cancel_flag) {
			return "", false, strings.clone("Model download cancelled", allocator)
		}
		gerr, gmsg := ai.validate_web_fetch_url(cur_url, dns_resolver, dns_resolver_user)
		if gerr != .None {
			return "", false, strings.clone(gmsg if len(gmsg) > 0 else "Model URL blocked by network guard", allocator)
		}
		if progress_cb != nil {
			progress_cb(progress_user, 0.1 + 0.1 * f32(hop))
		}
		req := jnet.Request{
			method             = .Get,
			url                = cur_url,
			timeout_ms         = 120_000,
			max_response_bytes = eff_max_bytes,
			follow_redirects   = false,
		}
		r := eff_transport.send(eff_transport.user, req, cancel_flag, context.allocator)
		if r.error != .None {
			jnet.response_destroy(&r)
			return "", false, strings.clone("Failed to download local voice model", allocator)
		}
		if r.status_code == 301 || r.status_code == 302 || r.status_code == 303 || r.status_code == 307 || r.status_code == 308 {
			loc := ""
			for h in r.headers {
				if strings.equal_fold(h.name, "location") {
					loc = strings.clone(h.value, context.temp_allocator)
					break
				}
			}
			jnet.response_destroy(&r)
			if hop == MAX_MODEL_REDIRECT_HOPS {
				return "", false, strings.clone("Model download exceeded redirect hop limit", allocator)
			}
			next_url, rok := resolve_redirect_url(cur_url, loc, context.temp_allocator)
			if !rok {
				return "", false, strings.clone("Model download redirect target is invalid", allocator)
			}
			cur_url = next_url
			continue
		}
		resp = r
		got_resp = true
		break
	}

	if !got_resp {
		return "", false, strings.clone("Model download failed without a response", allocator)
	}
	defer jnet.response_destroy(&resp)

	if resp.status_code < 200 || resp.status_code >= 300 {
		return "", false, fmt.aprintf("Model download returned HTTP %d", resp.status_code, allocator = allocator)
	}
	if len(resp.body) == 0 || len(resp.body) > eff_max_bytes {
		return "", false, strings.clone("Downloaded model size is empty or exceeds the 100 MiB safety limit", allocator)
	}
	if progress_cb != nil {
		progress_cb(progress_user, 0.85)
	}

	digest := hash.hash_bytes(.SHA256, resp.body, context.temp_allocator)
	got_hex := strings.to_lower(string(hex.encode(digest, context.temp_allocator)), context.temp_allocator)
	exp_hex := strings.to_lower(strings.trim_space(expected_sha256), context.temp_allocator)
	if len(got_hex) != len(exp_hex) || crypto.compare_constant_time(transmute([]u8)got_hex, transmute([]u8)exp_hex) != 1 {
		return "", false, strings.clone("Downloaded model failed SHA-256 integrity verification", allocator)
	}

	if !sys.ensure_private_dir(dest_dir) {
		return "", false, strings.clone("Failed to create private model directory", allocator)
	}
	written, wok := sys.write_private_file_atomic(dest_dir, filename, resp.body, allocator)
	if !wok {
		return "", false, strings.clone("Failed to save verified model file atomically", allocator)
	}
	if progress_cb != nil {
		progress_cb(progress_user, 1.0)
	}
	return written, true, ""
}

transcribe_local_whisper :: proc(
	samples: []i16,
	cfg: STT_Config,
	cancel_flag: ^bool,
	allocator := context.allocator,
) -> STT_Result {
	if len(samples) == 0 {
		return STT_Result{ok = false, err_msg = strings.clone("No speech audio captured", allocator)}
	}
	trimmed := trim_silence_pcm16(samples)
	if len(trimmed) == 0 {
		return STT_Result{ok = false, err_msg = strings.clone("Audio recording was silent", allocator)}
	}

	runner: Subprocess_Run_Proc = cfg.subprocess_runner
	if runner == nil {
		runner = sys.run_subprocess_bounded
	}
	bin_path := ""
	if cfg.subprocess_runner != nil && len(strings.trim_space(cfg.whisper_bin)) > 0 {
		bin_path = strings.clone(strings.trim_space(cfg.whisper_bin), context.temp_allocator)
	} else {
		cands: [2]string
		n_cands := 0
		if len(strings.trim_space(cfg.whisper_bin)) > 0 {
			cands[0] = strings.trim_space(cfg.whisper_bin)
			n_cands = 1
		} else {
			cands[0] = "whisper-cli"
			cands[1] = "whisper-cpp"
			n_cands = 2
		}
		resolved, rok := sys.find_executable_in_path(cands[:n_cands], context.temp_allocator)
		if !rok || len(resolved) == 0 {
			return STT_Result{
				ok      = false,
				err_msg = strings.clone("Local whisper-cli was not found on this device. Install whisper-cpp or enable Cloud STT fallback in Private & Local.", allocator),
			}
		}
		bin_path = resolved
	}

	mpath, mok := local_model_path(cfg.data_dir, cfg.model_preset, context.temp_allocator)
	if !mok || !os.exists(mpath) {
		return STT_Result{
			ok      = false,
			err_msg = strings.clone("Local voice model is not installed yet. Download Tiny Model in Private & Local.", allocator),
		}
	}

	tmp_dir, derr := os.join_path([]string{strings.trim_space(cfg.data_dir), "tmp-voice"}, context.temp_allocator)
	if derr != nil || !sys.ensure_private_dir(tmp_dir) {
		return STT_Result{
			ok      = false,
			err_msg = strings.clone("Failed to prepare private temporary voice directory", allocator),
		}
	}

	rnd: [8]u8
	crypto.rand_bytes(rnd[:])
	wav_name := fmt.tprintf("voice-%s.wav", string(hex.encode(rnd[:], context.temp_allocator)))
	wav_bytes := encode_wav_pcm16(trimmed, DEFAULT_SAMPLE_RATE, context.temp_allocator)
	wav_path, wok := sys.write_private_file_atomic(tmp_dir, wav_name, wav_bytes, context.temp_allocator)
	if !wok {
		return STT_Result{
			ok      = false,
			err_msg = strings.clone("Failed to write private temporary WAV file", allocator),
		}
	}
	defer _ = sys.secure_wipe_and_remove_file(wav_path)

	argv := [7]string{bin_path, "-m", mpath, "-f", wav_path, "--no-timestamps", "-nt"}
	stdout, _, ok, err_msg := runner(argv[:], 45_000, 64 * 1024, cancel_flag, context.allocator)
	defer if len(stdout) > 0 { delete(stdout) }
	defer if len(err_msg) > 0 { delete(err_msg) }

	if !ok {
		return STT_Result{
			ok      = false,
			err_msg = strings.clone(err_msg if len(err_msg) > 0 else "Local speech transcription failed", allocator),
		}
	}
	clean := strings.trim_space(stdout)
	if len(clean) == 0 {
		return STT_Result{
			ok      = false,
			err_msg = strings.clone("No speech recognized in recording", allocator),
		}
	}
	return STT_Result{
		ok         = true,
		transcript = strings.clone(clean, allocator),
		used_cloud = false,
	}
}

@(private="file")
parse_openai_transcript_json :: proc(body: string, allocator: mem.Allocator) -> (string, bool) {
	sc := jnet.json_scanner_init(body)
	if !jnet.json_expect_byte(&sc, '{') {
		return "", false
	}
	first := true
	for key, ok := jnet.json_object_next(&sc, &first, context.temp_allocator); ok; key, ok = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		if key == "text" {
			if val, vok := jnet.json_read_string(&sc, allocator); vok {
				return val, true
			}
			return "", false
		}
		if !jnet.json_skip_value(&sc) {
			return "", false
		}
	}
	return "", false
}

@(private="file")
parse_gemini_transcript_json :: proc(body: string, allocator: mem.Allocator) -> (string, bool) {
	sc := jnet.json_scanner_init(body)
	if !jnet.json_expect_byte(&sc, '{') {
		return "", false
	}
	first := true
	for key, ok := jnet.json_object_next(&sc, &first, context.temp_allocator); ok; key, ok = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		if key == "candidates" {
			if !jnet.json_expect_byte(&sc, '[') { return "", false }
			fa := true
			for jnet.json_array_next(&sc, &fa) {
				if !jnet.json_expect_byte(&sc, '{') { return "", false }
				fc := true
				for ck, cok := jnet.json_object_next(&sc, &fc, context.temp_allocator); cok; ck, cok = jnet.json_object_next(&sc, &fc, context.temp_allocator) {
					if ck == "content" {
						if !jnet.json_expect_byte(&sc, '{') { return "", false }
						fco := true
						for pk, pok := jnet.json_object_next(&sc, &fco, context.temp_allocator); pok; pk, pok = jnet.json_object_next(&sc, &fco, context.temp_allocator) {
							if pk == "parts" {
								if !jnet.json_expect_byte(&sc, '[') { return "", false }
								fp := true
								for jnet.json_array_next(&sc, &fp) {
									if !jnet.json_expect_byte(&sc, '{') { return "", false }
									fpo := true
									for tk, tok := jnet.json_object_next(&sc, &fpo, context.temp_allocator); tok; tk, tok = jnet.json_object_next(&sc, &fpo, context.temp_allocator) {
										if tk == "text" {
											if val, vok := jnet.json_read_string(&sc, allocator); vok {
												return val, true
											}
										} else {
											_ = jnet.json_skip_value(&sc)
										}
									}
								}
							} else {
								_ = jnet.json_skip_value(&sc)
							}
						}
					} else {
						_ = jnet.json_skip_value(&sc)
					}
				}
			}
		} else {
			_ = jnet.json_skip_value(&sc)
		}
	}
	return "", false
}

transcribe_cloud_stt :: proc(
	samples: []i16,
	cfg: STT_Config,
	cancel_flag: ^bool,
	allocator := context.allocator,
) -> STT_Result {
	if !cfg.cloud_opt_in || cfg.mode != .Cloud {
		return STT_Result{
			ok      = false,
			err_msg = strings.clone("Cloud speech transcription is disabled. Enable Cloud STT fallback in Private & Local first.", allocator),
		}
	}
	if len(strings.trim_space(cfg.api_key)) == 0 {
		return STT_Result{
			ok      = false,
			err_msg = strings.clone("Cloud STT requires an API key saved in System Keychain.", allocator),
		}
	}
	if len(samples) == 0 {
		return STT_Result{ok = false, err_msg = strings.clone("No speech audio captured", allocator)}
	}
	trimmed := trim_silence_pcm16(samples)
	if len(trimmed) == 0 {
		return STT_Result{ok = false, err_msg = strings.clone("Audio recording was silent", allocator)}
	}

	wav_bytes := encode_wav_pcm16(trimmed, DEFAULT_SAMPLE_RATE, context.temp_allocator)
	eff_transport := cfg.transport
	if eff_transport.send == nil {
		eff_transport = jnet.default_transport()
	}
	extras := [1]string{cfg.api_key}
	provider := strings.to_lower(strings.trim_space(cfg.cloud_provider), context.temp_allocator)

	if provider == "gemini" {
		b64 := base64.encode(wav_bytes, base64.ENC_TABLE, context.temp_allocator)
		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, len(b64) + 256, context.temp_allocator)
		strings.write_string(&sb, `{"contents":[{"parts":[{"text":"Transcribe this speech accurately as plain text with no extra commentary."},{"inline_data":{"mime_type":"audio/wav","data":"`)
		strings.write_string(&sb, b64)
		strings.write_string(&sb, `"}}]}]}`)
		body_str := strings.to_string(sb)
		headers := [2]jnet.Header{
			{name = "Content-Type", value = "application/json"},
			{name = "x-goog-api-key", value = cfg.api_key},
		}
		req := jnet.Request{
			method             = .Post,
			url                = "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent",
			headers            = headers[:],
			body               = transmute([]u8)body_str,
			timeout_ms         = 45_000,
			max_response_bytes = 256 * 1024,
			follow_redirects   = false,
		}
		resp := eff_transport.send(eff_transport.user, req, cancel_flag, context.allocator)
		defer jnet.response_destroy(&resp)
		if resp.error != .None {
			return STT_Result{ok = false, err_msg = strings.clone("Cloud STT network request failed", allocator), used_cloud = true}
		}
		if resp.status_code < 200 || resp.status_code >= 300 {
			raw_err := fmt.tprintf("Cloud STT returned HTTP %d: %s", resp.status_code, string(resp.body[:min(len(resp.body), 240)]))
			return STT_Result{ok = false, err_msg = sec.redact_text(raw_err, extras[:], allocator), used_cloud = true}
		}
		txt, pok := parse_gemini_transcript_json(string(resp.body), allocator)
		if !pok || len(strings.trim_space(txt)) == 0 {
			if len(txt) > 0 { delete(txt, allocator) }
			return STT_Result{ok = false, err_msg = strings.clone("Cloud STT returned an empty transcript", allocator), used_cloud = true}
		}
		return STT_Result{ok = true, transcript = txt, used_cloud = true}
	}

	boundary := "----WorkingAvocadoVoiceBoundary7MA4YWxk"
	body := make([dynamic]u8, 0, len(wav_bytes) + 512, context.temp_allocator)
	append(&body, ..transmute([]u8)fmt.tprintf("--%s\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\nwhisper-1\r\n", boundary))
	append(&body, ..transmute([]u8)fmt.tprintf("--%s\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n", boundary))
	append(&body, ..wav_bytes)
	append(&body, ..transmute([]u8)fmt.tprintf("\r\n--%s--\r\n", boundary))

	auth_hdr := fmt.tprintf("Bearer %s", cfg.api_key)
	ct_hdr := fmt.tprintf("multipart/form-data; boundary=%s", boundary)
	headers := [2]jnet.Header{
		{name = "Authorization", value = auth_hdr},
		{name = "Content-Type", value = ct_hdr},
	}
	req := jnet.Request{
		method             = .Post,
		url                = "https://api.openai.com/v1/audio/transcriptions",
		headers            = headers[:],
		body               = body[:],
		timeout_ms         = 45_000,
		max_response_bytes = 256 * 1024,
		follow_redirects   = false,
	}
	resp := eff_transport.send(eff_transport.user, req, cancel_flag, context.allocator)
	defer jnet.response_destroy(&resp)
	if resp.error != .None {
		return STT_Result{ok = false, err_msg = strings.clone("Cloud STT network request failed", allocator), used_cloud = true}
	}
	if resp.status_code < 200 || resp.status_code >= 300 {
		raw_err := fmt.tprintf("Cloud STT returned HTTP %d: %s", resp.status_code, string(resp.body[:min(len(resp.body), 240)]))
		return STT_Result{ok = false, err_msg = sec.redact_text(raw_err, extras[:], allocator), used_cloud = true}
	}
	txt, pok := parse_openai_transcript_json(string(resp.body), allocator)
	if !pok || len(strings.trim_space(txt)) == 0 {
		if len(txt) > 0 { delete(txt, allocator) }
		return STT_Result{ok = false, err_msg = strings.clone("Cloud STT returned an empty transcript", allocator), used_cloud = true}
	}
	return STT_Result{ok = true, transcript = txt, used_cloud = true}
}

@(private="file")
production_stt_transcribe :: proc(
	user: rawptr,
	samples: []i16,
	cfg: STT_Config,
	cancel_flag: ^bool,
	allocator: mem.Allocator,
) -> STT_Result {
	_ = user
	if cfg.mode == .Cloud {
		return transcribe_cloud_stt(samples, cfg, cancel_flag, allocator)
	}
	return transcribe_local_whisper(samples, cfg, cancel_flag, allocator)
}

production_stt_engine :: proc() -> STT_Engine {
	return STT_Engine{
		user       = nil,
		transcribe = production_stt_transcribe,
	}
}

Mock_STT_Engine :: struct {
	transcript: string,
	fail:       bool,
	err_msg:    string,
	calls:      int,
}

@(private="file")
mock_stt_transcribe :: proc(
	user: rawptr,
	samples: []i16,
	cfg: STT_Config,
	cancel_flag: ^bool,
	allocator: mem.Allocator,
) -> STT_Result {
	_ = samples
	_ = cfg
	_ = cancel_flag
	m := cast(^Mock_STT_Engine)user
	if m == nil {
		return STT_Result{ok = false, err_msg = strings.clone("Mock STT missing", allocator)}
	}
	m.calls += 1
	if m.fail {
		msg := m.err_msg if len(m.err_msg) > 0 else "Mock STT error"
		return STT_Result{ok = false, err_msg = strings.clone(msg, allocator)}
	}
	return STT_Result{ok = true, transcript = strings.clone(m.transcript, allocator)}
}

mock_stt_engine_as_engine :: proc(m: ^Mock_STT_Engine) -> STT_Engine {
	return STT_Engine{
		user       = m,
		transcribe = mock_stt_transcribe,
	}
}

Voice_Session_Kind :: enum u8 {
	Idle,
	Transcribing,
	Downloading_Model,
}

Voice_Session :: struct {
	mu:                 sync.Mutex,
	worker:             ^thread.Thread,
	generation:         u64,
	kind:               Voice_Session_Kind,
	cancel_flag:        bool,
	download_progress:  f32,
	wake_cb:            proc(user: rawptr),
	wake_user:          rawptr,
	has_stt_result:     bool,
	stt_result:         STT_Result,
	has_dl_result:      bool,
	dl_result:          Model_Download_Result,
	allocator:          mem.Allocator,
}

@(private="file")
Voice_Job :: struct {
	session:           ^Voice_Session,
	kind:              Voice_Session_Kind,
	generation:        u64,
	engine:            STT_Engine,
	samples:           []i16,
	cfg:               STT_Config,
	url:               string,
	expected_sha256:   string,
	dest_dir:          string,
	filename:          string,
	transport:         jnet.Transport,
	dns_resolver:      ai.DNS_Resolver_Proc,
	dns_resolver_user: rawptr,
	allocator:         mem.Allocator,
}

@(private="file")
destroy_voice_job :: proc(job: ^Voice_Job) {
	if job == nil {
		return
	}
	alloc := job.allocator
	if len(job.samples) > 0 { delete(job.samples, alloc) }
	destroy_stt_config(&job.cfg, alloc)
	if len(job.url) > 0 { delete(job.url, alloc) }
	if len(job.expected_sha256) > 0 { delete(job.expected_sha256, alloc) }
	if len(job.dest_dir) > 0 { delete(job.dest_dir, alloc) }
	if len(job.filename) > 0 { delete(job.filename, alloc) }
	free(job, alloc)
}

voice_session_init :: proc(vs: ^Voice_Session, allocator := context.allocator) {
	if vs == nil {
		return
	}
	vs^ = Voice_Session{
		kind      = .Idle,
		allocator = allocator,
	}
}

voice_session_set_wake :: proc(vs: ^Voice_Session, cb: proc(user: rawptr), user: rawptr = nil) {
	if vs == nil {
		return
	}
	sync.mutex_lock(&vs.mu)
	vs.wake_cb = cb
	vs.wake_user = user
	sync.mutex_unlock(&vs.mu)
}

@(private="file")
join_voice_worker :: proc(vs: ^Voice_Session) {
	sync.mutex_lock(&vs.mu)
	w := vs.worker
	vs.worker = nil
	sync.mutex_unlock(&vs.mu)
	if w != nil {
		thread.join(w)
		thread.destroy(w)
	}
}

voice_session_cancel :: proc(vs: ^Voice_Session) {
	if vs == nil {
		return
	}
	sync.atomic_store(&vs.cancel_flag, true)
	sync.mutex_lock(&vs.mu)
	vs.generation += 1
	vs.kind = .Idle
	if vs.has_stt_result {
		destroy_stt_result(&vs.stt_result, vs.allocator)
		vs.has_stt_result = false
	}
	if vs.has_dl_result {
		destroy_model_download_result(&vs.dl_result, vs.allocator)
		vs.has_dl_result = false
	}
	sync.mutex_unlock(&vs.mu)
}

voice_session_destroy :: proc(vs: ^Voice_Session) {
	if vs == nil {
		return
	}
	sync.atomic_store(&vs.cancel_flag, true)
	sync.mutex_lock(&vs.mu)
	vs.wake_cb = nil
	vs.wake_user = nil
	vs.generation += 1
	sync.mutex_unlock(&vs.mu)

	join_voice_worker(vs)

	sync.mutex_lock(&vs.mu)
	alloc := vs.allocator
	if vs.has_stt_result {
		destroy_stt_result(&vs.stt_result, alloc)
		vs.has_stt_result = false
	}
	if vs.has_dl_result {
		destroy_model_download_result(&vs.dl_result, alloc)
		vs.has_dl_result = false
	}
	vs.kind = .Idle
	sync.mutex_unlock(&vs.mu)
}

@(private="file")
dl_progress_cb :: proc(user: rawptr, progress: f32) {
	vs := cast(^Voice_Session)user
	if vs == nil {
		return
	}
	sync.mutex_lock(&vs.mu)
	vs.download_progress = clamp(progress, 0, 1)
	cb := vs.wake_cb
	cu := vs.wake_user
	sync.mutex_unlock(&vs.mu)
	if cb != nil {
		cb(cu)
	}
}

@(private="file")
voice_worker_proc :: proc(t: ^thread.Thread) {
	job := cast(^Voice_Job)t.data
	if job == nil {
		return
	}
	context.allocator = job.allocator
	defer free_all(context.temp_allocator)
	defer destroy_voice_job(job)

	vs := job.session
	switch job.kind {
	case .Transcribing:
		eff_eng := job.engine
		if eff_eng.transcribe == nil {
			eff_eng = production_stt_engine()
		}
		res := eff_eng.transcribe(eff_eng.user, job.samples, job.cfg, &vs.cancel_flag, vs.allocator)
		wake_cb: proc(user: rawptr) = nil
		wake_user: rawptr = nil
		sync.mutex_lock(&vs.mu)
		if job.generation == vs.generation && !sync.atomic_load(&vs.cancel_flag) {
			if vs.has_stt_result {
				destroy_stt_result(&vs.stt_result, vs.allocator)
			}
			vs.stt_result = res
			vs.has_stt_result = true
			vs.kind = .Idle
			wake_cb = vs.wake_cb
			wake_user = vs.wake_user
		} else {
			destroy_stt_result(&res, vs.allocator)
			if job.generation == vs.generation {
				vs.kind = .Idle
			}
		}
		sync.mutex_unlock(&vs.mu)
		if wake_cb != nil {
			wake_cb(wake_user)
		}

	case .Downloading_Model:
		fpath, ok, err_msg := download_stt_model(
			job.url,
			job.expected_sha256,
			job.dest_dir,
			job.filename,
			job.transport,
			&vs.cancel_flag,
			dl_progress_cb,
			vs,
			job.dns_resolver,
			job.dns_resolver_user,
			vs.allocator,
		)
		res := Model_Download_Result{
			ok         = ok,
			final_path = fpath,
			err_msg    = err_msg,
		}
		wake_cb: proc(user: rawptr) = nil
		wake_user: rawptr = nil
		sync.mutex_lock(&vs.mu)
		if job.generation == vs.generation && !sync.atomic_load(&vs.cancel_flag) {
			if vs.has_dl_result {
				destroy_model_download_result(&vs.dl_result, vs.allocator)
			}
			vs.dl_result = res
			vs.has_dl_result = true
			vs.kind = .Idle
			wake_cb = vs.wake_cb
			wake_user = vs.wake_user
		} else {
			destroy_model_download_result(&res, vs.allocator)
			if job.generation == vs.generation {
				vs.kind = .Idle
			}
		}
		sync.mutex_unlock(&vs.mu)
		if wake_cb != nil {
			wake_cb(wake_user)
		}

	case .Idle:
	}
}

voice_session_start_transcribe :: proc(
	vs: ^Voice_Session,
	engine: STT_Engine,
	samples: []i16,
	cfg: STT_Config,
) -> bool {
	if vs == nil || len(samples) == 0 {
		return false
	}
	sync.atomic_store(&vs.cancel_flag, true)
	join_voice_worker(vs)

	sync.mutex_lock(&vs.mu)
	vs.generation += 1
	gen := vs.generation
	alloc := vs.allocator
	if vs.has_stt_result {
		destroy_stt_result(&vs.stt_result, alloc)
		vs.has_stt_result = false
	}
	sync.mutex_unlock(&vs.mu)

	sync.atomic_store(&vs.cancel_flag, false)

	cloned_samples := make([]i16, len(samples), alloc)
	copy(cloned_samples, samples)

	job := new(Voice_Job, alloc)
	job^ = Voice_Job{
		session    = vs,
		kind       = .Transcribing,
		generation = gen,
		engine     = engine,
		samples    = cloned_samples,
		cfg        = clone_stt_config(cfg, alloc),
		allocator  = alloc,
	}
	w := thread.create(voice_worker_proc)
	if w == nil {
		destroy_voice_job(job)
		return false
	}
	w.data = job
	sync.mutex_lock(&vs.mu)
	vs.worker = w
	vs.kind = .Transcribing
	sync.mutex_unlock(&vs.mu)
	thread.start(w)
	return true
}

voice_session_start_model_download :: proc(
	vs: ^Voice_Session,
	url: string,
	expected_sha256: string,
	dest_dir: string,
	filename: string,
	transport: jnet.Transport,
	dns_resolver: ai.DNS_Resolver_Proc = nil,
	dns_resolver_user: rawptr = nil,
) -> bool {
	if vs == nil {
		return false
	}
	sync.atomic_store(&vs.cancel_flag, true)
	join_voice_worker(vs)

	sync.mutex_lock(&vs.mu)
	vs.generation += 1
	gen := vs.generation
	alloc := vs.allocator
	vs.download_progress = 0
	if vs.has_dl_result {
		destroy_model_download_result(&vs.dl_result, alloc)
		vs.has_dl_result = false
	}
	sync.mutex_unlock(&vs.mu)

	sync.atomic_store(&vs.cancel_flag, false)

	job := new(Voice_Job, alloc)
	job^ = Voice_Job{
		session           = vs,
		kind              = .Downloading_Model,
		generation        = gen,
		url               = strings.clone(url, alloc),
		expected_sha256   = strings.clone(expected_sha256, alloc),
		dest_dir          = strings.clone(dest_dir, alloc),
		filename          = strings.clone(filename, alloc),
		transport         = transport,
		dns_resolver      = dns_resolver,
		dns_resolver_user = dns_resolver_user,
		allocator         = alloc,
	}
	w := thread.create(voice_worker_proc)
	if w == nil {
		destroy_voice_job(job)
		return false
	}
	w.data = job
	sync.mutex_lock(&vs.mu)
	vs.worker = w
	vs.kind = .Downloading_Model
	sync.mutex_unlock(&vs.mu)
	thread.start(w)
	return true
}

voice_session_poll_stt :: proc(vs: ^Voice_Session) -> (STT_Result, bool) {
	if vs == nil {
		return {}, false
	}
	sync.mutex_lock(&vs.mu)
	defer sync.mutex_unlock(&vs.mu)
	if !vs.has_stt_result {
		return {}, false
	}
	out := vs.stt_result
	vs.stt_result = {}
	vs.has_stt_result = false
	return out, true
}

voice_session_poll_download :: proc(vs: ^Voice_Session) -> (Model_Download_Result, bool, f32) {
	if vs == nil {
		return {}, false, 0
	}
	sync.mutex_lock(&vs.mu)
	defer sync.mutex_unlock(&vs.mu)
	prog := vs.download_progress
	if !vs.has_dl_result {
		return {}, false, prog
	}
	out := vs.dl_result
	vs.dl_result = {}
	vs.has_dl_result = false
	return out, true, prog
}
