package ai

import "core:fmt"
import "core:testing"
import "core:time"

@(test)
test_bench_acp_1000_messages :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	sample_update := `{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"sess-1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Here is a concise summary of the role and key interview risks."}}}}`
	start := time.tick_now()
	for i in 0 ..< 1000 {
		enc := acp_encode_request(i64(i + 1), "session/prompt", `{"sessionId":"sess-1","prompt":[{"type":"text","text":"hi"}]}`, context.temp_allocator)
		testing.expect(t, len(enc) > 10)
		parsed := acp_parse_line(sample_update, context.temp_allocator)
		testing.expect_value(t, parsed.kind, ACP_Message_Kind.Update_Delta)
		if i % 64 == 63 {
			free_all(context.temp_allocator)
		}
	}
	elapsed_ms := time.duration_milliseconds(time.tick_since(start))
	budget_ms := f64(10.0) if ODIN_OPTIMIZATION_MODE >= .Speed else f64(80.0)
	fmt.printf("ACP 1000 encode+parse: %.3f ms (budget %.1f ms)\n", elapsed_ms, budget_ms)
	testing.expectf(t, elapsed_ms < budget_ms, "ACP 1000 encode+parse took %.3f ms (budget %.1f ms)", elapsed_ms, budget_ms)
}
