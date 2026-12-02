/**
* Pre-execution static bytecode verifier for Mizu programs.
*
* Validates an opcode slice in O(n) time before running it so malformed or untrusted programs fail upfront with zero hot-loop overhead:
*
* $(UL
*   $(LI Every instruction pointer must be known to the active `Lookup` table (or be `programEnd`).)
*   $(LI Register operands (`out_`, `a`, `b`) on built-in instructions must lie strictly below `mizu.opcode.registerCount`.)
*   $(LI Static relative jump, branch, and fork immediates (`jumpRelativeImmediate`, `branchRelativeImmediate`, `forkRelativeImmediate`) must target an index inside `[0, program.length)`.))
*/
module mizu.verify;

static import mizu.config;
static import mizu.instructions.core;
static import mizu.instructions.parallel;
static import mizu.instructions.unsafe;
static import mizu.lookup;
static import mizu.opcode;
static if (!mizu.config.noFFI) static import mizu.ffi.instructions;

@nogc nothrow:

/// Reason `verifyProgram` rejected an instruction.
enum VerificationError : ubyte {
	/// Program passed all static checks.
	none = 0,
	/// Instruction pointer is not registered in the active `Lookup` table.
	unknownInstruction,
	/// `out_` operand is `>= registerCount` on an instruction that uses it as a register.
	invalidOutRegister,
	/// `a` operand is `>= registerCount` on an instruction that uses it as a register.
	invalidARegister,
	/// `b` operand is `>= registerCount` on an instruction that uses it as a register.
	invalidBRegister,
	/// Static relative jump, branch, or fork target falls outside `[0, program.length)`.
	branchOutOfBounds,
}

/// Result returned by `verifyProgram`.
struct VerificationResult {
	/// Index of the first failing instruction (valid only when `error != VerificationError.none`).
	size_t instructionIndex = 0;
	/// Failure category, or `VerificationError.none` when the program is valid.
	VerificationError error = VerificationError.none;
}

/**
* Statically validates every instruction in `program` against `lookupTable`.
*
* Params:
*   lookupTable = lookup table defining valid instructions (defaults to `mizu.lookup.defaultLookup`)
*   program = opcode slice to verify before execution
* Returns: a `VerificationResult` whose `valid` is true if all checks succeeded, or describing the first failing instruction.
*
* Examples:
* ---
* import mizu.opcode : setImmediate, setImmediateSigned;
* static immutable mizu.Opcode[2] good = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(42),
* 	mizu.Opcode(&mizu.halt),
* ];
* assert(verifyProgram(good[]).valid);
* static immutable mizu.Opcode[1] badJump = [
* 	mizu.Opcode(&mizu.jumpRelativeImmediate).setImmediateSigned(5),
* ];
* assert(verifyProgram(badJump[]).error == VerificationError.branchOutOfBounds);
* ---
*/
VerificationResult verifyProgram(alias lookupTable = mizu.lookup.defaultLookup)(const(mizu.opcode.Opcode)[] program) {
	foreach (i, ref code; program) {
		immutable id = lookupTable.lookupId(code.instruction);
		if (!lookupTable.validId(id))
			return VerificationResult(i, VerificationError.unknownInstruction);

		immutable mask = registerMask(code.instruction);
		if ((mask & outIsRegister) && code.out_ >= mizu.opcode.registerCount)
			return VerificationResult(i, VerificationError.invalidOutRegister);
		if ((mask & aIsRegister) && code.a >= mizu.opcode.registerCount)
			return VerificationResult(i, VerificationError.invalidARegister);
		if ((mask & bIsRegister) && code.b >= mizu.opcode.registerCount)
			return VerificationResult(i, VerificationError.invalidBRegister);

		if (code.instruction is &mizu.instructions.core.jumpRelativeImmediate || code.instruction is &mizu.instructions.parallel.forkRelativeImmediate) {
			if (!relativeTargetInBounds(i, mizu.opcode.immediateSigned(code), program.length))
				return VerificationResult(i, VerificationError.branchOutOfBounds);
		} else if (code.instruction is &mizu.instructions.core.branchRelativeImmediate) {
			if (!relativeTargetInBounds(i, mizu.opcode.branchImmediate(code), program.length))
				return VerificationResult(i, VerificationError.branchOutOfBounds);
		}
	}
	return VerificationResult(0, VerificationError.none);
}

/**
* Reports whether `result` says the program passed every verification check.
*
* Params:
*   result = outcome of `verifyProgram`
* Returns: true when `result.error` is `VerificationError.none`.
*
* Examples:
* ---
* VerificationResult passed;
* assert(passed.valid);
* assert(!VerificationResult(0, VerificationError.unknownInstruction).valid);
* ---
*/
bool valid(const VerificationResult result) {
	return result.error == VerificationError.none;
}

// --- helpers ---

// Bitmask of which operand fields (`out_`, `a`, `b`) an instruction treats as register indices rather than immediates.
private enum ubyte outIsRegister = 1 << 0;
private enum ubyte aIsRegister = 1 << 1;
private enum ubyte bIsRegister = 1 << 2;

// Returns the register-operand bitmask for built-in instructions whose `a` or `b` hold immediates; defaults to checking `out_`, `a`, `b`.
private ubyte registerMask(mizu.opcode.Instruction instruction) {
	if (instruction is null || instruction is &mizu.instructions.core.label || instruction is &mizu.instructions.core.halt
		|| instruction is &mizu.instructions.core.stackPushImmediate || instruction is &mizu.instructions.core.stackPopImmediate)
		return 0;

	if (instruction is &mizu.instructions.core.findLabel || instruction is &mizu.instructions.core.loadImmediate
		|| instruction is &mizu.instructions.core.loadUpperImmediate || instruction is &mizu.instructions.core.jumpRelativeImmediate
		|| instruction is &mizu.instructions.parallel.forkRelativeImmediate)
		return outIsRegister;

	static if (!mizu.config.noFFI) {
		if (instruction is &mizu.ffi.instructions.loadFirstFound)
			return outIsRegister;
	}

	if (instruction is &mizu.instructions.core.branchRelativeImmediate
		|| instruction is &mizu.instructions.unsafe.copyMemoryImmediate
		|| instruction is &mizu.instructions.unsafe.setMemoryImmediate)
		return outIsRegister | aIsRegister;

	return outIsRegister | aIsRegister | bIsRegister;
}

// Checks whether a static relative offset from `index` lands inside `[0, length)`.
private bool relativeTargetInBounds(size_t index, long offset, size_t length) {
	if (offset < 0)
		return cast(ulong)(-offset) <= index;
	return cast(ulong) offset < length - index;
}

@system unittest {
	static immutable mizu.opcode.Opcode[4] valid = [
		mizu.opcode.setImmediate(mizu.opcode.Opcode(&mizu.instructions.core.loadImmediate, mizu.opcode.Registers.t(0)), 0xDEAD_BEEF),
		mizu.opcode.setBranchImmediate(mizu.opcode.Opcode(&mizu.instructions.core.branchRelativeImmediate, 0, mizu.opcode.Registers.t(0)), 2),
		mizu.opcode.setImmediate(mizu.opcode.Opcode(&mizu.instructions.core.stackPushImmediate), 0x1000),
		mizu.opcode.Opcode(&mizu.instructions.core.halt),
	];
	assert(verifyProgram(valid[]).valid, "valid program with large immediates should pass verification");

	static extern(C) void* unregisteredInstruction(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) @nogc nothrow {
		return null;
	}
	assert(unregisteredInstruction(null, null, null, null) is null, "the unregistered instruction ends dispatch");

	const mizu.opcode.Opcode[1] unregistered = [mizu.opcode.Opcode(&unregisteredInstruction)];
	immutable unregisteredResult = verifyProgram(unregistered[]);
	assert(!unregisteredResult.valid, "unknown instruction should fail verification");
	assert(unregisteredResult.error == VerificationError.unknownInstruction, "unknown instruction should report unknownInstruction");

	static immutable mizu.opcode.Opcode[1] badOut = [mizu.opcode.Opcode(&mizu.instructions.core.add, mizu.opcode.registerCount, 0, 0)];
	assert(verifyProgram(badOut[]).error == VerificationError.invalidOutRegister, "out_ >= registerCount should fail");

	static immutable mizu.opcode.Opcode[1] badA = [mizu.opcode.Opcode(&mizu.instructions.core.add, 0, mizu.opcode.registerCount, 0)];
	assert(verifyProgram(badA[]).error == VerificationError.invalidARegister, "a >= registerCount should fail");

	static immutable mizu.opcode.Opcode[1] badB = [mizu.opcode.Opcode(&mizu.instructions.core.add, 0, 0, mizu.opcode.registerCount)];
	assert(verifyProgram(badB[]).error == VerificationError.invalidBRegister, "b >= registerCount should fail");

	static immutable mizu.opcode.Opcode[2] badForward = [
		mizu.opcode.setImmediateSigned(mizu.opcode.Opcode(&mizu.instructions.core.jumpRelativeImmediate), 2),
		mizu.opcode.Opcode(&mizu.instructions.core.halt),
	];
	assert(verifyProgram(badForward[]).error == VerificationError.branchOutOfBounds, "forward jump past end should fail");

	static immutable mizu.opcode.Opcode[2] badBackward = [
		mizu.opcode.setBranchImmediate(mizu.opcode.Opcode(&mizu.instructions.core.branchRelativeImmediate, 0, mizu.opcode.Registers.zero), -1),
		mizu.opcode.Opcode(&mizu.instructions.core.halt),
	];
	assert(verifyProgram(badBackward[]).error == VerificationError.branchOutOfBounds, "backward branch before index 0 should fail");

	static immutable mizu.opcode.Opcode[2] badFork = [
		mizu.opcode.setImmediateSigned(mizu.opcode.Opcode(&mizu.instructions.parallel.forkRelativeImmediate, mizu.opcode.Registers.t(0)), 3),
		mizu.opcode.Opcode(&mizu.instructions.core.halt),
	];
	assert(verifyProgram(badFork[]).error == VerificationError.branchOutOfBounds, "forkRelativeImmediate past end should fail");
}

static if (!mizu.config.noFFI)
@system unittest {
	// `loadFirstFound` keeps a path count in `a` and `b`, so only `out_` is checked as a register.
	static immutable mizu.opcode.Opcode[2] counted = [
		mizu.opcode.setImmediate(mizu.opcode.Opcode(&mizu.ffi.instructions.loadFirstFound, mizu.opcode.Registers.t(0)), 0xFFFF_FFFF),
		mizu.opcode.Opcode(&mizu.instructions.core.halt),
	];
	assert(verifyProgram(counted[]).valid, "loadFirstFound's count is not a register");
	static immutable mizu.opcode.Opcode[1] badOut = [mizu.opcode.Opcode(&mizu.ffi.instructions.loadFirstFound, mizu.opcode.registerCount)];
	assert(verifyProgram(badOut[]).error == VerificationError.invalidOutRegister, "loadFirstFound's out_ is still a register");
}
