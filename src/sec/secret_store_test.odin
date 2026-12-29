package sec

import "core:mem"
import "core:strings"
import "core:testing"

@(test)
test_mock_secret_store_crud_and_validation :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mock: Mock_Secret_Store
	mock_secret_store_init(&mock)
	defer mock_secret_store_destroy(&mock)

	st := mock_secret_store_as_store(&mock)
	testing.expect_value(t, st.backend_name(st.user), "System Keychain")

	_, err0 := st.get(st.user, SERVICE_NAME, "anthropic-key", context.allocator)
	testing.expect_value(t, err0, Sec_Error.Not_Found)

	testing.expect_value(t, st.set(st.user, SERVICE_NAME, "anthropic-key", "secret-val-1"), Sec_Error.None)

	got1, err1 := st.get(st.user, SERVICE_NAME, "anthropic-key", context.allocator)
	testing.expect_value(t, err1, Sec_Error.None)
	testing.expect_value(t, got1, "secret-val-1")
	delete(got1)

	testing.expect_value(t, st.set(st.user, SERVICE_NAME, "anthropic-key", "secret-val-2"), Sec_Error.None)

	got2, err2 := st.get(st.user, SERVICE_NAME, "anthropic-key", context.allocator)
	testing.expect_value(t, err2, Sec_Error.None)
	testing.expect_value(t, got2, "secret-val-2")
	delete(got2)

	testing.expect_value(t, st.del(st.user, SERVICE_NAME, "anthropic-key"), Sec_Error.None)
	_, err3 := st.get(st.user, SERVICE_NAME, "anthropic-key", context.allocator)
	testing.expect_value(t, err3, Sec_Error.Not_Found)

	testing.expect_value(t, st.set(st.user, SERVICE_NAME, "-bad", "x"), Sec_Error.Invalid_Input)
	testing.expect_value(t, st.set(st.user, SERVICE_NAME, "a;b", "x"), Sec_Error.Invalid_Input)
	testing.expect_value(t, st.set(st.user, "", "acct", "x"), Sec_Error.Invalid_Input)
	testing.expect_value(t, st.set(st.user, SERVICE_NAME, ".", "x"), Sec_Error.Invalid_Input)
	testing.expect_value(t, st.set(st.user, SERVICE_NAME, "..", "x"), Sec_Error.Invalid_Input)
	testing.expect(t, !validate_secret_label(""))
	testing.expect(t, !validate_secret_label("-flag"))
	testing.expect(t, !validate_secret_label("."))
	testing.expect(t, !validate_secret_label(".."))
	testing.expect(t, !validate_secret_label("bad/slash"))
	testing.expect(t, validate_secret_label("com.workingavocado.app"))
	testing.expect(t, validate_secret_label("db-master-key-v1"))
}

@(test)
test_parse_op_uri_valid_and_invalid :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	ref3, err3 := parse_op_uri("op://Private/Anthropic/credential", context.temp_allocator)
	testing.expect_value(t, err3, Sec_Error.None)
	testing.expect_value(t, ref3.vault, "Private")
	testing.expect_value(t, ref3.item, "Anthropic")
	testing.expect_value(t, ref3.section, "")
	testing.expect_value(t, ref3.field, "credential")
	testing.expect_value(t, ref3.canonical, "op://Private/Anthropic/credential")

	ref4, err4 := parse_op_uri("op://Work/API/Section/token", context.temp_allocator)
	testing.expect_value(t, err4, Sec_Error.None)
	testing.expect_value(t, ref4.vault, "Work")
	testing.expect_value(t, ref4.item, "API")
	testing.expect_value(t, ref4.section, "Section")
	testing.expect_value(t, ref4.field, "token")
	testing.expect_value(t, ref4.canonical, "op://Work/API/Section/token")

	bad_cases := [?]string{
		"",
		"http://example.com/a/b",
		"op://Vault/Item",
		"op://Vault//field",
		"op://-flag/Item/field",
		"op://Vault/../Item/field",
		"op://Vault/Item/field;rm",
		"op://Vault/Item/field|cat",
		"op://Vault/Item/$(id)",
		"op://Vault/Item/field\nnewline",
		"op://Vault/Item/s1/s2/too-many",
		"op://Vault/./field",
	}
	for bc in bad_cases {
		_, berr := parse_op_uri(bc, context.temp_allocator)
		testing.expectf(t, berr == .Invalid_Input, "expected Invalid_Input for %q, got %v", bc, berr)
	}

	long_seg := strings.repeat("a", 520, context.temp_allocator)
	long_uri := strings.concatenate({"op://Vault/", long_seg, "/field"}, context.temp_allocator)
	_, lerr := parse_op_uri(long_uri, context.temp_allocator)
	testing.expect_value(t, lerr, Sec_Error.Invalid_Input)
}

@(private="file")
Mock_Op_Ctx :: struct {
	reply:     string,
	exit_code: int,
	err:       Sec_Error,
	last_uri:  string,
}

@(private="file")
mock_op_runner :: proc(user: rawptr, uri: string, timeout_ms: i32, allocator: mem.Allocator) -> (string, int, Sec_Error) {
	_ = timeout_ms
	ctx := cast(^Mock_Op_Ctx)user
	ctx.last_uri = uri
	if ctx.err != .None {
		return "", ctx.exit_code, ctx.err
	}
	return strings.clone(ctx.reply, allocator), ctx.exit_code, .None
}

@(test)
test_resolve_op_uri_mock_runner :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	ctx := Mock_Op_Ctx{reply = "resolved-secret-value\r\n", exit_code = 0, err = .None}
	val, err := resolve_op_uri("op://Private/Anthropic/credential", mock_op_runner, &ctx, 5000, context.allocator)
	testing.expect_value(t, err, Sec_Error.None)
	testing.expect_value(t, val, "resolved-secret-value")
	testing.expect_value(t, ctx.last_uri, "op://Private/Anthropic/credential")
	delete(val)

	ctx_missing := Mock_Op_Ctx{err = .Not_Installed}
	v1, e1 := resolve_op_uri("op://Private/Anthropic/credential", mock_op_runner, &ctx_missing, 5000, context.allocator)
	testing.expect_value(t, e1, Sec_Error.Not_Installed)
	testing.expect_value(t, len(v1), 0)

	ctx_timeout := Mock_Op_Ctx{err = .Timeout}
	v2, e2 := resolve_op_uri("op://Private/Anthropic/credential", mock_op_runner, &ctx_timeout, 5000, context.allocator)
	testing.expect_value(t, e2, Sec_Error.Timeout)
	testing.expect_value(t, len(v2), 0)

	ctx_fail := Mock_Op_Ctx{reply = "sensitive-error-leak", exit_code = 1, err = .None}
	v3, e3 := resolve_op_uri("op://Private/Anthropic/credential", mock_op_runner, &ctx_fail, 5000, context.allocator)
	testing.expect_value(t, e3, Sec_Error.Process_Failed)
	testing.expect_value(t, len(v3), 0)
}
