package tests

import "core:testing"
import test "src:testing"

@(test)
action_fill_struct_uses_variables_and_zero_values :: proc(t: ^testing.T) {
	source := test.Source {
		main = `package main
Reader :: struct {}
E :: enum { A, B }
S :: struct {
	reader: ^Reader,
	logger: ^int,
	count:  int,
	name:   string,
	done:   bool,
	kind:   E,
	items:  []int,
}
logger: ^int
run :: proc(reader: ^Reader) {
	count := "not an int"
	data := S{{*}}
}
`,
	}
	test.expect_action_applied(
		t,
		&source,
		"fill struct",
		`package main
Reader :: struct {}
E :: enum { A, B }
S :: struct {
	reader: ^Reader,
	logger: ^int,
	count:  int,
	name:   string,
	done:   bool,
	kind:   E,
	items:  []int,
}
logger: ^int
run :: proc(reader: ^Reader) {
	count := "not an int"
	data := S{
		reader = reader,
		logger = logger,
		count = 0,
		name = "",
		done = false,
		kind = {},
		items = {},
	}
}
`,
	)
}

@(test)
action_fill_struct_keeps_multiline_elements :: proc(t: ^testing.T) {
	source := test.Source {
		main = `package main
S :: struct { a, b: int }
main :: proc() {
	s := S{
		a = 1 // one{*}
	}
}
`,
	}
	test.expect_action_applied(
		t,
		&source,
		"fill struct",
		`package main
S :: struct { a, b: int }
main :: proc() {
	s := S{
		a = 1, // one
		b = 0,
	}
}
`,
	)
}

@(test)
action_fill_struct_splits_single_line_literal :: proc(t: ^testing.T) {
	source := test.Source {
		main = `package main
S :: struct { a, b, c: int }
main :: proc() {
	s := S{a = 1, c = 3{*}}
}
`,
	}
	test.expect_action_applied(
		t,
		&source,
		"fill struct",
		`package main
S :: struct { a, b, c: int }
main :: proc() {
	s := S{
		a = 1,
		c = 3,
		b = 0,
	}
}
`,
	)
}

@(test)
action_fill_struct_nested_literal :: proc(t: ^testing.T) {
	source := test.Source {
		main = `package main
Inner :: struct { x: int }
Outer :: struct { inner: Inner, y: int }
main :: proc() {
	o := Outer{
		inner = {{*}},
	}
}
`,
	}
	test.expect_action_applied(
		t,
		&source,
		"fill struct",
		`package main
Inner :: struct { x: int }
Outer :: struct { inner: Inner, y: int }
main :: proc() {
	o := Outer{
		inner = {
			x = 0,
		},
	}
}
`,
	)
}

@(test)
action_fill_struct_not_offered_when_full :: proc(t: ^testing.T) {
	source := test.Source {
		main = `package main
S :: struct { a: int }
main :: proc() {
	s := S{a = 1{*}}
}
`,
	}
	test.expect_action(t, &source, {})
}

@(test)
action_fill_struct_brace_at_line_end :: proc(t: ^testing.T) {
	source := test.Source {
		main = `package main
S :: struct {
	a: int,
	b: int,
}
main :: proc() {
	s := S{

{*}
	}
}
`,
	}
	test.expect_action_applied(
		t,
		&source,
		"fill struct",
		`package main
S :: struct {
	a: int,
	b: int,
}
main :: proc() {
	s := S{
		a = 0,
		b = 0,
	}
}
`,
	)
}

@(test)
action_fill_struct_tie_picks_first_declared :: proc(t: ^testing.T) {
	source := test.Source {
		main = `package main
S :: struct {
	value: int,
}
value2: int
main :: proc() {
	value1: int
	s := S{{*}}
}
`,
	}
	test.expect_action_applied(
		t,
		&source,
		"fill struct",
		`package main
S :: struct {
	value: int,
}
value2: int
main :: proc() {
	value1: int
	s := S{
		value = value2,
	}
}
`,
	)
}

@(test)
action_fill_struct_reverse_match :: proc(t: ^testing.T) {
	source := test.Source {
		main = `package main
S :: struct {
	logger: ^int,
}
main :: proc() {
	log: ^int
	s := S{{*}}
}
`,
	}
	test.expect_action_applied(
		t,
		&source,
		"fill struct",
		`package main
S :: struct {
	logger: ^int,
}
main :: proc() {
	log: ^int
	s := S{
		logger = log,
	}
}
`,
	)
}

@(test)
action_fill_struct_skips_later_variables :: proc(t: ^testing.T) {
	source := test.Source {
		main = `package main
S :: struct {
	count: int,
}
main :: proc() {
	s := S{{*}}
	count: int
}
`,
	}
	test.expect_action_applied(
		t,
		&source,
		"fill struct",
		`package main
S :: struct {
	count: int,
}
main :: proc() {
	s := S{
		count = 0,
	}
	count: int
}
`,
	)
}
