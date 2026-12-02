/**
* Core Mizu virtual machine types: the register file, the `Opcode` layout, the execution environment holding registers and stack, trap handling, the dispatch mixin (`nextInstruction`), and (when hardware threads are disabled) the cooperative `CoroutineScheduler`.
*/
module mizu.opcode;

static import fp.dynarray;
static import fp.io;
static import fp.lifecycle;
static import fp.pointer;

static import mizu.config;

// DMD performs no tail calls, so dispatch overflows the stack; `MizuAllowDMD` lets analysis-only tools such as `dmd -o-` and ddoc through.
version(DigitalMars) {
	static if (mizu.config.allowDMD)
		pragma(msg, "mizu: warning - DMD does not perform tail call optimization, so Mizu's dispatch will overflow the stack at run time.");
	else
		static assert(0, "DMD cannot build Mizu. It performs no tail call optimization, so the dispatch below overflows the stack on the first loop of any size, and it emits druntime calls that -betterC then refuses to link. Build with LDC (--compiler=ldc2) at -O1 or higher. To analyse these sources with DMD without running them, set -version=MizuAllowDMD.");
}

@nogc nothrow:

/// Register index stored inside an `Opcode`.
alias Register = ushort;

/// Total number of virtual registers in an environment; the stack begins immediately after them.
enum size_t registerCount = 256;

/// Width of one register in bits.
enum size_t registerBits = 8 * ulong.sizeof;

/// Number of temporary registers (`t0` through `t19`).
enum size_t temporaryCount = 20;

/// Number of argument registers (`a0` onward): every register after `ra`.
enum size_t argumentCount = registerCount - temporaryCount - 2;

/**
* The virtual register file, modeled after RISC-V.
*
* $(UL
*   $(LI `x0` (`zero`) always reads as zero.)
*   $(LI `x1`–`x20` (`t0`–`t19`) are caller-saved temporaries.)
*   $(LI `x21` (`ra`) is the callee-saved return address.)
*   $(LI `x22`–`x255` (`a0`–`a233`) are callee-saved argument registers.))
*
* Note: `a0`/`x22` and `a1`/`x23` are the canonical return registers.
*
* This `struct` is a namespace mirroring C++ `mizu::registers`, so call sites write `Registers.t(0)`.
*/
struct Registers {
	@disable this();
static @nogc nothrow:

	// wrapper: spells general register `x(i)` as RISC-V assembly does, beside `t(i)` and `a(i)`
	/// Returns the general-purpose register index `i`.
	///
	/// Params:
	///   i = zero-based register index, strictly less than `registerCount`
	/// Returns: the register index as a `Register`.
	///
	/// Examples:
	/// ---
	/// static assert(Registers.x(7) == 7);
	/// ---
	Register x(size_t i) {
		assert(i < registerCount, "register index out of range");

		return cast(Register) i;
	}

	/// Returns the `i`-th temporary register (`t0` through `t19`).
	///
	/// Params:
	///   i = zero-based temporary index, strictly less than `temporaryCount`
	/// Returns: the register index for `t(i)`.
	///
	/// Examples:
	/// ---
	/// static assert(Registers.t(0) == 1);
	/// static assert(Registers.t(19) == 20);
	/// ---
	Register t(size_t i) {
		assert(i < temporaryCount, "temporary register index out of range");

		return cast(Register)(i + 1);
	}

	/// Returns the `i`-th argument register (`a0` through `a233`).
	///
	/// Params:
	///   i = zero-based argument index, strictly less than `argumentCount`
	/// Returns: the register index for `a(i)`.
	///
	/// Examples:
	/// ---
	/// static assert(Registers.a(0) == 22);
	/// ---
	Register a(size_t i) {
		assert(i < argumentCount, "argument register index out of range");

		return cast(Register)(returnAddress + 1 + i);
	}

	/// The always-zero register (`x0`).
	enum Register zero = 0;
	/// The return address register (`x21`).
	enum Register returnAddress = temporaryCount + 1;
	/// Ditto
	alias ra = returnAddress;
}

/**
* Function pointer signature implemented by every Mizu instruction.
*
* `extern(C)` is load-bearing: every instruction tail-calls the next through this pointer, and tail-call elimination requires both caller and callee to share a calling convention.
*/
alias Instruction = extern(C) void* function(Opcode* programCounter, ulong* registers, RegistersAndStack* environment, ubyte* stackPointer) @nogc nothrow;

/// Category of a runtime VM fault reported through `Trap`.
enum TrapCode : ubyte {
	/// No fault has occurred.
	none = 0,
	/// Integer division or remainder by zero.
	divisionByZero,
	/// Signed integer overflow (such as `long.min / -1`).
	signedOverflow,
	/// Stack pointer moved past `stackBoundary`.
	stackOverflow,
	/// Stack pointer moved past `stackBottom`.
	stackUnderflow,
	/// Null or invalid runtime handle (mutex, channel, or FFI interface).
	invalidHandle,
	/// Host heap allocation failed while executing an instruction.
	allocationFailed,
	/// Foreign function interface setup or invocation failed.
	ffiError,
	/// Thread or coroutine creation failed.
	threadError,
}

/// Describes a runtime fault caught by a Mizu environment's `errorHandler`.
struct Trap {
	/// Human-readable description of the fault.
	const(char)[] message;
	/// Pointer to the `Opcode` that faulted, or null if unavailable.
	const(Opcode)* instruction;
	/// Machine-readable category of the fault.
	TrapCode code = TrapCode.none;
}

/**
* Optional callback invoked when a VM fault occurs in an environment.
*
* When `RegistersAndStack.errorHandler` is non-null, faulting instructions record `environment.trap`, invoke this handler, and return `null` cleanly instead of aborting the process.
*/
alias ErrorHandler = void function(ref RegistersAndStack environment, Trap trap) @nogc nothrow;

/**
* A single decoded VM instruction paired with up to three register operands.
*
* Because `Instruction` is a host function pointer, `Opcode` size depends on pointer width.
* Use `mizu.serialize` or `mizu.portable_format` when saving programs to disk or sending them across hosts.
*
* The immediate helpers pack a 32-bit value across `a` (low 16 bits) and `b` (high 16 bits) with shifts so that constant programs fold at compile time and live in read-only data independent of host endianness.
*/
struct Opcode {
	/// Function pointer to the instruction to execute.
	Instruction instruction;
	/// Destination register index (or first operand for instructions that do not write a result).
	Register out_;
	/// First source register index, or low 16 bits of a 32-bit immediate.
	Register a;
	/// Second source register index, signed 16-bit branch offset, or high 16 bits of a 32-bit immediate.
	Register b;
}

/**
* Reads the unsigned 32-bit immediate packed into `code.a` (low half) and `code.b` (high half).
*
* Params:
*   code = opcode to read the immediate from
* Returns: the unpacked `uint` immediate value.
*
* Examples:
* ---
* static assert(Opcode.init.setImmediate(0xDEADBEEF).immediate == 0xDEADBEEF);
* ---
*/
uint immediate(const Opcode code) { return code.a | (cast(uint) code.b << 16); }

/**
* Returns a copy of `code` with `a` and `b` replaced by an unsigned 32-bit immediate.
*
* Params:
*   code = base opcode to copy
*   value = 32-bit unsigned immediate to pack into `a` and `b`
* Returns: the updated `Opcode`.
*
* Examples:
* ---
* static immutable Opcode code = Opcode(&mizu.loadImmediate, Registers.t(0)).setImmediate(0xDEADBEEF);
* static assert(code.a == 0xBEEF);
* static assert(code.b == 0xDEAD);
* ---
*/
Opcode setImmediate(Opcode code, uint value) {
	static assert(Register.sizeof * 2 == uint.sizeof, "an immediate must be two registers wide");

	code.a = cast(Register)(value & 0xFFFF);
	code.b = cast(Register)(value >> 16);

	assert(immediate(code) == value, "packed immediate did not read back identically");
	return code;
}

// wrapper: the signed reading of the packed 32-bit immediate the encoding defines
/**
* Reads the signed 32-bit immediate packed into `code.a` and `code.b`.
*
* Params:
*   code = opcode to read the signed immediate from
* Returns: the unpacked `int` immediate value.
*
* Examples:
* ---
* static assert(Opcode.init.setImmediateSigned(-1).immediateSigned == -1);
* ---
*/
int immediateSigned(const Opcode code) { return cast(int) immediate(code); }

// wrapper: the signed writing of the packed 32-bit immediate the encoding defines
/**
* Returns a copy of `code` with `a` and `b` replaced by a signed 32-bit immediate.
*
* Params:
*   code = base opcode to copy
*   value = 32-bit signed immediate to pack into `a` and `b`
* Returns: the updated `Opcode`.
*
* Examples:
* ---
* static assert(Opcode.init.setImmediateSigned(int.min).immediateSigned == int.min);
* ---
*/
Opcode setImmediateSigned(Opcode code, int value) { return setImmediate(code, cast(uint) value); }

// wrapper: the signed 16-bit branch offset the encoding keeps in `b`
/**
* Reads the signed 16-bit branch offset stored in `code.b`.
*
* Params:
*   code = opcode to read the branch offset from
* Returns: the signed 16-bit instruction offset.
*
* Examples:
* ---
* static assert(Opcode.init.setBranchImmediate(-2).branchImmediate == -2);
* ---
*/
short branchImmediate(const Opcode code) { return cast(short) code.b; }

/**
* Returns a copy of `code` with `b` replaced by a signed 16-bit branch offset, leaving `a` untouched.
*
* Params:
*   code = base opcode to copy
*   value = signed 16-bit instruction offset to pack into `b`
* Returns: the updated `Opcode`.
*
* Examples:
* ---
* static immutable Opcode code = Opcode(&mizu.branchRelativeImmediate, 0, Registers.t(0)).setBranchImmediate(-1);
* static assert(code.a == Registers.t(0));
* static assert(code.branchImmediate == -1);
* ---
*/
Opcode setBranchImmediate(Opcode code, short value) {
	immutable kept = code.a;
	code.b = cast(Register) value;

	assert(branchImmediate(code) == value, "packed branch offset did not read back identically");
	assert(code.a == kept, "packing branch offset modified register a");
	return code;
}

/**
* Reads the 32-bit IEEE 754 float immediate packed into `code.a` and `code.b`.
*
* Params:
*   code = opcode to read the `float` immediate from
* Returns: the unpacked `float` value.
*
* Examples:
* ---
* static assert(Opcode.init.setImmediateF32(1.5f).immediateF32 == 1.5f);
* ---
*/
float immediateF32(const Opcode code) {
	static assert(float.sizeof == uint.sizeof, "a float immediate must be 32 bits wide");

	immutable bits = immediate(code);
	return *cast(const float*) &bits;
}

// wrapper: the `float` writing of the packed 32-bit immediate the encoding defines
/**
* Returns a copy of `code` with `a` and `b` replaced by a 32-bit float immediate.
*
* Params:
*   code = base opcode to copy
*   value = `float` value to pack into `a` and `b`
* Returns: the updated `Opcode`.
*
* Examples:
* ---
* static assert(Opcode.init.setImmediateF32(-0.125f).immediateF32 == -0.125f);
* ---
*/
Opcode setImmediateF32(Opcode code, float value) { return setImmediate(code, *cast(uint*) &value); }

/**
* Returns a copy of `code` with `a` and `b` replaced by the lower 32 bits of a `double` immediate; pair with `setUpperImmediateF64`.
*
* Params:
*   code = base opcode to copy
*   value = `double` whose low 32 bits are packed into `a` and `b`
* Returns: the updated `Opcode`.
*
* Examples:
* ---
* enum double value = 1234.5678;
* immutable ulong bits = Opcode.init.setLowerImmediateF64(value).immediate | (cast(ulong) Opcode.init.setUpperImmediateF64(value).immediate << 32);
* assert(*cast(const double*) &bits == value);
* ---
*/
Opcode setLowerImmediateF64(Opcode code, double value) {
	auto set = setImmediate(code, cast(uint)(*cast(ulong*) &value));

	assert(immediate(set) == cast(uint)(*cast(ulong*) &value), "low half of double immediate did not read back");
	return set;
}

/**
* Returns a copy of `code` with `a` and `b` replaced by the upper 32 bits of a `double` immediate; pair with `setLowerImmediateF64`.
*
* Params:
*   code = base opcode to copy
*   value = `double` whose high 32 bits are packed into `a` and `b`
* Returns: the updated `Opcode`.
*
* Examples:
* ---
* static assert(Opcode.init.setUpperImmediateF64(-2.0).immediate == 0xC000_0000);
* ---
*/
Opcode setUpperImmediateF64(Opcode code, double value) {
	auto set = setImmediate(code, cast(uint)((*cast(ulong*) &value) >> 32));

	assert(immediate(set) == cast(uint)((*cast(ulong*) &value) >> 32), "high half of double immediate did not read back");
	return set;
}

/**
* Returns a copy of `code` with `a` and `b` replaced by the lower 32 bits of a host pointer; pair with `setHostPointerUpperImmediate`.
*
* Params:
*   code = base opcode to copy
*   pointer = host pointer whose low 32 bits are packed into `a` and `b`
* Returns: the updated `Opcode`.
*
* Examples:
* ---
* static int target;
* auto code = Opcode.init.setHostPointerLowerImmediate(&target);
* assert(code.immediate == cast(uint) cast(size_t) &target);
* ---
*/
Opcode setHostPointerLowerImmediate(Opcode code, const(void)* pointer) {
	auto set = setImmediate(code, cast(uint) cast(size_t) pointer);

	assert(immediate(set) == cast(uint) cast(size_t) pointer, "low half of host pointer did not read back");
	return set;
}

/**
* Returns a copy of `code` with `a` and `b` replaced by the upper 32 bits of a host pointer (or zero on 32-bit hosts); pair with `setHostPointerLowerImmediate`.
*
* Params:
*   code = base opcode to copy
*   pointer = host pointer whose high 32 bits are packed into `a` and `b`
* Returns: the updated `Opcode`.
*
* Examples:
* ---
* static int target;
* auto code = Opcode.init.setHostPointerUpperImmediate(&target);
* assert((cast(ulong) code.immediate << 32 | Opcode.init.setHostPointerLowerImmediate(&target).immediate) == cast(size_t) &target);
* ---
*/
Opcode setHostPointerUpperImmediate(Opcode code, const(void)* pointer) {
	static if (size_t.sizeof > uint.sizeof) {
		auto set = setImmediate(code, cast(uint)((cast(size_t) pointer) >> 32));

		assert(((cast(ulong) immediate(set) << 32) | (cast(size_t) pointer & uint.max)) == cast(size_t) pointer, "host pointer did not reassemble from halves");
		return set;
	} else
		return setImmediate(code, 0);
}

/**
* Total number of 64-bit words in a Mizu environment's memory (registers plus stack).
* See_Also: `mizu.config.stackSizeKilobytes`
*/
enum size_t memorySize = cast(size_t)(1024 * mizu.config.stackSizeKilobytes) / ulong.sizeof;
/// Total size of a Mizu environment's memory in bytes.
enum size_t memorySizeBytes = memorySize * ulong.sizeof;
/// Size of the stack region in bytes (total memory minus the register file).
enum size_t stackSizeBytes = (memorySize - registerCount) * ulong.sizeof;
static assert(memorySize > registerCount, "stackSizeKilobytes must leave room for a stack after the registers");

static if (mizu.config.noHardwareThreads) {
	/// Whether a `CoroutineScheduler` frees a context's environment when the context is joined or the scheduler is freed.
	enum Ownership {
		/// The caller owns the environment and frees it.
		borrowed,
		/// The scheduler allocated the environment and frees it.
		owned,
	}

	/**
	* Re-entrant cooperative coroutine scheduler used when `MizuNoHardwareThreads` is active.
	*
	* Each logical thread is an `ExecutionContext` stored in `contexts`.
	* A running coroutine executes up to `mizu.config.coroutineReductionBudget` instructions per slice before yielding to the next runnable context; blocking instructions (channels, mutexes, joins, sleeps) call `requestYield` to switch immediately.
	*/
	struct CoroutineScheduler {
		/// One suspended or running Mizu coroutine context.
		static struct ExecutionContext {
			/// Instruction this context last executed; null marks a context that has halted.
			Opcode* programCounter;
			/// Saved stack pointer while suspended.
			ubyte* stackPointer;
			/// Registers and stack backing this coroutine.
			RegistersAndStack* environment;
			/// Whether the scheduler frees `environment` on join or when it is freed.
			Ownership ownership = Ownership.borrowed;
		}

		/// All live and completed contexts managed by this scheduler.
		fp.dynarray.DynamicArray!ExecutionContext contexts;
		/// Index of the context currently executing.
		size_t currentContext = 0;
		/// Remaining instructions before this context yields its time slice.
		size_t remainingBudget = mizu.config.coroutineReductionBudget;
	}
}

/// Registers, stack memory, program bounds, and error handler backing one Mizu program or thread.
struct RegistersAndStack {
	/**
	* Backing storage holding the register file followed by the stack.
	* See_Also: `mizu.config.stackSizeKilobytes`
	*/
	fp.pointer.Array!(ulong, memorySize) memory;
	/// Most recent fault caught by `errorHandler`, or `Trap.init` if none occurred.
	Trap trap;
	/// First byte of the stack (immediately after the registers).
	ubyte* stackBoundary;
	/**
	* One past the last byte of the stack.
	*
	* Note: Mizu's stack grows downward from `stackBottom` toward `stackBoundary`.
	*/
	ubyte* stackBottom;
	/// Start of the executing program, or null if unknown.
	const(Opcode)* programStart = null;
	/// One past the end of the executing program, or null if unknown.
	const(Opcode)* programEnd = null;
	/// Optional fault handler; when null, VM faults abort via `fp.io.abort`.
	ErrorHandler errorHandler = null;
	static if (mizu.config.noHardwareThreads) {
		/// Active coroutine scheduler while executing under `MizuNoHardwareThreads`, or null when idle.
		mizu.opcode.CoroutineScheduler* scheduler = null;
	}
}

/**
* Records a runtime VM fault in `environment` and invokes `environment.errorHandler`, or aborts via `fp.io.abort` when `environment.errorHandler` is null.
*
* Marked `pragma(inline, false)` so cold trap paths do not enlarge hot instruction stack frames or inhibit tail-call optimization.
*
* Params:
*   environment = active execution environment (may be null)
*   programCounter = instruction that faulted (may be null)
*   code = machine-readable fault category
*   message = human-readable description of the fault
*
* Examples:
* ---
* static __gshared TrapCode caught;
* static void onError(ref RegistersAndStack environment, Trap trap) @nogc nothrow {
* 	caught = trap.code;
* }
* RegistersAndStack environment;
* setupEnvironment(environment);
* environment.errorHandler = &onError;
* recordTrap(&environment, null, TrapCode.divisionByZero, "divide by zero");
* assert(caught == TrapCode.divisionByZero);
* assert(environment.trap.code == TrapCode.divisionByZero);
* ---
*/
pragma(inline, false)
void recordTrap(RegistersAndStack* environment, const(Opcode)* programCounter, TrapCode code, const(char)[] message) @trusted {
	if (environment !is null && environment.errorHandler !is null) {
		environment.trap = Trap(message, programCounter, code);
		static if (mizu.config.noHardwareThreads) {
			if (environment.scheduler !is null && environment.scheduler.currentContext < fp.dynarray.size(environment.scheduler.contexts))
				environment.scheduler.contexts[environment.scheduler.currentContext].programCounter = null;
		}
		environment.errorHandler(*environment, environment.trap);
		return;
	}
	fp.io.abort("mizu: fatal: ", message, '\n');
}

// wrapper: single-exit tail-call target for instructions that trapped via `recordTrap`
/**
* Tail-call target that unwinds a trapped instruction by returning `null`.
*
* Params:
*   programCounter = unused program counter
*   registers = unused register file pointer
*   environment = unused environment pointer
*   stackPointer = unused stack pointer
* Returns: always `null`.
*
* Examples:
* ---
* assert(trapHalt(null, null, null, null) is null);
* ---
*/
extern(C) void* trapHalt(Opcode* programCounter, ulong* registers, RegistersAndStack* environment, ubyte* stackPointer) {
	return null;
}

/**
* Verifies that `environment` was configured by `setupEnvironment` and has not been moved in memory since.
*
* A bitwise copy of a `RegistersAndStack` still points `stackBoundary` and `stackBottom` at the original's buffer, so running it would corrupt the original; calling `setupEnvironment` again rebinds them.
*
* Params:
*   environment = environment to check
* Returns: true if `environment`'s stack bounds point into its own memory and its program bounds are ordered.
*
* Examples:
* ---
* RegistersAndStack environment;
* assert(!validateInvariants(environment));
* setupEnvironment(environment);
* assert(validateInvariants(environment));
* ---
*/
bool validateInvariants(ref const RegistersAndStack environment) @trusted {
	if (environment.programStart !is null && environment.programEnd !is null && environment.programStart > environment.programEnd)
		return false;
	return environment.stackBoundary is cast(const(ubyte)*)(environment.memory.ptr + registerCount)
		&& environment.stackBottom is cast(const(ubyte)*)(environment.memory.ptr + memorySize);
}

/**
* Estimates or returns where the program running in `environment` begins.
*
* When `environment.programStart` is null, falls back to `mizu.config.maximumLabelSearch` instructions before `programCounter`.
*
* Params:
*   environment = active environment
*   programCounter = current program counter
* Returns: pointer to the start of the search range.
*
* Examples:
* ---
* static immutable Opcode[1] program = [Opcode(&mizu.halt)];
* RegistersAndStack environment;
* assert(calculateProgramStart(environment, program.ptr) is program.ptr - mizu.maximumLabelSearch);
* setupEnvironment(environment, program[]);
* assert(calculateProgramStart(environment, program.ptr) is program.ptr);
* ---
*/
const(Opcode)* calculateProgramStart(ref const RegistersAndStack environment, const(Opcode)* programCounter) {
	assert(environment.programStart is null || programCounter >= environment.programStart, "program counter precedes programStart");
	assert(environment.programStart is null || environment.programEnd is null || programCounter < environment.programEnd, "program counter is past programEnd");

	return environment.programStart ? environment.programStart : programCounter - mizu.config.maximumLabelSearch;
}

/**
* Estimates or returns where the program running in `environment` ends.
*
* When `environment.programEnd` is null, falls back to `mizu.config.maximumLabelSearch` instructions after `programCounter`.
*
* Params:
*   environment = active environment
*   programCounter = current program counter
* Returns: pointer to one past the end of the search range.
*
* Examples:
* ---
* static immutable Opcode[1] program = [Opcode(&mizu.halt)];
* RegistersAndStack environment;
* setupEnvironment(environment, program[]);
* assert(calculateProgramEnd(environment, program.ptr) is program.ptr + 1);
* ---
*/
const(Opcode)* calculateProgramEnd(ref const RegistersAndStack environment, const(Opcode)* programCounter) {
	assert(environment.programEnd is null || programCounter < environment.programEnd, "program counter is past programEnd");
	assert(environment.programEnd is null || environment.programStart is null || programCounter >= environment.programStart, "program counter precedes programStart");

	return environment.programEnd ? environment.programEnd : programCounter + mizu.config.maximumLabelSearch;
}

/**
* Configures a Mizu environment, zeroing register `x0`, clearing `trap`, and binding its stack bounds to its own `memory` buffer.
*
* Params:
*   environment = environment to configure
*   programStart = pointer to the first instruction of the program (optional)
*   programEnd = pointer to one past the last instruction of the program (optional)
*
* Examples:
* ---
* RegistersAndStack environment;
* setupEnvironment(environment);
* assert(environment.memory[0] == 0);
* assert(environment.stackBottom - environment.stackBoundary == stackSizeBytes);
* ---
*/
void setupEnvironment(ref RegistersAndStack environment, const(Opcode)* programStart = null, const(Opcode)* programEnd = null) @trusted {
	assert(programStart is null || programEnd is null || programStart <= programEnd, "programEnd must not precede programStart");

	environment.memory[0] = 0;
	environment.trap = Trap.init;
	environment.stackBoundary = cast(ubyte*)(environment.memory.ptr + registerCount);
	environment.stackBottom = cast(ubyte*)(environment.memory.ptr + memorySize);
	environment.programStart = programStart;
	environment.programEnd = programEnd;

	assert(validateInvariants(environment), "configured environment failed invariant check");
	assert(environment.stackBottom - environment.stackBoundary == stackSizeBytes, "configured stack span disagrees with stackSizeBytes");
}

/**
* Configures a Mizu environment to run `program`, binding `programStart` and `programEnd` to the slice.
*
* Params:
*   environment = environment to configure
*   program = slice of opcodes the environment will execute
*
* Examples:
* ---
* import mizu.instructions.core : programEnd;
* static immutable Opcode[1] program = [Opcode(&mizu.halt)];
* RegistersAndStack environment;
* setupEnvironment(environment, program[]);
* assert(environment.programStart == program.ptr);
* assert(environment.programEnd == program.ptr + 1);
* ---
*/
void setupEnvironment(ref RegistersAndStack environment, const(Opcode)[] program) @trusted {
	assert(program.ptr !is null || program.length == 0, "non-empty program slice has null pointer");

	setupEnvironment(environment, program.ptr, program.ptr + program.length);

	assert(environment.programEnd - environment.programStart == program.length, "environment program bounds disagree with slice length");
}

/**
* Copies `binary` into the bottom of an environment's stack.
*
* Data longer than `stackSizeBytes` continues into the register region, which is how a full `memory` snapshot from `mizu.portable_format.toPortable` restores both registers and stack.
*
* Params:
*   environment = environment to copy data into
*   binary = bytes to place at the bottom of the stack, at most `memorySizeBytes` long
*
* Examples:
* ---
* static immutable ubyte[4] data = [0xDE, 0xAD, 0xBE, 0xEF];
* RegistersAndStack environment;
* setupEnvironment(environment);
* fillStackBottom(environment, data[]);
* assert((environment.stackBottom - 4)[0 .. 4] == data[]);
* ---
*/
void fillStackBottom(ref RegistersAndStack environment, const(void)[] binary) @trusted {
	assert(binary.length <= memorySizeBytes, "binary data exceeds environment memorySizeBytes");

	auto end = cast(ubyte*)(environment.memory.ptr + memorySize);
	fp.lifecycle.copy((end - binary.length)[0 .. binary.length], cast(const(ubyte)[]) binary);

	assert(binary.length == 0 || (end - binary.length)[0] == (cast(const(ubyte)[]) binary)[0], "binary data was not copied to stack bottom");
}

/**
* Checks that each named operand field of `code` holds a valid register index below `registerCount`.
*
* Every index at or above `registerCount` would alias the stack, which shares the same backing array as the registers.
*
* Params:
*   fields = operand field names (`"out_"`, `"a"`, `"b"`) to validate
*   code = opcode whose register fields are checked
* Returns: true if every listed field is strictly less than `registerCount`.
*
* Examples:
* ---
* assert(registersValid!("out_", "a")(Opcode(null, Registers.t(0), Registers.a(0))));
* assert(!registersValid!("b")(Opcode(null, 0, 0, cast(Register) registerCount)));
* ---
*/
bool registersValid(fields...)(const Opcode code) {
	static assert(fields.length > 0, "registersValid requires at least one field name");

	static foreach (field; fields)
		if (__traits(getMember, code, field) >= registerCount) return false;
	return true;
}

/**
* Prints one instruction's name and operands to standard output when `MizuEnableTracing` is enabled.
*
* Params:
*   name = instruction name (typically `__FUNCTION__`)
*   programCounter = pointer to the executing opcode
*
* Examples:
* ---
* static immutable Opcode code = Opcode(&mizu.halt);
* trace("halt", &code);
* ---
*/
void trace(scope const(char)[] name, const(Opcode)* programCounter) @trusted {
	static if (mizu.config.enableTracing) {
		static import fp.io;
		cast(void) fp.io.print(name, '(', programCounter.out_, ", ", programCounter.a, ", ", programCounter.b, ")\n");
	}
}

/**
* Dispatches the next instruction via tail call.
*
* Mix this in at the end of every instruction (`mixin(nextInstruction);`).
* It must be a mixin rather than a helper function so the tail call happens directly from the instruction's own frame.
*
* Examples:
* ---
* static extern(C) void* nop(Opcode* programCounter, ulong* registers, RegistersAndStack* environment, ubyte* stackPointer) @nogc nothrow {
* 	mixin(nextInstruction);
* }
* static immutable Opcode[2] program = [Opcode(&nop), Opcode(&mizu.halt)];
* RegistersAndStack environment;
* setupEnvironment(environment, program[]);
* assert(startFromEnvironment(program[], environment) is null);
* ---
*/
enum string nextInstruction = mizu.config.noHardwareThreads
	? q{
		{
			mizu.opcode.trace(__FUNCTION__, programCounter);
			assert(stackPointer >= environment.stackBoundary, "stack pointer moved past stackBoundary");
			assert(stackPointer <= environment.stackBottom, "stack pointer moved past stackBottom");
			registers[0] = 0;
			return mizu.opcode.coroutineNext(programCounter, registers, environment, stackPointer);
		}
	}
	: q{
		{
			mizu.opcode.trace(__FUNCTION__, programCounter);
			assert(stackPointer >= environment.stackBoundary, "stack pointer moved past stackBoundary");
			assert(stackPointer <= environment.stackBottom, "stack pointer moved past stackBottom");
			registers[0] = 0;
			++programCounter;
			return programCounter.instruction(programCounter, registers, environment, stackPointer);
		}
	};

/**
* Single-exit dispatch mixin for instructions that may trap via `recordTrap`.
*
* Expects a local boolean `trapped`: when false, dispatches the next instruction; when true, tail-calls `trapHalt` so WebAssembly preserves `return_call_indirect` through a single return site.
*/
enum string nextOrTrap = mizu.config.noHardwareThreads
	? q{
		{
			mizu.opcode.Instruction continuation = &mizu.opcode.trapHalt;
			if (!trapped) {
				mizu.opcode.trace(__FUNCTION__, programCounter);
				assert(stackPointer >= environment.stackBoundary, "stack pointer moved past stackBoundary");
				assert(stackPointer <= environment.stackBottom, "stack pointer moved past stackBottom");
				registers[0] = 0;
				continuation = &mizu.opcode.coroutineNext;
			}
			return continuation(programCounter, registers, environment, stackPointer);
		}
	}
	: q{
		{
			mizu.opcode.Instruction continuation = &mizu.opcode.trapHalt;
			if (!trapped) {
				mizu.opcode.trace(__FUNCTION__, programCounter);
				assert(stackPointer >= environment.stackBoundary, "stack pointer moved past stackBoundary");
				assert(stackPointer <= environment.stackBottom, "stack pointer moved past stackBottom");
				registers[0] = 0;
				++programCounter;
				continuation = programCounter.instruction;
			}
			return continuation(programCounter, registers, environment, stackPointer);
		}
	};

static if (!mizu.config.noHardwareThreads) {

	/**
	* Starts executing `program` in `environment` from its first instruction.
	*
	* Params:
	*   program = pointer to the first instruction to run
	*   environment = environment configured by `setupEnvironment`
	* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
	*
	* Examples:
	* ---
	* static immutable Opcode[2] program = [
	* 	Opcode(&mizu.loadImmediate, Registers.t(0)).setImmediate(42),
	* 	Opcode(&mizu.halt),
	* ];
	* RegistersAndStack environment;
	* setupEnvironment(environment, program[]);
	* assert(startFromEnvironment(program.ptr, environment) is null);
	* assert(environment.memory[Registers.t(0)] == 42);
	* ---
	*/
	void* startFromEnvironment(const(Opcode)* program, ref RegistersAndStack environment) @trusted {
		assert(program !is null, "program pointer must not be null");
		assert(validateInvariants(environment), "environment was not configured by setupEnvironment");

		auto programCounter = cast(Opcode*) program;
		return programCounter.instruction(programCounter, environment.memory.ptr, &environment, environment.stackBottom);
	}

} else {

	/**
	* Adds a coroutine context to `scheduler` that starts at `programCounter`, and attaches `scheduler` to `environment`.
	*
	* Params:
	*   scheduler = scheduler to add the context to
	*   programCounter = first instruction the new context will execute
	*   environment = configured environment backing the new context
	*   stackPointer = initial stack pointer, or null to use `environment.stackBottom`
	*   ownership = whether `scheduler` frees `environment` on join or when it is freed
	* Returns: true on success, or false if allocation failed, leaving `scheduler` and `environment` unchanged.
	*
	* Examples:
	* ---
	* static if (mizu.noHardwareThreads) {
	* 	static immutable Opcode[1] program = [Opcode(&mizu.halt)];
	* 	RegistersAndStack environment;
	* 	setupEnvironment(environment, program[]);
	* 	CoroutineScheduler scheduler;
	* 	scope(exit) free(scheduler);
	* 	assert(spawn(scheduler, cast(Opcode*) program.ptr, &environment));
	* 	assert(!done(scheduler));
	* }
	* ---
	*/
	bool spawn(ref CoroutineScheduler scheduler, Opcode* programCounter, RegistersAndStack* environment, ubyte* stackPointer = null, Ownership ownership = Ownership.borrowed) @trusted {
		assert(programCounter !is null, "coroutine programCounter must not be null");
		assert(environment !is null, "coroutine environment must not be null");
		assert(validateInvariants(*environment), "coroutine environment was not configured by setupEnvironment");

		auto initialStackPointer = stackPointer is null ? environment.stackBottom : stackPointer;
		if (!fp.dynarray.pushBack(scheduler.contexts, CoroutineScheduler.ExecutionContext(programCounter - 1, initialStackPointer, environment, ownership)))
			return false;
		environment.scheduler = &scheduler;

		assert(validateInvariants(scheduler), "scheduler invariants violated after spawn");
		return true;
	}

	/**
	* Frees every environment `scheduler` owns, detaches the rest, and frees its context list, leaving it empty.
	*
	* Params:
	*   scheduler = scheduler to free
	*
	* Examples:
	* ---
	* static if (mizu.noHardwareThreads) {
	* 	CoroutineScheduler scheduler;
	* 	free(scheduler);
	* 	assert(done(scheduler));
	* }
	* ---
	*/
	void free(ref CoroutineScheduler scheduler) @trusted {
		foreach (ref context; fp.dynarray.slice(scheduler.contexts)) {
			if (context.environment is null) continue;
			context.environment.scheduler = null;
			if (context.ownership == Ownership.owned)
				fp.pointer.free(context.environment);
		}
		fp.dynarray.free(scheduler.contexts);
		scheduler.currentContext = 0;
		scheduler.remainingBudget = mizu.config.coroutineReductionBudget;

		assert(validateInvariants(scheduler), "scheduler invariants violated after free");
	}

	/**
	* Ends the current time slice so the next dispatch switches to another runnable context.
	*
	* Params:
	*   scheduler = scheduler whose running context gives up its slice
	*
	* Examples:
	* ---
	* static if (mizu.noHardwareThreads) {
	* 	CoroutineScheduler scheduler;
	* 	requestYield(scheduler);
	* 	assert(scheduler.remainingBudget == 0);
	* }
	* ---
	*/
	void requestYield(ref CoroutineScheduler scheduler) {
		scheduler.remainingBudget = 0;
	}

	/**
	* Moves `scheduler.currentContext` to the next slot, wrapping around to zero.
	*
	* Params:
	*   scheduler = scheduler holding at least one context
	* Returns: the new `currentContext` index.
	*
	* Examples:
	* ---
	* static if (mizu.noHardwareThreads) {
	* 	static immutable Opcode[1] program = [Opcode(&mizu.halt)];
	* 	RegistersAndStack environment;
	* 	setupEnvironment(environment, program[]);
	* 	CoroutineScheduler scheduler;
	* 	scope(exit) free(scheduler);
	* 	assert(spawn(scheduler, cast(Opcode*) program.ptr, &environment));
	* 	assert(spawn(scheduler, cast(Opcode*) program.ptr, &environment));
	* 	assert(advanceContext(scheduler) == 1);
	* 	assert(advanceContext(scheduler) == 0);
	* }
	* ---
	*/
	size_t advanceContext(ref CoroutineScheduler scheduler) {
		immutable count = fp.dynarray.size(scheduler.contexts);
		assert(count > 0, "cannot advance context in an empty scheduler");

		immutable next = scheduler.currentContext + 1;
		if (next == count)
			scheduler.currentContext = 0;
		else
			scheduler.currentContext = next;
		return scheduler.currentContext;
	}

	/**
	* Reports whether every context in `scheduler` has halted, which includes when it has none.
	*
	* Params:
	*   scheduler = scheduler to inspect
	* Returns: true if no runnable context remains.
	*
	* Examples:
	* ---
	* static if (mizu.noHardwareThreads) {
	* 	CoroutineScheduler scheduler;
	* 	assert(done(scheduler));
	* }
	* ---
	*/
	bool done(ref const CoroutineScheduler scheduler) @trusted {
		foreach (ref context; fp.dynarray.slice(scheduler.contexts))
			if (context.programCounter !is null)
				return false;
		return true;
	}

	/**
	* Verifies `scheduler`'s internal consistency.
	*
	* Params:
	*   scheduler = scheduler to check
	* Returns: true if `currentContext` is in range (or 0 when empty) and every live context has a valid environment.
	*
	* Examples:
	* ---
	* static if (mizu.noHardwareThreads) {
	* 	CoroutineScheduler scheduler;
	* 	assert(validateInvariants(scheduler));
	* }
	* ---
	*/
	bool validateInvariants(ref const CoroutineScheduler scheduler) @trusted {
		immutable count = fp.dynarray.size(scheduler.contexts);
		if (count == 0) return scheduler.currentContext == 0;
		if (scheduler.currentContext >= count) return false;
		foreach (ref context; fp.dynarray.slice(scheduler.contexts)) {
			if (context.programCounter is null) continue;
			if (context.environment is null) return false;
			if (!validateInvariants(*context.environment)) return false;
		}
		return true;
	}

	/**
	* Advances the active coroutine or switches to the next runnable context when the current time slice expires or yields.
	*
	* Shares `Instruction`'s `extern(C)` signature so every instruction can tail-call it directly.
	*
	* Params:
	*   programCounter = instruction that just finished executing
	*   registers = active register file pointer
	*   environment = active environment (must have a non-null `scheduler`)
	*   stackPointer = active stack pointer
	* Returns: whatever the final instruction returns (`null` once every context has halted).
	*
	* Examples:
	* ---
	* static if (mizu.noHardwareThreads) {
	* 	static immutable Opcode[2] program = [Opcode(&mizu.label), Opcode(&mizu.halt)];
	* 	RegistersAndStack environment;
	* 	setupEnvironment(environment, program[]);
	* 	CoroutineScheduler scheduler;
	* 	scope(exit) free(scheduler);
	* 	assert(spawn(scheduler, cast(Opcode*) program.ptr, &environment));
	* 	auto context = &scheduler.contexts[scheduler.currentContext];
	* 	assert(coroutineNext(context.programCounter, environment.memory.ptr, &environment, environment.stackBottom) is null);
	* }
	* ---
	*/
	extern(C) void* coroutineNext(Opcode* programCounter, ulong* registers, RegistersAndStack* environment, ubyte* stackPointer) @trusted {
		assert(environment !is null, "coroutineNext requires a non-null environment");
		assert(stackPointer !is null, "coroutineNext requires a non-null stack pointer");
		assert(environment.scheduler !is null, "coroutineNext requires an active CoroutineScheduler");

		auto scheduler = environment.scheduler;
		auto current = &scheduler.contexts[scheduler.currentContext];
		current.stackPointer = stackPointer;

		// Wasm cannot tail-call from a shared return block across branches, so every path funnels into this single tail call.
		Instruction next = &trapHalt;
		immutable count = fp.dynarray.size(scheduler.contexts);
		if (count == 1) {
			if (programCounter !is null) {
				current.programCounter = ++programCounter;
				next = programCounter.instruction;
			}
		} else if (programCounter !is null && scheduler.remainingBudget > 1) {
			--scheduler.remainingBudget;
			current.programCounter = ++programCounter;
			next = programCounter.instruction;
		} else {
			scheduler.remainingBudget = mizu.config.coroutineReductionBudget;
			current.programCounter = programCounter;

			immutable start = scheduler.currentContext;
			do {
				CoroutineScheduler.ExecutionContext* candidate;
				candidate = &scheduler.contexts[advanceContext(*scheduler)];
				if (candidate.programCounter is null) continue;

				programCounter = ++candidate.programCounter;
				next = programCounter.instruction;
				environment = candidate.environment;
				registers = environment.memory.ptr;
				stackPointer = candidate.stackPointer;
				break;
			} while (scheduler.currentContext != start);
		}
		return next(programCounter, registers, environment, stackPointer);
	}

	/// Ditto
	void* startFromEnvironment(const(Opcode)* program, ref RegistersAndStack environment) @trusted {
		assert(program !is null, "program pointer must not be null");
		assert(validateInvariants(environment), "environment was not configured by setupEnvironment");

		CoroutineScheduler scheduler;
		scope(exit) free(scheduler);
		if (!spawn(scheduler, cast(Opcode*) program, &environment)) {
			recordTrap(&environment, program, TrapCode.allocationFailed, "Failed to allocate an execution context.");
			return null;
		}

		void* result;
		do {
			auto current = &scheduler.contexts[scheduler.currentContext];
			if (current.programCounter is null)
				requestYield(scheduler);
			result = coroutineNext(current.programCounter, current.environment.memory.ptr, current.environment, current.stackPointer);
		} while (result is null && !done(scheduler));

		return result;
	}
}

/**
* Starts executing `program` in `environment`, taking the whole program as a slice.
*
* Params:
*   program = slice of opcodes to execute
*   environment = environment configured by `setupEnvironment`
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable Opcode[1] program = [Opcode(&mizu.halt)];
* RegistersAndStack environment;
* setupEnvironment(environment, program[]);
* assert(startFromEnvironment(program[], environment) is null);
* ---
*/
void* startFromEnvironment(const(Opcode)[] program, ref RegistersAndStack environment) {
	return startFromEnvironment(program.ptr, environment);
}

@safe unittest {
	// Registers follow RISC-V's layout: x0 is zero, t0..t19 then ra, then a0..a233.
	static assert(Registers.zero == 0, "zero register must be x0");
	static assert(Registers.t(0) == 1, "t0 must be x1");
	static assert(Registers.t(19) == 20, "t19 must be x20");
	static assert(Registers.returnAddress == 21, "returnAddress must be x21");
	static assert(Registers.ra == 21, "ra alias must equal returnAddress");
	static assert(Registers.a(0) == 22, "a0 must be x22");
	static assert(Registers.a(1) == 23, "a1 must be x23");
	static assert(Registers.a(argumentCount - 1) == registerCount - 1, "last argument register must be x255");
	static assert(Registers.x(7) == 7, "generic register x(7) must equal 7");

	// Each accessor refuses an index past its own range: t(20) would alias ra, and a(argumentCount) the stack.
	static assert(!__traits(compiles, { enum index = Registers.t(temporaryCount); }), "t(temporaryCount) must not compile");
	static assert(!__traits(compiles, { enum index = Registers.a(argumentCount); }), "a(argumentCount) must not compile");
	static assert(!__traits(compiles, { enum index = Registers.x(registerCount); }), "x(registerCount) must not compile");
}

@system unittest {
	// Immediate packing round-trips unsigned, signed, branch, f32, f64, and host pointer values.
	assert(Opcode.init.setImmediate(0x1234_5678).immediate == 0x1234_5678, "u32 immediate should round-trip");
	assert(Opcode.init.setImmediateSigned(-42).immediateSigned == -42, "i32 immediate should round-trip");
	assert(Opcode.init.setBranchImmediate(-10).branchImmediate == -10, "i16 branch immediate should round-trip");
	assert(Opcode.init.setImmediateF32(3.25f).immediateF32 == 3.25f, "f32 immediate should round-trip");

	immutable double sample = -9876.54321;
	immutable ulong bits = Opcode.init.setLowerImmediateF64(sample).immediate
		| (cast(ulong) Opcode.init.setUpperImmediateF64(sample).immediate << 32);
	assert(*cast(const double*) &bits == sample, "f64 immediate halves should reassemble");

	static int anchor;
	immutable ulong pointerBits = Opcode.init.setHostPointerLowerImmediate(&anchor).immediate
		| (cast(ulong) Opcode.init.setHostPointerUpperImmediate(&anchor).immediate << 32);
	assert(pointerBits == cast(size_t) &anchor, "host pointer immediate halves should reassemble");

	// Environment invariants reject unconfigured environments and moved copies.
	RegistersAndStack environment;
	assert(!validateInvariants(environment), "unconfigured environment should fail invariants");
	setupEnvironment(environment);
	assert(validateInvariants(environment), "configured environment should pass invariants");
	auto copied = environment;
	assert(!validateInvariants(copied), "bitwise copy should fail invariants until reconfigured");

	static immutable Opcode[2] bounds = [Opcode(null), Opcode(null)];
	setupEnvironment(environment, bounds[]);
	environment.programStart = bounds.ptr + 1;
	environment.programEnd = bounds.ptr;
	assert(!validateInvariants(environment), "a program ending before it starts fails invariants");
}

static if (mizu.config.noHardwareThreads)
@system unittest {
	// The scheduler's invariants reject a current index past its contexts, a live context with no environment, and an unconfigured environment.
	static immutable Opcode[1] program = [Opcode(null)];
	RegistersAndStack environment;
	setupEnvironment(environment, program[]);
	CoroutineScheduler scheduler;
	scope(exit) free(scheduler);
	assert(spawn(scheduler, cast(Opcode*) program.ptr, &environment), "the scheduler stores one context");
	assert(validateInvariants(scheduler), "a fresh context is consistent");

	scheduler.currentContext = 1;
	assert(!validateInvariants(scheduler), "a current index past the contexts is inconsistent");
	scheduler.currentContext = 0;

	CoroutineScheduler.ExecutionContext* context;
	context = &scheduler.contexts[0];
	context.environment = null;
	assert(!validateInvariants(scheduler), "a live context without an environment is inconsistent");
	RegistersAndStack unconfigured;
	unconfigured = RegistersAndStack.init;
	context.environment = &unconfigured;
	assert(!validateInvariants(scheduler), "a live context with an unconfigured environment is inconsistent");
	context.environment = &environment;
}
