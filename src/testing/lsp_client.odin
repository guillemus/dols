package ols_testing

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:os"
import "core:reflect"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"

import "src:common"

// The dols binary the tests talk to. `mise run test` builds it before the tests.
DOLS_PATH :: #directory + "/../../dols-test" + (".exe" when ODIN_OS == .Windows else "")

// process_start is not thread-safe, and the tests run on several threads.
@(private)
process_start_mutex: sync.Mutex

// A dols process started for one test, with its own workspace on disk.
Client :: struct {
	process:  os.Process,
	input:    ^os.File,
	output:   ^os.File,
	received: [dynamic]u8,
	next_id:  int,
	root:     string, // the workspace, which holds the test files under `test/`
	root_uri: string,
	main_uri: string,
	ok:       bool,
	src:      ^Source,
}

// Writes the test files into a new workspace, starts dols on it and opens the main file.
client_start :: proc(src: ^Source) -> ^Client {
	client := new(Client, context.temp_allocator)
	client.src = src
	client.received = make([dynamic]u8, context.temp_allocator)

	if len(src.main) > 0 {
		files := make([]File, len(src.files) + 1, context.temp_allocator)
		files[0] = {"main.odin", src.main}
		copy(files[1:], src.files)
		src.files = files
		src.main = ""
	}

	if len(src.files) == 0 {
		log.error("Expected at least one file")
		return client
	}

	temp_root, temp_err := os.make_directory_temp("", "dols-test-*", context.temp_allocator)
	if temp_err != nil {
		log.errorf("Failed to create the test workspace: %v", temp_err)
		return client
	}
	// The server reports real paths, and the temp folder can be behind a symlink.
	root, _ := os.get_absolute_path(temp_root, context.temp_allocator)
	client.root, _ = strings.replace_all(root, "\\", "/", context.temp_allocator)
	client.root_uri = path_to_uri(client.root)

	for file in src.files {
		workspace_file_write(client.root, {"test", file.name}, file.source)
	}
	for pkg in src.packages {
		if len(pkg.files) == 0 {
			workspace_file_write(client.root, {"test", pkg.pkg, "package.odin"}, pkg.source)
		}
		for file in pkg.files {
			workspace_file_write(client.root, {"test", pkg.pkg, file.name}, file.source)
		}
	}
	// An empty Odin root, so that only the test's own packages exist, like in the unit tests.
	os.make_directory_all(strings.concatenate({client.root, "/odin_root"}, context.temp_allocator))

	stdin_read, stdin_write, _ := os.pipe()
	stdout_read, stdout_write, _ := os.pipe()

	builtin_env := strings.concatenate({"OLS_BUILTIN_FOLDER=", #directory, "/../../builtin"}, context.temp_allocator)
	environment, _ := os.environ(context.temp_allocator)
	env := make([dynamic]string, context.temp_allocator)
	append(&env, ..environment)
	append(&env, builtin_env)

	sync.mutex_lock(&process_start_mutex)
	process, start_err := os.process_start({command = {DOLS_PATH}, env = env[:], stdin = stdin_read, stdout = stdout_write})
	sync.mutex_unlock(&process_start_mutex)

	os.close(stdin_read)
	os.close(stdout_write)

	if start_err != nil {
		log.errorf("Failed to start %v: %v. Build it with `mise run test`.", DOLS_PATH, start_err)
		os.close(stdin_write)
		os.close(stdout_read)
		return client
	}

	client.process = process
	client.input = stdin_write
	client.output = stdout_read
	client.ok = true

	client_request(client, "initialize", initialize_params(client, src))
	client_notify(client, "initialized", "{}")

	client.main_uri = client_uri(client, strings.concatenate({"test/", src.files[0].name}, context.temp_allocator))
	open_params := fmt.tprintf(
		`{{"textDocument":{{"uri":%v,"languageId":"odin","version":1,"text":%v}}}}`,
		json_string(client.main_uri),
		json_string(src.files[0].source),
	)
	client_notify(client, "textDocument/didOpen", open_params)

	return client
}

client_stop :: proc(client: ^Client) {
	if client.process.pid != 0 {
		if client.ok {
			client_request(client, "shutdown", "null")
			client_notify(client, "exit", "null")
		}

		state, wait_err := os.process_wait(client.process, 5 * time.Second)
		if wait_err != nil || !state.exited {
			_ = os.process_kill(client.process)
			_, _ = os.process_wait(client.process)
		}
	}

	if client.input != nil do os.close(client.input)
	if client.output != nil do os.close(client.output)
	if client.root != "" do os.remove_all(client.root)

	// The tests make these maps with the default allocator.
	if client.src != nil {
		delete(client.src.collections)
		delete(client.src.config.collections)
	}
}

// Sends a request and returns its result, after skipping what the server sends in between.
client_request :: proc(client: ^Client, method: string, params: string) -> json.Value {
	if !client.ok do return nil

	client.next_id += 1
	id := client.next_id
	client_send(client, fmt.tprintf(`{{"jsonrpc":"2.0","id":%v,"method":%v,"params":%v}}`, id, json_string(method), params))

	for client.ok {
		message := client_receive(client)
		object, is_object := message.(json.Object)
		if !is_object do continue

		message_id, has_id := object["id"]
		_, is_request := object["method"]

		if has_id && is_request {
			// The server asks the client something, like workspace/configuration.
			client_send(client, fmt.tprintf(`{{"jsonrpc":"2.0","id":%v,"result":null}}`, json_raw(message_id)))
			continue
		}

		if !has_id || json_int(message_id) != id do continue

		if response_error, failed := object["error"]; failed {
			log.errorf("%v failed: %v", method, json_raw(response_error))
			return nil
		}

		return object["result"]
	}

	return nil
}

client_notify :: proc(client: ^Client, method: string, params: string) {
	if !client.ok do return

	client_send(client, fmt.tprintf(`{{"jsonrpc":"2.0","method":%v,"params":%v}}`, json_string(method), params))
}

// The params of a request at the cursor in the main file.
position_params :: proc(client: ^Client, position: common.Position, extra := "") -> string {
	return fmt.tprintf(
		`{{"textDocument":{{"uri":%v}},"position":{{"line":%v,"character":%v}}%v}}`,
		json_string(client.main_uri),
		position.line,
		position.character,
		extra,
	)
}

// The server's uri of a file given relative to the workspace, like `test/main.odin`.
client_uri :: proc(client: ^Client, relative_path: string) -> string {
	return strings.concatenate({client.root_uri, "/", relative_path}, context.temp_allocator)
}

// Turns a uri from the server back into the form the tests use, `file://test/main.odin`.
client_uri_to_test :: proc(client: ^Client, uri: string) -> string {
	prefix := strings.concatenate({client.root_uri, "/"}, context.temp_allocator)
	if strings.has_prefix(uri, prefix) {
		return strings.concatenate({"file://", uri[len(prefix):]}, context.temp_allocator)
	}
	return uri
}

@(private)
client_send :: proc(client: ^Client, content: string) {
	header := fmt.tprintf("Content-Length: %v\r\n\r\n", len(content))
	_, header_err := os.write(client.input, transmute([]u8)header)
	_, content_err := os.write(client.input, transmute([]u8)content)

	if header_err != nil || content_err != nil {
		log.errorf("Failed to write to dols: %v %v", header_err, content_err)
		client.ok = false
	}
}

@(private)
client_receive :: proc(client: ^Client) -> json.Value {
	HEADER_END :: "\r\n\r\n"

	header_end := -1
	for header_end < 0 {
		header_end = strings.index(string(client.received[:]), HEADER_END)
		if header_end < 0 && !client_read_more(client) do return nil
	}

	content_length := 0
	headers := string(client.received[:header_end])
	for line in strings.split_lines_iterator(&headers) {
		name, _, value := strings.partition(line, ":")
		if strings.equal_fold(strings.trim_space(name), "Content-Length") {
			content_length, _ = strconv.parse_int(strings.trim_space(value))
		}
	}

	content_start := header_end + len(HEADER_END)
	for len(client.received) < content_start + content_length {
		if !client_read_more(client) do return nil
	}

	content := strings.clone(string(client.received[content_start:content_start + content_length]), context.temp_allocator)
	remove_range(&client.received, 0, content_start + content_length)

	value, err := json.parse_string(content, allocator = context.temp_allocator)
	if err != nil {
		log.errorf("Failed to parse a message from dols: %v\n%v", err, content)
		return nil
	}
	return value
}

@(private)
client_read_more :: proc(client: ^Client) -> bool {
	buffer: [64 * 1024]u8
	read, err := os.read(client.output, buffer[:])
	if read <= 0 || err != nil {
		log.errorf("dols stopped answering: %v", err)
		client.ok = false
		return false
	}

	append(&client.received, ..buffer[:read])
	return true
}

@(private)
initialize_params :: proc(client: ^Client, src: ^Source) -> string {
	config := src.config
	// These only switch requests on and off. The unit tests called the features directly.
	config.enable_completions = true
	config.enable_semantic_tokens = true

	options := strings.builder_make(context.temp_allocator)
	strings.write_string(&options, "{")

	// Every switch the server reads from ols.json, so that the server runs with the test's config.
	for field in reflect.struct_fields_zipped(common.Config) {
		if field.type.id != bool do continue

		value := (cast(^bool)(uintptr(&config) + field.offset))^
		key := field.name
		if key == "enable_fake_method" do key = "enable_fake_methods"

		fmt.sbprintf(&options, `"%v":%v,`, key, value)
	}

	odin_root := strings.concatenate({client.root, "/odin_root"}, context.temp_allocator)
	fmt.sbprintf(&options, `"odin_root_override":%v,`, json_string(odin_root))

	exclude_attributes := make([dynamic]string, context.temp_allocator)
	for attribute in config.completion_exclude_attributes {
		append(&exclude_attributes, json_string(attribute))
	}
	exclude_list := strings.join(exclude_attributes[:], ",", context.temp_allocator)
	fmt.sbprintf(&options, `"completion_exclude_attributes":[%v],`, exclude_list)

	switch config.struct_fields_underscore_visibility {
	case .Private_File:
		strings.write_string(&options, `"struct_fields_underscore_visibility":"file",`)
	case .Private_Package:
		strings.write_string(&options, `"struct_fields_underscore_visibility":"package",`)
	case .None:
	}

	collections := make([dynamic]string, context.temp_allocator)
	for name, collection_path in src.collections {
		append(&collections, fmt.tprintf(`{{"name":%v,"path":%v}}`, json_string(name), json_string(collection_path)))
	}
	for name, collection_path in config.collections {
		append(&collections, fmt.tprintf(`{{"name":%v,"path":%v}}`, json_string(name), json_string(collection_path)))
	}
	fmt.sbprintf(&options, `"collections":[%v]}`, strings.join(collections[:], ",", context.temp_allocator))

	// The client capabilities that the test's config stands for.
	documentation_formats := "[]"
	if config.completion_support_md do documentation_formats = `["markdown"]`
	hover_formats := "[]"
	if config.hover_support_md do hover_formats = `["markdown"]`

	return fmt.tprintf(
		`{{"processId":null,"rootUri":%v,"clientInfo":{{"name":"dols-tests"}},"initializationOptions":%v,` +
		`"capabilities":{{"textDocument":{{"hover":{{"contentFormat":%v}},"completion":{{"documentationFormat":%v,` +
		`"completionItem":{{"snippetSupport":true,"labelDetailsSupport":%v,"insertReplaceSupport":%v}}}},` +
		`"signatureHelp":{{"signatureInformation":{{"parameterInformation":{{"labelOffsetSupport":%v}}}}}}}}}}}}`,
		json_string(client.root_uri),
		strings.to_string(options),
		hover_formats,
		documentation_formats,
		config.enable_label_details,
		config.completion_insert_replace_support,
		config.signature_offset_support,
	)
}

@(private)
workspace_file_write :: proc(root: string, parts: []string, source: string) {
	elems := make([dynamic]string, context.temp_allocator)
	append(&elems, root)
	append(&elems, ..parts)
	file_path := strings.join(elems[:], "/", context.temp_allocator)

	dir := file_path[:strings.last_index(file_path, "/")]
	os.make_directory_all(dir)

	if err := os.write_entire_file(file_path, transmute([]u8)source); err != nil {
		log.errorf("Failed to write %v: %v", file_path, err)
	}
}

@(private)
path_to_uri :: proc(file_path: string) -> string {
	if strings.has_prefix(file_path, "/") {
		return strings.concatenate({"file://", file_path}, context.temp_allocator)
	}
	return strings.concatenate({"file:///", file_path}, context.temp_allocator)
}

json_string :: proc(s: string) -> string {
	data, _ := json.marshal(s, allocator = context.temp_allocator)
	return string(data)
}

json_raw :: proc(value: json.Value) -> string {
	data, _ := json.marshal(value, allocator = context.temp_allocator)
	return string(data)
}

// Reads a field path from a json value, like `json_get(hover, "contents", "value")`.
json_get :: proc(value: json.Value, keys: ..string) -> json.Value {
	current := value
	for key in keys {
		object, is_object := current.(json.Object)
		if !is_object do return nil
		current = object[key]
	}
	return current
}

json_str :: proc(value: json.Value) -> string {
	return value.(json.String) or_else ""
}

json_int :: proc(value: json.Value) -> int {
	#partial switch number in value {
	case json.Integer:
		return int(number)
	case json.Float:
		return int(number)
	}
	return 0
}

json_bool :: proc(value: json.Value) -> bool {
	return value.(json.Boolean) or_else false
}

json_array :: proc(value: json.Value) -> json.Array {
	return value.(json.Array) or_else nil
}

json_position :: proc(value: json.Value) -> common.Position {
	return {line = json_int(json_get(value, "line")), character = json_int(json_get(value, "character"))}
}

json_range :: proc(value: json.Value) -> common.Range {
	return {start = json_position(json_get(value, "start")), end = json_position(json_get(value, "end"))}
}
