/**
* Mizu's core instruction set: labels and jumps, register and stack moves, comparisons, and 64-bit integer arithmetic.
*
* Every instruction implements the `mizu.opcode.Instruction` signature and finishes by mixing in `mizu.opcode.nextInstruction`, which tail-calls whatever instruction `programCounter` now points at.
*/
module mizu.instructions.core;

static import fp.io;
static import fp.lifecycle;

static import mizu.config;
static import mizu.opcode;

@nogc nothrow:

/**
* Packs the first four bytes of a label string into an unsigned 32-bit immediate for `label` and `findLabel`.
*
* Only the first four characters are significant, so longer labels that share a four-character prefix collide.
*
* Params:
*   label = ASCII label name to encode
* Returns: the 32-bit immediate value to store with `setImmediate`.
*
* Examples:
* ---
* static assert(labelToImmediate("fib") != labelToImmediate("bub"));
* static assert(labelToImmediate("threadA") == labelToImmediate("threadB"));
* ---
*/
uint labelToImmediate(scope const(char)[] label) {
	uint result = 0;
	immutable count = label.length > uint.sizeof ? uint.sizeof : label.length;
	foreach (i; 0 .. count)
		result |= cast(uint) cast(ubyte) label[i] << (i * 8);
	return result;
}

/// Sentinel null instruction that marks the end of a serialized program.
enum mizu.opcode.Instruction programEnd = null;

extern(C):

/**
* Marks a named jump target in the instruction stream for `findLabel` and `jumpTo`.
* Executes as a no-op at run time.
*
* Params:
*   immediate = 32-bit label identifier, usually produced by `labelToImmediate`
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&findLabel, mizu.Registers.t(0)).setImmediate(labelToImmediate("here")),
* 	mizu.Opcode(&label).setImmediate(labelToImmediate("here")),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == cast(ulong) &program[1]);
* ---
*/
void* label(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	mixin(mizu.opcode.nextInstruction);
}

/**
* Scans the program for a matching `label` instruction and stores its address in `out_`, or zero if not found.
*
* Searches forward from `programCounter` first and then backward, so the nearest following label wins when duplicate labels exist.
* Because this performs a linear scan at run time, cluster `findLabel` calls near program startup and cache the resulting addresses in registers.
* When `environment` has no known program bounds, the scan is bounded to `mizu.config.maximumLabelSearch` instructions in each direction.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to receive the label's `Opcode*` address (or zero if missing)
*   immediate = 32-bit label identifier to search for
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&label).setImmediate(labelToImmediate("top")),
* 	mizu.Opcode(&findLabel, mizu.Registers.t(0)).setImmediate(labelToImmediate("top")),
* 	mizu.Opcode(&findLabel, mizu.Registers.t(1)).setImmediate(labelToImmediate("none")),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == cast(ulong) &program[0]);
* assert(environment.memory[mizu.Registers.t(1)] == 0);
* ---
*/
void* findLabel(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	const start = mizu.opcode.calculateProgramStart(*environment, programCounter);
	const end = mizu.opcode.calculateProgramEnd(*environment, programCounter);
	immutable needle = mizu.opcode.immediate(*programCounter);
	registers[programCounter.out_] = 0;

	for (auto candidate = programCounter; candidate !is end; ++candidate)
		if (candidate.instruction is &label && mizu.opcode.immediate(*candidate) == needle) {
			registers[programCounter.out_] = cast(ulong) candidate;
			break;
		}
	// Checked after the body so `start` itself is examined even if the label is at index 0.
	if (registers[programCounter.out_] == 0)
		for (auto candidate = programCounter;; --candidate) {
			if (candidate.instruction is &label && mizu.opcode.immediate(*candidate) == needle) {
				registers[programCounter.out_] = cast(ulong) candidate;
				break;
			}
			if (candidate is start) break;
		}
	mixin(mizu.opcode.nextInstruction);
}

/**
* Stops execution of the current program or thread and returns `null`.
* Under `MizuNoHardwareThreads`, also marks the active coroutine context as finished so the scheduler can resume other coroutines.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*
* Returns: `null`, which ends the program.
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(1),
* 	mizu.Opcode(&halt),
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(2),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* assert(mizu.startFromEnvironment(program[], environment) is null);
* assert(environment.memory[mizu.Registers.t(0)] == 1);
* ---
*/
void* halt(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	static if (mizu.config.noHardwareThreads) {
		if (environment !is null && environment.scheduler !is null)
			environment.scheduler.contexts[environment.scheduler.currentContext].programCounter = null;
	}
	return null;
}

/**
* Prints register `a` to standard output formatted simultaneously as `u64`, `i64`, `f64`, and `f32`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to the number of bytes written, or `-1` on allocation or write failure
*   a = register holding the value to print
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(42),
* 	mizu.Opcode(&debugPrint, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] > 0);
* ---
*/
void* debugPrint(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	auto value = &registers[programCounter.a];
	immutable printed = fp.io.print("u64 = ", *value, ", i64 = ", *cast(long*) value, ", f64 = ", *cast(double*) value, ", f32 = ", *cast(float*) value, '\n');
	registers[programCounter.out_] = printed.isNull ? cast(ulong) -1L : printed.get;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Prints register `a` in 64-bit binary notation followed by the same `u64`/`i64`/`f64`/`f32` breakdown as `debugPrint`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to the number of bytes written by `debugPrint`, or `-1` on failure
*   a = register holding the value to print
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(5),
* 	mizu.Opcode(&debugPrintBinary, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] > 0);
* ---
*/
void* debugPrintBinary(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a")(*programCounter), "register index out of range");

	auto bytes = cast(const(ubyte)*) &registers[programCounter.a];

	char[8 * ulong.sizeof] bits;
	size_t at = 0;
	for (byte byteIndex = ulong.sizeof - 1; byteIndex >= 0; --byteIndex)
		for (byte bit = 7; bit >= 0; --bit)
			bits[at++] = cast(char)('0' + ((bytes[byteIndex] >> bit) & 1));
	cast(void) fp.io.print("binary = ", bits[], ", ");

	return debugPrint(programCounter, registers, environment, stackPointer);
}

/**
* Loads a 32-bit unsigned immediate into the low half of `out_`, clearing its upper 32 bits to zero.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the zero-extended immediate in
*   immediate = 32-bit unsigned constant set with `setImmediate`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(42),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 42);
* ---
*/
void* loadImmediate(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = mizu.opcode.immediate(*programCounter);
	mixin(mizu.opcode.nextInstruction);
}

/**
* ORs a 32-bit immediate into the upper 32 bits of `out_`, preserving its lower 32 bits.
*
* Pair this with `loadImmediate` to materialize a 64-bit constant; run `loadImmediate` first because it clears the upper half.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register whose upper 32 bits are updated
*   immediate = 32-bit constant shifted left by 32 bits and ORed into `out_`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(2),
* 	mizu.Opcode(&loadUpperImmediate, mizu.Registers.t(0)).setImmediate(1),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 0x1_0000_0002);
* ---
*/
void* loadUpperImmediate(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] |= cast(ulong) mizu.opcode.immediate(*programCounter) << 32;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Copies all 64 bits of register `a` into `out_`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = destination register
*   a = source register
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&convertToU64, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = ulong.max;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == ulong.max);
* ---
*/
void* convertToU64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	registers[programCounter.out_] = registers[programCounter.a];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Copies the low 32 bits of register `a` into the low 32 bits of `out_`, leaving the upper 32 bits of `out_` unchanged.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = destination register whose low 32 bits are overwritten
*   a = source register to truncate
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&convertToU32, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 0x1_2345_6789;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 0x2345_6789);
* ---
*/
void* convertToU32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	registers[programCounter.out_] = (registers[programCounter.out_] & ~ulong(uint.max)) | cast(uint) registers[programCounter.a];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Copies the low 16 bits of register `a` into the low 16 bits of `out_`, leaving the upper 48 bits of `out_` unchanged.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = destination register whose low 16 bits are overwritten
*   a = source register to truncate
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&convertToU16, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 0x1_2345;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 0x2345);
* ---
*/
void* convertToU16(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	registers[programCounter.out_] = (registers[programCounter.out_] & ~ulong(ushort.max)) | cast(ushort) registers[programCounter.a];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Copies the low 8 bits of register `a` into the low 8 bits of `out_`, leaving the upper 56 bits of `out_` unchanged.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = destination register whose low 8 bits are overwritten
*   a = source register to truncate
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&convertToU8, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 0x1234;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 0x34);
* ---
*/
void* convertToU8(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	registers[programCounter.out_] = (registers[programCounter.out_] & ~ulong(ubyte.max)) | cast(ubyte) registers[programCounter.a];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Loads a 64-bit unsigned integer from `stackPointer + a` on the stack, safely supporting unaligned offsets.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the loaded value in
*   a = register holding the byte offset from `stackPointer`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&stackPushImmediate).setImmediate(8),
* 	mizu.Opcode(&stackLoadU64, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* *cast(ulong*)(environment.stackBottom - 8) = 42;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 42);
* ---
*/
void* stackLoadU64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	registers[programCounter.out_] = readUnaligned!ulong(stackAddress(environment, stackPointer, registers[programCounter.a], ulong.sizeof));
	mixin(mizu.opcode.nextInstruction);
}

/**
* Stores a 64-bit unsigned integer from register `a` into `stackPointer + b` on the stack, safely supporting unaligned offsets.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to receive a copy of the stored value
*   a = register holding the value to store
*   b = register holding the byte offset from `stackPointer`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(42),
* 	mizu.Opcode(&stackPushImmediate).setImmediate(8),
* 	mizu.Opcode(&stackStoreU64, 0, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(*cast(ulong*)(environment.stackBottom - 8) == 42);
* ---
*/
void* stackStoreU64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	immutable value = registers[programCounter.a];
	writeUnaligned!ulong(stackAddress(environment, stackPointer, registers[programCounter.b], ulong.sizeof), value);
	registers[programCounter.out_] = value;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Loads a 32-bit unsigned integer from `stackPointer + a` on the stack (zero-extended to 64 bits), safely supporting unaligned offsets.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the loaded value in
*   a = register holding the byte offset from `stackPointer`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&stackPushImmediate).setImmediate(4),
* 	mizu.Opcode(&stackLoadU32, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* *cast(uint*)(environment.stackBottom - 4) = 42;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 42);
* ---
*/
void* stackLoadU32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	registers[programCounter.out_] = readUnaligned!uint(stackAddress(environment, stackPointer, registers[programCounter.a], uint.sizeof));
	mixin(mizu.opcode.nextInstruction);
}

/**
* Stores the low 32 bits of register `a` into `stackPointer + b` on the stack, safely supporting unaligned offsets.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to receive a copy of the truncated 32-bit value
*   a = register holding the value to store
*   b = register holding the byte offset from `stackPointer`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(42),
* 	mizu.Opcode(&stackPushImmediate).setImmediate(4),
* 	mizu.Opcode(&stackStoreU32, 0, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(*cast(uint*)(environment.stackBottom - 4) == 42);
* ---
*/
void* stackStoreU32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	immutable value = cast(uint) registers[programCounter.a];
	writeUnaligned!uint(stackAddress(environment, stackPointer, registers[programCounter.b], uint.sizeof), value);
	registers[programCounter.out_] = value;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Loads a 16-bit unsigned integer from `stackPointer + a` on the stack (zero-extended to 64 bits), safely supporting unaligned offsets.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the loaded value in
*   a = register holding the byte offset from `stackPointer`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&stackPushImmediate).setImmediate(2),
* 	mizu.Opcode(&stackLoadU16, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* *cast(ushort*)(environment.stackBottom - 2) = 42;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 42);
* ---
*/
void* stackLoadU16(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	registers[programCounter.out_] = readUnaligned!ushort(stackAddress(environment, stackPointer, registers[programCounter.a], ushort.sizeof));
	mixin(mizu.opcode.nextInstruction);
}

/**
* Stores the low 16 bits of register `a` into `stackPointer + b` on the stack, safely supporting unaligned offsets.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to receive a copy of the truncated 16-bit value
*   a = register holding the value to store
*   b = register holding the byte offset from `stackPointer`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(42),
* 	mizu.Opcode(&stackPushImmediate).setImmediate(2),
* 	mizu.Opcode(&stackStoreU16, 0, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(*cast(ushort*)(environment.stackBottom - 2) == 42);
* ---
*/
void* stackStoreU16(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	immutable value = cast(ushort) registers[programCounter.a];
	writeUnaligned!ushort(stackAddress(environment, stackPointer, registers[programCounter.b], ushort.sizeof), value);
	registers[programCounter.out_] = value;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Loads an 8-bit unsigned integer from `stackPointer + a` on the stack (zero-extended to 64 bits).
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the loaded byte in
*   a = register holding the byte offset from `stackPointer`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&stackPushImmediate).setImmediate(1),
* 	mizu.Opcode(&stackLoadU8, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.stackBottom[-1] = 42;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 42);
* ---
*/
void* stackLoadU8(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	registers[programCounter.out_] = *stackAddress(environment, stackPointer, registers[programCounter.a], ubyte.sizeof);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Stores the low 8 bits of register `a` into `stackPointer + b` on the stack.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to receive a copy of the stored byte
*   a = register holding the value to store
*   b = register holding the byte offset from `stackPointer`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(42),
* 	mizu.Opcode(&stackPushImmediate).setImmediate(1),
* 	mizu.Opcode(&stackStoreU8, 0, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.stackBottom[-1] == 42);
* ---
*/
void* stackStoreU8(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	immutable value = cast(ubyte) registers[programCounter.a];
	*stackAddress(environment, stackPointer, registers[programCounter.b], ubyte.sizeof) = value;
	registers[programCounter.out_] = value;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Reserves `a` bytes on the stack by subtracting `a` from `stackPointer`.
* Traps with `TrapCode.stackOverflow` if the request exceeds remaining stack space.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   a = register holding how many bytes to reserve
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(8),
* 	mizu.Opcode(&stackPush, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(1)).setImmediate(42),
* 	mizu.Opcode(&stackStoreU64, 0, mizu.Registers.t(1), mizu.Registers.zero),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(*cast(ulong*)(environment.stackBottom - 8) == 42);
* ---
*/
void* stackPush(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a")(*programCounter), "register index out of range");

	immutable amount = registers[programCounter.a];
	immutable bool trapped = amount > cast(size_t)(stackPointer - environment.stackBoundary);
	if (trapped)
		mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.stackOverflow, "Stack overflow.");
	else
		stackPointer -= amount;
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Reserves an immediate number of bytes on the stack by subtracting `immediate` from `stackPointer`.
* Traps with `TrapCode.stackOverflow` if the request exceeds remaining stack space.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   immediate = number of bytes to reserve
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&stackPushImmediate).setImmediate(8),
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(42),
* 	mizu.Opcode(&stackStoreU64, 0, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(*cast(ulong*)(environment.stackBottom - 8) == 42);
* ---
*/
void* stackPushImmediate(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	immutable amount = mizu.opcode.immediate(*programCounter);
	immutable bool trapped = amount > cast(size_t)(stackPointer - environment.stackBoundary);
	if (trapped)
		mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.stackOverflow, "Stack overflow.");
	else
		stackPointer -= amount;
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Releases `a` bytes from the stack by adding `a` to `stackPointer`.
* Traps with `TrapCode.stackUnderflow` if `a` exceeds the bytes currently pushed.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   a = register holding how many bytes to release
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&stackPushImmediate).setImmediate(16),
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(8),
* 	mizu.Opcode(&stackPop, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(1)).setImmediate(42),
* 	mizu.Opcode(&stackStoreU64, 0, mizu.Registers.t(1), mizu.Registers.zero),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(*cast(ulong*)(environment.stackBottom - 8) == 42);
* ---
*/
void* stackPop(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a")(*programCounter), "register index out of range");

	immutable amount = registers[programCounter.a];
	immutable bool trapped = amount > cast(size_t)(environment.stackBottom - stackPointer);
	if (trapped)
		mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.stackUnderflow, "Stack underflow.");
	else
		stackPointer += amount;
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Releases an immediate number of bytes from the stack by adding `immediate` to `stackPointer`.
* Traps with `TrapCode.stackUnderflow` if `immediate` exceeds the bytes currently pushed.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   immediate = number of bytes to release
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&stackPushImmediate).setImmediate(16),
* 	mizu.Opcode(&stackPopImmediate).setImmediate(8),
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(42),
* 	mizu.Opcode(&stackStoreU64, 0, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(*cast(ulong*)(environment.stackBottom - 8) == 42);
* ---
*/
void* stackPopImmediate(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	immutable amount = mizu.opcode.immediate(*programCounter);
	immutable bool trapped = amount > cast(size_t)(environment.stackBottom - stackPointer);
	if (trapped)
		mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.stackUnderflow, "Stack underflow.");
	else
		stackPointer += amount;
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Computes the byte offset from `stackPointer` to a position measured upward from `stackBottom`, for use with stack loads and stores.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `(stackBottom - a) - stackPointer` in
*   a = register holding a signed byte distance above `stackBottom`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&stackPushImmediate).setImmediate(16),
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(8),
* 	mizu.Opcode(&offsetOfStackBottom, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 8);
* ---
*/
void* offsetOfStackBottom(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	immutable offset = *cast(long*) &registers[programCounter.a];
	const bottom = environment.stackBottom - offset;
	assert(onStack(environment, bottom, 0), "stack-bottom offset falls outside the stack");
	registers[programCounter.out_] = cast(ulong)(bottom - stackPointer);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Jumps by a signed instruction offset stored in register `a`, saving the return address `programCounter + 1` in `out_`.
* Zero re-executes this instruction, one falls through, and negative offsets jump backward.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `programCounter + 1` in (use `Registers.zero` to discard)
*   a = register holding the signed instruction offset
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(2),
* 	mizu.Opcode(&jumpRelative, mizu.Registers.t(2), mizu.Registers.t(0)),
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(1)).setImmediate(1),
* 	mizu.Opcode(&halt),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 0);
* assert(environment.memory[mizu.Registers.t(2)] == cast(ulong) &program[2]);
* ---
*/
void* jumpRelative(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	immutable offset = *cast(long*) &registers[programCounter.a];
	registers[programCounter.out_] = cast(ulong)(programCounter + 1);
	programCounter += offset - 1;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Jumps by a signed 32-bit immediate instruction offset, saving the return address `programCounter + 1` in `out_`.
* Zero re-executes this instruction, one falls through, and negative offsets jump backward.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `programCounter + 1` in (use `Registers.zero` to discard)
*   immediate = signed 32-bit instruction offset set with `setImmediateSigned`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate, setImmediateSigned;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&jumpRelativeImmediate).setImmediateSigned(2),
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(1),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 0);
* ---
*/
void* jumpRelativeImmediate(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = cast(ulong)(programCounter + 1);
	programCounter += mizu.opcode.immediateSigned(*programCounter) - 1;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Jumps to an absolute instruction pointer in register `a` (typically from `findLabel` or a saved return address), saving `programCounter + 1` in `out_`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `programCounter + 1` in (use `Registers.zero` for tail jumps or returns)
*   a = register holding the destination `Opcode*`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&findLabel, mizu.Registers.t(0)).setImmediate(labelToImmediate("end")),
* 	mizu.Opcode(&jumpTo, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(1)).setImmediate(1),
* 	mizu.Opcode(&label).setImmediate(labelToImmediate("end")),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 0);
* ---
*/
void* jumpTo(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	auto target = cast(mizu.opcode.Opcode*) registers[programCounter.a];
	registers[programCounter.out_] = cast(ulong)(programCounter + 1);
	programCounter = target - 1;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Jumps by signed instruction offset `b` when condition register `a` is non-zero, saving `programCounter + 1` in `out_`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `programCounter + 1` in
*   a = condition register; zero skips the jump
*   b = register holding the signed instruction offset
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(1),
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(1)).setImmediate(2),
* 	mizu.Opcode(&branchRelative, 0, mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(2)).setImmediate(1),
* 	mizu.Opcode(&halt),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 0);
* ---
*/
void* branchRelative(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	immutable condition = registers[programCounter.a];
	immutable offset = *cast(long*) &registers[programCounter.b];
	registers[programCounter.out_] = cast(ulong)(programCounter + 1);
	if (condition)
		programCounter += offset - 1;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Jumps by a signed 16-bit immediate offset in `b` when condition register `a` is non-zero, saving `programCounter + 1` in `out_`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `programCounter + 1` in
*   a = condition register; zero skips the jump
*   b = signed 16-bit instruction offset set with `setBranchImmediate`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setBranchImmediate, setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&branchRelativeImmediate, 0, mizu.Registers.zero).setBranchImmediate(2),
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(1),
* 	mizu.Opcode(&halt),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 1);
* ---
*/
void* branchRelativeImmediate(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	immutable condition = registers[programCounter.a];
	registers[programCounter.out_] = cast(ulong)(programCounter + 1);
	if (condition)
		programCounter += mizu.opcode.branchImmediate(*programCounter) - 1;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Jumps to absolute instruction pointer `b` when condition register `a` is non-zero, saving `programCounter + 1` in `out_`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `programCounter + 1` in
*   a = condition register; zero skips the jump
*   b = register holding the destination `Opcode*`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&findLabel, mizu.Registers.t(0)).setImmediate(labelToImmediate("end")),
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(1)).setImmediate(1),
* 	mizu.Opcode(&branchTo, 0, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(2)).setImmediate(1),
* 	mizu.Opcode(&label).setImmediate(labelToImmediate("end")),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 0);
* ---
*/
void* branchTo(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	immutable condition = registers[programCounter.a];
	auto target = cast(mizu.opcode.Opcode*) registers[programCounter.b];
	registers[programCounter.out_] = cast(ulong)(programCounter + 1);
	if (condition)
		programCounter = target - 1;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Sets `out_` to 1 if `a == b`, or 0 otherwise.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to `a == b`
*   a = first register to compare
*   b = second register to compare
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&setIfEqual, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&setIfEqual, mizu.Registers.t(3), mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 5;
* environment.memory[mizu.Registers.t(1)] = 5;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* assert(environment.memory[mizu.Registers.t(3)] == 0);
* ---
*/
void* setIfEqual(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = registers[programCounter.a] == registers[programCounter.b];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Sets `out_` to 1 if `a != b`, or 0 otherwise.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to `a != b`
*   a = first register to compare
*   b = second register to compare
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&setIfNotEqual, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&setIfNotEqual, mizu.Registers.t(3), mizu.Registers.t(0), mizu.Registers.t(0)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 5;
* environment.memory[mizu.Registers.t(1)] = 6;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* assert(environment.memory[mizu.Registers.t(3)] == 0);
* ---
*/
void* setIfNotEqual(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = registers[programCounter.a] != registers[programCounter.b];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Sets `out_` to 1 if `a < b` as unsigned 64-bit integers, or 0 otherwise.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to `a < b` (unsigned)
*   a = first register to compare
*   b = second register to compare
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&setIfLess, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&setIfLess, mizu.Registers.t(3), mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 1;
* environment.memory[mizu.Registers.t(1)] = -1;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* assert(environment.memory[mizu.Registers.t(3)] == 0);
* ---
*/
void* setIfLess(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = registers[programCounter.a] < registers[programCounter.b];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Sets `out_` to 1 if `a < b` as signed two's-complement 64-bit integers, or 0 otherwise.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to `a < b` (signed)
*   a = first register to compare
*   b = second register to compare
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&setIfLessSigned, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = -1;
* environment.memory[mizu.Registers.t(1)] = 1;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* ---
*/
void* setIfLessSigned(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = *cast(long*) &registers[programCounter.a] < *cast(long*) &registers[programCounter.b];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Sets `out_` to 1 if `a >= b` as unsigned 64-bit integers, or 0 otherwise.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to `a >= b` (unsigned)
*   a = first register to compare
*   b = second register to compare
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&setIfGreaterEqual, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(0)),
* 	mizu.Opcode(&setIfGreaterEqual, mizu.Registers.t(3), mizu.Registers.zero, mizu.Registers.t(0)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 5;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* assert(environment.memory[mizu.Registers.t(3)] == 0);
* ---
*/
void* setIfGreaterEqual(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = registers[programCounter.a] >= registers[programCounter.b];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Sets `out_` to 1 if `a >= b` as signed two's-complement 64-bit integers, or 0 otherwise.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to `a >= b` (signed)
*   a = first register to compare
*   b = second register to compare
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&setIfGreaterEqualSigned, mizu.Registers.t(2), mizu.Registers.zero, mizu.Registers.t(0)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = -1;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* ---
*/
void* setIfGreaterEqualSigned(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = *cast(long*) &registers[programCounter.a] >= *cast(long*) &registers[programCounter.b];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Adds two 64-bit integers with wraparound arithmetic.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `a + b` in
*   a = first operand register
*   b = second operand register
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(0)).setImmediate(40),
* 	mizu.Opcode(&loadImmediate, mizu.Registers.t(1)).setImmediate(2),
* 	mizu.Opcode(&add, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 42);
* ---
*/
void* add(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = registers[programCounter.a] + registers[programCounter.b];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Subtracts `b` from `a` with 64-bit wraparound arithmetic.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `a - b` in
*   a = minuend register
*   b = subtrahend register
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&subtract, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 44;
* environment.memory[mizu.Registers.t(1)] = 2;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 42);
* ---
*/
void* subtract(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = registers[programCounter.a] - registers[programCounter.b];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Multiplies `a` by `b` with 64-bit wraparound arithmetic.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `a * b` in
*   a = first factor register
*   b = second factor register
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&multiply, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 6;
* environment.memory[mizu.Registers.t(1)] = 7;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 42);
* ---
*/
void* multiply(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = registers[programCounter.a] * registers[programCounter.b];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Divides `a` by `b` as unsigned 64-bit integers.
* Traps with `TrapCode.divisionByZero` if `b` is zero.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `a / b` in
*   a = dividend register
*   b = non-zero divisor register
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&divide, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 85;
* environment.memory[mizu.Registers.t(1)] = 2;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 42);
* ---
*/
void* divide(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	immutable bool trapped = registers[programCounter.b] == 0;
	if (trapped)
		mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.divisionByZero, "Unsigned division by zero.");
	else
		registers[programCounter.out_] = registers[programCounter.a] / registers[programCounter.b];
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Computes the unsigned 64-bit remainder of dividing `a` by `b`.
* Traps with `TrapCode.divisionByZero` if `b` is zero.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `a % b` in
*   a = dividend register
*   b = non-zero divisor register
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&remainder, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 142;
* environment.memory[mizu.Registers.t(1)] = 100;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 42);
* ---
*/
void* remainder(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	immutable bool trapped = registers[programCounter.b] == 0;
	if (trapped)
		mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.divisionByZero, "Unsigned remainder by zero.");
	else
		registers[programCounter.out_] = registers[programCounter.a] % registers[programCounter.b];
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Shifts `a` left by `b & 63` bits, matching RISC-V and WebAssembly shift masking.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `a << (b & 63)` in
*   a = value register
*   b = shift amount register (masked to 0..63)
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&shiftLeft, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 21;
* environment.memory[mizu.Registers.t(1)] = 1;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 42);
* ---
*/
void* shiftLeft(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = registers[programCounter.a] << (registers[programCounter.b] & shiftAmountMask);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Shifts `a` logically right by `b & 63` bits, filling high bits with zeros.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `a >>> (b & 63)` in
*   a = value register
*   b = shift amount register (masked to 0..63)
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&shiftRightLogical, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = ulong.max;
* environment.memory[mizu.Registers.t(1)] = 63;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* ---
*/
void* shiftRightLogical(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = registers[programCounter.a] >> (registers[programCounter.b] & shiftAmountMask);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Shifts `a` arithmetically right by `b & 63` bits, replicating the sign bit into vacated high bits.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `cast(long) a >> (b & 63)` in
*   a = signed value register
*   b = shift amount register (masked to 0..63)
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&shiftRightArithmetic, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = -84;
* environment.memory[mizu.Registers.t(1)] = 1;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(cast(long) environment.memory[mizu.Registers.t(2)] == -42);
* ---
*/
void* shiftRightArithmetic(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = *cast(long*) &registers[programCounter.a] >> (registers[programCounter.b] & shiftAmountMask);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Computes the bitwise exclusive-OR of `a` and `b`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `a ^ b` in
*   a = first operand register
*   b = second operand register
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&bitwiseXor, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 0b1100;
* environment.memory[mizu.Registers.t(1)] = 0b1010;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 0b0110);
* ---
*/
void* bitwiseXor(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = registers[programCounter.a] ^ registers[programCounter.b];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Computes the bitwise AND of `a` and `b`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `a & b` in
*   a = first operand register
*   b = second operand register
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&bitwiseAnd, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 0b1100;
* environment.memory[mizu.Registers.t(1)] = 0b1010;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 0b1000);
* ---
*/
void* bitwiseAnd(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = registers[programCounter.a] & registers[programCounter.b];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Computes the bitwise OR of `a` and `b`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `a | b` in
*   a = first operand register
*   b = second operand register
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&bitwiseOr, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 0b1100;
* environment.memory[mizu.Registers.t(1)] = 0b1010;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 0b1110);
* ---
*/
void* bitwiseOr(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = registers[programCounter.a] | registers[programCounter.b];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Divides `a` by `b` as signed two's-complement 64-bit integers, truncating toward zero.
* Traps with `TrapCode.divisionByZero` if `b` is zero, or `TrapCode.signedOverflow` on `long.min / -1`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `cast(long) a / cast(long) b` in
*   a = signed dividend register
*   b = signed non-zero divisor register
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&divideSigned, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = cast(ulong) -85L;
* environment.memory[mizu.Registers.t(1)] = 2;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(cast(long) environment.memory[mizu.Registers.t(2)] == -42);
* ---
*/
void* divideSigned(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	immutable dividend = *cast(long*) &registers[programCounter.a];
	immutable divisor = *cast(long*) &registers[programCounter.b];
	bool trapped = false;
	if (divisor == 0) {
		mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.divisionByZero, "Signed division by zero.");
		trapped = true;
	} else if (dividend == long.min && divisor == -1) {
		mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.signedOverflow, "Signed division overflow.");
		trapped = true;
	} else
		registers[programCounter.out_] = cast(ulong)(dividend / divisor);
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Computes the signed 64-bit remainder of dividing `a` by `b` (matching the sign of the dividend).
* Traps with `TrapCode.divisionByZero` if `b` is zero, or `TrapCode.signedOverflow` on `long.min % -1`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `cast(long) a % cast(long) b` in
*   a = signed dividend register
*   b = signed non-zero divisor register
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&remainderSigned, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = cast(ulong) -142L;
* environment.memory[mizu.Registers.t(1)] = 100;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(cast(long) environment.memory[mizu.Registers.t(2)] == -42);
* ---
*/
void* remainderSigned(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	immutable dividend = *cast(long*) &registers[programCounter.a];
	immutable divisor = *cast(long*) &registers[programCounter.b];
	bool trapped = false;
	if (divisor == 0) {
		mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.divisionByZero, "Signed remainder by zero.");
		trapped = true;
	} else if (dividend == long.min && divisor == -1) {
		mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.signedOverflow, "Signed remainder overflow.");
		trapped = true;
	} else
		registers[programCounter.out_] = cast(ulong)(dividend % divisor);
	mixin(mizu.opcode.nextOrTrap);
}

extern(D):

// --- package helpers ---

/// Reads a `Value` from an arbitrarily aligned address without undefined behavior.
package(mizu) Value readUnaligned(Value)(const(ubyte)* address) @trusted {
	assert(address !is null, "read address must not be null");

	Value value = 0;
	fp.lifecycle.copy((cast(ubyte*) &value)[0 .. Value.sizeof], address[0 .. Value.sizeof]);
	return value;
}

/// Writes `value` to an arbitrarily aligned address without undefined behavior.
package(mizu) void writeUnaligned(Value)(ubyte* address, Value value) @trusted {
	assert(address !is null, "write address must not be null");

	fp.lifecycle.copy(address[0 .. Value.sizeof], (cast(const(ubyte)*) &value)[0 .. Value.sizeof]);
}

// --- helpers ---

// The bits of a shift amount the shift instructions use, so a shift by 64 or more wraps modulo 64 instead of being undefined.
private enum ulong shiftAmountMask = mizu.opcode.registerBits - 1;

// Whether `size` bytes starting at `address` lie completely inside the stack region (`[stackBoundary, stackBottom]`).
private bool onStack(const mizu.opcode.RegistersAndStack* environment, const(ubyte)* address, size_t size) {
	return address >= environment.stackBoundary && address <= environment.stackBottom && size <= cast(size_t)(environment.stackBottom - address);
}

// Computes `stackPointer + offset` and asserts that `size` bytes at that address remain inside the stack.
private ubyte* stackAddress(const mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer, ulong offset, size_t size) {
	ubyte* address = stackPointer + offset;

	assert(onStack(environment, address, size), "stack access is out of bounds");
	return address;
}


@safe unittest {
	static assert(labelToImmediate("fib") == labelToImmediate("fib"), "identical labels should encode identically");
	static assert(labelToImmediate("fib") != labelToImmediate("bub"), "distinct labels should encode differently");
	// Only the first four characters matter.
	static assert(labelToImmediate("threadA") == labelToImmediate("threadB"), "labels sharing a 4-byte prefix should encode identically");
}

@system unittest {
	// The stack runs from `stackBoundary` inclusive to `stackBottom` exclusive, so an access must end at or before the bottom.
	mizu.opcode.RegistersAndStack environment;
	mizu.opcode.setupEnvironment(environment);
	assert(onStack(&environment, environment.stackBoundary, ulong.sizeof), "ulong at stackBoundary should be on stack");
	assert(onStack(&environment, environment.stackBottom - ulong.sizeof, ulong.sizeof), "ulong ending at stackBottom should be on stack");
	assert(onStack(&environment, environment.stackBottom, 0), "zero-byte slice at stackBottom should be on stack");
	assert(!onStack(&environment, environment.stackBottom, 1), "byte at stackBottom should be out of bounds");
	assert(!onStack(&environment, environment.stackBottom - 4, ulong.sizeof), "ulong crossing stackBottom should be out of bounds");
	assert(!onStack(&environment, environment.stackBoundary - 1, 1), "byte before stackBoundary should be out of bounds");
}

@system unittest {
	// Jumps and branches read their operands before writing `out_`, so `out_` may alias an operand register.
	static immutable mizu.opcode.Opcode[9] program = [
		mizu.opcode.setBranchImmediate(mizu.opcode.Opcode(&branchRelativeImmediate, mizu.opcode.Registers.zero, mizu.opcode.Registers.zero), 2),
		mizu.opcode.setImmediate(mizu.opcode.Opcode(&loadImmediate, mizu.opcode.Registers.t(0)), 1),
		mizu.opcode.Opcode(&branchTo, mizu.opcode.Registers.zero, mizu.opcode.Registers.zero, mizu.opcode.Registers.zero),
		mizu.opcode.setImmediate(mizu.opcode.Opcode(&loadImmediate, mizu.opcode.Registers.t(1)), 1),
		mizu.opcode.setImmediate(mizu.opcode.Opcode(&findLabel, mizu.opcode.Registers.t(2)), labelToImmediate("end")),
		mizu.opcode.Opcode(&jumpTo, mizu.opcode.Registers.t(2), mizu.opcode.Registers.t(2)),
		mizu.opcode.Opcode(&halt),
		mizu.opcode.setImmediate(mizu.opcode.Opcode(&label), labelToImmediate("end")),
		mizu.opcode.Opcode(&halt),
	];

	mizu.opcode.RegistersAndStack environment;
	mizu.opcode.setupEnvironment(environment, program[]);
	assert(mizu.opcode.startFromEnvironment(program[], environment) is null, "program should halt cleanly");
	assert(environment.memory[mizu.opcode.Registers.t(0)] == 1, "first skipped branch should fall through");
	assert(environment.memory[mizu.opcode.Registers.t(1)] == 1, "second skipped branch should fall through");
	assert(environment.memory[mizu.opcode.Registers.t(2)] == cast(ulong) &program[6], "jumpTo should save return address");
}
