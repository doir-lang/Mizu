/**
* The D port of the C++ `tests/bubble.cpp`: bubble sort 100 numbers that have been copied onto Mizu's stack, then assert the result matches the expected ordering.
*
* Run with: `dub run -c example-bubble --compiler=ldc2`
*/
module examples.bubble;

static import fp.io;

static import mizu;
import mizu.opcode : setHostPointerLowerImmediate, setHostPointerUpperImmediate, setImmediate;

private immutable ulong[100] numbers = [
	179, 1630, 754, 259, 858, 970, 310, 1612, 1269, 1000, 397, 783, 814, 1812, 1778, 641, 1925, 382, 82, 1147,
	152, 399, 1061, 1364, 1323, 1753, 96, 980, 1849, 1155, 1355, 1558, 168, 982, 1659, 598, 8, 1547, 52, 1164,
	1555, 445, 1069, 1921, 627, 1337, 845, 193, 1829, 1572, 1681, 1885, 197, 894, 1940, 1081, 1839, 313, 26, 116,
	692, 1105, 489, 1293, 502, 1019, 567, 496, 787, 1757, 1333, 1863, 1291, 1975, 744, 457, 1113, 1974, 246, 164,
	1441, 854, 1710, 583, 648, 484, 1279, 1890, 1588, 1073, 1944, 1231, 656, 566, 1676, 301, 1931, 667, 1167, 707
];

private immutable ulong[100] sorted = [
	8, 26, 52, 82, 96, 116, 152, 164, 168, 179, 193, 197, 246, 259, 301, 310, 313, 382, 397, 399, 445, 457, 484, 489,
	496, 502, 566, 567, 583, 598, 627, 641, 648, 656, 667, 692, 707, 744, 754, 783, 787, 814, 845, 854, 858, 894, 970,
	980, 982, 1000, 1019, 1061, 1069, 1073, 1081, 1105, 1113, 1147, 1155, 1164, 1167, 1231, 1269, 1279, 1291, 1293,
	1323, 1333, 1337, 1355, 1364, 1441, 1547, 1555, 1558, 1572, 1588, 1612, 1630, 1659, 1676, 1681, 1710, 1753, 1757,
	1778, 1812, 1829, 1839, 1849, 1863, 1885, 1890, 1921, 1925, 1931, 1940, 1944, 1974, 1975
];

extern(C) int main() {
	// The array's address is only known at run time, so unlike the other examples this program cannot be a compile-time constant.
	mizu.Opcode[36] program = [
		mizu.Opcode(&mizu.findLabel, 200).setImmediate(mizu.labelToImmediate("bub")),   // outer loop
		mizu.Opcode(&mizu.findLabel, 201).setImmediate(mizu.labelToImmediate("innr")),  // inner loop
		mizu.Opcode(&mizu.findLabel, 202).setImmediate(mizu.labelToImmediate("done")),  // finished
		mizu.Opcode(&mizu.loadImmediate, 204).setImmediate(ulong.sizeof),         // element size
		mizu.Opcode(&mizu.loadImmediate, 206).setImmediate(1),                    // the constant 1
		// a0 (size) = numbers.length, 205 = size - 1
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediate(numbers.length),
		mizu.Opcode(&mizu.subtract, 205, mizu.Registers.a(0), 206),
		// Reserve size * 8 bytes of stack and copy the array into it.
		mizu.Opcode(&mizu.multiply, mizu.Registers.t(0), 204, mizu.Registers.a(0)),
		mizu.Opcode(&mizu.stackPush, 0, mizu.Registers.t(0)),
		mizu.Opcode(&mizu.pointerToStack, mizu.Registers.t(1)),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setHostPointerLowerImmediate(numbers.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(2)).setHostPointerUpperImmediate(numbers.ptr),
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
	cast(void) mizu.startFromEnvironment(program[], environment);

	// The sorted array is still sitting on Mizu's stack.
	auto result = cast(const(ulong)*)(environment.stackBottom - numbers.length * ulong.sizeof);
	foreach (i; 0 .. numbers.length)
		if (result[i] != sorted[i]) {
			cast(void) fp.io.print("Mismatch at index ", i, ": expected ", sorted[i], ", got ", result[i], '\n');
			return 1;
		}

	cast(void) fp.io.print("Sorted ", numbers.length, " numbers correctly.\n");
	return 0;
}
