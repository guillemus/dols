package odin_printer

import "base:intrinsics"
import "core:odin/ast"

// `#unroll(...)` arguments on for loops only exist in newer `core:odin/ast` versions
HAS_UNROLL_ARGS :: intrinsics.type_has_field(ast.For_Stmt, "unroll_args")

for_unroll_args :: proc(stmt: ^ast.For_Stmt) -> []^ast.Expr {
	when HAS_UNROLL_ARGS {
		return stmt.unroll_args
	} else {
		return nil
	}
}

range_unroll_args :: proc(p: ^Printer, stmt: ^ast.Range_Stmt) -> (args: []^ast.Expr, unroll: bool) {
	when HAS_UNROLL_ARGS {
		return stmt.unroll_args, stmt.unroll
	} else {
		unroll_args, found := p.unroll_args[stmt]
		return unroll_args, found
	}
}

when HAS_UNROLL_ARGS {
	unroll_range_view :: proc(p: ^Printer, stmt: ^ast.Stmt) -> ^ast.Stmt {
		return stmt
	}
} else {
	// Older `core:odin/ast` keeps `#unroll for x in xs` as its own node. This shows it as the
	// Range_Stmt that newer versions use, and keeps its arguments for range_unroll_args.
	unroll_range_view :: proc(p: ^Printer, stmt: ^ast.Stmt) -> ^ast.Stmt {
		unroll, is_unroll := stmt.derived.(^ast.Unroll_Range_Stmt)
		if !is_unroll do return stmt

		vals := make([dynamic]^ast.Expr, 0, 2, p.allocator)
		append(&vals, unroll.val0)
		if unroll.val1 != nil do append(&vals, unroll.val1)

		range := new(ast.Range_Stmt, p.allocator)
		range.pos = unroll.pos
		range.end = unroll.end
		range.derived = range
		range.derived_stmt = range
		range.label = unroll.label
		range.for_pos = unroll.for_pos
		range.vals = vals[:]
		range.in_pos = unroll.in_pos
		range.expr = unroll.expr
		range.body = unroll.body

		p.unroll_args[range] = unroll.args
		return range
	}
}
