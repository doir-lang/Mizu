/**
* The D port of the C++ `tests/fib.cpp`: recursive Fibonacci, computed by a Mizu program that saves and restores registers on Mizu's own stack.
*
* Run with: `dub run -c example-fib --compiler=ldc2`
*/
module examples.fib;

static import fp.io;

static import mizu;
import mizu.opcode : setBranchImmediate, setImmediate;

private enum uint target = 30;

/// Everything up to restoring `a2`; split only to keep the literals readable.
immutable mizu.Opcode[32] fibHead = [
	mizu.Opcode(&mizu.findLabel, 200).setImmediate(mizu.labelToImmediate("fib")),
	// a0 = target, then a0 = fib(a0)
	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediate(target),
	mizu.Opcode(&mizu.jumpTo, mizu.Registers.ra, 200),
	mizu.Opcode(&mizu.debugPrint, 0, mizu.Registers.a(0)),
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

/// Ditto
immutable mizu.Opcode[4] fibTail = [
	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0),
	mizu.Opcode(&mizu.stackLoadU64, mizu.Registers.a(3), mizu.Registers.t(0)),
	mizu.Opcode(&mizu.stackPopImmediate).setImmediate(24),
	mizu.Opcode(&mizu.jumpTo, 0, mizu.Registers.ra), // return
];

private immutable mizu.Opcode[36] program = fibHead ~ fibTail;

extern(C) int main() {
	cast(void) fp.io.print("fib(", target, ") = ");

	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	cast(void) mizu.startFromEnvironment(program[], environment);

	return 0;
}
