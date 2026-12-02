/**
* Unsafe memory instructions that reach outside Mizu's register-and-stack sandbox: host heap allocation, raw pointers into VM memory, and unchecked block copy/fill.
*
* Nothing here is bounds-checked against a sandbox.
* A program that dereferences a bad pointer or overruns an allocation can corrupt the host process.
*/
module mizu.instructions.unsafe;

static import core.checkedint;

static import fp.io;
static import fp.lifecycle;
static import fp.pointer;
static import fp.string;

static import mizu.instructions.core;
static import mizu.opcode;

@nogc nothrow:

extern(C):

/**
* Allocates raw bytes on the host heap via `fp.pointer.allocator` (without a fat-pointer header).
* Unless the host replaced that allocator, it is C's `realloc`, so C code can free the returned pointer directly.
*
* Params:
*   out_ = register to store the allocated pointer in, or zero on allocation failure
*   a = register holding the byte count to allocate
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[7] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(8),
* 	mizu.Opcode(&allocate, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(42),
* 	mizu.Opcode(&pointerStoreU64, 0, mizu.Registers.t(2), mizu.Registers.t(1)),
* 	mizu.Opcode(&pointerLoadU64, mizu.Registers.t(3), mizu.Registers.t(1)),
* 	mizu.Opcode(&freeAllocated, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(3)] == 42);
* assert(environment.memory[mizu.Registers.t(1)] == 0);
* ---
*/
void* allocate(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	registers[programCounter.out_] = cast(size_t) fp.pointer.allocator(null, hostSize(registers[programCounter.a]));
	mixin(mizu.opcode.nextInstruction);
}

/**
* Frees a raw host heap allocation returned by `allocate`, then overwrites register `a` with register `b`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   a = register holding the pointer to free, overwritten with `b` afterward
*   b = register holding the replacement value for `a` (usually `Registers.zero`)
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(8),
* 	mizu.Opcode(&allocate, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&freeAllocated, 0, mizu.Registers.t(1), mizu.Registers.zero),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 0);
* ---
*/
void* freeAllocated(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a", "b")(*programCounter), "register index out of range");

	cast(void) fp.pointer.allocator(cast(void*) registers[programCounter.a], 0);
	registers[programCounter.a] = registers[programCounter.b];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Allocates a `libfp` fat pointer of `a * b` bytes on the host heap so the allocation records its own byte size.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the fat pointer in, or zero on overflow, zero size, or allocation failure
*   a = register holding the size of one element in bytes
*   b = register holding the number of elements
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(4),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(2),
* 	mizu.Opcode(&allocateFatPointer, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(fp.pointer.size(cast(ubyte*) environment.memory[mizu.Registers.t(2)]) == 8);
* fp.pointer.free(cast(ubyte*) environment.memory[mizu.Registers.t(2)]);
* ---
*/
void* allocateFatPointer(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	bool overflow;
	overflow = false;
	immutable bytes = core.checkedint.mulu(registers[programCounter.a], registers[programCounter.b], overflow);
	registers[programCounter.out_] = overflow ? 0 : cast(size_t) fp.pointer.allocate!ubyte(hostSize(bytes));
	mixin(mizu.opcode.nextInstruction);
}

/**
* Frees a `libfp` fat pointer returned by `allocateFatPointer`, then overwrites register `a` with register `b`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   a = register holding the fat pointer to free, overwritten with `b` afterward
*   b = register holding the replacement value for `a` (usually `Registers.zero`)
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(8),
* 	mizu.Opcode(&allocateFatPointer, mizu.Registers.t(1), mizu.Registers.t(0), mizu.Registers.t(0)),
* 	mizu.Opcode(&freeFatPointer, 0, mizu.Registers.t(1), mizu.Registers.zero),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 0);
* ---
*/
void* freeFatPointer(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a", "b")(*programCounter), "register index out of range");

	fp.pointer.free(cast(const(ubyte)*) registers[programCounter.a]);
	registers[programCounter.a] = registers[programCounter.b];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Computes a raw host pointer into Mizu's stack at `stackPointer + a`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the resulting pointer in
*   a = register holding a signed byte offset from `stackPointer`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&mizu.stackPushImmediate).setImmediate(8),
* 	mizu.Opcode(&pointerToStack, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == cast(size_t)(environment.stackBottom - 8));
* ---
*/
void* pointerToStack(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	immutable offset = *cast(long*) &registers[programCounter.a];
	registers[programCounter.out_] = cast(size_t)(stackPointer + offset);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Computes a raw host pointer measured upward from `stackBottom` (`stackBottom - a`).
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the resulting pointer in
*   a = register holding a signed byte distance above `stackBottom`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(4),
* 	mizu.Opcode(&pointerToStackBottom, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == cast(size_t)(environment.stackBottom - 4));
* ---
*/
void* pointerToStackBottom(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	immutable offset = *cast(long*) &registers[programCounter.a];
	registers[programCounter.out_] = cast(size_t)(environment.stackBottom - offset);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Computes a raw host pointer to register slot `a` (`&registers[a]`).
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the pointer in
*   a = index of the register whose address is taken (the index itself, not its value)
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == cast(size_t) &environment.memory[mizu.Registers.t(0)]);
* ---
*/
void* pointerToRegister(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	registers[programCounter.out_] = cast(size_t)(registers + programCounter.a);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Copies `b` bytes from non-overlapping source address `a` to destination address `out_`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register holding the destination pointer (read, not written)
*   a = register holding the source pointer
*   b = register holding the byte count to copy
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&pointerToRegister, mizu.Registers.t(2), mizu.Registers.t(0)),
* 	mizu.Opcode(&pointerToRegister, mizu.Registers.t(3), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(4)).setImmediate(8),
* 	mizu.Opcode(&copyMemory, mizu.Registers.t(3), mizu.Registers.t(2), mizu.Registers.t(4)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 42;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 42);
* ---
*/
void* copyMemory(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	immutable byteCount = cast(size_t) registers[programCounter.b];
	assert(disjoint(registers[programCounter.out_], registers[programCounter.a], byteCount), "source and destination ranges must not overlap");

	fp.lifecycle.copy((cast(ubyte*) registers[programCounter.out_])[0 .. byteCount], (cast(const(ubyte)*) registers[programCounter.a])[0 .. byteCount]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Copies an immediate number of bytes (`b`) from non-overlapping source address `a` to destination address `out_`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register holding the destination pointer (read, not written)
*   a = register holding the source pointer
*   b = literal unsigned 16-bit byte count (not a register index)
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&pointerToRegister, mizu.Registers.t(2), mizu.Registers.t(0)),
* 	mizu.Opcode(&pointerToRegister, mizu.Registers.t(3), mizu.Registers.t(1)),
* 	mizu.Opcode(&copyMemoryImmediate, mizu.Registers.t(3), mizu.Registers.t(2), 8),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 42;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 42);
* ---
*/
void* copyMemoryImmediate(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");
	assert(disjoint(registers[programCounter.out_], registers[programCounter.a], programCounter.b), "source and destination ranges must not overlap");

	fp.lifecycle.copy((cast(ubyte*) registers[programCounter.out_])[0 .. programCounter.b], (cast(const(ubyte)*) registers[programCounter.a])[0 .. programCounter.b]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Fills `b` bytes at address `out_` with the low byte of register `a`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register holding the destination pointer (read, not written)
*   a = register holding the fill byte in its low 8 bits
*   b = register holding the number of bytes to fill
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(0xAB),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(3)).setImmediate(2),
* 	mizu.Opcode(&setMemory, mizu.Registers.t(1), mizu.Registers.t(2), mizu.Registers.t(3)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 0xABAB);
* ---
*/
void* setMemory(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	fp.pointer.fill((cast(ubyte*) registers[programCounter.out_])[0 .. cast(size_t) registers[programCounter.b]], cast(ubyte) registers[programCounter.a]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Fills an immediate number of bytes (`b`) at address `out_` with the low byte of register `a`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register holding the destination pointer (read, not written)
*   a = register holding the fill byte in its low 8 bits
*   b = literal unsigned 16-bit byte count (not a register index)
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(0xAB),
* 	mizu.Opcode(&setMemoryImmediate, mizu.Registers.t(1), mizu.Registers.t(2), 2),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 0xABAB);
* ---
*/
void* setMemoryImmediate(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	fp.pointer.fill((cast(ubyte*) registers[programCounter.out_])[0 .. programCounter.b], cast(ubyte) registers[programCounter.a]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Writes the null-terminated C string at address `a` followed by a newline to standard output.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to 0 on success, or `-1` on write failure
*   a = register holding a pointer to the null-terminated string
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&printString, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = cast(size_t) "Hello from Mizu".ptr;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(cast(long) environment.memory[mizu.Registers.t(1)] >= 0);
* ---
*/
void* printString(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	immutable printed = fp.io.writeAll(fp.io.Console.output, fp.string.sliceTerminated(cast(const(char)*) registers[programCounter.a]))
		&& fp.io.writeAll(fp.io.Console.output, "\n");
	registers[programCounter.out_] = printed ? 0 : cast(ulong) -1L;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Loads a 64-bit unsigned integer from host address `a`, safely supporting unaligned pointers.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the loaded value in
*   a = register holding the source address
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&pointerLoadU64, mizu.Registers.t(2), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 0x1_2345_6789;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 0x1_2345_6789);
* ---
*/
void* pointerLoadU64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	registers[programCounter.out_] = mizu.instructions.core.readUnaligned!ulong(cast(const(ubyte)*) registers[programCounter.a]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Stores a 64-bit unsigned integer from register `a` to host address `b`, safely supporting unaligned pointers.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to receive a copy of the stored value
*   a = register holding the value to store
*   b = register holding the destination address
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(2)),
* 	mizu.Opcode(&pointerStoreU64, 0, mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 0x1_2345_6789;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 0x1_2345_6789);
* ---
*/
void* pointerStoreU64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	immutable value = registers[programCounter.a];
	mizu.instructions.core.writeUnaligned!ulong(cast(ubyte*) registers[programCounter.b], value);
	registers[programCounter.out_] = value;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Loads a 32-bit unsigned integer from host address `a` (zero-extended to 64 bits), safely supporting unaligned pointers.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the loaded value in
*   a = register holding the source address
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&pointerLoadU32, mizu.Registers.t(2), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 0x1_2345_6789;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 0x2345_6789);
* ---
*/
void* pointerLoadU32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	registers[programCounter.out_] = mizu.instructions.core.readUnaligned!uint(cast(const(ubyte)*) registers[programCounter.a]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Stores the low 32 bits of register `a` to host address `b`, safely supporting unaligned pointers.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to receive a copy of the stored 32-bit value
*   a = register holding the value to store
*   b = register holding the destination address
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(2)),
* 	mizu.Opcode(&pointerStoreU32, 0, mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 0x1_2345_6789;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 0x2345_6789);
* ---
*/
void* pointerStoreU32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	immutable value = cast(uint) registers[programCounter.a];
	mizu.instructions.core.writeUnaligned!uint(cast(ubyte*) registers[programCounter.b], value);
	registers[programCounter.out_] = value;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Loads a 16-bit unsigned integer from host address `a` (zero-extended to 64 bits), safely supporting unaligned pointers.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the loaded value in
*   a = register holding the source address
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&pointerLoadU16, mizu.Registers.t(2), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 0x1_2345_6789;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 0x6789);
* ---
*/
void* pointerLoadU16(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	registers[programCounter.out_] = mizu.instructions.core.readUnaligned!ushort(cast(const(ubyte)*) registers[programCounter.a]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Stores the low 16 bits of register `a` to host address `b`, safely supporting unaligned pointers.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to receive a copy of the stored 16-bit value
*   a = register holding the value to store
*   b = register holding the destination address
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(2)),
* 	mizu.Opcode(&pointerStoreU16, 0, mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 0x1_2345_6789;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 0x6789);
* ---
*/
void* pointerStoreU16(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	immutable value = cast(ushort) registers[programCounter.a];
	mizu.instructions.core.writeUnaligned!ushort(cast(ubyte*) registers[programCounter.b], value);
	registers[programCounter.out_] = value;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Loads an 8-bit unsigned integer from host address `a` (zero-extended to 64 bits).
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the loaded byte in
*   a = register holding the source address
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&pointerLoadU8, mizu.Registers.t(2), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 0x1_2345_6789;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 0x89);
* ---
*/
void* pointerLoadU8(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	registers[programCounter.out_] = *cast(ubyte*) registers[programCounter.a];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Stores the low 8 bits of register `a` to host address `b`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to receive a copy of the stored byte
*   a = register holding the value to store
*   b = register holding the destination address
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(2)),
* 	mizu.Opcode(&pointerStoreU8, 0, mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 0x1_2345_6789;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 0x89);
* ---
*/
void* pointerStoreU8(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	immutable value = cast(ubyte) registers[programCounter.a];
	*cast(ubyte*) registers[programCounter.b] = value;
	registers[programCounter.out_] = value;
	mixin(mizu.opcode.nextInstruction);
}

extern(D):

// --- helpers ---

// Whether the `length` bytes at addresses `first` and `second` do not overlap.
private bool disjoint(ulong first, ulong second, size_t length) {
	if (first + length <= second) return true;
	return second + length <= first;
}

// Clamps a 64-bit byte count to `size_t.max` on 32-bit hosts so oversized requests fail allocation rather than truncating.
private size_t hostSize(ulong bytes) {
	return bytes > size_t.max ? size_t.max : cast(size_t) bytes;
}
