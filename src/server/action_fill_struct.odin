#+private file

package server

import "core:odin/ast"
import "core:slice"
import "core:strings"

import "src:common"

@(private = "package")
add_fill_struct_action :: proc(
	ast_context: ^AstContext,
	position_context: ^DocumentPositionContext,
	uri: string,
	actions: ^[dynamic]CodeAction,
) {
	comp_lit := position_context.comp_lit
	if comp_lit == nil do return

	reset_ast_context(ast_context)
	struct_symbol, resolved := resolve_comp_literal(ast_context, position_context)
	if !resolved do return

	struct_value, is_struct := struct_symbol.value.(SymbolStructValue)
	if !is_struct do return

	set_fields := make(map[string]struct{}, context.temp_allocator)
	for elem in comp_lit.elems {
		field_value, is_named := elem.derived.(^ast.Field_Value)
		if !is_named do return

		field_name := get_field_value_name(field_value) or_continue
		set_fields[field_name] = {}
	}

	fields := make([dynamic]string, context.temp_allocator)
	for field_name, i in struct_value.names {
		if field_name == "_" || field_name in set_fields do continue

		// Fields promoted by `using` are filled through the field that embeds them.
		if i < len(struct_value.from_usings) && struct_value.from_usings[i] != -1 {
			continue
		}

		value := field_value_text(ast_context, comp_lit, struct_symbol, field_name, struct_value.types[i])
		append(&fields, strings.concatenate({field_name, " = ", value, ","}, context.temp_allocator))
	}

	if len(fields) == 0 do return

	text_edits := make([]TextEdit, 1, context.temp_allocator)
	text_edits[0] = fields_insert_edit(ast_context.file.src, comp_lit, fields[:])

	workspace_edit: WorkspaceEdit
	workspace_edit.changes = make(map[string][]TextEdit, 0, context.temp_allocator)
	workspace_edit.changes[uri] = text_edits

	append(
		actions,
		CodeAction {
			kind = "refactor.rewrite.fillStruct",
			isPreferred = false,
			title = "fill struct",
			edit = workspace_edit,
		},
	)
}

// The variable of the same type whose name best matches the field, or else the zero value.
field_value_text :: proc(
	ast_context: ^AstContext,
	comp_lit: ^ast.Comp_Lit,
	struct_symbol: Symbol,
	field_name: string,
	field_type: ^ast.Expr,
) -> string {
	reset_ast_context(ast_context)
	set_ast_package_from_symbol_scoped(ast_context, struct_symbol)
	field_symbol, resolved := resolve_type_expression(ast_context, field_type)
	if !resolved do return "{}"

	candidates := variables_before(ast_context, comp_lit.open.offset)

	// Like gopls: the best fuzzy score wins and ties go to the variable declared first.
	matcher := common.make_fuzzy_matcher(field_name)
	best_name := ""
	best_score: f32
	for candidate in candidates {
		score := fuzzy_score(matcher, candidate.name)
		if score == 0 {
			reverse_matcher := common.make_fuzzy_matcher(candidate.name)
			score = fuzzy_score(reverse_matcher, field_name)
		}
		if score <= best_score do continue

		if !variable_has_type(ast_context, comp_lit, candidate.name, field_symbol) do continue

		best_name = candidate.name
		best_score = score
	}

	if best_name != "" do return best_name

	return zero_value_text(field_symbol)
}

Variable :: struct {
	name:   string,
	offset: int,
}

// The mutable locals, parameters and file globals declared before the offset, in source order.
variables_before :: proc(ast_context: ^AstContext, offset: int) -> []Variable {
	variables := make([dynamic]Variable, context.temp_allocator)
	local_names := make(map[string]struct{}, context.temp_allocator)

	for name, head_idx in ast_context.locals.heads {
		entry_idx := head_idx
		for entry_idx >= 0 {
			entry := ast_context.locals.entries[entry_idx]
			if entry.local.local_global || entry.local.offset <= offset {
				if .Mutable in entry.local.flags {
					append(&variables, Variable{name = name, offset = entry.local.offset})
				}
				local_names[name] = {}
				break
			}
			entry_idx = entry.prev_idx
		}
	}

	for name, global in ast_context.globals {
		if .Mutable not_in global.flags do continue
		if name in local_names do continue

		global_offset := global.expr.pos.offset
		if global.name_expr != nil do global_offset = global.name_expr.pos.offset

		if global_offset < offset {
			append(&variables, Variable{name = name, offset = global_offset})
		}
	}

	slice.sort_by(variables[:], proc(a, b: Variable) -> bool {
		return a.offset < b.offset
	})

	return variables[:]
}

fuzzy_score :: proc(matcher: ^common.FuzzyMatcher, word: string) -> f32 {
	score, matched := common.fuzzy_match(matcher, word)
	if matched != 1 || score <= 0 do return 0

	return score
}

variable_has_type :: proc(ast_context: ^AstContext, comp_lit: ^ast.Comp_Lit, name: string, type: Symbol) -> bool {
	ident := new_type(ast.Ident, comp_lit.open, comp_lit.open, context.temp_allocator)
	ident.name = name

	reset_ast_context(ast_context)
	ast_context.current_package = ast_context.document_package
	variable_symbol := resolve_type_expression(ast_context, ident) or_return

	return is_symbol_same_typed(ast_context, type, variable_symbol)
}

zero_value_text :: proc(symbol: Symbol) -> string {
	if symbol.pointers > 0 do return "nil"

	#partial switch value in symbol.value {
	case SymbolProcedureValue, SymbolMultiPointerValue:
		return "nil"
	case SymbolBasicValue:
		switch value.ident.name {
		case "bool", "b8", "b16", "b32", "b64":
			return "false"
		case "string", "string16":
			return `""`
		case "cstring", "cstring16", "rawptr", "typeid", "any":
			return "nil"
		}
		return "0"
	}

	return "{}"
}

// Replaces what is between the braces, keeping the existing elements and their comments.
fields_insert_edit :: proc(src: string, comp_lit: ^ast.Comp_Lit, fields: []string) -> TextEdit {
	inside_start := comp_lit.open.offset + 1
	inside := src[inside_start:comp_lit.close.offset]
	indentation := get_line_indentation(src, comp_lit.open.offset)

	existing := inside
	if len(comp_lit.elems) > 0 {
		if strings.contains(inside, "\n") {
			existing = trailing_comma_add(inside, comp_lit.elems[len(comp_lit.elems) - 1].end.offset - inside_start)
		} else {
			existing = elems_split_lines(src, comp_lit, indentation)
		}
	}

	builder := strings.builder_make(context.temp_allocator)
	strings.write_string(&builder, strings.trim_right_space(existing))
	for field in fields {
		strings.write_string(&builder, "\n")
		strings.write_string(&builder, indentation)
		strings.write_string(&builder, "\t")
		strings.write_string(&builder, field)
	}
	strings.write_string(&builder, "\n")
	strings.write_string(&builder, indentation)

	// Measured from `{` itself: the offset after it can be the newline, which token_pos_to_position
	// would measure against the next line.
	start := common.token_pos_to_position(comp_lit.open, src)
	start.character += 1

	range := common.Range {
		start = start,
		end   = common.token_pos_to_position(comp_lit.close, src),
	}

	return TextEdit{range = range, newText = strings.to_string(builder)}
}

trailing_comma_add :: proc(inside: string, last_elem_end: int) -> string {
	rest := strings.trim_left_space(inside[last_elem_end:])
	if strings.has_prefix(rest, ",") do return inside

	return strings.concatenate({inside[:last_elem_end], ",", inside[last_elem_end:]}, context.temp_allocator)
}

elems_split_lines :: proc(src: string, comp_lit: ^ast.Comp_Lit, indentation: string) -> string {
	builder := strings.builder_make(context.temp_allocator)
	start := comp_lit.open.offset + 1
	for elem in comp_lit.elems {
		text := strings.trim_space(src[start:elem.end.offset])
		text = strings.trim_space(strings.trim_prefix(text, ","))

		strings.write_string(&builder, "\n")
		strings.write_string(&builder, indentation)
		strings.write_string(&builder, "\t")
		strings.write_string(&builder, text)
		strings.write_string(&builder, ",")

		start = elem.end.offset
	}

	rest := strings.trim_space(src[start:comp_lit.close.offset])
	rest = strings.trim_space(strings.trim_prefix(rest, ","))
	if rest != "" {
		strings.write_string(&builder, " ")
		strings.write_string(&builder, rest)
	}

	return strings.to_string(builder)
}
