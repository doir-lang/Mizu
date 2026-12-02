/**
* Debugging instructions.
*
* Named `dbg` rather than `debug` because `debug` is a D keyword.
*/
module mizu.instructions.dbg;

static import fp.testing;
static import mizu.opcode;

@nogc nothrow extern(C):

/**
* Stops in an attached debugger through `fp.testing.breakpoint`, and acts as a no-op on WASI.
*
* Note: without an attached debugger or a handler such as `fp.testing.countBreakpoints`, trapping terminates the process with `SIGTRAP` on POSIX or `EXCEPTION_BREAKPOINT` on Windows.
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&breakpoint),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(1),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* static if (fp.testing.catchesBreakpoints) {
* 	immutable hits = fp.testing.countBreakpoints(() {
* 		cast(void) mizu.startFromEnvironment(program[], environment);
* 	});
* 	assert(hits == 1);
* } else {
* 	cast(void) mizu.startFromEnvironment(program[], environment);
* }
* assert(environment.memory[mizu.Registers.t(0)] == 1);
* ---
*/
void* breakpoint(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	fp.testing.breakpoint();
	mixin(mizu.opcode.nextInstruction);
}

@system unittest {
	static import mizu.instructions.core;
	import mizu.opcode : setImmediate;

	static immutable mizu.opcode.Opcode[4] program = [
		mizu.opcode.Opcode(&breakpoint),
		mizu.opcode.Opcode(&mizu.instructions.core.loadImmediate, mizu.opcode.Registers.t(0)).setImmediate(7),
		mizu.opcode.Opcode(&breakpoint),
		mizu.opcode.Opcode(&mizu.instructions.core.halt),
	];
	mizu.opcode.RegistersAndStack environment;
	mizu.opcode.setupEnvironment(environment, program[]);
	static if (fp.testing.catchesBreakpoints) {
		immutable hits = fp.testing.countBreakpoints(() {
			cast(void) mizu.opcode.startFromEnvironment(program[], environment);
		});
		assert(hits == 2, "each breakpoint instruction triggers a trap");
	} else {
		cast(void) mizu.opcode.startFromEnvironment(program[], environment);
	}
	assert(environment.memory[mizu.opcode.Registers.t(0)] == 7, "execution continues after breakpoints");
}
