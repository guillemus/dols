package odinfmt_tests

import "core:mem"
import "core:os"

import "snapshot"


main :: proc() {
	init_global_temporary_allocator(mem.Megabyte * 100)

	if !snapshot.snapshot_directory("tests") {
		os.exit(1)
	}

}
