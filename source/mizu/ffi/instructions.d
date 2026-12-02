/**
* Foreign function interface instructions: Mizu calls host C functions the same way it calls its own, substituting `call` or `callWithReturn` for `jumpTo`.
*
* Describing a foreign signature takes two steps: push the return type followed by each parameter type onto the current thread's type stack (`pushType*`), then run `createInterface` to compile that stack into a reusable interface handle.
* `call` and `callWithReturn` read arguments sequentially from the argument registers (`a0`, `a1`, ...).
*
* Calls go through `libffi` by default, or through the compile-time trampolines in `mizu.ffi.trampoline` when `MizuFFITrampolines` is set (implied on WebAssembly, up to `mizu.config.maximumTrampolineArguments` parameters).
*/
module mizu.ffi.instructions;

static import fp.dynarray;
static import fp.io.library;
static import fp.pointer;
static import fp.string;

static import mizu.config;
static import mizu.opcode;

static if (mizu.config.ffiTrampolines) static import mizu.ffi.trampoline;
static if (!mizu.config.noLibFFI) static import mizu.ffi.libffi;

@nogc nothrow:

extern(C):

/**
* Pushes `void` (valid only as the return type) onto this thread's FFI type stack.
* The first type pushed is the return type and subsequent types are parameters.
*
* Examples:
* ---
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&pushTypeVoid),
* 	mizu.Opcode(&pushTypePointer),
* 	mizu.Opcode(&createInterface, mizu.Registers.t(1)),
* 	mizu.Opcode(&call, 0, mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&freeInterface, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* static int calls;
* static extern(C) void bump(int* counter) @nogc nothrow { ++*counter; }
* environment.memory[mizu.Registers.t(0)] = cast(size_t) &bump;
* environment.memory[mizu.Registers.a(0)] = cast(size_t) &calls;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(calls == 1);
* ---
*/
void* pushTypeVoid(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	bool trapped;
	trapped = !pushType!("void", "void_")(environment, programCounter);
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Pushes `void*` onto this thread's FFI type stack.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import core.stdc.string : strlen;
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&pushTypeU64),
* 	mizu.Opcode(&pushTypePointer),
* 	mizu.Opcode(&createInterface, mizu.Registers.t(1)),
* 	mizu.Opcode(&callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&freeInterface, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = cast(size_t) &strlen;
* environment.memory[mizu.Registers.a(0)] = cast(size_t) "four".ptr;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 4);
* ---
*/
void* pushTypePointer(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	bool trapped;
	trapped = !pushType!("pointer", "pointer")(environment, programCounter);
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Pushes `int32_t` onto this thread's FFI type stack.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import core.stdc.stdlib : abs;
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&pushTypeI32),
* 	mizu.Opcode(&pushTypeI32),
* 	mizu.Opcode(&createInterface, mizu.Registers.t(1)),
* 	mizu.Opcode(&callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&freeInterface, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = cast(size_t) &abs;
* *cast(int*) &environment.memory[mizu.Registers.a(0)] = -42;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(cast(int) environment.memory[mizu.Registers.t(2)] == 42);
* ---
*/
void* pushTypeI32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	bool trapped;
	trapped = !pushType!("sint32", "i32")(environment, programCounter);
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Pushes `uint32_t` onto this thread's FFI type stack.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&pushTypeU32),
* 	mizu.Opcode(&pushTypeU32),
* 	mizu.Opcode(&createInterface, mizu.Registers.t(1)),
* 	mizu.Opcode(&callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&freeInterface, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* static extern(C) uint twice(uint value) @nogc nothrow { return 2 * value; }
* environment.memory[mizu.Registers.t(0)] = cast(size_t) &twice;
* environment.memory[mizu.Registers.a(0)] = 21;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(cast(uint) environment.memory[mizu.Registers.t(2)] == 42);
* ---
*/
void* pushTypeU32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	bool trapped;
	trapped = !pushType!("uint32", "u32")(environment, programCounter);
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Pushes `int64_t` onto this thread's FFI type stack.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import core.stdc.stdlib : llabs;
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&pushTypeI64),
* 	mizu.Opcode(&pushTypeI64),
* 	mizu.Opcode(&createInterface, mizu.Registers.t(1)),
* 	mizu.Opcode(&callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&freeInterface, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = cast(size_t) &llabs;
* environment.memory[mizu.Registers.a(0)] = -42;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 42);
* ---
*/
void* pushTypeI64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	bool trapped;
	trapped = !pushType!("sint64", "i64")(environment, programCounter);
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Pushes `uint64_t` onto this thread's FFI type stack.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&pushTypeU64),
* 	mizu.Opcode(&pushTypeU64),
* 	mizu.Opcode(&createInterface, mizu.Registers.t(1)),
* 	mizu.Opcode(&callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&freeInterface, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* static extern(C) ulong twice(ulong value) @nogc nothrow { return 2 * value; }
* environment.memory[mizu.Registers.t(0)] = cast(size_t) &twice;
* environment.memory[mizu.Registers.a(0)] = 1UL << 40;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1UL << 41);
* ---
*/
void* pushTypeU64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	bool trapped;
	trapped = !pushType!("uint64", "u64")(environment, programCounter);
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Pushes `float` onto this thread's FFI type stack.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import core.stdc.math : sqrtf;
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&pushTypeF32),
* 	mizu.Opcode(&pushTypeF32),
* 	mizu.Opcode(&createInterface, mizu.Registers.t(1)),
* 	mizu.Opcode(&callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&freeInterface, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = cast(size_t) &sqrtf;
* mizu.floatRegister!float(environment.memory.ptr, mizu.Registers.a(0)) = 1764;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(mizu.floatRegister!float(environment.memory.ptr, mizu.Registers.t(2)) == 42);
* ---
*/
void* pushTypeF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	bool trapped;
	trapped = !pushType!("float", "f32")(environment, programCounter);
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Pushes `double` onto this thread's FFI type stack.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import core.stdc.math : sqrt;
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&pushTypeF64),
* 	mizu.Opcode(&pushTypeF64),
* 	mizu.Opcode(&createInterface, mizu.Registers.t(1)),
* 	mizu.Opcode(&callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&freeInterface, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = cast(size_t) &sqrt;
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.a(0)) = 1764;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(2)) == 42);
* ---
*/
void* pushTypeF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	bool trapped;
	trapped = !pushType!("double", "f64")(environment, programCounter);
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Empties this thread's FFI type stack while keeping its allocated capacity, so a new signature can be built.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import core.stdc.stdlib : abs;
* static immutable mizu.Opcode[8] program = [
* 	mizu.Opcode(&pushTypeF64),
* 	mizu.Opcode(&clearTypeStack),
* 	mizu.Opcode(&pushTypeI32),
* 	mizu.Opcode(&pushTypeI32),
* 	mizu.Opcode(&createInterface, mizu.Registers.t(1)),
* 	mizu.Opcode(&callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&freeInterface, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = cast(size_t) &abs;
* *cast(int*) &environment.memory[mizu.Registers.a(0)] = -42;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(cast(int) environment.memory[mizu.Registers.t(2)] == 42);
* ---
*/
void* clearTypeStack(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	static if (mizu.config.ffiTrampolines) fp.dynarray.clear(currentKinds);
	else static if (!mizu.config.noLibFFI) fp.dynarray.clear(currentTypes);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Compiles this thread's type stack into a reusable call interface handle and clears the type stack.
* An empty stack or an unsupported signature traps via `environment.errorHandler` (or aborts if unset).
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the interface handle in, for `call`, `callWithReturn`, and `freeInterface`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import core.stdc.stdlib : abs;
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&pushTypeI32),
* 	mizu.Opcode(&pushTypeI32),
* 	mizu.Opcode(&createInterface, mizu.Registers.t(1)),
* 	mizu.Opcode(&callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&freeInterface, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = cast(size_t) &abs;
* *cast(int*) &environment.memory[mizu.Registers.a(0)] = -42;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(cast(int) environment.memory[mizu.Registers.t(2)] == 42);
* ---
*/
void* createInterface(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	bool trapped = false;
	static if (mizu.config.ffiTrampolines) {
		immutable count = fp.dynarray.size(currentKinds);
		if (count == 0) {
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.ffiError, "Function interfaces must at least specify the return type.");
			trapped = true;
		} else {
			immutable handle = mizu.ffi.trampoline.find(fp.dynarray.slice(currentKinds));
			if (!mizu.ffi.trampoline.isValid(handle)) {
				mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.ffiError, "No FFI trampoline for a void argument or too many arguments.");
				trapped = true;
			} else {
				fp.dynarray.clear(currentKinds);
				assert(fp.dynarray.size(currentKinds) == 0, "type stack must be empty after creating trampoline interface");
				registers[programCounter.out_] = mizu.ffi.trampoline.pack(handle);
			}
		}
	} else static if (mizu.config.noLibFFI) {
		mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.ffiError, "This build of Mizu has no FFI backend (MizuNoLibFFI).");
		trapped = true;
	} else {
		immutable count = fp.dynarray.size(currentTypes);
		if (count == 0) {
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.ffiError, "Function interfaces must at least specify the return type.");
			trapped = true;
		} else {
			auto callInterface = fp.pointer.allocate!Interface(1);
			if (callInterface is null) {
				mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.allocationFailed, "Failed to allocate an FFI interface.");
				trapped = true;
			} else {
				*callInterface = Interface.init;
				callInterface.types = currentTypes;
				callInterface.argumentCount = cast(uint)(count - 1);

				auto typesSlice = fp.dynarray.slice(callInterface.types);
				immutable status = mizu.ffi.libffi.ffi_prep_cif(callInterface.cif.ptr, mizu.ffi.libffi.defaultAbi, callInterface.argumentCount, typesSlice[0], typesSlice.ptr + 1);
				// libffi rejects only bad ABIs and malformed struct types, and the type stack holds only libffi's own scalars.
				assert(status == mizu.ffi.libffi.ffi_status.FFI_OK, "libffi prepares every signature built from the pushed scalar types");
				// Ownership of the type array transfers to `callInterface`, so reset the thread-local handle without freeing.
				currentTypes = typeof(currentTypes).init;
				assert(callInterface.argumentCount + 1 == fp.dynarray.size(callInterface.types), "interface argumentCount disagrees with type list length");
				registers[programCounter.out_] = cast(size_t) callInterface;
			}
		}
	}
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Releases an interface handle created by `createInterface` and overwrites register `a` with register `b`.
* A zero handle traps with `TrapCode.invalidHandle`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   a = register holding the interface handle to free, overwritten with `b` afterward
*   b = register holding the replacement value for `a` (usually `Registers.zero`)
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&pushTypeVoid),
* 	mizu.Opcode(&createInterface, mizu.Registers.t(0)),
* 	mizu.Opcode(&freeInterface, 0, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 0);
* ---
*/
void* freeInterface(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a", "b")(*programCounter), "register index out of range");

	bool trapped = false;
	static if (mizu.config.ffiTrampolines) {
		if (registers[programCounter.a] == 0) {
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.invalidHandle, "FFI interface does not exist.");
			trapped = true;
		}
	} else static if (!mizu.config.noLibFFI) {
		auto callInterface = cast(Interface*) registers[programCounter.a];
		if (callInterface is null) {
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.invalidHandle, "FFI interface does not exist.");
			trapped = true;
		} else {
			fp.dynarray.free(callInterface.types);
			fp.pointer.free(callInterface);
		}
	}
	if (!trapped)
		registers[programCounter.a] = registers[programCounter.b];
	mixin(mizu.opcode.nextOrTrap);
}

// wrapper: an instruction; the opcode table needs each call form as its own `Instruction`
/**
* Calls foreign function `a` using interface `b` and discards its return value.
* Arguments are read sequentially from `a0`, `a1`, ... up to `mizu.opcode.argumentCount`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   a = register holding the foreign function pointer
*   b = register holding the prepared interface handle
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&pushTypeVoid),
* 	mizu.Opcode(&pushTypePointer),
* 	mizu.Opcode(&createInterface, mizu.Registers.t(1)),
* 	mizu.Opcode(&call, 0, mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&freeInterface, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* static int calls;
* static extern(C) void bump(int* counter) @nogc nothrow { ++*counter; }
* environment.memory[mizu.Registers.t(0)] = cast(size_t) &bump;
* environment.memory[mizu.Registers.a(0)] = cast(size_t) &calls;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(calls == 1);
* ---
*/
void* call(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	return callForeign!(ReturnValue.discarded)(programCounter, registers, environment, stackPointer);
}

// wrapper: an instruction; the opcode table needs each call form as its own `Instruction`
/**
* Calls foreign function `a` using interface `b` and stores its return value in `out_`.
* Arguments are read sequentially from `a0`, `a1`, ... up to `mizu.opcode.argumentCount`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the foreign return value in
*   a = register holding the foreign function pointer
*   b = register holding the prepared interface handle
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import core.stdc.stdlib : abs;
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&pushTypeI32),
* 	mizu.Opcode(&pushTypeI32),
* 	mizu.Opcode(&createInterface, mizu.Registers.t(1)),
* 	mizu.Opcode(&callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&freeInterface, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = cast(size_t) &abs;
* *cast(int*) &environment.memory[mizu.Registers.a(0)] = -5;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(cast(int) environment.memory[mizu.Registers.t(2)] == 5);
* ---
*/
void* callWithReturn(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	return callForeign!(ReturnValue.stored)(programCounter, registers, environment, stackPointer);
}

/**
* Loads a shared library by null-terminated path `a`, trying the raw path first and then appending the platform extension.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the `Library*` handle in, or zero if loading failed
*   a = register holding a pointer to the null-terminated library path
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static import fp.io.library;
* version(linux) {
* 	static immutable mizu.Opcode[2] program = [
* 		mizu.Opcode(&loadLibrary, mizu.Registers.t(1), mizu.Registers.t(0)),
* 		mizu.Opcode(&mizu.halt),
* 	];
* 	mizu.RegistersAndStack environment;
* 	mizu.setupEnvironment(environment, program[]);
* 	environment.memory[mizu.Registers.t(0)] = cast(size_t) "libc.so.6".ptr;
* 	cast(void) mizu.startFromEnvironment(program[], environment);
* 	assert(environment.memory[mizu.Registers.t(1)] != 0);
* 	assert(fp.io.library.close(cast(fp.io.library.Library*) environment.memory[mizu.Registers.t(1)]));
* }
* ---
*/
void* loadLibrary(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	auto path = cast(const(char)*) registers[programCounter.a];
	auto pathSlice = fp.string.sliceTerminated(path);

	auto library = fp.io.library.loadShared(pathSlice, fp.io.library.Extension.asGiven);
	if (library is null) library = fp.io.library.loadShared(pathSlice, fp.io.library.Extension.appendPlatform);
	registers[programCounter.out_] = cast(size_t) library;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Tries `immediate` candidate library paths stored in `a0`, `a1`, ... (raw first, then with platform extension) and returns the first that loads.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the loaded `Library*` handle in, or zero if none loaded
*   immediate = number of candidate paths in `a0..a(immediate - 1)` (at most `mizu.opcode.argumentCount`)
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static import fp.io.library;
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&loadFirstFound, mizu.Registers.t(0)).setImmediate(3),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.a(0)] = cast(size_t) "libc.so.6".ptr;
* environment.memory[mizu.Registers.a(1)] = cast(size_t) "libSystem.B.dylib".ptr;
* environment.memory[mizu.Registers.a(2)] = cast(size_t) "msvcrt".ptr;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] != 0);
* assert(fp.io.library.close(cast(fp.io.library.Library*) environment.memory[mizu.Registers.t(0)]));
* ---
*/
void* loadFirstFound(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	immutable count = mizu.opcode.immediate(*programCounter);
	bool trapped = false;
	if (count > mizu.opcode.argumentCount) {
		mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.ffiError, "Too many library paths.");
		trapped = true;
	} else
		registers[programCounter.out_] = cast(size_t) loadFirstFoundFromRegisters(registers, count);
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Resolves a symbol named by null-terminated string `b` inside library `a` (or the host executable when `a` is zero).
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the resolved function pointer in, or zero if not found
*   a = register holding the `Library*` handle, or zero for the host executable
*   b = register holding a pointer to the null-terminated symbol name
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static import fp.io.library;
* static immutable const(char)[][3] names = ["libc.so.6", "libSystem.B.dylib", "msvcrt"];
* fp.io.library.Library* cRuntime = fp.io.library.loadFirstFound(names[]);
* scope(exit) cast(void) fp.io.library.close(cRuntime);
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&loadLibraryFunction, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = cast(size_t) cRuntime;
* environment.memory[mizu.Registers.t(1)] = cast(size_t) "abs".ptr;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] != 0);
* ---
*/
void* loadLibraryFunction(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	auto library = cast(fp.io.library.Library*) registers[programCounter.a];
	auto name = cast(const(char)*) registers[programCounter.b];
	registers[programCounter.out_] = cast(size_t) fp.io.library.lookup(name, library);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Pushes `int8_t` onto this thread's FFI type stack.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&pushTypeI8),
* 	mizu.Opcode(&pushTypeI8),
* 	mizu.Opcode(&createInterface, mizu.Registers.t(1)),
* 	mizu.Opcode(&callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&freeInterface, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* static extern(C) byte negate(byte value) @nogc nothrow { return cast(byte) -value; }
* environment.memory[mizu.Registers.t(0)] = cast(size_t) &negate;
* environment.memory[mizu.Registers.a(0)] = 7;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(cast(byte) environment.memory[mizu.Registers.t(2)] == -7);
* ---
*/
void* pushTypeI8(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	bool trapped;
	trapped = !pushType!("sint8", "i8")(environment, programCounter);
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Pushes `uint8_t` onto this thread's FFI type stack.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&pushTypeU8),
* 	mizu.Opcode(&pushTypeU8),
* 	mizu.Opcode(&createInterface, mizu.Registers.t(1)),
* 	mizu.Opcode(&callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&freeInterface, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* static extern(C) ubyte increment(ubyte value) @nogc nothrow { return cast(ubyte)(value + 1); }
* environment.memory[mizu.Registers.t(0)] = cast(size_t) &increment;
* environment.memory[mizu.Registers.a(0)] = 41;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(cast(ubyte) environment.memory[mizu.Registers.t(2)] == 42);
* ---
*/
void* pushTypeU8(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	bool trapped;
	trapped = !pushType!("uint8", "u8")(environment, programCounter);
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Pushes `int16_t` onto this thread's FFI type stack.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&pushTypeI16),
* 	mizu.Opcode(&pushTypeI16),
* 	mizu.Opcode(&createInterface, mizu.Registers.t(1)),
* 	mizu.Opcode(&callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&freeInterface, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* static extern(C) short negate(short value) @nogc nothrow { return cast(short) -value; }
* environment.memory[mizu.Registers.t(0)] = cast(size_t) &negate;
* environment.memory[mizu.Registers.a(0)] = 300;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(cast(short) environment.memory[mizu.Registers.t(2)] == -300);
* ---
*/
void* pushTypeI16(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	bool trapped;
	trapped = !pushType!("sint16", "i16")(environment, programCounter);
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Pushes `uint16_t` onto this thread's FFI type stack.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&pushTypeU16),
* 	mizu.Opcode(&pushTypeU16),
* 	mizu.Opcode(&createInterface, mizu.Registers.t(1)),
* 	mizu.Opcode(&callWithReturn, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&freeInterface, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* static extern(C) ushort increment(ushort value) @nogc nothrow { return cast(ushort)(value + 1); }
* environment.memory[mizu.Registers.t(0)] = cast(size_t) &increment;
* environment.memory[mizu.Registers.a(0)] = 41;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(cast(ushort) environment.memory[mizu.Registers.t(2)] == 42);
* ---
*/
void* pushTypeU16(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	bool trapped;
	trapped = !pushType!("uint16", "u16")(environment, programCounter);
	mixin(mizu.opcode.nextOrTrap);
}

extern(D):

// --- package helpers ---

/**
* Releases the current thread's FFI type stack buffer, which `clearTypeStack` only resets to empty.
* `mizu.instructions.parallel` calls this automatically before each forked OS thread exits.
*
* Examples:
* ---
* mizu.ffi.instructions.releaseTypeStack();
* ---
*/
package(mizu) void releaseTypeStack() {
	static if (mizu.config.ffiTrampolines)
		fp.dynarray.free(currentKinds);
	else static if (!mizu.config.noLibFFI)
		fp.dynarray.free(currentTypes);
}

// --- helpers ---

// Whether `callForeign` stores the foreign return value in `out_` or drops it.
private enum ReturnValue {
	discarded,
	stored,
}

// With trampolines, an interface handle is just the compiled `Trampoline` function pointer and needs no heap allocation.
static if (mizu.config.ffiTrampolines) {
	// Per-thread type stack accumulated by `pushType*` instructions.
	private fp.dynarray.DynamicArray!(mizu.ffi.trampoline.Kind) currentKinds;
} else static if (!mizu.config.noLibFFI) {
	// Per-thread type stack accumulated by `pushType*` instructions.
	private fp.dynarray.DynamicArray!(mizu.ffi.libffi.ffi_type*) currentTypes;

	// Prepared libffi call interface owning its type array and aligned `ffi_cif` scratch storage.
	private struct Interface {
		align(16) ubyte[mizu.ffi.libffi.cifStorageBytes] cif;
		fp.dynarray.DynamicArray!(mizu.ffi.libffi.ffi_type*) types;
		uint argumentCount;
	}
}

static if (!mizu.config.ffiTrampolines && !mizu.config.noLibFFI) {
	// Kept out of `callImpl`'s frame so tail-call dispatch never carries an 1872-byte argument pointer array.
	pragma(inline, false)
	private bool invokeLibFFI(void* callee, Interface* callInterface, ulong* registers, ulong* result, mizu.opcode.RegistersAndStack* environment, const(mizu.opcode.Opcode)* programCounter) {
		void*[mizu.opcode.argumentCount] arguments;
		if (callInterface.argumentCount > arguments.length) {
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.ffiError, "Too many FFI arguments.");
			return false;
		}
		foreach (i; 0 .. callInterface.argumentCount)
			arguments[i] = &registers[mizu.opcode.Registers.a(i)];
		mizu.ffi.libffi.ffi_call(callInterface.cif.ptr, callee, result, arguments.ptr);
		return true;
	}
}

// Shared body of `call` and `callWithReturn`; `result` says whether the foreign return value lands in `out_`.
private void* callForeign(ReturnValue result)(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	static if (result == ReturnValue.stored)
		assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");
	else
		assert(mizu.opcode.registersValid!("a", "b")(*programCounter), "register index out of range");

	bool trapped = false;
	static if (mizu.config.ffiTrampolines) {
		immutable handle = mizu.ffi.trampoline.unpack(registers[programCounter.b]);
		if (!mizu.ffi.trampoline.isValid(handle)) {
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.invalidHandle, "FFI interface does not exist.");
			trapped = true;
		} else {
			ulong discarded;
			auto destination = result == ReturnValue.stored ? &registers[programCounter.out_] : &discarded;
			mizu.ffi.trampoline.invoke(handle, cast(void*) registers[programCounter.a], &registers[mizu.opcode.Registers.a(0)], destination);
		}
	} else static if (mizu.config.noLibFFI) {
		mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.ffiError, "This build of Mizu has no FFI backend (MizuNoLibFFI).");
		trapped = true;
	} else {
		auto callee = cast(void*) registers[programCounter.a];
		auto callInterface = cast(Interface*) registers[programCounter.b];
		auto destination = result == ReturnValue.stored ? &registers[programCounter.out_] : null;
		if (callInterface is null) {
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.invalidHandle, "FFI interface does not exist.");
			trapped = true;
		} else if (!invokeLibFFI(callee, callInterface, registers, destination, environment, programCounter))
			trapped = true;
	}
	mixin(mizu.opcode.nextOrTrap);
}

// Pushes one scalar type onto the current thread's type stack; returns false after trapping if an allocation was refused.
private bool pushType(string typeName, string kindName)(mizu.opcode.RegistersAndStack* environment, const(mizu.opcode.Opcode)* programCounter) {
	static if (mizu.config.ffiTrampolines) {
		immutable before = fp.dynarray.size(currentKinds);
		if (!fp.dynarray.pushBack(currentKinds, mixin("mizu.ffi.trampoline.Kind." ~ kindName))) {
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.allocationFailed, "Failed to grow the FFI type stack.");
			return false;
		}
		assert(fp.dynarray.size(currentKinds) == before + 1, "pushing FFI kind did not increase stack size by one");
	} else static if (!mizu.config.noLibFFI) {
		immutable before = fp.dynarray.size(currentTypes);
		if (!fp.dynarray.pushBack(currentTypes, &mixin("mizu.ffi.libffi.ffi_type_" ~ typeName))) {
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.allocationFailed, "Failed to grow the FFI type stack.");
			return false;
		}
		assert(fp.dynarray.size(currentTypes) == before + 1, "pushing FFI type did not increase stack size by one");
	}
	return true;
}

// Kept out of `loadFirstFound`'s frame so tail-call dispatch does not carry a large path slice array.
pragma(inline, false)
private fp.io.library.Library* loadFirstFoundFromRegisters(ulong* registers, uint count) {
	const(char)[][mizu.opcode.argumentCount] paths;
	assert(count <= paths.length, "library path count fits the argument registers");

	foreach (i; 0 .. count) {
		auto path = cast(const(char)*) registers[mizu.opcode.Registers.a(i)];
		paths[i] = fp.string.sliceTerminated(path);
	}
	auto library = fp.io.library.loadFirstFound(paths[0 .. count], fp.io.library.Extension.asGiven);
	if (library is null) library = fp.io.library.loadFirstFound(paths[0 .. count], fp.io.library.Extension.appendPlatform);
	return library;
}
