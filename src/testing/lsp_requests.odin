package ols_testing

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:slice"
import "core:strings"

import "src:common"
import "src:server"

// Sends a request and reads its result into a T. ok is false when the result is null.
lsp_result :: proc(client: ^Client, method: string, params: string, $T: typeid) -> (T, bool) {
	value: T
	result := client_request(client, method, params)
	if json_is_null(result) do return value, false

	if err := json.unmarshal_string(json_raw(result), &value, allocator = context.temp_allocator); err != nil {
		log.errorf("Failed to read the result of %v: %v\n%v", method, err, json_raw(result))
		return value, false
	}
	return value, true
}

lsp_hover :: proc(client: ^Client, cursor: common.Position) -> (hover: server.Hover, valid: bool, ok: bool) {
	hover, ok = lsp_result(client, "textDocument/hover", position_params(client, cursor), server.Hover)
	return hover, ok, ok
}

lsp_signature_help :: proc(client: ^Client, cursor: common.Position) -> (server.SignatureHelp, bool) {
	help, has_help := lsp_result(client, "textDocument/signatureHelp", position_params(client, cursor), server.SignatureHelp)

	// No signature comes as null.
	return help, has_help || client.ok
}

lsp_completion :: proc(
	client: ^Client,
	cursor: common.Position,
	completion_context: server.CompletionContext,
) -> (
	server.CompletionList,
	bool,
) {
	trigger_context := `,"context":{"triggerKind":1}`
	if completion_context.triggerCharacter != "" {
		trigger_character := json_string(completion_context.triggerCharacter)
		trigger_context = fmt.tprintf(`,"context":{{"triggerKind":2,"triggerCharacter":%v}}`, trigger_character)
	}

	params := position_params(client, cursor, trigger_context)
	return lsp_result(client, "textDocument/completion", params, server.CompletionList)
}

// Locations of a definition, type definition or references request, with the uris the tests use.
lsp_locations :: proc(client: ^Client, method: string, params: string) -> ([]common.Location, bool) {
	result := client_request(client, method, params)
	if json_is_null(result) do return nil, false

	// A definition can come as one location instead of a list.
	if _, is_object := result.(json.Object); is_object {
		array := make(json.Array, context.temp_allocator)
		append(&array, result)
		result = array
	}

	locations: []common.Location
	if err := json.unmarshal_string(json_raw(result), &locations, allocator = context.temp_allocator); err != nil {
		log.errorf("Failed to read the result of %v: %v", method, err)
		return nil, false
	}

	for &location in locations {
		location.uri = client_uri_to_test(client, location.uri)
	}
	return locations, true
}

lsp_code_actions :: proc(
	client: ^Client,
	range: common.Range,
	ctx: server.CodeActionContext,
) -> (
	[]server.CodeAction,
	bool,
) {
	only := make([dynamic]string, context.temp_allocator)
	for kind in ctx.only {
		append(&only, json_string(kind))
	}

	params := fmt.tprintf(
		`{{"textDocument":{{"uri":%v}},"range":%v,"context":{{"diagnostics":[],"only":[%v]}}}}`,
		json_string(client.main_uri),
		range_json(range),
		strings.join(only[:], ",", context.temp_allocator),
	)
	return lsp_result(client, "textDocument/codeAction", params, []server.CodeAction)
}

lsp_semantic_tokens :: proc(client: ^Client) -> []server.SemanticToken {
	params := fmt.tprintf(`{{"textDocument":{{"uri":%v}}}}`, json_string(client.main_uri))
	response, _ := lsp_result(client, "textDocument/semanticTokens/full", params, server.SemanticTokensResponseParams)

	// The data is the tokens' fields one after the other.
	return slice.reinterpret([]server.SemanticToken, response.data[:len(response.data) / 5 * 5])
}

lsp_inlay_hints :: proc(client: ^Client) -> ([]server.InlayHint, bool) {
	whole_file := common.Range {
		end = {line = 9000000},
	}
	params := fmt.tprintf(`{{"textDocument":{{"uri":%v}},"range":%v}}`, json_string(client.main_uri), range_json(whole_file))

	return lsp_result(client, "textDocument/inlayHint", params, []server.InlayHint)
}

@(private)
range_json :: proc(range: common.Range) -> string {
	return fmt.tprintf(
		`{{"start":{{"line":%v,"character":%v}},"end":{{"line":%v,"character":%v}}}}`,
		range.start.line,
		range.start.character,
		range.end.line,
		range.end.character,
	)
}

@(private)
json_is_null :: proc(value: json.Value) -> bool {
	switch _ in value {
	case nil, json.Null:
		return true
	case json.Integer, json.Float, json.Boolean, json.String, json.Array, json.Object:
	}
	return false
}
