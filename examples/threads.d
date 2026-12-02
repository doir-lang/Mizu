/**
* The D port of the C++ `tests/test.cpp`: a Mizu program that forks a thread, has that thread call a host function through the FFI and compute Fibonacci recursively, and passes the answer back over a channel.
*
* Run with: `dub run -c example-threads --compiler=ldc2`
*/
module examples.threads;

static import fp.io;
static import fp.string;

static import mizu;
static import mizu.ffi;
import mizu.opcode : setBranchImmediate, setHostPointerLowerImmediate, setHostPointerUpperImmediate, setImmediate;

// wrapper: exported C entry point invoked by the Mizu program via FFI
/// Host function invoked by the Mizu worker thread through the FFI.
///
/// Params:
///   text = null-terminated C string to print
export extern(C) void mizuExamplePrint(const(char)* text) @nogc nothrow {
	cast(void) fp.io.print("[host] ", fp.string.sliceTerminated(text), '\n');
}

private immutable char[7] greeting = "Hello\0";
private immutable char[19] symbolName = "mizuExamplePrint\0";

extern(C) int main() {
	// Host pointers are only known at run time, so this program is built here rather than being a compile-time constant.
	mizu.Opcode[57] program = [
		mizu.Opcode(&mizu.findLabel, 200).setImmediate(mizu.labelToImmediate("thrd")),

		// Describe void mizuExamplePrint(void*) and find the function.
		mizu.Opcode(&mizu.ffi.pushTypeVoid),
		mizu.Opcode(&mizu.ffi.pushTypePointer),
		mizu.Opcode(&mizu.ffi.createInterface, 201),
		mizu.Opcode(&mizu.loadImmediate, 205).setHostPointerLowerImmediate(symbolName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, 205).setHostPointerUpperImmediate(symbolName.ptr),
		mizu.Opcode(&mizu.ffi.loadLibraryFunction, 203, 0, 205),
		mizu.Opcode(&mizu.loadImmediate, 204).setHostPointerLowerImmediate(greeting.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, 204).setHostPointerUpperImmediate(greeting.ptr),

		// A single-slot channel, then fork the worker.
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(1),
		mizu.Opcode(&mizu.channelCreate, 220, mizu.Registers.t(0)),
		mizu.Opcode(&mizu.forkTo, 221, 200),

		// Wait for the worker's answer, tidy up, and print it.
		mizu.Opcode(&mizu.channelReceive, 222, 220),
		mizu.Opcode(&mizu.joinThread, 0, 221, 0),
		mizu.Opcode(&mizu.channelClose, 0, 220, 0),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, 201, 0),
		mizu.Opcode(&mizu.debugPrint, 0, 222),
		mizu.Opcode(&mizu.halt),

		// The worker thread.
		mizu.Opcode(&mizu.label).setImmediate(mizu.labelToImmediate("thrd")),
		mizu.Opcode(&mizu.findLabel, 202).setImmediate(mizu.labelToImmediate("fib")),
		// mizuExamplePrint(greeting)
		mizu.Opcode(&mizu.add, mizu.Registers.a(0), 204, 0),
		mizu.Opcode(&mizu.ffi.call, 0, 203, 201),
		// a0 = fib(25)
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediate(25),
		mizu.Opcode(&mizu.jumpTo, mizu.Registers.ra, 202),
		mizu.Opcode(&mizu.channelSend, 0, 220, mizu.Registers.a(0)),
		mizu.Opcode(&mizu.halt),

		// Recursive Fibonacci, as in examples/fib.d.
		mizu.Opcode(&mizu.label).setImmediate(mizu.labelToImmediate("fib")),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(3),
		mizu.Opcode(&mizu.setIfGreaterEqual, mizu.Registers.t(0), mizu.Registers.a(0), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.branchRelativeImmediate, 0, mizu.Registers.t(0)).setBranchImmediate(3),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediate(1),
		mizu.Opcode(&mizu.jumpTo, 0, mizu.Registers.ra),
		mizu.Opcode(&mizu.stackPushImmediate, 0).setImmediate(24),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(16),
		mizu.Opcode(&mizu.stackStoreU64, 0, mizu.Registers.ra, mizu.Registers.t(0)),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(8),
		mizu.Opcode(&mizu.stackStoreU64, 0, mizu.Registers.a(2), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0),
		mizu.Opcode(&mizu.stackStoreU64, 0, mizu.Registers.a(3), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(1),
		mizu.Opcode(&mizu.subtract, mizu.Registers.a(2), mizu.Registers.a(0), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(2),
		mizu.Opcode(&mizu.subtract, mizu.Registers.a(3), mizu.Registers.a(0), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.add, mizu.Registers.a(0), mizu.Registers.a(2), 0),
		mizu.Opcode(&mizu.jumpTo, mizu.Registers.ra, 202),
		mizu.Opcode(&mizu.add, mizu.Registers.a(2), mizu.Registers.a(0), 0),
		mizu.Opcode(&mizu.add, mizu.Registers.a(0), mizu.Registers.a(3), 0),
		mizu.Opcode(&mizu.jumpTo, mizu.Registers.ra, 202),
		mizu.Opcode(&mizu.add, mizu.Registers.a(0), mizu.Registers.a(2), mizu.Registers.a(0)),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(16),
		mizu.Opcode(&mizu.stackLoadU64, mizu.Registers.ra, mizu.Registers.t(0)),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(8),
		mizu.Opcode(&mizu.stackLoadU64, mizu.Registers.a(2), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0),
		mizu.Opcode(&mizu.stackLoadU64, mizu.Registers.a(3), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.stackPopImmediate).setImmediate(24),
		mizu.Opcode(&mizu.jumpTo, 0, mizu.Registers.ra),
	];

	cast(void) fp.io.print("fib(25), computed on a forked Mizu thread:\n");

	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	cast(void) mizu.startFromEnvironment(program[], environment);

	return 0;
}
