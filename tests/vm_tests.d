/**
* End-to-end tests: real Mizu programs, run by the real VM, checked against the values they are supposed to produce.
*
* These are the D ports of `tests/fib.cpp` and `tests/bubble.cpp`, plus coverage of the pieces those two do not reach.
*/
module vm_tests;

static import bc.thread;

static import fp.io.library;
static import fp.testing;

static import mizu;
static import mizu.config;
import mizu.opcode : setBranchImmediate, setHostPointerLowerImmediate, setHostPointerUpperImmediate, setImmediate, setImmediateF32, setImmediateSigned, setLowerImmediateF64, setUpperImmediateF64;

@nogc nothrow:

// Runs `program` to completion in a fresh environment, which it leaves holding the final registers and stack.
private void run(const(mizu.Opcode)[] program, ref mizu.RegistersAndStack environment) @trusted {
	mizu.setupEnvironment(environment, program);
	assert(mizu.startFromEnvironment(program, environment) is null, "the program halts without trapping");
}

// `fp.testing.aborts` catches `fatal` everywhere but WASI; coverage builds throw on a failed assert instead, so assert-abort tests skip them.
version(MizuCoverage) private enum bool assertsAbort = false;
else private enum bool assertsAbort = true;

// Whether the FFI instructions have libffi or trampolines behind them; the tests that also load libraries need a dynamic loader.
private enum bool hasFFIBackend = !mizu.config.noLibFFI || mizu.config.ffiTrampolines;
private enum bool callsForeign = hasFFIBackend && fp.io.library.dynamicLoadingSupported;

// Host functions the FFI tests call through library handle zero, the executable itself; exported so Windows' `GetProcAddress` finds them too.
export extern(C) {
	/// A pointer in and a `u64` out.
	ulong mizuTestLength(const(char)* text) @nogc nothrow {
		static import fp.string;
		return fp.string.sliceTerminated(text).length;
	}

	/// An `i32` in and an `i32` out, for the signed 32 bit call path.
	int mizuTestNegate(int value) @nogc nothrow { return -value; }

	/// A pointer in and nothing out, for the call path that has no result; it counts its calls, so a test can tell it really ran.
	void mizuTestDiscard(void*) @nogc nothrow { ++mizuTestDiscardCalls; }
}

// How many times `mizuTestDiscard` has been called.
private __gshared uint mizuTestDiscardCalls = 0;

// Host functions for the test that passes every type through a foreign call, each checking its arguments and returning a value built from them.
private extern(C) {
	int mizuTestMixed(uint first, long second, float third, double fourth) @nogc nothrow {
		if (first != 7) return 0;
		if (second != -(1L << 40)) return 0;
		if (third != 1.5f) return 0;
		if (fourth != -2.25) return 0;
		return -42;
	}
	uint mizuTestUnsigned(int value) @nogc nothrow { return cast(uint) -value; }
	ulong mizuTestWide(ulong wide, uint narrow) @nogc nothrow { return wide + narrow; }
	float mizuTestHalf(double value) @nogc nothrow { return cast(float) (value / 2); }
	double mizuTestSum(float first, float second, double third) @nogc nothrow { return first + second + third; }
	void* mizuTestOffset(void* pointer, int by) @nogc nothrow { return pointer + by; }
}

@system unittest {
	// Arithmetic and immediates: t0 = 40, t1 = 2, t2 = t0 + t1, t3 = t0 / t1.
	static immutable mizu.Opcode[6] program = [
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(40),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(2),
		mizu.Opcode(&mizu.add, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.divide, mizu.Registers.t(3), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.remainder, mizu.Registers.t(4), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);

	assert(environment.memory[mizu.Registers.t(0)] == 40, "loadImmediate wrote t0");
	assert(environment.memory[mizu.Registers.t(2)] == 42, "add sums t0 and t1");
	assert(environment.memory[mizu.Registers.t(3)] == 20, "divide gives the quotient");
	assert(environment.memory[mizu.Registers.t(4)] == 0, "remainder gives zero for an exact division");
	assert(environment.memory[0] == 0, "x0 stays zero");
}

@system unittest {
	// A 32 bit immediate really does survive both halves, and the upper immediate lands in the top 32 bits.
	static immutable mizu.Opcode[3] program = [
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0xDEADBEEF),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(0)).setImmediate(0xCAFEBABE),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);
	assert(environment.memory[mizu.Registers.t(0)] == 0xCAFEBABE_DEADBEEF, "the lower and upper immediates fill both halves of t0");
}

@system unittest {
	// The stack: push, store, load back, pop.
	static immutable mizu.Opcode[7] program = [
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0x1234),
		mizu.Opcode(&mizu.stackPushImmediate).setImmediate(8),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(0),
		mizu.Opcode(&mizu.stackStoreU64, 0, mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.stackLoadU64, mizu.Registers.t(2), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.stackPopImmediate).setImmediate(8),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);
	assert(environment.memory[mizu.Registers.t(2)] == 0x1234, "the value stored on the stack loads back");
}

static if (fp.testing.catchesAborts)
@system unittest {
	// With nothing pushed, a store at the stack pointer would write past the end of memory, so it aborts.
	static immutable mizu.Opcode[2] overflow = [
		mizu.Opcode(&mizu.stackStoreU64, 0, mizu.Registers.t(0), mizu.Registers.zero),
		mizu.Opcode(&mizu.halt),
	];
	mizu.RegistersAndStack empty;
	assert(fp.testing.aborts({ run(overflow[], empty); }), "a store past the end of an empty stack aborts");
}

static if (fp.testing.catchesAborts)
@system unittest {
	// A register index past `registerCount` would reach the stack, which shares the registers' memory, so it aborts.
	static immutable mizu.Opcode[2] stray = [
		mizu.Opcode(&mizu.add, cast(mizu.Register) mizu.registerCount, mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.halt),
	];
	mizu.RegistersAndStack strayed;
	assert(fp.testing.aborts({ run(stray[], strayed); }), "a register index past registerCount aborts");
}

@system unittest {
	// A counted loop, exercising comparison + backward branch: t0 = 0; do { t0 += 1 } while (t0 < 10)
	static immutable mizu.Opcode[6] program = [
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(1),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(10),
		mizu.Opcode(&mizu.add, mizu.Registers.t(0), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.setIfLess, mizu.Registers.t(3), mizu.Registers.t(0), mizu.Registers.t(2)),
		mizu.Opcode(&mizu.branchRelativeImmediate, 0, mizu.Registers.t(3)).setBranchImmediate(-2),
	];
	// The branch falls through to one-past-the-end, so give the program a halt.
	static immutable mizu.Opcode[7] full = program ~ [mizu.Opcode(&mizu.halt)];

	mizu.RegistersAndStack environment;
	run(full[], environment);
	assert(environment.memory[mizu.Registers.t(0)] == 10, "the loop counted up to ten");
}

@system unittest {
	// Float math in the float registers, then read back as an integer.
	static immutable mizu.Opcode[8] program = [
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(7),
		mizu.Opcode(&mizu.convertToF64, mizu.Registers.t(0), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(2),
		mizu.Opcode(&mizu.convertToF64, mizu.Registers.t(1), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.divideF64, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.multiplyF64, mizu.Registers.t(3), mizu.Registers.t(2), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.convertFromF64, mizu.Registers.t(4), mizu.Registers.t(3)),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);

	assert(*cast(double*)&environment.memory[mizu.Registers.t(2)] == 3.5, "divideF64 gives 3.5");
	assert(environment.memory[mizu.Registers.t(4)] == 7, "multiplying back and converting gives the integer again");
}

@system unittest {
	// f32 predicates: 0.0/0.0 is nan, 1.0/0.0 is infinity, -1.0 is negative.
	static immutable mizu.Opcode[11] program = [
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediateF32(0.0f),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediateF32(1.0f),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediateF32(-1.0f),
		mizu.Opcode(&mizu.divideF32, mizu.Registers.t(3), mizu.Registers.t(0), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.divideF32, mizu.Registers.t(4), mizu.Registers.t(1), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.setIfNanF32, mizu.Registers.t(5), mizu.Registers.t(3)),
		mizu.Opcode(&mizu.setIfInfiniteF32, mizu.Registers.t(6), mizu.Registers.t(4)),
		mizu.Opcode(&mizu.setIfNegativeF32, mizu.Registers.t(7), mizu.Registers.t(2)),
		mizu.Opcode(&mizu.setIfPositiveF32, mizu.Registers.t(8), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.squareRootF32, mizu.Registers.t(9), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);

	assert(environment.memory[mizu.Registers.t(5)] == 1, "setIfNanF32 sees 0/0 as nan");
	assert(environment.memory[mizu.Registers.t(6)] == 1, "setIfInfiniteF32 sees 1/0 as infinite");
	assert(environment.memory[mizu.Registers.t(7)] == 1, "setIfNegativeF32 sees -1 as negative");
	assert(environment.memory[mizu.Registers.t(8)] == 1, "setIfPositiveF32 sees 1 as positive");
	assert(*cast(float*)&environment.memory[mizu.Registers.t(9)] == 1.0f, "the square root of one is one");
}

@system unittest {
	// label / findLabel / jumpTo: a function call and return.
	static immutable mizu.Opcode[9] program = [
		mizu.Opcode(&mizu.findLabel, 200).setImmediate(mizu.labelToImmediate("dbl")),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediate(21),
		mizu.Opcode(&mizu.jumpTo, mizu.Registers.ra, 200),
		mizu.Opcode(&mizu.halt),

		// dbl: a0 = a0 + a0; return
		mizu.Opcode(&mizu.label).setImmediate(mizu.labelToImmediate("dbl")),
		mizu.Opcode(&mizu.add, mizu.Registers.a(0), mizu.Registers.a(0), mizu.Registers.a(0)),
		mizu.Opcode(&mizu.jumpTo, 0, mizu.Registers.ra),
		mizu.Opcode(&mizu.halt),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);
	assert(environment.memory[mizu.Registers.a(0)] == 42, "the called function doubled a0");
}

// The D port of `tests/fib.cpp`: recursive fib(n) through Mizu's own stack.
private immutable mizu.Opcode[30] fibProgram = [
	mizu.Opcode(&mizu.findLabel, 200).setImmediate(mizu.labelToImmediate("fib")),
	// a0 = fib(a0)
	mizu.Opcode(&mizu.jumpTo, mizu.Registers.ra, 200),
	mizu.Opcode(&mizu.halt),

	// Recursive Fibonacci
	mizu.Opcode(&mizu.label).setImmediate(mizu.labelToImmediate("fib")),
	// if (a0 >= 3) skip "return 1"
	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(3),
	mizu.Opcode(&mizu.setIfGreaterEqual, mizu.Registers.t(0), mizu.Registers.a(0), mizu.Registers.t(0)),
	mizu.Opcode(&mizu.branchRelativeImmediate, 0, mizu.Registers.t(0)).setBranchImmediate(3),
	// return 1
	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediate(1),
	mizu.Opcode(&mizu.jumpTo, 0, mizu.Registers.ra),
	// save ra, a2, a3
	mizu.Opcode(&mizu.stackPushImmediate, 0).setImmediate(24),
	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(16),
	mizu.Opcode(&mizu.stackStoreU64, 0, mizu.Registers.ra, mizu.Registers.t(0)),
	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(8),
	mizu.Opcode(&mizu.stackStoreU64, 0, mizu.Registers.a(2), mizu.Registers.t(0)),
	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0),
	mizu.Opcode(&mizu.stackStoreU64, 0, mizu.Registers.a(3), mizu.Registers.t(0)),
	// a2 = a0 - 1
	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(1),
	mizu.Opcode(&mizu.subtract, mizu.Registers.a(2), mizu.Registers.a(0), mizu.Registers.t(0)),
	// a3 = a0 - 2
	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(2),
	mizu.Opcode(&mizu.subtract, mizu.Registers.a(3), mizu.Registers.a(0), mizu.Registers.t(0)),
	// a2 = fib(a2)
	mizu.Opcode(&mizu.add, mizu.Registers.a(0), mizu.Registers.a(2), 0),
	mizu.Opcode(&mizu.jumpTo, mizu.Registers.ra, 200),
	mizu.Opcode(&mizu.add, mizu.Registers.a(2), mizu.Registers.a(0), 0),
	// a0 = fib(a3)
	mizu.Opcode(&mizu.add, mizu.Registers.a(0), mizu.Registers.a(3), 0),
	mizu.Opcode(&mizu.jumpTo, mizu.Registers.ra, 200),
	// a0 = a2 + a0
	mizu.Opcode(&mizu.add, mizu.Registers.a(0), mizu.Registers.a(2), mizu.Registers.a(0)),
	// restore ra, a2, a3
	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(16),
	mizu.Opcode(&mizu.stackLoadU64, mizu.Registers.ra, mizu.Registers.t(0)),
	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(8),
	mizu.Opcode(&mizu.stackLoadU64, mizu.Registers.a(2), mizu.Registers.t(0)),
];

// The rest of `fibProgram`, split off because a 34-entry literal reads more easily in two halves.
private immutable mizu.Opcode[4] fibProgramTail = [
	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0),
	mizu.Opcode(&mizu.stackLoadU64, mizu.Registers.a(3), mizu.Registers.t(0)),
	mizu.Opcode(&mizu.stackPopImmediate).setImmediate(24),
	mizu.Opcode(&mizu.jumpTo, 0, mizu.Registers.ra), // return
];

@system unittest {
	static immutable mizu.Opcode[34] program = fibProgram ~ fibProgramTail;

	// fib(1) = fib(2) = 1, then the usual sequence.
	static immutable ulong[11] expected = [0, 1, 1, 2, 3, 5, 8, 13, 21, 34, 55];

	foreach (index; 1 .. expected.length) {
		mizu.RegistersAndStack environment;
		mizu.setupEnvironment(environment, program[]);
		environment.memory[mizu.Registers.a(0)] = index;
		assert(mizu.startFromEnvironment(program[], environment) is null, "fib halts without trapping");
		assert(environment.memory[mizu.Registers.a(0)] == expected[index], "fib(n) matches the sequence");
	}
}

@system unittest {
	// A deep recursion, to prove the tail-call dispatch really does reuse one stack frame: fib(27) is ~600k instruction dispatches.
	static immutable mizu.Opcode[34] program = fibProgram ~ fibProgramTail;

	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	environment.memory[mizu.Registers.a(0)] = 27;
	assert(mizu.startFromEnvironment(program[], environment) is null, "the deep recursion halts without trapping");
	assert(environment.memory[mizu.Registers.a(0)] == 196_418, "fib(27) is 196418");
}

private immutable ulong[10] unsorted = [179, 1630, 754, 259, 858, 970, 310, 1612, 1269, 1000];

@system unittest {
	// `tests/bubble.cpp`: bubble sort a stack array, guarded by `i >= size - 1` in x205, as the C++ original's `i >= size` overran it.

	// Host pointer immediates are not compile-time constants, so this program is built at run time.
	mizu.Opcode[36] program = [
		mizu.Opcode(&mizu.findLabel, 200).setImmediate(mizu.labelToImmediate("bub")),   // outer loop
		mizu.Opcode(&mizu.findLabel, 201).setImmediate(mizu.labelToImmediate("innr")),  // inner loop
		mizu.Opcode(&mizu.findLabel, 202).setImmediate(mizu.labelToImmediate("done")),  // finished
		mizu.Opcode(&mizu.loadImmediate, 204).setImmediate(ulong.sizeof),         // element size
		mizu.Opcode(&mizu.loadImmediate, 206).setImmediate(1),                    // the constant 1
		// a0 (size) = unsorted.length, 205 = size - 1
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediate(unsorted.length),
		mizu.Opcode(&mizu.subtract, 205, mizu.Registers.a(0), 206),
		// Reserve size * 8 bytes of stack and copy the array into it.
		mizu.Opcode(&mizu.multiply, mizu.Registers.t(0), 204, mizu.Registers.a(0)),
		mizu.Opcode(&mizu.stackPush, 0, mizu.Registers.t(0)),
		mizu.Opcode(&mizu.pointerToStack, mizu.Registers.t(1)),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setHostPointerLowerImmediate(unsorted.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(2)).setHostPointerUpperImmediate(unsorted.ptr),
		mizu.Opcode(&mizu.copyMemory, mizu.Registers.t(1), mizu.Registers.t(2), mizu.Registers.t(0)),
		// a1 (changed) = true
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(1)).setImmediate(1),
		mizu.Opcode(&mizu.label).setImmediate(mizu.labelToImmediate("bub")),
			// if (!changed) goto done
			mizu.Opcode(&mizu.setIfEqual, mizu.Registers.t(0), mizu.Registers.a(1), 0),
			mizu.Opcode(&mizu.branchTo, 0, mizu.Registers.t(0), 202),
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(1)).setImmediate(0), // changed = false
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(2)).setImmediate(0), // i = 0
			mizu.Opcode(&mizu.label).setImmediate(mizu.labelToImmediate("innr")),
				// if (i >= size - 1) goto bub
				mizu.Opcode(&mizu.setIfGreaterEqual, mizu.Registers.t(0), mizu.Registers.a(2), 205),
				mizu.Opcode(&mizu.branchTo, 0, mizu.Registers.t(0), 200),
				// t0 = i, then i += 1, so t0 is "i - 1" from here on
				mizu.Opcode(&mizu.add, mizu.Registers.t(0), mizu.Registers.a(2), 0),
				mizu.Opcode(&mizu.add, mizu.Registers.a(2), mizu.Registers.a(2), 206),
				// t0 = stack[i - 1] at offset t2, t1 = stack[i] at offset t3
				mizu.Opcode(&mizu.multiply, mizu.Registers.t(2), mizu.Registers.t(0), 204),
				mizu.Opcode(&mizu.stackLoadU64, mizu.Registers.t(0), mizu.Registers.t(2)),
				mizu.Opcode(&mizu.multiply, mizu.Registers.t(3), mizu.Registers.a(2), 204),
				mizu.Opcode(&mizu.stackLoadU64, mizu.Registers.t(1), mizu.Registers.t(3)),
				// if (stack[i] >= stack[i - 1]) continue
				mizu.Opcode(&mizu.setIfGreaterEqual, mizu.Registers.t(4), mizu.Registers.t(1), mizu.Registers.t(0)),
				mizu.Opcode(&mizu.branchTo, 0, mizu.Registers.t(4), 201),
				// swap them and note that something changed
				mizu.Opcode(&mizu.stackStoreU64, 0, mizu.Registers.t(1), mizu.Registers.t(2)),
				mizu.Opcode(&mizu.stackStoreU64, 0, mizu.Registers.t(0), mizu.Registers.t(3)),
				mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(1)).setImmediate(1),
				mizu.Opcode(&mizu.jumpTo, 0, 201),
		mizu.Opcode(&mizu.label).setImmediate(mizu.labelToImmediate("done")),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	assert(mizu.startFromEnvironment(program[], environment) is null, "bubble sort halts without trapping");

	// The sorted array is still on the stack, size * 8 bytes above the bottom.
	auto sorted = cast(const(ulong)*)(environment.stackBottom - unsorted.length * ulong.sizeof);
	foreach (i; 1 .. unsorted.length)
		assert(sorted[i - 1] <= sorted[i], "the stack array is sorted");
	// And it is a permutation of the input, not merely something sorted.
	ulong inputSum = 0;
	ulong outputSum = 0;
	foreach (i; 0 .. unsorted.length) {
		inputSum += unsorted[i];
		outputSum += sorted[i];
	}
	assert(inputSum == outputSum, "sorting kept every element");
}

@system unittest {
	// unsafe.allocate / copyMemory / freeAllocated round trip through the heap.
	static immutable mizu.Opcode[9] program = [
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(8),
		mizu.Opcode(&mizu.allocate, mizu.Registers.t(1), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(0xABCD),
		mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(3), mizu.Registers.t(2)),
		mizu.Opcode(&mizu.copyMemory, mizu.Registers.t(1), mizu.Registers.t(3), mizu.Registers.t(0)),
		// Read it back through a second copy, into t4.
		mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(5), mizu.Registers.t(4)),
		mizu.Opcode(&mizu.copyMemory, mizu.Registers.t(5), mizu.Registers.t(1), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.freeAllocated, 0, mizu.Registers.t(1), 0),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);
	assert(environment.memory[mizu.Registers.t(4)] == 0xABCD, "the heap block round-tripped the value");
	assert(environment.memory[mizu.Registers.t(1)] == 0, "freeAllocated cleared it");
}

@system unittest {
	// unsafe.pointerStore* / pointerLoad* reach the same bytes a stack store wrote, at every width, through an address rather than an offset.
	static immutable mizu.Opcode[16] program = [
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(32),
		mizu.Opcode(&mizu.stackPush, 0, mizu.Registers.t(0), 0),
		// t1 = the address of the region just reserved.
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(0),
		mizu.Opcode(&mizu.pointerToStack, mizu.Registers.t(1), mizu.Registers.t(2)),

		// A different value at each width, each 8 bytes apart so the narrow stores cannot overlap one another.
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(3)).setImmediate(0x0BADF00D),
		mizu.Opcode(&mizu.pointerStoreU64, 0, mizu.Registers.t(3), mizu.Registers.t(1)),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(4)).setImmediate(8),
		mizu.Opcode(&mizu.add, mizu.Registers.t(4), mizu.Registers.t(1), mizu.Registers.t(4)),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(5)).setImmediate(0xFEED),
		mizu.Opcode(&mizu.pointerStoreU16, 0, mizu.Registers.t(5), mizu.Registers.t(4)),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(6)).setImmediate(16),
		mizu.Opcode(&mizu.add, mizu.Registers.t(6), mizu.Registers.t(1), mizu.Registers.t(6)),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(7)).setImmediate(0x7F),
		mizu.Opcode(&mizu.pointerStoreU8, 0, mizu.Registers.t(7), mizu.Registers.t(6)),

		// Read the 64 bit one back the way `stack_load_u64` would not be able to: through the address itself.
		mizu.Opcode(&mizu.pointerLoadU64, mizu.Registers.t(8), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);
	assert(environment.memory[mizu.Registers.t(8)] == 0x0BADF00D, "pointerLoadU64 reads what pointerStoreU64 wrote");
	// The two narrow stores wrote where their addresses said, and the store's `out_` of 0 discarded the extra copy rather than clobbering anything.
	assert(environment.memory[mizu.Registers.t(4)] == environment.memory[mizu.Registers.t(1)] + 8, "the 16-bit store's address is eight bytes in");
	assert(environment.memory[mizu.Registers.t(6)] == environment.memory[mizu.Registers.t(1)] + 16, "the 8-bit store's address is sixteen bytes in");
}

@system unittest {
	// A pointer load narrower than 64 bits reads only its own width, and a store of the same width leaves the bytes above it alone.
	static immutable mizu.Opcode[12] program = [
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(8),
		mizu.Opcode(&mizu.allocate, mizu.Registers.t(1), mizu.Registers.t(0)),

		// Fill all eight bytes, both 32 bit halves explicitly so the `u64` read is not checking heap residue, then overwrite the low two.
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(0xAAAAAAAA),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(2)).setImmediate(0xAAAAAAAA),
		mizu.Opcode(&mizu.pointerStoreU64, 0, mizu.Registers.t(2), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(3)).setImmediate(0x1234),
		mizu.Opcode(&mizu.pointerStoreU16, mizu.Registers.t(4), mizu.Registers.t(3), mizu.Registers.t(1)),

		// u16 sees the overwrite, u32 sees it beside the byte above it, and u64 still has the top half of the original.
		mizu.Opcode(&mizu.pointerLoadU16, mizu.Registers.t(5), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.pointerLoadU32, mizu.Registers.t(6), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.pointerLoadU64, mizu.Registers.t(7), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.freeAllocated, 0, mizu.Registers.t(1), 0),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);
	assert(environment.memory[mizu.Registers.t(5)] == 0x1234, "pointerLoadU16 sees the overwrite");
	assert(environment.memory[mizu.Registers.t(6)] == 0xAAAA1234, "pointerLoadU32 sees the overwrite beside the original byte");
	assert(environment.memory[mizu.Registers.t(7)] == 0xAAAAAAAA_AAAA1234, "pointerLoadU64 keeps the original top half");
	// A store's `out_` is the extra copy, truncated to the width it wrote.
	assert(environment.memory[mizu.Registers.t(4)] == 0x1234, "a store's out_ is its value truncated to the width written");
}

@system unittest {
	// The same through a 32 bit store and an 8 bit load.
	static immutable mizu.Opcode[8] narrow = [
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(8),
		mizu.Opcode(&mizu.allocate, mizu.Registers.t(1), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(0xAABBCCDD),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(2)).setImmediate(0x11),
		mizu.Opcode(&mizu.pointerStoreU32, mizu.Registers.t(4), mizu.Registers.t(2), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.pointerLoadU8, mizu.Registers.t(5), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.freeAllocated, 0, mizu.Registers.t(1), 0),
		mizu.Opcode(&mizu.halt),
	];
	mizu.RegistersAndStack narrowEnvironment;
	run(narrow[], narrowEnvironment);
	assert(narrowEnvironment.memory[mizu.Registers.t(4)] == 0xAABBCCDD, "pointerStoreU32 returns the low 32 bits it wrote");
	assert(narrowEnvironment.memory[mizu.Registers.t(5)] == 0xDD, "pointerLoadU8 reads only the lowest byte");
}

@system unittest {
	// Printing a string reports success; this one is empty, so the test prints only a line break.
	static immutable mizu.Opcode[2] print = [mizu.Opcode(&mizu.printString, mizu.Registers.t(1), mizu.Registers.t(0)), mizu.Opcode(&mizu.halt)];
	mizu.RegistersAndStack printEnvironment;
	mizu.setupEnvironment(printEnvironment, print[]);
	printEnvironment.memory[mizu.Registers.t(0)] = cast(size_t) "".ptr;
	assert(mizu.startFromEnvironment(print[], printEnvironment) is null, "printString halts without trapping");
	assert(printEnvironment.memory[mizu.Registers.t(1)] == 0, "printString reports success");
}

@system unittest {
	// Fork a thread, hand a value back through a channel, and join it.
	static immutable mizu.Opcode[12] program = [
		mizu.Opcode(&mizu.findLabel, 200).setImmediate(mizu.labelToImmediate("work")),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(1), // channel capacity
		mizu.Opcode(&mizu.channelCreate, 220, mizu.Registers.t(0)),
		mizu.Opcode(&mizu.forkTo, 221, 200),
		mizu.Opcode(&mizu.channelReceive, 222, 220),
		mizu.Opcode(&mizu.joinThread, 0, 221, 0),
		mizu.Opcode(&mizu.channelClose, 0, 220, 0),
		mizu.Opcode(&mizu.halt),

		// work: send 42 down the channel and stop.
		mizu.Opcode(&mizu.label).setImmediate(mizu.labelToImmediate("work")),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(42),
		mizu.Opcode(&mizu.channelSend, 0, 220, mizu.Registers.t(1)),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);

	assert(environment.memory[222] == 42, "the forked thread's value arrived over the channel");
	assert(environment.memory[221] == 0, "joinThread cleared the handle");
	assert(environment.memory[220] == 0, "channelClose cleared the channel");
}

@system unittest {
	// Mutexes: a write lock excludes, and after unlocking a read lock is free.
	static immutable mizu.Opcode[7] program = [
		mizu.Opcode(&mizu.mutexCreate, mizu.Registers.t(0)),
		mizu.Opcode(&mizu.mutexTryWriteLock, mizu.Registers.t(1), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.mutexWriteUnlock, 0, mizu.Registers.t(0)),
		mizu.Opcode(&mizu.mutexTryReadLock, mizu.Registers.t(2), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.mutexReadUnlock, 0, mizu.Registers.t(0)),
		mizu.Opcode(&mizu.mutexFree, 0, mizu.Registers.t(0), 0),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);

	assert(environment.memory[mizu.Registers.t(1)] == 1, "mutexTryWriteLock took the free lock");
	assert(environment.memory[mizu.Registers.t(2)] == 1, "mutexTryReadLock took the lock once it was unlocked");
	assert(environment.memory[mizu.Registers.t(0)] == 0, "mutexFree cleared the handle");
}

@system unittest {
	// sleepMicroseconds returns, and really does wait.
	static immutable mizu.Opcode[3] program = [
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(2000),
		mizu.Opcode(&mizu.sleepMicroseconds, mizu.Registers.t(1), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	immutable before = bc.thread.monotonicNanoseconds();
	run(program[], environment);
	assert(bc.thread.monotonicNanoseconds() - before >= 2000 * 1_000, "sleepMicroseconds waited at least 2000 microseconds");
}

static if (callsForeign)
@system unittest {
	// `mizuTestLength("Hello 世界")` through libffi, found through library handle zero, the host executable.
	static import mizu.ffi;

	static immutable char[13] subject = "Hello 世界\0"; // 12 bytes plus terminator
	static immutable char[16] symbol = "mizuTestLength\0\0";

	mizu.Opcode[13] program = [
		// Describe u64 mizuTestLength(void*).
		mizu.Opcode(&mizu.ffi.pushTypeU64),
		mizu.Opcode(&mizu.ffi.pushTypePointer),
		mizu.Opcode(&mizu.ffi.createInterface, 201),
		// 202 = &mizuTestLength
		mizu.Opcode(&mizu.loadImmediate, 203).setHostPointerLowerImmediate(symbol.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, 203).setHostPointerUpperImmediate(symbol.ptr),
		mizu.Opcode(&mizu.ffi.loadLibraryFunction, 202, 0, 203),
		// a0 = &subject
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setHostPointerLowerImmediate(subject.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(0)).setHostPointerUpperImmediate(subject.ptr),
		// t0 = mizuTestLength(a0)
		mizu.Opcode(&mizu.ffi.callWithReturn, mizu.Registers.t(0), 202, 201),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, 201, 0),
		mizu.Opcode(&mizu.halt),
		mizu.Opcode(&mizu.halt),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	assert(mizu.startFromEnvironment(program[], environment) is null, "the program halts without trapping");

	assert(environment.memory[202] != 0, "loadLibraryFunction found mizuTestLength in the host");
	assert(environment.memory[mizu.Registers.t(0)] == 12, "mizuTestLength counted the bytes");
	assert(environment.memory[201] == 0, "freeInterface cleared it");
}

static if (callsForeign)
@system unittest {
	// The void call path, which hands libffi a null return slot; `mizuTestDiscard`'s counter is the only evidence it ran.
	static import mizu.ffi;

	static immutable char[18] symbol = "mizuTestDiscard\0\0\0";

	immutable before = mizuTestDiscardCalls;

	mizu.Opcode[9] program = [
		mizu.Opcode(&mizu.ffi.pushTypeVoid),
		mizu.Opcode(&mizu.ffi.pushTypePointer),
		mizu.Opcode(&mizu.ffi.createInterface, 201),
		mizu.Opcode(&mizu.loadImmediate, 203).setHostPointerLowerImmediate(symbol.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, 203).setHostPointerUpperImmediate(symbol.ptr),
		mizu.Opcode(&mizu.ffi.loadLibraryFunction, 202, 0, 203),
		// a0 is still zero, and the callee ignores it anyway.
		mizu.Opcode(&mizu.ffi.call, 0, 202, 201),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, 201, 0),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	assert(mizu.startFromEnvironment(program[], environment) is null, "the program halts without trapping");

	assert(environment.memory[202] != 0, "loadLibraryFunction found mizuTestDiscard in the host");
	assert(mizuTestDiscardCalls == before + 1, "the void call reached mizuTestDiscard");
	assert(environment.memory[201] == 0, "freeInterface cleared it");
}

@system unittest {
	// Bitwise, shift and signed comparisons; `loadImmediate` zero extends, so negative values add an all-ones upper half.
	static immutable mizu.Opcode[16] program = [
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0b1100),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(0b1010),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(2),
		// t3 = -16
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(3)).setImmediate(0xFFFFFFF0),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(3)).setImmediate(0xFFFFFFFF),

		mizu.Opcode(&mizu.bitwiseAnd, mizu.Registers.t(4), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.bitwiseOr, mizu.Registers.t(5), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.bitwiseXor, mizu.Registers.t(6), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.shiftLeft, mizu.Registers.t(7), mizu.Registers.t(0), mizu.Registers.t(2)),
		mizu.Opcode(&mizu.shiftRightLogical, mizu.Registers.t(8), mizu.Registers.t(0), mizu.Registers.t(2)),
		// Arithmetic shift keeps the sign; logical shift would not.
		mizu.Opcode(&mizu.shiftRightArithmetic, mizu.Registers.t(9), mizu.Registers.t(3), mizu.Registers.t(2)),
		mizu.Opcode(&mizu.shiftRightLogical, mizu.Registers.t(10), mizu.Registers.t(3), mizu.Registers.t(2)),

		mizu.Opcode(&mizu.setIfNotEqual, mizu.Registers.t(11), mizu.Registers.t(0), mizu.Registers.t(1)),
		// Unsigned, -16 is huge; signed, it is less than 12.
		mizu.Opcode(&mizu.setIfLessSigned, mizu.Registers.t(12), mizu.Registers.t(3), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.setIfGreaterEqualSigned, mizu.Registers.t(13), mizu.Registers.t(0), mizu.Registers.t(3)),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);

	assert(environment.memory[mizu.Registers.t(4)] == 0b1000, "bitwiseAnd of 0b1100 and 0b1010");
	assert(environment.memory[mizu.Registers.t(5)] == 0b1110, "bitwiseOr of 0b1100 and 0b1010");
	assert(environment.memory[mizu.Registers.t(6)] == 0b0110, "bitwiseXor of 0b1100 and 0b1010");
	assert(environment.memory[mizu.Registers.t(7)] == 0b110000, "shiftLeft of 0b1100 by 2");
	assert(environment.memory[mizu.Registers.t(8)] == 0b11, "shiftRightLogical of 0b1100 by 2");
	assert(*cast(long*)&environment.memory[mizu.Registers.t(9)] == -4, "shiftRightArithmetic keeps the sign");
	assert(environment.memory[mizu.Registers.t(10)] == 0x3FFFFFFF_FFFFFFFC, "shiftRightLogical fills with zeros");
	assert(environment.memory[mizu.Registers.t(11)] == 1, "setIfNotEqual on 0b1100 and 0b1010");
	assert(environment.memory[mizu.Registers.t(12)] == 1, "setIfLessSigned sees -16 below 12");
	assert(environment.memory[mizu.Registers.t(13)] == 1, "setIfGreaterEqualSigned sees 12 above -16");
	// The unsigned comparison of the same pair goes the other way.
	assert(environment.memory[mizu.Registers.t(3)] > environment.memory[mizu.Registers.t(0)], "unsigned, -16 is above 12");
}

@system unittest {
	// The width conversions; the narrow ones overwrite only the bottom of their destination, so each starts all ones to show what survives.
	static immutable mizu.Opcode[15] program = [
		// t0 = 0xCAFEBABE_DEADBEEF
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0xDEADBEEF),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(0)).setImmediate(0xCAFEBABE),
		// t1..t4 = all ones
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(0xFFFFFFFF),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(1)).setImmediate(0xFFFFFFFF),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(0xFFFFFFFF),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(2)).setImmediate(0xFFFFFFFF),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(3)).setImmediate(0xFFFFFFFF),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(3)).setImmediate(0xFFFFFFFF),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(4)).setImmediate(0xFFFFFFFF),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(4)).setImmediate(0xFFFFFFFF),

		mizu.Opcode(&mizu.convertToU64, mizu.Registers.t(1), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.convertToU32, mizu.Registers.t(2), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.convertToU16, mizu.Registers.t(3), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.convertToU8, mizu.Registers.t(4), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);

	assert(environment.memory[mizu.Registers.t(1)] == 0xCAFEBABE_DEADBEEF, "convertToU64 copies every bit");
	assert(environment.memory[mizu.Registers.t(2)] == 0xFFFFFFFF_DEADBEEF, "convertToU32 keeps the destination's upper half");
	assert(environment.memory[mizu.Registers.t(3)] == 0xFFFFFFFF_FFFFBEEF, "convertToU16 keeps the destination's upper six bytes");
	assert(environment.memory[mizu.Registers.t(4)] == 0xFFFFFFFF_FFFFFFEF, "convertToU8 keeps the destination's upper seven bytes");
}

@system unittest {
	// The 32, 16 and 8 bit stack moves: each store writes the bottom of `t0` and each load reads it straight back.
	static immutable mizu.Opcode[12] program = [
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0x12345678),
		mizu.Opcode(&mizu.stackPushImmediate).setImmediate(8),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(9)).setImmediate(0), // the offset

		mizu.Opcode(&mizu.stackStoreU32, mizu.Registers.t(1), mizu.Registers.t(0), mizu.Registers.t(9)),
		mizu.Opcode(&mizu.stackLoadU32, mizu.Registers.t(2), mizu.Registers.t(9)),
		mizu.Opcode(&mizu.stackStoreU16, mizu.Registers.t(3), mizu.Registers.t(0), mizu.Registers.t(9)),
		mizu.Opcode(&mizu.stackLoadU16, mizu.Registers.t(4), mizu.Registers.t(9)),
		mizu.Opcode(&mizu.stackStoreU8, mizu.Registers.t(5), mizu.Registers.t(0), mizu.Registers.t(9)),
		mizu.Opcode(&mizu.stackLoadU8, mizu.Registers.t(6), mizu.Registers.t(9)),

		mizu.Opcode(&mizu.stackPopImmediate).setImmediate(8),
		mizu.Opcode(&mizu.halt),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);

	assert(environment.memory[mizu.Registers.t(1)] == 0x12345678, "stackStoreU32 returns its value");
	assert(environment.memory[mizu.Registers.t(2)] == 0x12345678, "stackLoadU32 reads it back");
	assert(environment.memory[mizu.Registers.t(3)] == 0x5678, "stackStoreU16 returns its value");
	assert(environment.memory[mizu.Registers.t(4)] == 0x5678, "stackLoadU16 reads it back");
	assert(environment.memory[mizu.Registers.t(5)] == 0x78, "stackStoreU8 returns its value");
	assert(environment.memory[mizu.Registers.t(6)] == 0x78, "stackLoadU8 reads it back");
}

@system unittest {
	// The three unconditional/conditional relative jumps.
	// `t0` stays zero because every instruction that would change it is jumped over.
	static immutable mizu.Opcode[19] program = [
		/*  0 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0),
		/*  1 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(3),
		/*  2 */ mizu.Opcode(&mizu.jumpRelative, mizu.Registers.t(2), mizu.Registers.t(1)), // -> 5
		/*  3 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(111),
		/*  4 */ mizu.Opcode(&mizu.halt),
		/*  5 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(3)).setImmediate(1),
		/*  6 */ mizu.Opcode(&mizu.jumpRelativeImmediate, mizu.Registers.t(4)).setImmediateSigned(3), // -> 9
		/*  7 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(222),
		/*  8 */ mizu.Opcode(&mizu.halt),
		/*  9 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(5)).setImmediate(1), // condition: true
		/* 10 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(6)).setImmediate(3), // distance
		/* 11 */ mizu.Opcode(&mizu.branchRelative, mizu.Registers.t(7), mizu.Registers.t(5), mizu.Registers.t(6)), // -> 14
		/* 12 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(333),
		/* 13 */ mizu.Opcode(&mizu.halt),
		/* 14 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(8)).setImmediate(1),
		// A false condition falls through instead of branching.
		/* 15 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(9)).setImmediate(0),
		/* 16 */ mizu.Opcode(&mizu.branchRelative, mizu.Registers.t(10), mizu.Registers.t(9), mizu.Registers.t(6)),
		/* 17 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(11)).setImmediate(1),
		/* 18 */ mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);

	assert(environment.memory[mizu.Registers.t(0)] == 0, "every skipped store really was skipped");
	assert(environment.memory[mizu.Registers.t(3)] == 1, "jumpRelativeImmediate landed");
	assert(environment.memory[mizu.Registers.t(8)] == 1, "the taken branch landed");
	assert(environment.memory[mizu.Registers.t(11)] == 1, "the untaken branch fell through");
	// Each jump leaves the address it would otherwise have continued at.
	assert(environment.memory[mizu.Registers.t(2)] == cast(ulong)&program[3], "jumpRelative leaves the address after it");
	assert(environment.memory[mizu.Registers.t(4)] == cast(ulong)&program[7], "jumpRelativeImmediate leaves the address after it");
	assert(environment.memory[mizu.Registers.t(7)] == cast(ulong)&program[12], "the taken branch leaves the address after it");
	assert(environment.memory[mizu.Registers.t(10)] == cast(ulong)&program[17], "the untaken branch leaves the address after it");
}

@system unittest {
	// Register push and pop, plus `offsetOfStackBottom`, whose offset makes `stackLoadU64` read where `pointerToStackBottom` points.
	static immutable mizu.Opcode[10] program = [
		/* 0 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(24),
		/* 1 */ mizu.Opcode(&mizu.stackPush, 0, mizu.Registers.t(0)),      // stackPointer = bottom - 24
		/* 2 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(0xAAAA),
		/* 3 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(8),
		/* 4 */ mizu.Opcode(&mizu.stackStoreU64, 0, mizu.Registers.t(1), mizu.Registers.t(2)), // at bottom - 16
		/* 5 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(3)).setImmediate(16),
		/* 6 */ mizu.Opcode(&mizu.offsetOfStackBottom, mizu.Registers.t(4), mizu.Registers.t(3)),
		/* 7 */ mizu.Opcode(&mizu.stackLoadU64, mizu.Registers.t(5), mizu.Registers.t(4)),
		/* 8 */ mizu.Opcode(&mizu.stackPop, 0, mizu.Registers.t(0)),
		/* 9 */ mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);

	assert(environment.memory[mizu.Registers.t(4)] == 8, "offsetOfStackBottom converts a bottom offset to a stack pointer offset");
	assert(environment.memory[mizu.Registers.t(5)] == 0xAAAA, "the stored value loads back through that offset");
}

@system unittest {
	// `findLabel` searches forward first and only then backward, so a label that is behind the search is found by the second pass.
	static immutable mizu.Opcode[4] program = [
		/* 0 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(1),
		/* 1 */ mizu.Opcode(&mizu.label).setImmediate(mizu.labelToImmediate("bak")),
		/* 2 */ mizu.Opcode(&mizu.findLabel, mizu.Registers.t(1)).setImmediate(mizu.labelToImmediate("bak")),
		/* 3 */ mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);
	assert(environment.memory[mizu.Registers.t(1)] == cast(ulong)&program[1], "findLabel found the label behind it");
}

@system unittest {
	// A label that is nowhere leaves the register at zero.
	static immutable mizu.Opcode[2] missing = [
		mizu.Opcode(&mizu.findLabel, mizu.Registers.t(1)).setImmediate(mizu.labelToImmediate("nope")),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack none;
	run(missing[], none);
	assert(none.memory[mizu.Registers.t(1)] == 0, "a missing label leaves zero");
}

@system unittest {
	// The backward search must examine the program's first instruction, where a loop's top label naturally sits, not stop before it.
	static immutable mizu.Opcode[4] program = [
		/* 0 */ mizu.Opcode(&mizu.label).setImmediate(mizu.labelToImmediate("top")),
		/* 1 */ mizu.Opcode(&mizu.findLabel, mizu.Registers.t(0)).setImmediate(mizu.labelToImmediate("top")),
		/* 2 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(7),
		/* 3 */ mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);
	assert(environment.memory[mizu.Registers.t(0)] == cast(ulong)&program[0], "findLabel examines the program's first instruction");
	assert(environment.memory[mizu.Registers.t(1)] == 7, "the program continued after findLabel");
}

@system unittest {
	// The debug instructions print to stdout and report how many characters they wrote, so a non-zero result means the register really was printed.
	static immutable mizu.Opcode[4] program = [
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(42),
		mizu.Opcode(&mizu.debugPrint, mizu.Registers.t(1), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.debugPrintBinary, mizu.Registers.t(2), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);

	assert(environment.memory[mizu.Registers.t(1)] > 0, "debugPrint wrote some characters");
	assert(environment.memory[mizu.Registers.t(2)] > 0, "debugPrintBinary wrote some characters");
}

@system unittest {
	// The `f32` arithmetic, conversions and comparisons.
	static immutable mizu.Opcode[22] program = [
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediateF32(7.5f),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediateF32(2.5f),

		mizu.Opcode(&mizu.addF32, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),      // 10.0
		mizu.Opcode(&mizu.subtractF32, mizu.Registers.t(3), mizu.Registers.t(0), mizu.Registers.t(1)), // 5.0
		mizu.Opcode(&mizu.multiplyF32, mizu.Registers.t(4), mizu.Registers.t(0), mizu.Registers.t(1)), // 18.75
		mizu.Opcode(&mizu.maxF32, mizu.Registers.t(5), mizu.Registers.t(1), mizu.Registers.t(0)),      // 7.5
		mizu.Opcode(&mizu.minF32, mizu.Registers.t(6), mizu.Registers.t(1), mizu.Registers.t(0)),      // 2.5

		mizu.Opcode(&mizu.setIfEqualF32, mizu.Registers.t(7), mizu.Registers.t(0), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.setIfNotEqualF32, mizu.Registers.t(8), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.setIfLessF32, mizu.Registers.t(9), mizu.Registers.t(1), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.setIfGreaterEqualF32, mizu.Registers.t(10), mizu.Registers.t(0), mizu.Registers.t(1)),
		// ... and the same comparisons the other way, so both answers are seen.
		mizu.Opcode(&mizu.setIfEqualF32, mizu.Registers.t(11), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.setIfNotEqualF32, mizu.Registers.t(12), mizu.Registers.t(0), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.setIfLessF32, mizu.Registers.t(13), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.setIfGreaterEqualF32, mizu.Registers.t(14), mizu.Registers.t(1), mizu.Registers.t(0)),

		// Integer <-> f32, unsigned and signed.
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(15)).setImmediate(9),
		mizu.Opcode(&mizu.convertToF32, mizu.Registers.t(16), mizu.Registers.t(15)),               // 9.0f
		mizu.Opcode(&mizu.convertFromF32, mizu.Registers.t(17), mizu.Registers.t(0)),              // 7
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(18)).setImmediateF32(-3.75f),
		mizu.Opcode(&mizu.convertSignedFromF32, mizu.Registers.t(19), mizu.Registers.t(18)),       // -3
		mizu.Opcode(&mizu.convertSignedToF32, mizu.Registers.t(18), mizu.Registers.t(19)),         // -3.0f
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);

	static float f32(ref mizu.RegistersAndStack state, mizu.Register register) @trusted {
		return *cast(float*)&state.memory[register];
	}

	assert(f32(environment, mizu.Registers.t(2)) == 10.0f, "addF32 of 7.5 and 2.5");
	assert(f32(environment, mizu.Registers.t(3)) == 5.0f, "subtractF32 of 7.5 and 2.5");
	assert(f32(environment, mizu.Registers.t(4)) == 18.75f, "multiplyF32 of 7.5 and 2.5");
	assert(f32(environment, mizu.Registers.t(5)) == 7.5f, "maxF32 of 2.5 and 7.5");
	assert(f32(environment, mizu.Registers.t(6)) == 2.5f, "minF32 of 2.5 and 7.5");

	assert(environment.memory[mizu.Registers.t(7)] == 1, "setIfEqualF32 on equal values");
	assert(environment.memory[mizu.Registers.t(8)] == 1, "setIfNotEqualF32 on different values");
	assert(environment.memory[mizu.Registers.t(9)] == 1, "setIfLessF32 on a smaller value");
	assert(environment.memory[mizu.Registers.t(10)] == 1, "setIfGreaterEqualF32 on a larger value");
	assert(environment.memory[mizu.Registers.t(11)] == 0, "setIfEqualF32 on different values");
	assert(environment.memory[mizu.Registers.t(12)] == 0, "setIfNotEqualF32 on equal values");
	assert(environment.memory[mizu.Registers.t(13)] == 0, "setIfLessF32 on a larger value");
	assert(environment.memory[mizu.Registers.t(14)] == 0, "setIfGreaterEqualF32 on a smaller value");

	assert(f32(environment, mizu.Registers.t(16)) == 9.0f, "convertToF32 of 9");
	assert(environment.memory[mizu.Registers.t(17)] == 7, "convertFromF32 truncates 7.5");
	assert(*cast(long*)&environment.memory[mizu.Registers.t(19)] == -3, "convertSignedFromF32 truncates -3.75 toward zero");
	assert(f32(environment, mizu.Registers.t(18)) == -3.0f, "convertSignedToF32 of -3");
}

@system unittest {
	// The `f64` instructions, each constant loaded in two halves, with results in argument registers since there are only 20 temporaries.
	static immutable mizu.Opcode[33] program = [
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setLowerImmediateF64(7.5),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(0)).setUpperImmediateF64(7.5),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setLowerImmediateF64(2.5),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(1)).setUpperImmediateF64(2.5),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setLowerImmediateF64(0.0),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(2)).setUpperImmediateF64(0.0),

		mizu.Opcode(&mizu.addF64, mizu.Registers.a(0), mizu.Registers.t(0), mizu.Registers.t(1)),      // 10.0
		mizu.Opcode(&mizu.subtractF64, mizu.Registers.a(1), mizu.Registers.t(0), mizu.Registers.t(1)), // 5.0
		mizu.Opcode(&mizu.maxF64, mizu.Registers.a(2), mizu.Registers.t(1), mizu.Registers.t(0)),      // 7.5
		mizu.Opcode(&mizu.minF64, mizu.Registers.a(3), mizu.Registers.t(1), mizu.Registers.t(0)),      // 2.5
		mizu.Opcode(&mizu.squareRootF64, mizu.Registers.a(4), mizu.Registers.a(1)),                // sqrt(5)

		mizu.Opcode(&mizu.setIfEqualF64, mizu.Registers.a(5), mizu.Registers.t(0), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.setIfNotEqualF64, mizu.Registers.a(6), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.setIfLessF64, mizu.Registers.a(7), mizu.Registers.t(1), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.setIfGreaterEqualF64, mizu.Registers.a(8), mizu.Registers.t(0), mizu.Registers.t(1)),
		// ... and the same comparisons the other way, so both answers are seen.
		mizu.Opcode(&mizu.setIfEqualF64, mizu.Registers.a(9), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.setIfNotEqualF64, mizu.Registers.a(10), mizu.Registers.t(0), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.setIfLessF64, mizu.Registers.a(11), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.setIfGreaterEqualF64, mizu.Registers.a(12), mizu.Registers.t(1), mizu.Registers.t(0)),

		// nan and infinity, built the same way the f32 test builds them.
		mizu.Opcode(&mizu.divideF64, mizu.Registers.a(13), mizu.Registers.t(2), mizu.Registers.t(2)),  // nan
		mizu.Opcode(&mizu.divideF64, mizu.Registers.a(14), mizu.Registers.t(0), mizu.Registers.t(2)),  // +inf
		mizu.Opcode(&mizu.setIfNanF64, mizu.Registers.a(15), mizu.Registers.a(13)),
		mizu.Opcode(&mizu.setIfInfiniteF64, mizu.Registers.a(16), mizu.Registers.a(14)),
		mizu.Opcode(&mizu.setIfNanF64, mizu.Registers.a(17), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.setIfInfiniteF64, mizu.Registers.a(18), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.subtractF64, mizu.Registers.a(19), mizu.Registers.t(2), mizu.Registers.t(0)), // -7.5
		mizu.Opcode(&mizu.setIfNegativeF64, mizu.Registers.a(20), mizu.Registers.a(19)),
		mizu.Opcode(&mizu.setIfPositiveF64, mizu.Registers.a(21), mizu.Registers.t(0)),

		// The two widths convert into each other, and signed integers convert in.
		mizu.Opcode(&mizu.convertF64ToF32, mizu.Registers.a(22), mizu.Registers.t(0)),            // 7.5f
		mizu.Opcode(&mizu.convertF32ToF64, mizu.Registers.a(23), mizu.Registers.a(22)),           // 7.5
		mizu.Opcode(&mizu.convertSignedFromF64, mizu.Registers.a(24), mizu.Registers.a(19)),      // -7
		mizu.Opcode(&mizu.convertSignedToF64, mizu.Registers.a(25), mizu.Registers.a(24)),        // -7.0
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);

	static double f64(ref mizu.RegistersAndStack state, mizu.Register register) @trusted {
		return *cast(double*)&state.memory[register];
	}

	assert(f64(environment, mizu.Registers.a(0)) == 10.0, "addF64 of 7.5 and 2.5");
	assert(f64(environment, mizu.Registers.a(1)) == 5.0, "subtractF64 of 7.5 and 2.5");
	assert(f64(environment, mizu.Registers.a(2)) == 7.5, "maxF64 of 2.5 and 7.5");
	assert(f64(environment, mizu.Registers.a(3)) == 2.5, "minF64 of 2.5 and 7.5");
	immutable root = f64(environment, mizu.Registers.a(4));
	assert(root * root - 5.0 < 1e-12, "squareRootF64(5) squared is not above 5");
	assert(5.0 - root * root < 1e-12, "squareRootF64(5) squared is not below 5");

	assert(environment.memory[mizu.Registers.a(5)] == 1, "setIfEqualF64 on equal values");
	assert(environment.memory[mizu.Registers.a(6)] == 1, "setIfNotEqualF64 on different values");
	assert(environment.memory[mizu.Registers.a(7)] == 1, "setIfLessF64 on a smaller value");
	assert(environment.memory[mizu.Registers.a(8)] == 1, "setIfGreaterEqualF64 on a larger value");
	assert(environment.memory[mizu.Registers.a(9)] == 0, "setIfEqualF64 on different values");
	assert(environment.memory[mizu.Registers.a(10)] == 0, "setIfNotEqualF64 on equal values");
	assert(environment.memory[mizu.Registers.a(11)] == 0, "setIfLessF64 on a larger value");
	assert(environment.memory[mizu.Registers.a(12)] == 0, "setIfGreaterEqualF64 on a smaller value");

	assert(environment.memory[mizu.Registers.a(15)] == 1, "setIfNanF64 sees 0/0 as nan");
	assert(environment.memory[mizu.Registers.a(16)] == 1, "setIfInfiniteF64 sees 7.5/0 as infinite");
	assert(environment.memory[mizu.Registers.a(17)] == 0, "setIfNanF64 sees 7.5 as a number");
	assert(environment.memory[mizu.Registers.a(18)] == 0, "setIfInfiniteF64 sees 7.5 as finite");
	assert(environment.memory[mizu.Registers.a(20)] == 1, "setIfNegativeF64 sees -7.5 as negative");
	assert(environment.memory[mizu.Registers.a(21)] == 1, "setIfPositiveF64 sees 7.5 as positive");

	assert(*cast(float*)&environment.memory[mizu.Registers.a(22)] == 7.5f, "convertF64ToF32 of 7.5");
	assert(f64(environment, mizu.Registers.a(23)) == 7.5, "convertF32ToF64 of 7.5");
	assert(*cast(long*)&environment.memory[mizu.Registers.a(24)] == -7, "convertSignedFromF64 truncates -7.5 toward zero");
	assert(f64(environment, mizu.Registers.a(25)) == -7.0, "convertSignedToF64 of -7");
}

@system unittest {
	// The rest of the unsafe instructions: the fat pointer allocator, the immediate forms of copy/set, and a pointer to the bottom of the stack.
	static immutable mizu.Opcode[24] program = [
		/*  0 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(8),  // element size
		/*  1 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(4),  // element count
		/*  2 */ mizu.Opcode(&mizu.allocateFatPointer, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
		/*  3 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(3)).setImmediate(0xFF),
		/*  4 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(4)).setImmediate(32),
		/*  5 */ mizu.Opcode(&mizu.setMemory, mizu.Registers.t(2), mizu.Registers.t(3), mizu.Registers.t(4)),
		// Read the first 8 bytes back into t6, through a pointer to t6 itself.
		/*  6 */ mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(5), mizu.Registers.t(6)),
		/*  7 */ mizu.Opcode(&mizu.copyMemoryImmediate, mizu.Registers.t(5), mizu.Registers.t(2), 8),
		// Then blank those same bytes with the immediate form and re-read.
		/*  8 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(7)).setImmediate(0),
		/*  9 */ mizu.Opcode(&mizu.setMemoryImmediate, mizu.Registers.t(2), mizu.Registers.t(7), 8),
		/* 10 */ mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(8), mizu.Registers.t(9)),
		/* 11 */ mizu.Opcode(&mizu.copyMemoryImmediate, mizu.Registers.t(8), mizu.Registers.t(2), 8),
		/* 12 */ mizu.Opcode(&mizu.freeFatPointer, 0, mizu.Registers.t(2), 0),

		// pointerToStackBottom addresses the same byte stackStoreU64 wrote.
		/* 13 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(10)).setImmediate(16),
		/* 14 */ mizu.Opcode(&mizu.stackPush, 0, mizu.Registers.t(10)),   // stackPointer = bottom - 16
		/* 15 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(11)).setImmediate(0xBEEF),
		/* 16 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(12)).setImmediate(8),
		/* 17 */ mizu.Opcode(&mizu.stackStoreU64, 0, mizu.Registers.t(11), mizu.Registers.t(12)), // bottom - 8
		/* 18 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(13)).setImmediate(8),
		/* 19 */ mizu.Opcode(&mizu.pointerToStackBottom, mizu.Registers.t(14), mizu.Registers.t(13)),
		/* 20 */ mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(15), mizu.Registers.t(16)),
		/* 21 */ mizu.Opcode(&mizu.copyMemory, mizu.Registers.t(15), mizu.Registers.t(14), mizu.Registers.t(0)),
		/* 22 */ mizu.Opcode(&mizu.stackPop, 0, mizu.Registers.t(10)),
		/* 23 */ mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);

	assert(environment.memory[mizu.Registers.t(6)] == ulong.max, "setMemory filled the fat pointer's bytes");
	assert(environment.memory[mizu.Registers.t(9)] == 0, "setMemoryImmediate blanked those bytes");
	assert(environment.memory[mizu.Registers.t(2)] == 0, "freeFatPointer cleared the handle");
	assert(environment.memory[mizu.Registers.t(16)] == 0xBEEF, "pointerToStackBottom addresses the bytes stackStoreU64 wrote");
}

@system unittest {
	// A size whose bytes overflow 64 bits, or a 32 bit host's address space, fails rather than allocating a truncated block.
	static immutable mizu.Opcode[3] huge = [
		mizu.Opcode(&mizu.allocateFatPointer, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.allocate, mizu.Registers.t(3), mizu.Registers.t(4)),
		mizu.Opcode(&mizu.halt),
	];
	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, huge[]);
	environment.memory[mizu.Registers.t(0)] = 1UL << 32;
	environment.memory[mizu.Registers.t(1)] = 1UL << 32;
	environment.memory[mizu.Registers.t(4)] = size_t.sizeof < ulong.sizeof ? (1UL << 32) + 8 : 0;
	assert(mizu.startFromEnvironment(huge[], environment) is null, "the oversized allocations halt without trapping");
	assert(environment.memory[mizu.Registers.t(2)] == 0, "allocateFatPointer refuses a size that overflows");
	static if (size_t.sizeof < ulong.sizeof) assert(environment.memory[mizu.Registers.t(3)] == 0, "allocate refuses a size the host cannot address");
	else {
		static import fp.pointer;
		cast(void) fp.pointer.allocator(cast(void*) environment.memory[mizu.Registers.t(3)], 0);
	}
}

@system unittest {
	// The two relative `fork` instructions, each starting a worker that reports back down a shared channel.
	static immutable mizu.Opcode[17] program = [
		/*  0 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(2),
		/*  1 */ mizu.Opcode(&mizu.channelCreate, 220, mizu.Registers.t(0)),
		/*  2 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(8),
		/*  3 */ mizu.Opcode(&mizu.forkRelative, 221, mizu.Registers.t(1)),                 // -> 11
		/*  4 */ mizu.Opcode(&mizu.forkRelativeImmediate, 222).setImmediateSigned(10), // -> 14
		/*  5 */ mizu.Opcode(&mizu.channelReceive, 223, 220),
		/*  6 */ mizu.Opcode(&mizu.channelReceive, 224, 220),
		/*  7 */ mizu.Opcode(&mizu.joinThread, 0, 221, 0),
		/*  8 */ mizu.Opcode(&mizu.joinThread, 0, 222, 0),
		/*  9 */ mizu.Opcode(&mizu.channelClose, 0, 220, 0),
		/* 10 */ mizu.Opcode(&mizu.halt),

		// worker A
		/* 11 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(11),
		/* 12 */ mizu.Opcode(&mizu.channelSend, 0, 220, mizu.Registers.t(2)),
		/* 13 */ mizu.Opcode(&mizu.halt),
		// worker B
		/* 14 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(3)).setImmediate(22),
		/* 15 */ mizu.Opcode(&mizu.channelSend, 0, 220, mizu.Registers.t(3)),
		/* 16 */ mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);

	// The two workers race, so only the pair of values is determined.
	immutable first = environment.memory[223];
	immutable second = environment.memory[224];
	assert(first + second == 11 + 22, "both workers' values arrived");
	assert(first * second == 11 * 22, "each worker's value arrived once");
	assert(environment.memory[221] == 0, "joinThread cleared the first handle");
	assert(environment.memory[222] == 0, "joinThread cleared the second handle");
	assert(environment.memory[220] == 0, "channelClose cleared the channel");
}

@system unittest {
	// The blocking (rather than "try") mutex locks.
	// Nothing else holds this mutex, so each lock is taken immediately.
	static immutable mizu.Opcode[7] program = [
		mizu.Opcode(&mizu.mutexCreate, mizu.Registers.t(0)),
		mizu.Opcode(&mizu.mutexWriteLock, 0, mizu.Registers.t(0)),
		mizu.Opcode(&mizu.mutexWriteUnlock, 0, mizu.Registers.t(0)),
		mizu.Opcode(&mizu.mutexReadLock, 0, mizu.Registers.t(0)),
		mizu.Opcode(&mizu.mutexReadUnlock, 0, mizu.Registers.t(0)),
		mizu.Opcode(&mizu.mutexFree, 0, mizu.Registers.t(0), 0),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);
	assert(environment.memory[mizu.Registers.t(0)] == 0, "mutexFree cleared the handle");
}

@system unittest {
	// Every remaining `pushType*`, emptied again with `clearTypeStack` so the stack is left the way the other FFI tests expect to find it.
	static import mizu.ffi;

	static immutable mizu.Opcode[9] program = [
		mizu.Opcode(&mizu.ffi.pushTypeU32),
		mizu.Opcode(&mizu.ffi.pushTypeI64),
		mizu.Opcode(&mizu.ffi.pushTypeU64),
		mizu.Opcode(&mizu.ffi.pushTypeF32),
		mizu.Opcode(&mizu.ffi.pushTypeF64),
		mizu.Opcode(&mizu.ffi.pushTypeVoid),
		mizu.Opcode(&mizu.ffi.pushTypePointer),
		mizu.Opcode(&mizu.ffi.clearTypeStack),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);
}

static if (callsForeign)
@system unittest {
	// A foreign call taking and returning `int32_t`: mizuTestNegate(-5).
	static import mizu.ffi;

	static immutable char[16] symbol = "mizuTestNegate\0\0";

	mizu.Opcode[10] program = [
		mizu.Opcode(&mizu.ffi.pushTypeI32), // return type
		mizu.Opcode(&mizu.ffi.pushTypeI32), // argument type
		mizu.Opcode(&mizu.ffi.createInterface, 201),
		mizu.Opcode(&mizu.loadImmediate, 203).setHostPointerLowerImmediate(symbol.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, 203).setHostPointerUpperImmediate(symbol.ptr),
		mizu.Opcode(&mizu.ffi.loadLibraryFunction, 202, 0, 203),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediate(0xFFFFFFFB), // -5 as i32
		mizu.Opcode(&mizu.ffi.callWithReturn, mizu.Registers.t(0), 202, 201),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, 201, 0),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	assert(mizu.startFromEnvironment(program[], environment) is null, "the program halts without trapping");

	assert(environment.memory[202] != 0, "loadLibraryFunction found mizuTestNegate in the host");
	assert(cast(int) environment.memory[mizu.Registers.t(0)] == 5, "mizuTestNegate(-5) returned 5");
	assert(environment.memory[201] == 0, "freeInterface cleared it");
}

static if (hasFFIBackend)
@system unittest {
	// Every type, as an argument and as a result, through function pointers placed in 210-215 and arguments staged in 220-232.
	static import mizu.ffi;

	// a(i) = staged register `from`.
	static mizu.Opcode argument(size_t index, mizu.Register from) { return mizu.Opcode(&mizu.add, mizu.Registers.a(index), from, mizu.Registers.zero); }

	static immutable mizu.Opcode[] program = [
		// t0 = mizuTestMixed(7, -2^40, 1.5f, -2.25)
		mizu.Opcode(&mizu.ffi.pushTypeI32), mizu.Opcode(&mizu.ffi.pushTypeU32), mizu.Opcode(&mizu.ffi.pushTypeI64), mizu.Opcode(&mizu.ffi.pushTypeF32), mizu.Opcode(&mizu.ffi.pushTypeF64),
		mizu.Opcode(&mizu.ffi.createInterface, 201),
		argument(0, 220), argument(1, 221), argument(2, 222), argument(3, 223),
		mizu.Opcode(&mizu.ffi.callWithReturn, mizu.Registers.t(0), 210, 201),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, 201, 0),
		// t1 = mizuTestUnsigned(5)
		mizu.Opcode(&mizu.ffi.pushTypeU32), mizu.Opcode(&mizu.ffi.pushTypeI32),
		mizu.Opcode(&mizu.ffi.createInterface, 201),
		argument(0, 224),
		mizu.Opcode(&mizu.ffi.callWithReturn, mizu.Registers.t(1), 211, 201),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, 201, 0),
		// t2 = mizuTestWide(2^40, 3)
		mizu.Opcode(&mizu.ffi.pushTypeU64), mizu.Opcode(&mizu.ffi.pushTypeU64), mizu.Opcode(&mizu.ffi.pushTypeU32),
		mizu.Opcode(&mizu.ffi.createInterface, 201),
		argument(0, 225), argument(1, 226),
		mizu.Opcode(&mizu.ffi.callWithReturn, mizu.Registers.t(2), 212, 201),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, 201, 0),
		// t3 = mizuTestHalf(5.0)
		mizu.Opcode(&mizu.ffi.pushTypeF32), mizu.Opcode(&mizu.ffi.pushTypeF64),
		mizu.Opcode(&mizu.ffi.createInterface, 201),
		argument(0, 227),
		mizu.Opcode(&mizu.ffi.callWithReturn, mizu.Registers.t(3), 213, 201),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, 201, 0),
		// t4 = mizuTestSum(1.5f, 2.5f, 0.25)
		mizu.Opcode(&mizu.ffi.pushTypeF64), mizu.Opcode(&mizu.ffi.pushTypeF32), mizu.Opcode(&mizu.ffi.pushTypeF32), mizu.Opcode(&mizu.ffi.pushTypeF64),
		mizu.Opcode(&mizu.ffi.createInterface, 201),
		argument(0, 228), argument(1, 229), argument(2, 230),
		mizu.Opcode(&mizu.ffi.callWithReturn, mizu.Registers.t(4), 214, 201),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, 201, 0),
		// t5 = mizuTestOffset(&buffer, 3)
		mizu.Opcode(&mizu.ffi.pushTypePointer), mizu.Opcode(&mizu.ffi.pushTypePointer), mizu.Opcode(&mizu.ffi.pushTypeI32),
		mizu.Opcode(&mizu.ffi.createInterface, 201),
		argument(0, 231), argument(1, 232),
		mizu.Opcode(&mizu.ffi.callWithReturn, mizu.Registers.t(5), 215, 201),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, 201, 0),
		mizu.Opcode(&mizu.halt),
	];

	static ubyte[8] buffer;
	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program);
	auto memory = environment.memory.ptr;
	memory[210] = cast(size_t) &mizuTestMixed;
	memory[211] = cast(size_t) &mizuTestUnsigned;
	memory[212] = cast(size_t) &mizuTestWide;
	memory[213] = cast(size_t) &mizuTestHalf;
	memory[214] = cast(size_t) &mizuTestSum;
	memory[215] = cast(size_t) &mizuTestOffset;
	memory[220] = 7;
	memory[221] = -(1L << 40);
	mizu.floatRegister!float(memory, 222) = 1.5f;
	mizu.floatRegister!double(memory, 223) = -2.25;
	memory[224] = 5;
	memory[225] = 1UL << 40;
	memory[226] = 3;
	mizu.floatRegister!double(memory, 227) = 5.0;
	mizu.floatRegister!float(memory, 228) = 1.5f;
	mizu.floatRegister!float(memory, 229) = 2.5f;
	mizu.floatRegister!double(memory, 230) = 0.25;
	memory[231] = cast(size_t) buffer.ptr;
	memory[232] = 3;
	assert(mizu.startFromEnvironment(program, environment) is null, "the program halts without trapping");

	assert(memory[mizu.Registers.t(0)] == cast(ulong) -42L, "i32 results are sign extended");
	assert(memory[mizu.Registers.t(1)] == 0xFFFF_FFFB, "u32 results are zero extended");
	assert(memory[mizu.Registers.t(2)] == (1UL << 40) + 3, "u64 arguments and results pass through");
	assert(mizu.floatRegister!float(memory, mizu.Registers.t(3)) == 2.5f, "a double argument narrows to a float result");
	assert(mizu.floatRegister!double(memory, mizu.Registers.t(4)) == 4.25, "float and double arguments sum to a double");
	assert(memory[mizu.Registers.t(5)] == cast(size_t) (buffer.ptr + 3), "pointer arguments and results pass through");
	assert(memory[201] == 0, "freeInterface cleared it");
}

static if (callsForeign)
@system unittest {
	// Library loading: a name that cannot resolve, and a list of non-path names holding the C library, exercising the loader's search.
	static import mizu.ffi;
	static import mizu.ffi.instructions;

	version(Windows) {
		static immutable char[7] first = "msvcrt\0";
		static immutable char[9] second = "ucrtbase\0";
	} else {
		static immutable char[10] first = "libc.so.6\0";
		static immutable char[18] second = "libSystem.B.dylib\0";
	}
	static immutable char[32] missing = "mizu_definitely_not_a_library\0\0\0";

	mizu.Opcode[10] program = [
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setHostPointerLowerImmediate(first.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(0)).setHostPointerUpperImmediate(first.ptr),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(1)).setHostPointerLowerImmediate(second.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(1)).setHostPointerUpperImmediate(second.ptr),
		mizu.Opcode(&mizu.ffi.instructions.loadFirstFound, mizu.Registers.t(0)).setImmediate(2),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setHostPointerLowerImmediate(missing.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(1)).setHostPointerUpperImmediate(missing.ptr),
		mizu.Opcode(&mizu.ffi.loadLibrary, mizu.Registers.t(2), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.halt),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	assert(mizu.startFromEnvironment(program[], environment) is null, "the program halts without trapping");

	assert(environment.memory[mizu.Registers.t(0)] != 0, "loadFirstFound loaded one of the C runtime's names");
	assert(environment.memory[mizu.Registers.t(2)] == 0, "loadLibrary refuses a library that does not exist");

	assert(fp.io.library.close(cast(fp.io.library.Library*) environment.memory[mizu.Registers.t(0)]), "the loaded C runtime closes");
}

static if (fp.testing.catchesAborts && hasFFIBackend)
@system unittest {
	// An interface has to describe at least a return type, so building one from an empty type stack is fatal.
	static import mizu.ffi;

	static immutable mizu.Opcode[3] program = [
		mizu.Opcode(&mizu.ffi.clearTypeStack),
		mizu.Opcode(&mizu.ffi.createInterface, 201),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	assert(fp.testing.aborts({ run(program[], environment); }), "an interface with no return type aborts");
}

static if (fp.testing.catchesAborts && hasFFIBackend)
@system unittest {
	// A signature wider than the argument registers is fatal, before the function pointer (here, null) is ever used.
	static import mizu.ffi;

	enum size_t tooMany = mizu.argumentCount + 1;
	mizu.Opcode[tooMany + 5] program;
	program[0] = mizu.Opcode(&mizu.ffi.clearTypeStack);
	program[1] = mizu.Opcode(&mizu.ffi.pushTypeU64); // the return type
	foreach (i; 0 .. tooMany)
		program[2 + i] = mizu.Opcode(&mizu.ffi.pushTypeU64);
	program[2 + tooMany] = mizu.Opcode(&mizu.ffi.createInterface, 201);
	program[3 + tooMany] = mizu.Opcode(&mizu.ffi.call, 0, 0, 201);
	program[4 + tooMany] = mizu.Opcode(&mizu.halt);

	mizu.RegistersAndStack environment;
	assert(fp.testing.aborts({ run(program[], environment); }), "a signature wider than the argument registers aborts");
}

static if (fp.testing.catchesAborts && hasFFIBackend)
@system unittest {
	// A type stack that cannot grow is fatal.
	static import mizu.ffi;

	static immutable mizu.Opcode[2] push = [mizu.Opcode(&mizu.ffi.pushTypeU64), mizu.Opcode(&mizu.halt)];
	static immutable mizu.Opcode[2] clear = [mizu.Opcode(&mizu.ffi.clearTypeStack), mizu.Opcode(&mizu.halt)];
	mizu.RegistersAndStack environment;
	auto previous = fp.testing.limitAllocations(0);
	immutable aborted = fp.testing.aborts({ foreach (i; 0 .. 1 << 20) run(push[], environment); });
	fp.testing.restoreAllocator(previous);
	assert(aborted, "a type stack that cannot grow aborts");
	run(clear[], environment);
}

static if (fp.testing.catchesAborts && mizu.noHardwareThreads)
@system unittest {
	// An execution context that cannot be stored traps (aborts when errorHandler is null).
	static immutable mizu.Opcode[1] program = [mizu.Opcode(&mizu.halt)];
	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	auto previous = fp.testing.limitAllocations(0);
	immutable aborted = fp.testing.aborts({ cast(void) mizu.startFromEnvironment(program[], environment); });
	fp.testing.restoreAllocator(previous);
	assert(aborted, "an execution context that cannot be stored aborts");
}

static if (mizu.noHardwareThreads)
@system unittest {
	// Coroutine back-pressure: the worker idles, so main deterministically fills the channel, then `channelSend` and `joinThread` rewind and yield.
	enum mizu.Register data = 220, worker = 221, results = 222;
	enum mizu.Opcode nop = mizu.Opcode(&mizu.add, 0, 0, 0); // Writes x0, which stays zero.

	static immutable mizu.Opcode[27] program = [
		/*  0 */ mizu.Opcode(&mizu.findLabel, 200).setImmediate(mizu.labelToImmediate("wrk")),
		/*  1 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(1), // capacity
		/*  2 */ mizu.Opcode(&mizu.channelCreate, data, mizu.Registers.t(0)),
		/*  3 */ mizu.Opcode(&mizu.channelCreate, results, mizu.Registers.t(0)),
		/*  4 */ mizu.Opcode(&mizu.forkTo, worker, 200),
		// Three values down a one-deep channel.
		/*  5 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(11),
		/*  6 */ mizu.Opcode(&mizu.channelSend, 0, data, mizu.Registers.t(1)),
		/*  7 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(22),
		/*  8 */ mizu.Opcode(&mizu.channelSend, 0, data, mizu.Registers.t(1)),
		/*  9 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(33),
		/* 10 */ mizu.Opcode(&mizu.channelSend, 0, data, mizu.Registers.t(1)),
		// Join before reading the answer, so the join has something to wait on.
		/* 11 */ mizu.Opcode(&mizu.joinThread, 0, worker, 0),
		/* 12 */ mizu.Opcode(&mizu.channelReceive, mizu.Registers.t(2), results),
		/* 13 */ mizu.Opcode(&mizu.channelClose, 0, data, 0),
		/* 14 */ mizu.Opcode(&mizu.channelClose, 0, results, 0),
		/* 15 */ mizu.Opcode(&mizu.halt),

		// wrk: dawdle, then drain the channel and send back the total.
		/* 16 */ mizu.Opcode(&mizu.label).setImmediate(mizu.labelToImmediate("wrk")),
		/* 17 */ nop,
		/* 18 */ nop,
		/* 19 */ nop,
		/* 20 */ mizu.Opcode(&mizu.channelReceive, mizu.Registers.t(3), data),
		/* 21 */ mizu.Opcode(&mizu.channelReceive, mizu.Registers.t(4), data),
		/* 22 */ mizu.Opcode(&mizu.channelReceive, mizu.Registers.t(5), data),
		/* 23 */ mizu.Opcode(&mizu.add, mizu.Registers.t(6), mizu.Registers.t(3), mizu.Registers.t(4)),
		/* 24 */ mizu.Opcode(&mizu.add, mizu.Registers.t(6), mizu.Registers.t(6), mizu.Registers.t(5)),
		/* 25 */ mizu.Opcode(&mizu.channelSend, 0, results, mizu.Registers.t(6)),
		/* 26 */ mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);

	// Every value crossed the channel, in order, despite it never holding more than one of them at a time.
	assert(environment.memory[mizu.Registers.t(2)] == 11 + 22 + 33, "every value crossed the channel");
	assert(environment.memory[worker] == 0, "joinThread cleared the handle");
	assert(environment.memory[data] == 0, "channelClose cleared the data channel");
	assert(environment.memory[results] == 0, "channelClose cleared the results channel");
}

static if (mizu.noHardwareThreads)
@system unittest {
	// Coroutine try-locks refusing: the register is the lock, so a context sees its own mutex refuse; relocking a `pthread_rwlock` is undefined.
	static immutable mizu.Opcode[10] program = [
		/* 0 */ mizu.Opcode(&mizu.mutexCreate, mizu.Registers.t(0)),
		/* 1 */ mizu.Opcode(&mizu.mutexTryWriteLock, mizu.Registers.t(1), mizu.Registers.t(0)),
		// Write locked, so neither lock can be taken now.
		/* 2 */ mizu.Opcode(&mizu.mutexTryWriteLock, mizu.Registers.t(2), mizu.Registers.t(0)),
		/* 3 */ mizu.Opcode(&mizu.mutexTryReadLock, mizu.Registers.t(3), mizu.Registers.t(0)),
		/* 4 */ mizu.Opcode(&mizu.mutexWriteUnlock, 0, mizu.Registers.t(0)),
		// Read locked, which still excludes a writer.
		/* 5 */ mizu.Opcode(&mizu.mutexTryReadLock, mizu.Registers.t(4), mizu.Registers.t(0)),
		/* 6 */ mizu.Opcode(&mizu.mutexTryWriteLock, mizu.Registers.t(5), mizu.Registers.t(0)),
		/* 7 */ mizu.Opcode(&mizu.mutexReadUnlock, 0, mizu.Registers.t(0)),
		/* 8 */ mizu.Opcode(&mizu.mutexFree, 0, mizu.Registers.t(0), 0),
		/* 9 */ mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);

	assert(environment.memory[mizu.Registers.t(1)] == 1, "mutexTryWriteLock took the free lock");
	assert(environment.memory[mizu.Registers.t(2)] == 0, "a second writer is refused");
	assert(environment.memory[mizu.Registers.t(3)] == 0, "a reader is refused while it is write locked");
	assert(environment.memory[mizu.Registers.t(4)] == 1, "once unlocked, a reader fits");
	assert(environment.memory[mizu.Registers.t(5)] == 0, "a writer is refused while it is read locked");
	assert(environment.memory[mizu.Registers.t(0)] == 0, "mutexFree cleared the handle");
}

static if (mizu.noHardwareThreads)
@system unittest {
	// Coroutine blocking locks share the heap-allocated mutex across forked coroutines and yield until the worker unlocks it.
	enum mizu.Register lock = mizu.Registers.t(0), gate = mizu.Registers.t(1), witness = mizu.Registers.t(2), worker = 220;

	static immutable mizu.Opcode[19] handoff = [
		/*  0 */ mizu.Opcode(&mizu.findLabel, 200).setImmediate(mizu.labelToImmediate("wrk")),
		/*  1 */ mizu.Opcode(&mizu.mutexCreate, lock),
		/*  2 */ mizu.Opcode(&mizu.channelCreate, gate, mizu.Registers.zero),
		/*  3 */ mizu.Opcode(&mizu.mutexWriteLock, 0, lock),
		/*  4 */ mizu.Opcode(&mizu.forkTo, worker, 200),
		/*  5 */ mizu.Opcode(&mizu.mutexWriteLock, 0, lock),   // blocks until worker unlocks
		/*  6 */ mizu.Opcode(&mizu.channelSend, 0, gate, lock), // signal worker that main re-acquired write lock
		/*  7 */ mizu.Opcode(&mizu.mutexReadLock, 0, lock),    // blocks until worker unlocks again
		/*  8 */ mizu.Opcode(&mizu.loadImmediate, witness).setImmediate(1),
		/*  9 */ mizu.Opcode(&mizu.joinThread, 0, worker, 0),
		/* 10 */ mizu.Opcode(&mizu.mutexReadUnlock, 0, lock),
		/* 11 */ mizu.Opcode(&mizu.mutexFree, 0, lock, 0),
		/* 12 */ mizu.Opcode(&mizu.channelClose, 0, gate, 0),
		/* 13 */ mizu.Opcode(&mizu.halt),

		/* 14 */ mizu.Opcode(&mizu.label).setImmediate(mizu.labelToImmediate("wrk")),
		/* 15 */ mizu.Opcode(&mizu.mutexWriteUnlock, 0, lock),
		/* 16 */ mizu.Opcode(&mizu.channelReceive, mizu.Registers.t(3), gate),
		/* 17 */ mizu.Opcode(&mizu.mutexWriteUnlock, 0, lock),
		/* 18 */ mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(handoff[], environment);

	assert(environment.memory[witness] == 1, "both blocking coroutine locks should complete");
	assert(environment.memory[worker] == 0, "joinThread should clear worker handle");
	assert(environment.memory[lock] == 0, "mutexFree should clear lock handle");
}

// Runs atomic instruction `instruction` with `a` holding `memory` and `b` `operand`, returning `out_` and updating `memory` to `a`'s final value.
private ulong atomically(mizu.Instruction instruction, ref ulong memory, ulong operand = 0, ulong out_ = 0) @trusted {
	mizu.Opcode[2] program = [mizu.Opcode(instruction, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)), mizu.Opcode(&mizu.halt)];
	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	environment.memory[mizu.Registers.t(0)] = memory;
	environment.memory[mizu.Registers.t(1)] = operand;
	environment.memory[mizu.Registers.t(2)] = out_;
	assert(mizu.startFromEnvironment(program[], environment) is null, "the instruction halts without trapping");
	memory = environment.memory[mizu.Registers.t(0)];
	return environment.memory[mizu.Registers.t(2)];
}

@system unittest {
	// Every atomic instruction's effect on its register and what it hands back in `out_`.
	ulong memory = 5;
	assert(atomically(&mizu.atomicFence, memory) == 0, "atomicFence returns nothing");
	assert(memory == 5, "atomicFence leaves memory alone");
	assert(atomically(&mizu.atomicLoad, memory) == 5, "atomicLoad reads the value");
	assert(atomically(&mizu.atomicStore, memory, 6) == 6, "atomicStore returns the stored value");
	assert(memory == 6, "atomicStore stores the operand");
	assert(atomically(&mizu.atomicExchange, memory, 7) == 6, "atomicExchange returns the previous value");
	assert(memory == 7, "atomicExchange stores the operand");

	// A compare-exchange stores only when `out_` matches, and returns what it found either way.
	assert(atomically(&mizu.atomicCompareExchange, memory, 9, 8) == 7, "atomicCompareExchange returns what it found");
	assert(memory == 7, "atomicCompareExchange leaves memory alone when out_ does not match");
	assert(atomically(&mizu.atomicCompareExchange, memory, 9, 7) == 7, "atomicCompareExchange returns what it found");
	assert(memory == 9, "atomicCompareExchange stores the operand when out_ matches");

	assert(atomically(&mizu.atomicFetchAdd, memory, 3) == 9, "atomicFetchAdd returns the previous value");
	assert(memory == 12, "atomicFetchAdd stores the sum");
	assert(atomically(&mizu.atomicFetchSubtract, memory, 13) == 12, "atomicFetchSubtract returns the previous value");
	assert(memory == ulong.max, "atomicFetchSubtract stores the wrapped difference");
	assert(atomically(&mizu.atomicFetchAnd, memory, 0b1100) == ulong.max, "atomicFetchAnd returns the previous value");
	assert(memory == 0b1100, "atomicFetchAnd stores the bitwise and");
	assert(atomically(&mizu.atomicFetchOr, memory, 0b1010) == 0b1100, "atomicFetchOr returns the previous value");
	assert(memory == 0b1110, "atomicFetchOr stores the bitwise or");
	assert(atomically(&mizu.atomicFetchXor, memory, 0b1010) == 0b1110, "atomicFetchXor returns the previous value");
	assert(memory == 0b0100, "atomicFetchXor stores the bitwise xor");

	// Unsigned min and max see -1 as the largest value; the signed ones as smaller than 4.
	assert(atomically(&mizu.atomicFetchMax, memory, -1L) == 4, "atomicFetchMax returns the previous value");
	assert(memory == ulong.max, "atomicFetchMax sees -1 as the largest unsigned value");
	assert(atomically(&mizu.atomicFetchMin, memory, 4) == ulong.max, "atomicFetchMin returns the previous value");
	assert(memory == 4, "atomicFetchMin sees 4 as smaller than unsigned -1");
	assert(atomically(&mizu.atomicFetchMaxSigned, memory, -1L) == 4, "atomicFetchMaxSigned returns the previous value");
	assert(memory == 4, "atomicFetchMaxSigned sees 4 as larger than signed -1");
	assert(atomically(&mizu.atomicFetchMinSigned, memory, -1L) == 4, "atomicFetchMinSigned returns the previous value");
	assert(memory == ulong.max, "atomicFetchMinSigned sees -1 as smaller than signed 4");
	assert(atomically(&mizu.atomicFetchMinSigned, memory, 4) == ulong.max, "atomicFetchMinSigned returns the previous value");
	assert(memory == ulong.max, "atomicFetchMinSigned keeps -1 as the signed minimum");
	assert(atomically(&mizu.atomicFetchMaxSigned, memory, 4) == ulong.max, "atomicFetchMaxSigned returns the previous value");
	assert(memory == 4, "atomicFetchMaxSigned sees 4 as larger than signed -1");
}

// Runs pointer atomic instruction `instruction` with `a` pointing at `memory` and `b` holding `operand`, returning `out_`.
private ulong atomicallyThrough(mizu.Instruction instruction, ref ulong memory, ulong operand = 0, ulong out_ = 0) @trusted {
	mizu.Opcode[2] program = [mizu.Opcode(instruction, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)), mizu.Opcode(&mizu.halt)];
	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	environment.memory[mizu.Registers.t(0)] = cast(ulong) &memory;
	environment.memory[mizu.Registers.t(1)] = operand;
	environment.memory[mizu.Registers.t(2)] = out_;
	assert(mizu.startFromEnvironment(program[], environment) is null, "the instruction halts without trapping");
	return environment.memory[mizu.Registers.t(2)];
}

@system unittest {
	// The pointer twins do the same to the memory they are pointed at.
	ulong memory = 5;
	assert(atomicallyThrough(&mizu.atomicLoadPointer, memory) == 5, "atomicLoadPointer reads the value");
	assert(atomicallyThrough(&mizu.atomicStorePointer, memory, 6) == 6, "atomicStorePointer returns the stored value");
	assert(memory == 6, "atomicStorePointer stores the operand");
	assert(atomicallyThrough(&mizu.atomicExchangePointer, memory, 7) == 6, "atomicExchangePointer returns the previous value");
	assert(memory == 7, "atomicExchangePointer stores the operand");

	assert(atomicallyThrough(&mizu.atomicCompareExchangePointer, memory, 9, 8) == 7, "atomicCompareExchangePointer returns what it found");
	assert(memory == 7, "atomicCompareExchangePointer leaves memory alone when out_ does not match");
	assert(atomicallyThrough(&mizu.atomicCompareExchangePointer, memory, 9, 7) == 7, "atomicCompareExchangePointer returns what it found");
	assert(memory == 9, "atomicCompareExchangePointer stores the operand when out_ matches");

	assert(atomicallyThrough(&mizu.atomicFetchAddPointer, memory, 3) == 9, "atomicFetchAddPointer returns the previous value");
	assert(memory == 12, "atomicFetchAddPointer stores the sum");
	assert(atomicallyThrough(&mizu.atomicFetchSubtractPointer, memory, 13) == 12, "atomicFetchSubtractPointer returns the previous value");
	assert(memory == ulong.max, "atomicFetchSubtractPointer stores the wrapped difference");
	assert(atomicallyThrough(&mizu.atomicFetchAndPointer, memory, 0b1100) == ulong.max, "atomicFetchAndPointer returns the previous value");
	assert(memory == 0b1100, "atomicFetchAndPointer stores the bitwise and");
	assert(atomicallyThrough(&mizu.atomicFetchOrPointer, memory, 0b1010) == 0b1100, "atomicFetchOrPointer returns the previous value");
	assert(memory == 0b1110, "atomicFetchOrPointer stores the bitwise or");
	assert(atomicallyThrough(&mizu.atomicFetchXorPointer, memory, 0b1010) == 0b1110, "atomicFetchXorPointer returns the previous value");
	assert(memory == 0b0100, "atomicFetchXorPointer stores the bitwise xor");

	assert(atomicallyThrough(&mizu.atomicFetchMaxPointer, memory, -1L) == 4, "atomicFetchMaxPointer returns the previous value");
	assert(memory == ulong.max, "atomicFetchMaxPointer sees -1 as the largest unsigned value");
	assert(atomicallyThrough(&mizu.atomicFetchMinPointer, memory, 4) == ulong.max, "atomicFetchMinPointer returns the previous value");
	assert(memory == 4, "atomicFetchMinPointer sees 4 as smaller than unsigned -1");
	assert(atomicallyThrough(&mizu.atomicFetchMaxSignedPointer, memory, -1L) == 4, "atomicFetchMaxSignedPointer returns the previous value");
	assert(memory == 4, "atomicFetchMaxSignedPointer sees 4 as larger than signed -1");
	assert(atomicallyThrough(&mizu.atomicFetchMinSignedPointer, memory, -1L) == 4, "atomicFetchMinSignedPointer returns the previous value");
	assert(memory == ulong.max, "atomicFetchMinSignedPointer sees -1 as smaller than signed 4");
	assert(atomicallyThrough(&mizu.atomicFetchMinSignedPointer, memory, 4) == ulong.max, "atomicFetchMinSignedPointer returns the previous value");
	assert(memory == ulong.max, "atomicFetchMinSignedPointer keeps -1 as the signed minimum");
	assert(atomicallyThrough(&mizu.atomicFetchMaxSignedPointer, memory, 4) == ulong.max, "atomicFetchMaxSignedPointer returns the previous value");
	assert(memory == 4, "atomicFetchMaxSignedPointer sees 4 as larger than signed -1");
}

@system unittest {
	// Two threads hammer one counter through a pointer; a lost update would leave it short.
	enum ulong iterations = 10_000;
	static immutable mizu.Opcode[16] program = [
		/*  0 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(8),
		/*  1 */ mizu.Opcode(&mizu.allocate, mizu.Registers.t(1), mizu.Registers.t(0)),
		/*  2 */ mizu.Opcode(&mizu.pointerStoreU64, 0, mizu.Registers.zero, mizu.Registers.t(1)),
		/*  3 */ mizu.Opcode(&mizu.forkRelativeImmediate, mizu.Registers.t(2)).setImmediateSigned(7), // -> 10
		/*  4 */ mizu.Opcode(&mizu.forkRelativeImmediate, mizu.Registers.t(3)).setImmediateSigned(6), // -> 10
		/*  5 */ mizu.Opcode(&mizu.joinThread, 0, mizu.Registers.t(2), 0),
		/*  6 */ mizu.Opcode(&mizu.joinThread, 0, mizu.Registers.t(3), 0),
		/*  7 */ mizu.Opcode(&mizu.atomicLoadPointer, mizu.Registers.t(4), mizu.Registers.t(1)),
		/*  8 */ mizu.Opcode(&mizu.freeAllocated, 0, mizu.Registers.t(1), 0),
		/*  9 */ mizu.Opcode(&mizu.halt),

		// worker: add one to the shared counter `iterations` times.
		/* 10 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(5)).setImmediate(iterations),
		/* 11 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(6)).setImmediate(1),
		/* 12 */ mizu.Opcode(&mizu.atomicFetchAddPointer, mizu.Registers.t(7), mizu.Registers.t(1), mizu.Registers.t(6)),
		/* 13 */ mizu.Opcode(&mizu.subtract, mizu.Registers.t(5), mizu.Registers.t(5), mizu.Registers.t(6)),
		/* 14 */ mizu.Opcode(&mizu.branchRelativeImmediate, mizu.Registers.t(7), mizu.Registers.t(5)).setBranchImmediate(-2),
		/* 15 */ mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	run(program[], environment);
	assert(environment.memory[mizu.Registers.t(4)] == 2 * iterations, "no increment was lost");
}

static if (fp.testing.catchesAborts && assertsAbort)
@system unittest {
	// The pointer twins assert their address is aligned rather than tearing silently.
	static immutable mizu.Opcode[4] program = [
		mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(1),
		mizu.Opcode(&mizu.add, mizu.Registers.t(1), mizu.Registers.t(1), mizu.Registers.t(2)),
		mizu.Opcode(&mizu.atomicLoadPointer, mizu.Registers.t(3), mizu.Registers.t(1)),
	];

	mizu.RegistersAndStack environment;
	assert(fp.testing.aborts(() @trusted { run(program[], environment); }), "an unaligned atomic address aborts");
}

// Runs the single checked instruction `instruction` on `left` and `right`, returning its `out_`.
private ulong checked(mizu.Instruction instruction, ulong left, ulong right = 0) @trusted {
	mizu.Opcode[2] program = [mizu.Opcode(instruction, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)), mizu.Opcode(&mizu.halt)];
	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	environment.memory[mizu.Registers.t(0)] = left;
	environment.memory[mizu.Registers.t(1)] = right;
	assert(mizu.startFromEnvironment(program[], environment) is null, "the instruction halts without trapping");
	return environment.memory[mizu.Registers.t(2)];
}

@system unittest {
	// Each checked instruction at the boundaries either side of overflow.
	assert(checked(&mizu.addWouldOverflow, ulong.max, 1) == 1, "addWouldOverflow(ulong.max, 1) overflows");
	assert(checked(&mizu.addWouldOverflow, ulong.max - 1, 1) == 0, "addWouldOverflow(ulong.max - 1, 1) fits");
	assert(checked(&mizu.addWouldOverflow, ulong.max, 0) == 0, "addWouldOverflow(ulong.max, 0) fits");

	assert(checked(&mizu.addWouldOverflowSigned, long.max, 1) == 1, "addWouldOverflowSigned(long.max, 1) overflows");
	assert(checked(&mizu.addWouldOverflowSigned, long.min, -1L) == 1, "addWouldOverflowSigned(long.min, -1L) overflows");
	assert(checked(&mizu.addWouldOverflowSigned, -1L, 1) == 0, "addWouldOverflowSigned(-1L, 1) fits");
	assert(checked(&mizu.addWouldOverflowSigned, long.max, long.min) == 0, "addWouldOverflowSigned(long.max, long.min) fits");

	assert(checked(&mizu.subtractWouldOverflow, 0, 1) == 1, "subtractWouldOverflow(0, 1) overflows");
	assert(checked(&mizu.subtractWouldOverflow, 1, 1) == 0, "subtractWouldOverflow(1, 1) fits");

	assert(checked(&mizu.subtractWouldOverflowSigned, long.min, 1) == 1, "subtractWouldOverflowSigned(long.min, 1) overflows");
	assert(checked(&mizu.subtractWouldOverflowSigned, long.max, -1L) == 1, "subtractWouldOverflowSigned(long.max, -1L) overflows");
	assert(checked(&mizu.subtractWouldOverflowSigned, 0, long.min) == 1, "subtractWouldOverflowSigned(0, long.min) overflows");
	assert(checked(&mizu.subtractWouldOverflowSigned, -1L, long.min) == 0, "subtractWouldOverflowSigned(-1L, long.min) fits");

	assert(checked(&mizu.multiplyWouldOverflow, 1UL << 32, 1UL << 32) == 1, "multiplyWouldOverflow(1UL << 32, 1UL << 32) overflows");
	assert(checked(&mizu.multiplyWouldOverflow, uint.max, uint.max) == 0, "multiplyWouldOverflow(uint.max, uint.max) fits");
	assert(checked(&mizu.multiplyWouldOverflow, 0, ulong.max) == 0, "multiplyWouldOverflow(0, ulong.max) fits");

	assert(checked(&mizu.multiplyWouldOverflowSigned, long.min, -1L) == 1, "multiplyWouldOverflowSigned(long.min, -1L) overflows");
	assert(checked(&mizu.multiplyWouldOverflowSigned, 1L << 32, 1L << 31) == 1, "multiplyWouldOverflowSigned(1L << 32, 1L << 31) overflows");
	assert(checked(&mizu.multiplyWouldOverflowSigned, 1L << 32, -(1L << 31)) == 0, "multiplyWouldOverflowSigned(1L << 32, -(1L << 31)) fits, landing exactly on long.min");
	assert(checked(&mizu.multiplyWouldOverflowSigned, -1L, -1L) == 0, "multiplyWouldOverflowSigned(-1L, -1L) fits");

	assert(checked(&mizu.shiftLeftWouldOverflow, 1, 63) == 0, "shiftLeftWouldOverflow(1, 63) fits");
	assert(checked(&mizu.shiftLeftWouldOverflow, 2, 63) == 1, "shiftLeftWouldOverflow(2, 63) overflows");
	assert(checked(&mizu.shiftLeftWouldOverflow, 1, 64) == 1, "shiftLeftWouldOverflow(1, 64) overflows");
	assert(checked(&mizu.shiftLeftWouldOverflow, 1, ulong.max) == 1, "shiftLeftWouldOverflow(1, ulong.max) overflows");
	assert(checked(&mizu.shiftLeftWouldOverflow, 0, 64) == 0, "shiftLeftWouldOverflow(0, 64) fits");

	assert(checked(&mizu.shiftLeftWouldOverflowSigned, 1, 62) == 0, "shiftLeftWouldOverflowSigned(1, 62) fits");
	assert(checked(&mizu.shiftLeftWouldOverflowSigned, 1, 63) == 1, "shiftLeftWouldOverflowSigned(1, 63) overflows onto the sign bit");
	assert(checked(&mizu.shiftLeftWouldOverflowSigned, -1L, 63) == 0, "shiftLeftWouldOverflowSigned(-1L, 63) fits, landing exactly on long.min");
	assert(checked(&mizu.shiftLeftWouldOverflowSigned, long.min, 1) == 1, "shiftLeftWouldOverflowSigned(long.min, 1) overflows");
	assert(checked(&mizu.shiftLeftWouldOverflowSigned, -1L, 64) == 1, "shiftLeftWouldOverflowSigned(-1L, 64) overflows");
	assert(checked(&mizu.shiftLeftWouldOverflowSigned, 0, 100) == 0, "shiftLeftWouldOverflowSigned(0, 100) fits");

	assert(checked(&mizu.convertToU32WouldOverflow, uint.max) == 0, "convertToU32WouldOverflow(uint.max) fits");
	assert(checked(&mizu.convertToU32WouldOverflow, uint.max + 1UL) == 1, "convertToU32WouldOverflow(uint.max + 1UL) overflows");
	assert(checked(&mizu.convertToU16WouldOverflow, ushort.max) == 0, "convertToU16WouldOverflow(ushort.max) fits");
	assert(checked(&mizu.convertToU16WouldOverflow, ushort.max + 1) == 1, "convertToU16WouldOverflow(ushort.max + 1) overflows");
	assert(checked(&mizu.convertToU8WouldOverflow, ubyte.max) == 0, "convertToU8WouldOverflow(ubyte.max) fits");
	assert(checked(&mizu.convertToU8WouldOverflow, ubyte.max + 1) == 1, "convertToU8WouldOverflow(ubyte.max + 1) overflows");
}

@system unittest {
	// Signed division/remainder and shift masking (>= 64 wraps modulo 64).
	static immutable mizu.Opcode[6] program = [
		mizu.Opcode(&mizu.divideSigned, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.remainderSigned, mizu.Registers.t(3), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.shiftLeft, mizu.Registers.t(4), mizu.Registers.t(5), mizu.Registers.t(6)),
		mizu.Opcode(&mizu.shiftRightLogical, mizu.Registers.t(7), mizu.Registers.t(5), mizu.Registers.t(6)),
		mizu.Opcode(&mizu.shiftRightArithmetic, mizu.Registers.t(8), mizu.Registers.t(0), mizu.Registers.t(6)),
		mizu.Opcode(&mizu.halt),
	];
	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	environment.memory[mizu.Registers.t(0)] = cast(ulong) -85L;
	environment.memory[mizu.Registers.t(1)] = 2;
	environment.memory[mizu.Registers.t(5)] = 20;
	environment.memory[mizu.Registers.t(6)] = 65; // 65 & 63 == 1
	assert(mizu.startFromEnvironment(program[], environment) is null, "signed div/rem and masked shift program should halt");
	assert(cast(long) environment.memory[mizu.Registers.t(2)] == -42, "divideSigned(-85, 2) should be -42");
	assert(cast(long) environment.memory[mizu.Registers.t(3)] == -1, "remainderSigned(-85, 2) should be -1");
	assert(environment.memory[mizu.Registers.t(4)] == 40, "shiftLeft(20, 65) should mask to shift by 1");
	assert(environment.memory[mizu.Registers.t(7)] == 10, "shiftRightLogical(20, 65) should mask to shift by 1");
	assert(cast(long) environment.memory[mizu.Registers.t(8)] == -43, "shiftRightArithmetic(-85, 65) should mask to shift by 1");
}

@system unittest {
	// Unaligned stack and pointer loads/stores at odd byte offsets.
	static immutable mizu.Opcode[12] program = [
		mizu.Opcode(&mizu.stackPushImmediate).setImmediate(17),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0x1234_5678),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(0)).setImmediate(0x9ABC_DEF0),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(1), // odd byte offset
		mizu.Opcode(&mizu.stackStoreU64, 0, mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.stackLoadU64, mizu.Registers.t(2), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.stackStoreU32, 0, mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.stackLoadU32, mizu.Registers.t(3), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.stackStoreU16, 0, mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.stackLoadU16, mizu.Registers.t(4), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.stackPopImmediate).setImmediate(17),
		mizu.Opcode(&mizu.halt),
	];
	mizu.RegistersAndStack environment;
	run(program[], environment);
	assert(environment.memory[mizu.Registers.t(2)] == 0x9ABC_DEF0_1234_5678, "unaligned stack U64 round-trip should match");
	assert(environment.memory[mizu.Registers.t(3)] == 0x1234_5678, "unaligned stack U32 round-trip should match");
	assert(environment.memory[mizu.Registers.t(4)] == 0x5678, "unaligned stack U16 round-trip should match");
}

@system unittest {
	// Recoverable traps via `environment.errorHandler`: faulting instructions record `environment.trap`, invoke the handler, and return null without aborting.
	static __gshared size_t handlerCalls = 0;
	static __gshared mizu.Trap lastTrap;
	static void onTrap(ref mizu.RegistersAndStack environment, mizu.Trap trap) @nogc nothrow {
		++handlerCalls;
		lastTrap = trap;
	}

	static mizu.Trap runExpectTrap(const(mizu.Opcode)[] program, ulong left = 0, ulong right = 0) @nogc nothrow {
		mizu.RegistersAndStack environment;
		mizu.setupEnvironment(environment, program);
		environment.errorHandler = &onTrap;
		environment.memory[mizu.Registers.t(0)] = left;
		environment.memory[mizu.Registers.t(1)] = right;
		assert(mizu.startFromEnvironment(program, environment) is null, "trapped program should unwind returning null");
		return environment.trap;
	}

	handlerCalls = 0;

	static immutable mizu.Opcode[2] divideByZero = [mizu.Opcode(&mizu.divide, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)), mizu.Opcode(&mizu.halt)];
	assert(runExpectTrap(divideByZero[], 10, 0).code == mizu.TrapCode.divisionByZero, "divide by zero should trap");

	static immutable mizu.Opcode[2] remainderByZero = [mizu.Opcode(&mizu.remainder, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)), mizu.Opcode(&mizu.halt)];
	assert(runExpectTrap(remainderByZero[], 10, 0).code == mizu.TrapCode.divisionByZero, "remainder by zero should trap");

	static immutable mizu.Opcode[2] signedDivideByZero = [mizu.Opcode(&mizu.divideSigned, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)), mizu.Opcode(&mizu.halt)];
	assert(runExpectTrap(signedDivideByZero[], 10, 0).code == mizu.TrapCode.divisionByZero, "divideSigned by zero should trap");

	static immutable mizu.Opcode[2] signedDivideOverflow = [mizu.Opcode(&mizu.divideSigned, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)), mizu.Opcode(&mizu.halt)];
	assert(runExpectTrap(signedDivideOverflow[], cast(ulong) long.min, cast(ulong) -1L).code == mizu.TrapCode.signedOverflow, "long.min / -1 should trap");

	static immutable mizu.Opcode[2] signedRemainderOverflow = [mizu.Opcode(&mizu.remainderSigned, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)), mizu.Opcode(&mizu.halt)];
	assert(runExpectTrap(signedRemainderOverflow[], cast(ulong) long.min, cast(ulong) -1L).code == mizu.TrapCode.signedOverflow, "long.min % -1 should trap");

	static immutable mizu.Opcode[2] stackOverflow = [mizu.Opcode(&mizu.stackPushImmediate).setImmediate(cast(uint) mizu.stackSizeBytes + 8), mizu.Opcode(&mizu.halt)];
	assert(runExpectTrap(stackOverflow[]).code == mizu.TrapCode.stackOverflow, "stackPushImmediate past stackSizeBytes should trap");

	static immutable mizu.Opcode[2] stackUnderflow = [mizu.Opcode(&mizu.stackPopImmediate).setImmediate(8), mizu.Opcode(&mizu.halt)];
	assert(runExpectTrap(stackUnderflow[]).code == mizu.TrapCode.stackUnderflow, "stackPopImmediate on empty stack should trap");

	static immutable mizu.Opcode[2] closeMissingChannel = [mizu.Opcode(&mizu.channelClose, 0, mizu.Registers.zero, mizu.Registers.zero), mizu.Opcode(&mizu.halt)];
	assert(runExpectTrap(closeMissingChannel[]).code == mizu.TrapCode.invalidHandle, "channelClose on null handle should trap");

	static immutable mizu.Opcode[2] lockMissingMutex = [mizu.Opcode(&mizu.mutexWriteLock, 0, mizu.Registers.zero), mizu.Opcode(&mizu.halt)];
	assert(runExpectTrap(lockMissingMutex[]).code == mizu.TrapCode.invalidHandle, "mutexWriteLock on null handle should trap");

	assert(handlerCalls == 9, "errorHandler should have been invoked once per trap");
	assert(lastTrap.code == mizu.TrapCode.invalidHandle, "lastTrap should reflect final trap");
}

static if (!mizu.config.noFFI && hasFFIBackend)
@system unittest {
	// Small integer FFI types (i8, u8, i16, u16) over both libffi and trampolines.
	static import mizu.ffi;
	static extern(C) byte addI8(byte left, byte right) @nogc nothrow { return cast(byte)(left + right); }
	static extern(C) ubyte addU8(ubyte left, ubyte right) @nogc nothrow { return cast(ubyte)(left + right); }
	static extern(C) short addI16(short left, short right) @nogc nothrow { return cast(short)(left + right); }
	static extern(C) ushort addU16(ushort left, ushort right) @nogc nothrow { return cast(ushort)(left + right); }

	static immutable mizu.Opcode[7] programI8 = [
		mizu.Opcode(&mizu.ffi.pushTypeI8),
		mizu.Opcode(&mizu.ffi.pushTypeI8),
		mizu.Opcode(&mizu.ffi.pushTypeI8),
		mizu.Opcode(&mizu.ffi.createInterface, mizu.Registers.t(1)),
		mizu.Opcode(&mizu.ffi.callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, mizu.Registers.t(1)),
		mizu.Opcode(&mizu.halt),
	];
	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, programI8[]);
	environment.memory[mizu.Registers.t(0)] = cast(size_t) &addI8;
	environment.memory[mizu.Registers.a(0)] = cast(ulong) -10L;
	environment.memory[mizu.Registers.a(1)] = 3;
	assert(mizu.startFromEnvironment(programI8[], environment) is null, "i8 FFI program should halt");
	assert(cast(byte) environment.memory[mizu.Registers.t(2)] == -7, "addI8(-10, 3) should return -7");

	static immutable mizu.Opcode[7] programU8 = [
		mizu.Opcode(&mizu.ffi.pushTypeU8),
		mizu.Opcode(&mizu.ffi.pushTypeU8),
		mizu.Opcode(&mizu.ffi.pushTypeU8),
		mizu.Opcode(&mizu.ffi.createInterface, mizu.Registers.t(1)),
		mizu.Opcode(&mizu.ffi.callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, mizu.Registers.t(1)),
		mizu.Opcode(&mizu.halt),
	];
	mizu.setupEnvironment(environment, programU8[]);
	environment.memory[mizu.Registers.t(0)] = cast(size_t) &addU8;
	environment.memory[mizu.Registers.a(0)] = 200;
	environment.memory[mizu.Registers.a(1)] = 50;
	assert(mizu.startFromEnvironment(programU8[], environment) is null, "u8 FFI program should halt");
	assert(cast(ubyte) environment.memory[mizu.Registers.t(2)] == 250, "addU8(200, 50) should return 250");

	static immutable mizu.Opcode[7] programI16 = [
		mizu.Opcode(&mizu.ffi.pushTypeI16),
		mizu.Opcode(&mizu.ffi.pushTypeI16),
		mizu.Opcode(&mizu.ffi.pushTypeI16),
		mizu.Opcode(&mizu.ffi.createInterface, mizu.Registers.t(1)),
		mizu.Opcode(&mizu.ffi.callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, mizu.Registers.t(1)),
		mizu.Opcode(&mizu.halt),
	];
	mizu.setupEnvironment(environment, programI16[]);
	environment.memory[mizu.Registers.t(0)] = cast(size_t) &addI16;
	environment.memory[mizu.Registers.a(0)] = cast(ulong) -1000L;
	environment.memory[mizu.Registers.a(1)] = 250;
	assert(mizu.startFromEnvironment(programI16[], environment) is null, "i16 FFI program should halt");
	assert(cast(short) environment.memory[mizu.Registers.t(2)] == -750, "addI16(-1000, 250) should return -750");

	static immutable mizu.Opcode[7] programU16 = [
		mizu.Opcode(&mizu.ffi.pushTypeU16),
		mizu.Opcode(&mizu.ffi.pushTypeU16),
		mizu.Opcode(&mizu.ffi.pushTypeU16),
		mizu.Opcode(&mizu.ffi.createInterface, mizu.Registers.t(1)),
		mizu.Opcode(&mizu.ffi.callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, mizu.Registers.t(1)),
		mizu.Opcode(&mizu.halt),
	];
	mizu.setupEnvironment(environment, programU16[]);
	environment.memory[mizu.Registers.t(0)] = cast(size_t) &addU16;
	environment.memory[mizu.Registers.a(0)] = 40_000;
	environment.memory[mizu.Registers.a(1)] = 20_000;
	assert(mizu.startFromEnvironment(programU16[], environment) is null, "u16 FFI program should halt");
	assert(cast(ushort) environment.memory[mizu.Registers.t(2)] == 60_000, "addU16(40000, 20000) should return 60000");
}

// The code of the last trap `recordLastTrap` caught.
private __gshared mizu.TrapCode lastTrapCode;

// An `errorHandler` keeping each trap's code, so trap paths run in this process instead of aborting it.
private void recordLastTrap(ref mizu.RegistersAndStack environment, mizu.Trap trap) @nogc nothrow {
	lastTrapCode = trap.code;
}

// Allocations `startFromEnvironment` makes before the first instruction: the coroutine scheduler stores the main context.
private enum size_t startAllocations = mizu.noHardwareThreads ? 1 : 0;

// Runs `program` in the set-up `environment` with `recordLastTrap` installed and `budget` allocations allowed after starting, returning the trap it raised or `TrapCode.none`.
private mizu.TrapCode trapOf(const(mizu.Opcode)[] program, ref mizu.RegistersAndStack environment, size_t budget = size_t.max / 2) @trusted {
	environment.errorHandler = &recordLastTrap;
	lastTrapCode = mizu.TrapCode.none;
	auto previous = fp.testing.limitAllocations(startAllocations + budget);
	const result = mizu.startFromEnvironment(program, environment);
	fp.testing.restoreAllocator(previous);
	assert(result is null, "a program unwinds to null whether or not it trapped");
	return lastTrapCode;
}

@system unittest {
	// The register forms of push and pop trap past either end of the stack.
	static immutable mizu.Opcode[2] push = [mizu.Opcode(&mizu.stackPush, 0, mizu.Registers.t(0)), mizu.Opcode(&mizu.halt)];
	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, push[]);
	environment.memory[mizu.Registers.t(0)] = mizu.stackSizeBytes + 8;
	assert(trapOf(push[], environment) == mizu.TrapCode.stackOverflow, "stackPush past stackBoundary traps");

	static immutable mizu.Opcode[2] pop = [mizu.Opcode(&mizu.stackPop, 0, mizu.Registers.t(0)), mizu.Opcode(&mizu.halt)];
	mizu.setupEnvironment(environment, pop[]);
	environment.memory[mizu.Registers.t(0)] = 8;
	assert(trapOf(pop[], environment) == mizu.TrapCode.stackUnderflow, "stackPop past stackBottom traps");
}

@system unittest {
	// A signed remainder by zero traps like the unsigned one.
	static immutable mizu.Opcode[2] program = [mizu.Opcode(&mizu.remainderSigned, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)), mizu.Opcode(&mizu.halt)];
	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	environment.memory[mizu.Registers.t(0)] = 10;
	assert(trapOf(program[], environment) == mizu.TrapCode.divisionByZero, "remainderSigned by zero traps");
}

@system unittest {
	// A channel too large to allocate traps rather than truncating its capacity.
	static immutable mizu.Opcode[2] program = [mizu.Opcode(&mizu.channelCreate, mizu.Registers.t(1), mizu.Registers.t(0)), mizu.Opcode(&mizu.halt)];
	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	environment.memory[mizu.Registers.t(0)] = ulong.max;
	assert(trapOf(program[], environment) == mizu.TrapCode.allocationFailed, "an unallocatable channel traps");
	assert(environment.memory[mizu.Registers.t(1)] == 0, "the refused channel leaves out_ alone");
}

@system unittest {
	// A mutex that cannot be allocated traps.
	static immutable mizu.Opcode[2] program = [mizu.Opcode(&mizu.mutexCreate, mizu.Registers.t(0)), mizu.Opcode(&mizu.halt)];
	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	assert(trapOf(program[], environment, 0) == mizu.TrapCode.allocationFailed, "a refused mutex allocation traps");
	assert(environment.memory[mizu.Registers.t(0)] == 0, "the refused mutex leaves out_ alone");
}

@system unittest {
	// Every allocation a fork makes can be refused; each refusal traps without starting anything, until the budget lets the fork through.
	static immutable mizu.Opcode[5] program = [
		/* 0 */ mizu.Opcode(&mizu.forkRelativeImmediate, mizu.Registers.t(0)).setImmediateSigned(3), // -> 3
		/* 1 */ mizu.Opcode(&mizu.joinThread, 0, mizu.Registers.t(0), 0),
		/* 2 */ mizu.Opcode(&mizu.halt),
		/* 3 */ mizu.Opcode(&mizu.halt),
		/* 4 */ mizu.Opcode(&mizu.halt),
	];
	size_t refusals = 0;
	bool forked = false;
	foreach (budget; 0 .. 8) {
		mizu.RegistersAndStack environment;
		mizu.setupEnvironment(environment, program[]);
		immutable trap = trapOf(program[], environment, budget);
		if (trap == mizu.TrapCode.none) {
			forked = true;
			break;
		}
		assert(trap == mizu.TrapCode.allocationFailed || trap == mizu.TrapCode.threadError, "a refused fork reports why");
		assert(environment.memory[mizu.Registers.t(0)] == 0, "a refused fork leaves out_ alone");
		++refusals;
	}
	assert(refusals > 0, "the fork needs at least one allocation");
	assert(forked, "the fork succeeds once its allocations are allowed");
}

static if (hasFFIBackend)
@system unittest {
	// FFI instructions with no interface, or too many library paths, trap instead of aborting under an errorHandler.
	static import mizu.ffi.instructions;

	static immutable mizu.Opcode[3] empty = [mizu.Opcode(&mizu.ffi.instructions.clearTypeStack), mizu.Opcode(&mizu.ffi.instructions.createInterface, 201), mizu.Opcode(&mizu.halt)];
	static immutable mizu.Opcode[2] freeMissing = [mizu.Opcode(&mizu.ffi.instructions.freeInterface, 0, mizu.Registers.zero), mizu.Opcode(&mizu.halt)];
	static immutable mizu.Opcode[2] callMissing = [mizu.Opcode(&mizu.ffi.instructions.call, 0, 0, mizu.Registers.zero), mizu.Opcode(&mizu.halt)];
	static immutable mizu.Opcode[2] tooManyPaths = [mizu.Opcode(&mizu.ffi.instructions.loadFirstFound, mizu.Registers.t(0)).setImmediate(mizu.argumentCount + 1), mizu.Opcode(&mizu.halt)];
	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, empty[]);
	assert(trapOf(empty[], environment) == mizu.TrapCode.ffiError, "createInterface on an empty type stack traps");
	mizu.setupEnvironment(environment, freeMissing[]);
	assert(trapOf(freeMissing[], environment) == mizu.TrapCode.invalidHandle, "freeInterface on a null handle traps");
	mizu.setupEnvironment(environment, callMissing[]);
	assert(trapOf(callMissing[], environment) == mizu.TrapCode.invalidHandle, "call through a null interface traps");
	mizu.setupEnvironment(environment, tooManyPaths[]);
	assert(trapOf(tooManyPaths[], environment) == mizu.TrapCode.ffiError, "loadFirstFound with more paths than argument registers traps");
}

static if (hasFFIBackend)
@system unittest {
	// A call whose interface describes more arguments than there are argument registers traps before using the callee.
	static import mizu.ffi.instructions;

	enum size_t tooMany = mizu.argumentCount + 1;
	mizu.Opcode[tooMany + 5] program;
	program[0] = mizu.Opcode(&mizu.ffi.instructions.clearTypeStack);
	program[1] = mizu.Opcode(&mizu.ffi.instructions.pushTypeU64);
	foreach (i; 0 .. tooMany)
		program[2 + i] = mizu.Opcode(&mizu.ffi.instructions.pushTypeU64);
	program[2 + tooMany] = mizu.Opcode(&mizu.ffi.instructions.createInterface, 201);
	program[3 + tooMany] = mizu.Opcode(&mizu.ffi.instructions.call, 0, 0, 201);
	program[4 + tooMany] = mizu.Opcode(&mizu.halt);

	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	assert(trapOf(program[], environment) == mizu.TrapCode.ffiError, "a call wider than the argument registers traps");
	// libffi builds the wide interface and traps at the call; trampolines have none that wide, so `createInterface` traps instead.
	if (environment.memory[201] != 0) {
		static immutable mizu.Opcode[2] release = [mizu.Opcode(&mizu.ffi.instructions.freeInterface, 0, 201), mizu.Opcode(&mizu.halt)];
		mizu.setupEnvironment(environment, release[]);
		assert(trapOf(release[], environment) == mizu.TrapCode.none, "the wide interface frees cleanly");
	}
}

static if (!mizu.config.noLibFFI)
@system unittest {
	// Both allocations behind a libffi interface, the type stack's and the interface's own, trap when refused, leaving nothing behind.
	static import mizu.ffi.instructions;

	static immutable mizu.Opcode[5] program = [
		mizu.Opcode(&mizu.ffi.instructions.clearTypeStack),
		mizu.Opcode(&mizu.ffi.instructions.pushTypeU64),
		mizu.Opcode(&mizu.ffi.instructions.createInterface, mizu.Registers.t(1)),
		mizu.Opcode(&mizu.ffi.instructions.freeInterface, 0, mizu.Registers.t(1)),
		mizu.Opcode(&mizu.halt),
	];
	// A first full run hands the type stack's buffer to an interface, so the stack starts the loop empty and must allocate.
	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	assert(trapOf(program[], environment) == mizu.TrapCode.none, "an unlimited budget builds and frees the interface");

	size_t refusals = 0;
	bool built = false;
	foreach (budget; 0 .. 8) {
		mizu.setupEnvironment(environment, program[]);
		immutable trap = trapOf(program[], environment, budget);
		if (trap == mizu.TrapCode.none) {
			built = true;
			break;
		}
		assert(trap == mizu.TrapCode.allocationFailed, "a refused interface allocation traps");
		++refusals;
	}
	assert(refusals == 2, "both the type stack and the interface allocate");
	assert(built, "the interface builds once both allocations are allowed");
}

static if (mizu.noHardwareThreads)
@system unittest {
	// A context the scheduler cannot store traps under an errorHandler instead of aborting.
	static immutable mizu.Opcode[1] program = [mizu.Opcode(&mizu.halt)];
	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	environment.errorHandler = &recordLastTrap;
	lastTrapCode = mizu.TrapCode.none;
	auto previous = fp.testing.limitAllocations(0);
	const result = mizu.startFromEnvironment(program[], environment);
	fp.testing.restoreAllocator(previous);
	assert(result is null, "the refused start returns null");
	assert(lastTrapCode == mizu.TrapCode.allocationFailed, "the refused start reports allocationFailed");
}

static if (mizu.noHardwareThreads)
@system unittest {
	// A coroutine still owned when the program ends, never joined, is freed with the scheduler.
	static immutable mizu.Opcode[3] program = [
		mizu.Opcode(&mizu.forkRelativeImmediate, mizu.Registers.t(0)).setImmediateSigned(2), // -> 2
		mizu.Opcode(&mizu.halt),
		mizu.Opcode(&mizu.halt),
	];
	mizu.RegistersAndStack environment;
	run(program[], environment);
	assert(environment.memory[mizu.Registers.t(0)] == 1, "the coroutine got the first handle after main's");
}

static if (mizu.noHardwareThreads)
@system unittest {
	// When a slice ends, the scheduler skips a coroutine that already halted and returns to the one still running.
	enum ulong iterations = 3 * mizu.config.coroutineReductionBudget;
	static immutable mizu.Opcode[8] program = [
		/* 0 */ mizu.Opcode(&mizu.forkRelativeImmediate, mizu.Registers.t(0)).setImmediateSigned(7), // -> 7
		/* 1 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(iterations),
		/* 2 */ mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(1),
		/* 3 */ mizu.Opcode(&mizu.subtract, mizu.Registers.t(1), mizu.Registers.t(1), mizu.Registers.t(2)),
		/* 4 */ mizu.Opcode(&mizu.branchRelativeImmediate, 0, mizu.Registers.t(1)).setBranchImmediate(-1),
		/* 5 */ mizu.Opcode(&mizu.joinThread, 0, mizu.Registers.t(0), 0),
		/* 6 */ mizu.Opcode(&mizu.halt),
		/* 7 */ mizu.Opcode(&mizu.halt),
	];
	mizu.RegistersAndStack environment;
	run(program[], environment);
	assert(environment.memory[mizu.Registers.t(1)] == 0, "main counted down past several slices");
	assert(environment.memory[mizu.Registers.t(0)] == 0, "joinThread cleared the finished coroutine's handle");
}
