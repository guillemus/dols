#!/usr/bin/env nu

# Builds dols and odinfmt and runs the tests. `mise tasks` lists the shortcuts.

const ROOT = path self .

def on_windows [] {
	$nu.os-info.name == "windows"
}

def exe [name: string] {
	if (on_windows) { $"($name).exe" } else { $name }
}

# Windows needs a bigger stack than the linker's default.
def platform_flags [] {
	if (on_windows) { ['-extra-linker-flags:/STACK:4000000,2000000'] } else { [] }
}

def version [prefix: string] {
	if ($env.OLS_VERSION? | is-not-empty) {
		return $env.OLS_VERSION
	}

	let today = date now | date to-timezone UTC | format date "%Y-%m-%d"
	let commit = git -C $ROOT rev-parse --short HEAD | str trim
	$"($prefix)-($today)-($commit)"
}

def dols_build [mode: string, args: list<string>] {
	let version = version "dev"
	print $"OLS_VERSION=($version)"

	let flags = match $mode {
		"release" => ["-o:speed" "-no-bounds-check" $"-define:VERSION=($version)"]
		"debug" => ["-microarch:native" "-no-bounds-check" "-use-separate-modules" "-debug" $"-define:VERSION=($version)-debug"]
		_ => ["-microarch:native" "-o:speed" "-no-bounds-check" $"-define:VERSION=($version)"]
	}

	cd $ROOT
	^odin build src -show-timings -collection:src=src $"-out:(exe dols)" ...$flags ...(platform_flags) ...$args
}

def tests_run [args: list<string>] {
	cd $ROOT
	# The tests talk to a real dols. An unoptimized build is enough and builds faster.
	^odin build src -collection:src=src $"-out:(exe dols-test)" -o:minimal ...(platform_flags)
	^odin test tests -collection:src=src $"-out:(exe tests/tests)" -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true ...(platform_flags) ...$args
}

# Builds dols for this machine.
def --wrapped main [...args: string] {
	dols_build "default" $args
}

# Builds dols for any machine of this platform.
def --wrapped "main release" [...args: string] {
	dols_build "release" $args
}

# Builds dols with debug info.
def --wrapped "main debug" [...args: string] {
	dols_build "debug" $args
}

# Runs the tests. Pass names to run only those, like `tests.ast_hover_in_nested_blocks`.
def --wrapped "main test" [...args: string] {
	let names = $args | where not ($it starts-with "-")
	let flags = $args | where $it starts-with "-"

	if ($names | is-empty) {
		tests_run $flags
	} else {
		tests_run [$"-define:ODIN_TEST_NAMES=($names | str join ',')" ...$flags]
	}
}

# Builds odinfmt.
def --wrapped "main odinfmt" [--debug, ...args: string] {
	let flags = if $debug { ["-o:none" "-debug"] } else { ["-o:speed"] }

	cd $ROOT
	^odin build tools/odinfmt/main.odin -file -show-timings -collection:src=src $"-out:(exe odinfmt)" ...$flags ...$args
}

# Runs the odinfmt snapshot tests.
def "main odinfmt-test" [] {
	cd ($ROOT | path join tools odinfmt)
	^odin run tests.odin -file -collection:src=../../src "-out:tests.exe"
}

# Release builds of dols and odinfmt, after the tests with --test. Extra args go to both builds.
def --wrapped "main ci" [--test, ...args: string] {
	if ($env.OLS_VERSION? | is-empty) {
		$env.OLS_VERSION = version "nightly"
	}

	if $test {
		main test
		main odinfmt-test
	}

	main release ...$args
	main odinfmt ...$args
}
