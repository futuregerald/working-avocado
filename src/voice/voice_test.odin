package voice

import "core:crypto/hash"
import "core:encoding/endian"
import "core:encoding/hex"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import jnet "jatelo:net"
import "../model"
import "../sys"

@(private="file")
voice_test_dns :: proc(user: rawptr, host: string, allocator := context.temp_allocator) -> ([]net.Address, bool) {
	_ = user
	_ = host
	addrs := make([]net.Address, 1, allocator)
	addrs[0] = net.IP4_Address{93, 184, 216, 34}
	return addrs, true
}

@(private="file")
g_captured_wav_path: string

@(private="file")
g_stub_should_fail: bool

@(private="file")
stub_whisper_runner :: proc(
	argv: []string,
	timeout_ms: i32,
	max_stdout: int,
	cancel_flag: ^bool,
	allocator: mem.Allocator,
) -> (stdout: string, exit_code: int, ok: bool, err_msg: string) {
	_ = timeout_ms
	_ = max_stdout
	_ = cancel_flag
	for i := 0; i + 1 < len(argv); i += 1 {
		if argv[i] == "-f" {
			g_captured_wav_path = strings.clone(argv[i + 1], context.temp_allocator)
		}
	}
	if g_stub_should_fail {
		return "", 1, false, strings.clone("stub whisper failure", allocator)
	}
	return strings.clone("Schedule a daily hunt at 8:00\n", allocator), 0, true, ""
}

@(test)
test_wav_encode_rms_and_silence_trim :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	silence := make([]i16, 3200, context.temp_allocator)
	testing.expect_value(t, compute_rms_level(silence), f32(0))
	trimmed_silent := trim_silence_pcm16(silence)
	testing.expect_value(t, len(trimmed_silent), 0)

	samples := make([]i16, 8000, context.temp_allocator)
	for i in 2000 ..< 6000 {
		angle := 2.0 * math.PI * 440.0 * f64(i) / 16000.0
		samples[i] = i16(math.sin(angle) * 20000.0)
	}
	rms := compute_rms_level(samples[2000:6000])
	testing.expect(t, rms > 0.35 && rms < 0.6)

	trimmed := trim_silence_pcm16(samples, 320, 400)
	testing.expect(t, len(trimmed) < len(samples))
	testing.expect(t, len(trimmed) >= 4000)

	wav := encode_wav_pcm16(trimmed, 16000, context.allocator)
	defer delete(wav)
	testing.expect_value(t, len(wav), WAV_HEADER_BYTES + len(trimmed) * 2)
	testing.expect_value(t, string(wav[0:4]), "RIFF")
	testing.expect_value(t, string(wav[8:12]), "WAVE")
	testing.expect_value(t, string(wav[12:16]), "fmt ")
	pcm_fmt, _ := endian.get_u16(wav[20:22], .Little)
	chans, _ := endian.get_u16(wav[22:24], .Little)
	rate, _ := endian.get_u32(wav[24:28], .Little)
	bits, _ := endian.get_u16(wav[34:36], .Little)
	data_sz, _ := endian.get_u32(wav[40:44], .Little)
	testing.expect_value(t, pcm_fmt, u16(1))
	testing.expect_value(t, chans, u16(1))
	testing.expect_value(t, rate, u32(16000))
	testing.expect_value(t, bits, u16(16))
	testing.expect_value(t, string(wav[36:40]), "data")
	testing.expect_value(t, data_sz, u32(len(trimmed) * 2))
}

@(test)
test_local_whisper_adapter_wipes_temp_wav_on_success_and_error :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	dir := fmt.tprintf("/tmp/wa-voice-local-%d", os.get_pid())
	models_dir := fmt.tprintf("%s/models", dir)
	testing.expect(t, sys.ensure_private_dir(models_dir))
	defer _ = os.remove_all(dir)

	samples := make([]i16, 1600, context.temp_allocator)
	for i in 0 ..< len(samples) {
		samples[i] = 8000 if (i % 2 == 0) else -8000
	}

	cfg_missing := STT_Config{
		mode              = .Local,
		model_preset      = .Tiny_En,
		whisper_bin       = "/opt/fake/whisper-cli",
		data_dir          = dir,
		subprocess_runner = stub_whisper_runner,
	}
	res_missing := transcribe_local_whisper(samples, cfg_missing, nil, context.allocator)
	defer destroy_stt_result(&res_missing)
	testing.expect(t, !res_missing.ok)
	testing.expect(t, strings.contains(res_missing.err_msg, "model"))

	mpath, mok := sys.write_private_file_atomic(models_dir, TINY_EN_MODEL_FILENAME, transmute([]u8)string("ggml-stub"), context.allocator)
	testing.expect(t, mok)
	defer delete(mpath)

	g_stub_should_fail = false
	g_captured_wav_path = ""
	res_ok := transcribe_local_whisper(samples, cfg_missing, nil, context.allocator)
	defer destroy_stt_result(&res_ok)
	testing.expect(t, res_ok.ok)
	testing.expect_value(t, res_ok.transcript, "Schedule a daily hunt at 8:00")
	testing.expect(t, len(g_captured_wav_path) > 0)
	testing.expect(t, !os.exists(g_captured_wav_path))

	g_stub_should_fail = true
	g_captured_wav_path = ""
	res_err := transcribe_local_whisper(samples, cfg_missing, nil, context.allocator)
	defer destroy_stt_result(&res_err)
	testing.expect(t, !res_err.ok)
	testing.expect(t, len(g_captured_wav_path) > 0)
	testing.expect(t, !os.exists(g_captured_wav_path))
}

@(test)
test_model_download_allowlist_and_sha256_verification :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	dir := fmt.tprintf("/tmp/wa-voice-dl-%d", os.get_pid())
	defer _ = os.remove_all(dir)

	payload := "verified-tiny-whisper-model-fixture"
	digest := hash.hash_bytes(.SHA256, transmute([]u8)payload, context.temp_allocator)
	good_sha := string(hex.encode(digest, context.temp_allocator))

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)
	jnet.mock_on(&mt, .Get, TINY_EN_MODEL_URL, 200, payload)

	_, bad_url_ok, bad_url_err := download_stt_model("https://evil.example.com/model.bin", good_sha, dir, TINY_EN_MODEL_FILENAME, jnet.mock_transport_as_transport(&mt), nil, nil, nil, voice_test_dns, nil, context.allocator)
	defer if len(bad_url_err) > 0 { delete(bad_url_err) }
	testing.expect(t, !bad_url_ok)

	bad_sha := "0000000000000000000000000000000000000000000000000000000000000000"
	_, bad_sha_ok, bad_sha_err := download_stt_model(TINY_EN_MODEL_URL, bad_sha, dir, TINY_EN_MODEL_FILENAME, jnet.mock_transport_as_transport(&mt), nil, nil, nil, voice_test_dns, nil, context.allocator)
	defer if len(bad_sha_err) > 0 { delete(bad_sha_err) }
	testing.expect(t, !bad_sha_ok)

	fpath, good_ok, good_err := download_stt_model(TINY_EN_MODEL_URL, good_sha, dir, TINY_EN_MODEL_FILENAME, jnet.mock_transport_as_transport(&mt), nil, nil, nil, voice_test_dns, nil, context.allocator)
	defer if len(fpath) > 0 { delete(fpath) }
	defer if len(good_err) > 0 { delete(good_err) }
	testing.expect(t, good_ok)
	testing.expect(t, os.exists(fpath))

	_, cap_ok, cap_err := download_stt_model(TINY_EN_MODEL_URL, good_sha, dir, TINY_EN_MODEL_FILENAME, jnet.mock_transport_as_transport(&mt), nil, nil, nil, voice_test_dns, nil, context.allocator, max_bytes = 8)
	defer if len(cap_err) > 0 { delete(cap_err) }
	testing.expect(t, !cap_ok)

	mt_ssrf: jnet.Mock_Transport
	jnet.mock_transport_init(&mt_ssrf)
	defer jnet.mock_transport_destroy(&mt_ssrf)
	jnet.mock_on(&mt_ssrf, .Get, TINY_EN_MODEL_URL, 302, "", headers = []jnet.Header{{name = "Location", value = "https://127.0.0.1/evil.bin"}})
	_, ssrf_ok, ssrf_err := download_stt_model(TINY_EN_MODEL_URL, good_sha, dir, TINY_EN_MODEL_FILENAME, jnet.mock_transport_as_transport(&mt_ssrf), nil, nil, nil, voice_test_dns, nil, context.allocator)
	defer if len(ssrf_err) > 0 { delete(ssrf_err) }
	testing.expect(t, !ssrf_ok)

	mt_hops: jnet.Mock_Transport
	jnet.mock_transport_init(&mt_hops)
	defer jnet.mock_transport_destroy(&mt_hops)
	jnet.mock_on(&mt_hops, .Get, TINY_EN_MODEL_URL, 302, "", headers = []jnet.Header{{name = "Location", value = "https://cdn.example.com/h1"}})
	jnet.mock_on(&mt_hops, .Get, "https://cdn.example.com/h1", 302, "", headers = []jnet.Header{{name = "Location", value = "https://cdn.example.com/h2"}})
	jnet.mock_on(&mt_hops, .Get, "https://cdn.example.com/h2", 302, "", headers = []jnet.Header{{name = "Location", value = "https://cdn.example.com/h3"}})
	jnet.mock_on(&mt_hops, .Get, "https://cdn.example.com/h3", 302, "", headers = []jnet.Header{{name = "Location", value = "https://cdn.example.com/h4"}})
	_, hops_ok, hops_err := download_stt_model(TINY_EN_MODEL_URL, good_sha, dir, TINY_EN_MODEL_FILENAME, jnet.mock_transport_as_transport(&mt_hops), nil, nil, nil, voice_test_dns, nil, context.allocator)
	defer if len(hops_err) > 0 { delete(hops_err) }
	testing.expect(t, !hops_ok)
}

@(test)
test_cloud_stt_opt_in_gate_providers_and_secret_redaction :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	samples := make([]i16, 1600, context.temp_allocator)
	for i in 0 ..< len(samples) {
		samples[i] = 9000 if (i % 2 == 0) else -9000
	}

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(&mt, .Post, "https://api.openai.com/v1/audio/transcriptions", 200, `{"text":"Move Northstar to Interviewing"}`)
	jnet.mock_on(&mt, .Post, "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent", 200, `{"candidates":[{"content":{"parts":[{"text":"Filter remote roles"}]}}]}`)

	secret_key := strings.concatenate({"sk-", "proj-", "SUPERSECRETKEY9999999999"}, context.temp_allocator)

	cfg_off := STT_Config{
		mode           = .Cloud,
		cloud_opt_in   = false,
		cloud_provider = "openai",
		api_key        = secret_key,
		transport      = jnet.mock_transport_as_transport(&mt),
	}
	res_off := transcribe_cloud_stt(samples, cfg_off, nil, context.allocator)
	defer destroy_stt_result(&res_off)
	testing.expect(t, !res_off.ok)

	cfg_oai := cfg_off
	cfg_oai.cloud_opt_in = true
	res_oai := transcribe_cloud_stt(samples, cfg_oai, nil, context.allocator)
	defer destroy_stt_result(&res_oai)
	testing.expect(t, res_oai.ok)
	testing.expect_value(t, res_oai.transcript, "Move Northstar to Interviewing")
	testing.expect(t, res_oai.used_cloud)

	cfg_gem := cfg_oai
	cfg_gem.cloud_provider = "gemini"
	res_gem := transcribe_cloud_stt(samples, cfg_gem, nil, context.allocator)
	defer destroy_stt_result(&res_gem)
	testing.expect(t, res_gem.ok)
	testing.expect_value(t, res_gem.transcript, "Filter remote roles")

	mt_err: jnet.Mock_Transport
	jnet.mock_transport_init(&mt_err)
	defer jnet.mock_transport_destroy(&mt_err)
	jnet.mock_on(&mt_err, .Post, "https://api.openai.com/v1/audio/transcriptions", 401, fmt.tprintf("Invalid API key %s provided", secret_key))
	cfg_err := cfg_oai
	cfg_err.transport = jnet.mock_transport_as_transport(&mt_err)
	res_err := transcribe_cloud_stt(samples, cfg_err, nil, context.allocator)
	defer destroy_stt_result(&res_err)
	testing.expect(t, !res_err.ok)
	testing.expect(t, !strings.contains(res_err.err_msg, secret_key))

	vs: Voice_Session
	voice_session_init(&vs)
	defer voice_session_destroy(&vs)
	mock_stt := Mock_STT_Engine{transcript = "Async mock transcript"}
	testing.expect(t, voice_session_start_transcribe(&vs, mock_stt_engine_as_engine(&mock_stt), samples, STT_Config{}))

	got_async := false
	for _ in 0 ..< 200 {
		if r, ok := voice_session_poll_stt(&vs); ok {
			defer destroy_stt_result(&r)
			testing.expect(t, r.ok)
			testing.expect_value(t, r.transcript, "Async mock transcript")
			got_async = true
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect(t, got_async)
}
