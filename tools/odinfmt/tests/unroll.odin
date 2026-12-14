package odinfmt_test

a :: proc() {
	#unroll    for x   in xs {}
			#unroll( 2 )   for x,i in xs   {}
}
