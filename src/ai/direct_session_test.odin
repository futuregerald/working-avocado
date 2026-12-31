package ai

import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import jnet "jatelo:net"

@(private="file")
Direct_Collector :: struct {
	mu:       sync.Mutex,
	deltas:   [dynamic]string,
	thoughts: [dynamic]string,
	phases:   [dynamic]string,
	tools:    [dynamic]Tool_Call,
	got_done: bool,
	got_err:  bool,
	err_msg:  string,
}

@(private="file")
direct_test_sink :: proc(user: rawptr, ev: Stream_Event) {
	c := cast(^Direct_Collector)user
	sync.mutex_lock(&c.mu)
	defer sync.mutex_unlock(&c.mu)
	switch ev.kind {
	case .Delta:
		append(&c.deltas, strings.clone(ev.text))
	case .Tool_Use:
		append(&c.tools, Tool_Call{
			id             = strings.clone(ev.tool_call.id),
			name           = strings.clone(ev.tool_call.name),
			arguments_json = strings.clone(ev.tool_call.arguments_json),
		})
	case .Progress:
		if len(ev.phase_text) > 0 {
			append(&c.phases, strings.clone(ev.phase_text))
		}
		if len(ev.thought_delta) > 0 {
			append(&c.thoughts, strings.clone(ev.thought_delta))
		}
	case .Session_Options:
	case .Done:
		c.got_done = true
	case .Error:
		c.got_err = true
		if len(c.err_msg) > 0 { delete(c.err_msg) }
		c.err_msg = strings.clone(ev.err_msg)
	}
}

@(private="file")
destroy_direct_collector :: proc(c: ^Direct_Collector) {
	for d in c.deltas { delete(d) }
	delete(c.deltas)
	for th in c.thoughts { delete(th) }
	delete(c.thoughts)
	for ph in c.phases { delete(ph) }
	delete(c.phases)
	for &tc in c.tools { destroy_tool_call(&tc) }
	delete(c.tools)
	if len(c.err_msg) > 0 { delete(c.err_msg) }
}

@(private="file")
pub_dns_resolver :: proc(user: rawptr, host: string, allocator: mem.Allocator) -> ([]net.Address, bool) {
	_ = user
	_ = host
	out := make([]net.Address, 1, allocator)
	out[0] = net.IP4_Address{104, 18, 7, 192}
	return out, true
}

@(test)
test_direct_anthropic_json_sse_and_tool_use :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	fake_key := strings.concatenate({"sk-", "ant-", "test-key-0123456789abcdef"}, context.temp_allocator)
	jnet.mock_on(
		&mt,
		.Post,
		"https://api.anthropic.com/v1/messages",
		status_code = 200,
		body = `{"id":"msg_1","type":"message","content":[{"type":"text","text":"Strong systems match."},{"type":"tool_use","id":"toolu_1","name":"search_notes","input":{"q":"comp"}}]}`,
	)

	col: Direct_Collector
	defer destroy_direct_collector(&col)
	msgs := [1]Chat_Message{{role = .User, content = "How do I fit?"}}
	cancel := false
	direct_run_prompt(
		Inference_Config{provider = .Direct_Anthropic, api_key = fake_key, model = "claude-sonnet-4-20250514"},
		Prompt_Request{system_prompt = "Helpful desk assistant", messages = msgs[:], max_tokens = 512},
		jnet.mock_transport_as_transport(&mt),
		&cancel,
		direct_test_sink,
		&col,
		pub_dns_resolver,
		nil,
	)

	testing.expect(t, col.got_done)
	testing.expect(t, !col.got_err)
	testing.expect_value(t, strings.concatenate(col.deltas[:], context.temp_allocator), "Strong systems match.")
	testing.expect_value(t, len(col.tools), 1)
	testing.expect_value(t, col.tools[0].id, "toolu_1")
	testing.expect_value(t, col.tools[0].name, "search_notes")

	got_key, has_key := jnet.mock_last_captured_header(&mt, "x-api-key", context.temp_allocator)
	testing.expect(t, has_key)
	testing.expect_value(t, got_key, fake_key)
	got_ver, has_ver := jnet.mock_last_captured_header(&mt, "anthropic-version", context.temp_allocator)
	testing.expect(t, has_ver)
	testing.expect_value(t, got_ver, "2023-06-01")

	sse_body := "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"Part A \"}}\n\nevent: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"Part B\"}}\n\nevent: message_stop\ndata: {\"type\":\"message_stop\"}\n"
	col_sse: Direct_Collector
	defer destroy_direct_collector(&col_sse)
	parse_sse_stream(.Direct_Anthropic, sse_body, direct_test_sink, &col_sse)
	testing.expect_value(t, strings.concatenate(col_sse.deltas[:], context.temp_allocator), "Part A Part B")
}

@(test)
test_direct_openai_local_and_gemini_and_error_redaction :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	oai_key := strings.concatenate({"sk-", "proj-", "0123456789abcdefABCDEF"}, context.temp_allocator)
	jnet.mock_on(
		&mt,
		.Post,
		"http://127.0.0.1:11434/v1/chat/completions",
		status_code = 200,
		body = `{"choices":[{"message":{"role":"assistant","content":"Local model reply.","tool_calls":[{"id":"call_1","type":"function","function":{"name":"draft_note","arguments":"{\"topic\":\"offer\"}"}}]}}]}`,
	)

	msgs := [1]Chat_Message{{role = .User, content = "Summarize"}}
	cancel := false

	col_blocked: Direct_Collector
	defer destroy_direct_collector(&col_blocked)
	direct_run_prompt(
		Inference_Config{provider = .Direct_OpenAI, api_key = oai_key, base_url = "http://127.0.0.1:11434/v1", allow_local_loopback = false},
		Prompt_Request{messages = msgs[:]},
		jnet.mock_transport_as_transport(&mt),
		&cancel,
		direct_test_sink,
		&col_blocked,
		pub_dns_resolver,
		nil,
	)
	testing.expect(t, col_blocked.got_err)
	testing.expect_value(t, jnet.mock_captured_count(&mt), 0)

	col_local: Direct_Collector
	defer destroy_direct_collector(&col_local)
	direct_run_prompt(
		Inference_Config{provider = .Direct_OpenAI, api_key = oai_key, base_url = "http://127.0.0.1:11434/v1", allow_local_loopback = true},
		Prompt_Request{messages = msgs[:]},
		jnet.mock_transport_as_transport(&mt),
		&cancel,
		direct_test_sink,
		&col_local,
		pub_dns_resolver,
		nil,
	)
	testing.expect(t, col_local.got_done)
	testing.expect_value(t, strings.concatenate(col_local.deltas[:], context.temp_allocator), "Local model reply.")
	testing.expect_value(t, len(col_local.tools), 1)
	testing.expect_value(t, col_local.tools[0].name, "draft_note")
	auth_hdr, has_auth := jnet.mock_last_captured_header(&mt, "Authorization", context.temp_allocator)
	testing.expect(t, has_auth)
	testing.expect(t, strings.has_prefix(auth_hdr, "Bearer "))

	gem_key := strings.concatenate({"AIza", "Sy", "TestGeminiKey1234567890ABCD"}, context.temp_allocator)
	gem_url := "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent"
	jnet.mock_on(
		&mt,
		.Post,
		gem_url,
		status_code = 200,
		body = `{"candidates":[{"content":{"parts":[{"text":"Gemini response."},{"functionCall":{"name":"check_fit","args":{"role":"em"}}}]}}]}`,
	)
	col_gem: Direct_Collector
	defer destroy_direct_collector(&col_gem)
	direct_run_prompt(
		Inference_Config{provider = .Direct_Gemini, api_key = gem_key, model = "gemini-2.5-flash"},
		Prompt_Request{system_prompt = "Desk", messages = msgs[:]},
		jnet.mock_transport_as_transport(&mt),
		&cancel,
		direct_test_sink,
		&col_gem,
		pub_dns_resolver,
		nil,
	)
	testing.expect(t, col_gem.got_done)
	testing.expect_value(t, strings.concatenate(col_gem.deltas[:], context.temp_allocator), "Gemini response.")
	testing.expect_value(t, len(col_gem.tools), 1)
	testing.expect_value(t, col_gem.tools[0].name, "check_fit")
	g_hdr, has_g := jnet.mock_last_captured_header(&mt, "x-goog-api-key", context.temp_allocator)
	testing.expect(t, has_g)
	testing.expect_value(t, g_hdr, gem_key)
	last_url := mt.captured[len(mt.captured) - 1].url
	testing.expect(t, !strings.contains(last_url, gem_key))

	err_secret := strings.concatenate({"sk-", "ant-", "secret-leak-in-401-body-9999"}, context.temp_allocator)
	jnet.mock_on(
		&mt,
		.Post,
		"https://api.anthropic.com/v1/messages",
		status_code = 401,
		body = strings.concatenate({`{"error":{"message":"Invalid key `, err_secret, `"}}`}, context.temp_allocator),
	)
	col_err: Direct_Collector
	defer destroy_direct_collector(&col_err)
	direct_run_prompt(
		Inference_Config{provider = .Direct_Anthropic, api_key = err_secret},
		Prompt_Request{messages = msgs[:]},
		jnet.mock_transport_as_transport(&mt),
		&cancel,
		direct_test_sink,
		&col_err,
		pub_dns_resolver,
		nil,
	)
	testing.expect(t, col_err.got_err)
	testing.expect(t, !strings.contains(col_err.err_msg, err_secret))
	testing.expect(t, strings.contains(col_err.err_msg, "[REDACTED]"))

	pad385 := strings.repeat("x", 385, context.temp_allocator)
	straddle_secret := "CUSTOM_STRADDLE_SECRET_998877665544"
	jnet.mock_on(
		&mt,
		.Post,
		"https://api.anthropic.com/v1/messages",
		status_code = 401,
		body = strings.concatenate({pad385, straddle_secret, " tail"}, context.temp_allocator),
	)
	col_strad: Direct_Collector
	defer destroy_direct_collector(&col_strad)
	direct_run_prompt(
		Inference_Config{provider = .Direct_Anthropic, api_key = straddle_secret},
		Prompt_Request{messages = msgs[:]},
		jnet.mock_transport_as_transport(&mt),
		&cancel,
		direct_test_sink,
		&col_strad,
		pub_dns_resolver,
		nil,
	)
	testing.expect(t, col_strad.got_err)
	testing.expect(t, !strings.contains(col_strad.err_msg, "CUSTOM_STRADDLE"))

	jnet.mock_on(
		&mt,
		.Post,
		"http://127.0.0.1:11434/v1/chat/completions",
		status_code = 200,
		body = `{"choices":[{"message":{"role":"assistant","tool_calls":null,"content":"OK after null tool_calls"}}]}`,
	)
	col_null_tc: Direct_Collector
	defer destroy_direct_collector(&col_null_tc)
	direct_run_prompt(
		Inference_Config{provider = .Direct_OpenAI, api_key = oai_key, base_url = "http://127.0.0.1:11434/v1", allow_local_loopback = true},
		Prompt_Request{messages = msgs[:]},
		jnet.mock_transport_as_transport(&mt),
		&cancel,
		direct_test_sink,
		&col_null_tc,
		pub_dns_resolver,
		nil,
	)
	testing.expect(t, col_null_tc.got_done)
	testing.expect(t, !col_null_tc.got_err)
	testing.expect_value(t, strings.concatenate(col_null_tc.deltas[:], context.temp_allocator), "OK after null tool_calls")
}

@(test)
test_async_session_streaming_cancel_and_health_check :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	fake_key := strings.concatenate({"sk-", "ant-", "session-key-1234567890ab"}, context.temp_allocator)
	jnet.mock_on(
		&mt,
		.Post,
		"https://api.anthropic.com/v1/messages",
		status_code = 200,
		body = `{"content":[{"type":"text","text":"Async reply OK"}]}`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://api.anthropic.com/v1/models",
		status_code = 200,
		body = `{"data":[{"id":"claude-sonnet-4-20250514"}]}`,
	)

	sess: Async_Session
	session_init(&sess)
	defer session_destroy(&sess)
	sess.dns_resolver = pub_dns_resolver

	msgs := [1]Chat_Message{{role = .User, content = "Ping"}}
	session_start_prompt(
		&sess,
		Inference_Config{provider = .Direct_Anthropic, api_key = fake_key},
		Prompt_Request{system_prompt = "Sys", messages = msgs[:]},
		jnet.mock_transport_as_transport(&mt),
	)

	evs := make([dynamic]Stream_Event, 0, 8, context.temp_allocator)
	got_text: strings.Builder
	strings.builder_init(&got_text, context.temp_allocator)
	done := false
	for _ in 0 ..< 400 {
		clear(&evs)
		_, st := session_poll_events(&sess, &evs, context.temp_allocator)
		for ev in evs {
			if ev.kind == .Delta {
				strings.write_string(&got_text, ev.text)
			} else if ev.kind == .Done {
				done = true
			}
		}
		if done || st == .Done || st == .Error {
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect(t, done)
	testing.expect_value(t, strings.to_string(got_text), "Async reply OK")

	session_start_health_check(
		&sess,
		Inference_Config{provider = .Direct_Anthropic, api_key = fake_key},
		jnet.mock_transport_as_transport(&mt),
	)
	hc_done := false
	hc_ok := false
	for _ in 0 ..< 400 {
		clear(&evs)
		_, st := session_poll_events(&sess, &evs, context.temp_allocator)
		for ev in evs {
			if ev.kind == .Delta && len(ev.text) > 0 {
				hc_ok = true
			} else if ev.kind == .Done {
				hc_done = true
			}
		}
		if hc_done || st == .Done || st == .Error {
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect(t, hc_done)
	testing.expect(t, hc_ok)

	env_bin := strings.trim_space(os.get_env("WA_MOCK_ACP_BIN", context.temp_allocator))
	if len(env_bin) == 0 && os.exists("./build/mock-acp") {
		env_bin = "./build/mock-acp"
	}
	if len(env_bin) > 0 && os.exists(env_bin) {
		acp_argv := [1]string{env_bin}
		slow_msgs := [1]Chat_Message{{role = .User, content = "SLOW_STREAM"}}
		session_start_prompt(
			&sess,
			Inference_Config{provider = .ACP_Custom, timeout_ms = 5000},
			Prompt_Request{messages = slow_msgs[:]},
			jnet.mock_transport_as_transport(&mt),
			acp_argv[:],
		)
		time.sleep(40 * time.Millisecond)
		session_cancel(&sess)
		for _ in 0 ..< 200 {
			clear(&evs)
			_, st := session_poll_events(&sess, &evs, context.temp_allocator)
			if st != .Running && st != .Cancelling {
				break
			}
			time.sleep(5 * time.Millisecond)
		}
	}
}

@(test)
test_direct_thinking_levels_and_gemini_thought_part_routing :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	req := Prompt_Request{
		system_prompt = "Sys",
		messages      = []Chat_Message{{role = .User, content = "Analyze"}},
		max_tokens    = 512,
	}

	anth_hi := build_anthropic_body("claude-sonnet-4-5", req, false, context.temp_allocator, "high")
	testing.expect(t, strings.contains(anth_hi, `"thinking":{"type":"enabled","budget_tokens":8192}`))
	testing.expect(t, strings.contains(anth_hi, `"max_tokens":9216`))
	sc_a := jnet.json_scanner_init(anth_hi)
	testing.expect(t, jnet.json_skip_value(&sc_a) && !sc_a.err && jnet.json_at_end(&sc_a))

	req_tool_round := Prompt_Request{
		system_prompt = "Sys",
		messages = []Chat_Message{
			{role = .User, content = "Check"},
			{role = .Assistant, tool_calls = []Tool_Call{{id = "t1", name = "list_roles", arguments_json = "{}"}}},
			{role = .Tool, tool_call_id = "t1", content = "ok"},
		},
		max_tokens = 512,
	}
	anth_follow := build_anthropic_body("claude-sonnet-4-5", req_tool_round, false, context.temp_allocator, "high")
	testing.expect(t, !strings.contains(anth_follow, `"thinking":`))

	oai_xh := build_openai_body("o3-mini", req, false, context.temp_allocator, "xhigh")
	testing.expect(t, strings.contains(oai_xh, `"reasoning_effort":"high"`))
	testing.expect(t, strings.contains(oai_xh, `"max_completion_tokens":512`))
	testing.expect(t, !strings.contains(oai_xh, `"max_tokens":`))
	sc_o := jnet.json_scanner_init(oai_xh)
	testing.expect(t, jnet.json_skip_value(&sc_o) && !sc_o.err && jnet.json_at_end(&sc_o))

	oai_off := build_openai_body("gpt-4o-mini", req, false, context.temp_allocator, "off")
	testing.expect(t, !strings.contains(oai_off, `"reasoning_effort"`))
	testing.expect(t, strings.contains(oai_off, `"max_tokens":512`))

	req_zero_max := Prompt_Request{
		messages   = []Chat_Message{{role = .User, content = "Think"}},
		max_tokens = 0,
	}
	gem_med := build_gemini_body(req_zero_max, false, context.temp_allocator, "medium")
	testing.expect(t, strings.contains(gem_med, `"generationConfig":{"thinkingConfig":{"thinkingBudget":4096}}`))
	sc_g := jnet.json_scanner_init(gem_med)
	testing.expect(t, jnet.json_skip_value(&sc_g) && !sc_g.err && jnet.json_at_end(&sc_g))

	gem_payload := `{"candidates":[{"content":{"parts":[{"text":"Internal reasoning step","thought":true},{"text":"Visible answer."}]}}]}`
	col_g: Direct_Collector
	defer destroy_direct_collector(&col_g)
	testing.expect(t, parse_sse_stream(.Direct_Gemini, gem_payload, direct_test_sink, &col_g))
	testing.expect_value(t, strings.concatenate(col_g.deltas[:], context.temp_allocator), "Visible answer.")
	testing.expect_value(t, strings.concatenate(col_g.thoughts[:], context.temp_allocator), "Internal reasoning step")
}
