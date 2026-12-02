/**
* Atomic instructions on 64 bit values, held either in registers or in memory a register points at.
*
* `a` names the register to update, `b` the register holding the operand, and `out_` receives the value `a` held before the instruction.
* Each instruction has a `Pointer` twin that instead updates the memory `a` points at, which is how threads forked by `mizu.instructions.parallel`, each with its own copy of the registers, share a value.
* Every access is sequentially consistent.
*
* Like `mizu.instructions.unsafe`'s pointer instructions, the `Pointer` twins check nothing beyond alignment: the address may be a host allocation from `allocate`, anywhere on Mizu's stack, or a register from `pointerToRegister`.
*/
module mizu.instructions.atomic;

static import bc.platform;
static import core.atomic;
static import mizu.opcode;

@nogc nothrow:

extern(C):

/**
* Orders every memory access before this instruction ahead of every access after it, as seen by other threads.
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [mizu.Opcode(&atomicFence), mizu.Opcode(&mizu.halt)];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* ---
*/
void* atomicFence(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	core.atomic.atomicFence();
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically copies one register into another.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the copy in
*   a = register to read
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(42),
* 	mizu.Opcode(&atomicLoad, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 42);
* ---
*/
void* atomicLoad(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = core.atomic.atomicLoad(*cell(registers, programCounter.a));
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically overwrites a register with another's value.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store another copy of `b` in
*   a = register to overwrite
*   b = register holding the value to store
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(42),
* 	mizu.Opcode(&atomicStore, 0, mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 42);
* ---
*/
void* atomicStore(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	immutable value = registers[programCounter.b];
	core.atomic.atomicStore(*cell(registers, programCounter.a), value);
	registers[programCounter.out_] = value;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically overwrites a register with another's value, keeping the value it held.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value `a` held before in
*   a = register to overwrite
*   b = register holding the value to store
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(1),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(2),
* 	mizu.Opcode(&atomicExchange, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* assert(environment.memory[mizu.Registers.t(0)] == 2);
* ---
*/
void* atomicExchange(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = core.atomic.atomicExchange(cell(registers, programCounter.a), registers[programCounter.b]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically overwrites a register with another's value, but only if it holds the value expected.
*
* Like RISC-V's `amocas.d`, `out_` is read as well as written: it holds the expected value going in and the value `a` held coming out.
* The store happened exactly when the two are equal, so keep a copy of the expected value to compare against.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register holding the expected value, overwritten with the value `a` held before
*   a = register to overwrite
*   b = register holding the value to store
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(1),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(2),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(1),
* 	mizu.Opcode(&atomicCompareExchange, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&atomicCompareExchange, mizu.Registers.t(3), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 2); // The first expected 1 and stored 2.
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* assert(environment.memory[mizu.Registers.t(3)] == 2); // The second expected 0, so stored nothing.
* ---
*/
void* atomicCompareExchange(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	ulong expected = registers[programCounter.out_];
	cast(void) core.atomic.cas(cell(registers, programCounter.a), &expected, registers[programCounter.b]);
	registers[programCounter.out_] = expected;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically adds one register's value to another.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value `a` held before in
*   a = register to add to
*   b = register holding the value to add
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(40),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(2),
* 	mizu.Opcode(&atomicFetchAdd, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 40);
* assert(environment.memory[mizu.Registers.t(0)] == 42);
* ---
*/
void* atomicFetchAdd(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	// `core.atomic.atomicFetchAdd` takes a `size_t`, too narrow on 32 bit targets; wrapping arithmetic recovers the old value from the new.
	immutable operand = registers[programCounter.b];
	registers[programCounter.out_] = core.atomic.atomicOp!"+="(*cell(registers, programCounter.a), operand) - operand;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically subtracts one register's value from another.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value `a` held before in
*   a = register to subtract from
*   b = register holding the value to subtract
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(44),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(2),
* 	mizu.Opcode(&atomicFetchSubtract, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 44);
* assert(environment.memory[mizu.Registers.t(0)] == 42);
* ---
*/
void* atomicFetchSubtract(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	immutable operand = registers[programCounter.b];
	registers[programCounter.out_] = core.atomic.atomicOp!"-="(*cell(registers, programCounter.a), operand) + operand;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically ands one register's value into another.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value `a` held before in
*   a = register to update
*   b = register holding the value to and with
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0b1100),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(0b1010),
* 	mizu.Opcode(&atomicFetchAnd, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 0b1100);
* assert(environment.memory[mizu.Registers.t(0)] == 0b1000);
* ---
*/
void* atomicFetchAnd(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = fetchCombine!((current, operand) => current & operand)(cell(registers, programCounter.a), registers[programCounter.b]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically ors one register's value into another.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value `a` held before in
*   a = register to update
*   b = register holding the value to or with
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0b1100),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(0b1010),
* 	mizu.Opcode(&atomicFetchOr, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 0b1100);
* assert(environment.memory[mizu.Registers.t(0)] == 0b1110);
* ---
*/
void* atomicFetchOr(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = fetchCombine!((current, operand) => current | operand)(cell(registers, programCounter.a), registers[programCounter.b]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically exclusive-ors one register's value into another.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value `a` held before in
*   a = register to update
*   b = register holding the value to exclusive-or with
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0b1100),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(0b1010),
* 	mizu.Opcode(&atomicFetchXor, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 0b1100);
* assert(environment.memory[mizu.Registers.t(0)] == 0b0110);
* ---
*/
void* atomicFetchXor(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = fetchCombine!((current, operand) => current ^ operand)(cell(registers, programCounter.a), registers[programCounter.b]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically replaces a register with the smaller of it and another register, comparing both as unsigned.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value `a` held before in
*   a = register to update
*   b = register holding the value to compare with
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(7),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(3),
* 	mizu.Opcode(&atomicFetchMin, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 7);
* assert(environment.memory[mizu.Registers.t(0)] == 3);
* ---
*/
void* atomicFetchMin(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = fetchCombine!((current, operand) => current < operand ? current : operand)(cell(registers, programCounter.a), registers[programCounter.b]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically replaces a register with the larger of it and another register, comparing both as unsigned.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value `a` held before in
*   a = register to update
*   b = register holding the value to compare with
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(3),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(7),
* 	mizu.Opcode(&atomicFetchMax, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 3);
* assert(environment.memory[mizu.Registers.t(0)] == 7);
* ---
*/
void* atomicFetchMax(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = fetchCombine!((current, operand) => current > operand ? current : operand)(cell(registers, programCounter.a), registers[programCounter.b]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically replaces a register with the smaller of it and another register, comparing both as signed.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value `a` held before in
*   a = register to update
*   b = register holding the value to compare with
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(3),
* 	mizu.Opcode(&atomicFetchMinSigned, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(1)] = -7L;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 3);
* assert(cast(long) environment.memory[mizu.Registers.t(0)] == -7);
* ---
*/
void* atomicFetchMinSigned(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = fetchCombine!((current, operand) => cast(long) current < cast(long) operand ? current : operand)(cell(registers, programCounter.a), registers[programCounter.b]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically replaces a register with the larger of it and another register, comparing both as signed.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value `a` held before in
*   a = register to update
*   b = register holding the value to compare with
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(7),
* 	mizu.Opcode(&atomicFetchMaxSigned, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = -3L;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(cast(long) environment.memory[mizu.Registers.t(2)] == -3);
* assert(environment.memory[mizu.Registers.t(0)] == 7);
* ---
*/
void* atomicFetchMaxSigned(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = fetchCombine!((current, operand) => cast(long) current > cast(long) operand ? current : operand)(cell(registers, programCounter.a), registers[programCounter.b]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically loads a 64 bit integer from the memory a register points at.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the result in
*   a = register holding the address to read, which must be 8 byte aligned
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(42),
* 	mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&atomicLoadPointer, mizu.Registers.t(2), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 42);
* ---
*/
void* atomicLoadPointer(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = core.atomic.atomicLoad(*pointee(registers, programCounter.a));
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically copies a register's value into the memory a register points at.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store another copy of `b` in
*   a = register holding the address to write, which must be 8 byte aligned
*   b = register holding the value to store
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(42),
* 	mizu.Opcode(&atomicStorePointer, 0, mizu.Registers.t(1), mizu.Registers.t(2)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 42);
* ---
*/
void* atomicStorePointer(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	immutable value = registers[programCounter.b];
	core.atomic.atomicStore(*pointee(registers, programCounter.a), value);
	registers[programCounter.out_] = value;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically swaps a register's value into the memory a register points at.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value the memory held before in
*   a = register holding the address to swap with, which must be 8 byte aligned
*   b = register holding the value to store
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(1),
* 	mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(2),
* 	mizu.Opcode(&atomicExchangePointer, mizu.Registers.t(3), mizu.Registers.t(1), mizu.Registers.t(2)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(3)] == 1);
* assert(environment.memory[mizu.Registers.t(0)] == 2);
* ---
*/
void* atomicExchangePointer(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = core.atomic.atomicExchange(pointee(registers, programCounter.a), registers[programCounter.b]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically stores a register's value into the memory a register points at, but only if that memory holds the value expected.
*
* As with `atomicCompareExchange`, `out_` holds the expected value going in and the value the memory held coming out.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register holding the expected value, overwritten with the value the memory held before
*   a = register holding the address to update, which must be 8 byte aligned
*   b = register holding the value to store
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[7] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(1),
* 	mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(2),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(3)).setImmediate(1),
* 	mizu.Opcode(&atomicCompareExchangePointer, mizu.Registers.t(3), mizu.Registers.t(1), mizu.Registers.t(2)),
* 	mizu.Opcode(&atomicCompareExchangePointer, mizu.Registers.t(4), mizu.Registers.t(1), mizu.Registers.t(2)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 2); // The first expected 1 and stored 2.
* assert(environment.memory[mizu.Registers.t(3)] == 1);
* assert(environment.memory[mizu.Registers.t(4)] == 2); // The second expected 0, so stored nothing.
* ---
*/
void* atomicCompareExchangePointer(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	ulong expected = registers[programCounter.out_];
	cast(void) core.atomic.cas(pointee(registers, programCounter.a), &expected, registers[programCounter.b]);
	registers[programCounter.out_] = expected;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically adds a register's value to the memory a register points at.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value the memory held before in
*   a = register holding the address to update, which must be 8 byte aligned
*   b = register holding the value to add
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(40),
* 	mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(2),
* 	mizu.Opcode(&atomicFetchAddPointer, mizu.Registers.t(3), mizu.Registers.t(1), mizu.Registers.t(2)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(3)] == 40);
* assert(environment.memory[mizu.Registers.t(0)] == 42);
* ---
*/
void* atomicFetchAddPointer(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	immutable operand = registers[programCounter.b];
	registers[programCounter.out_] = core.atomic.atomicOp!"+="(*pointee(registers, programCounter.a), operand) - operand;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically subtracts a register's value from the memory a register points at.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value the memory held before in
*   a = register holding the address to update, which must be 8 byte aligned
*   b = register holding the value to subtract
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(44),
* 	mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(2),
* 	mizu.Opcode(&atomicFetchSubtractPointer, mizu.Registers.t(3), mizu.Registers.t(1), mizu.Registers.t(2)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(3)] == 44);
* assert(environment.memory[mizu.Registers.t(0)] == 42);
* ---
*/
void* atomicFetchSubtractPointer(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	immutable operand = registers[programCounter.b];
	registers[programCounter.out_] = core.atomic.atomicOp!"-="(*pointee(registers, programCounter.a), operand) + operand;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically ands a register's value into the memory a register points at.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value the memory held before in
*   a = register holding the address to update, which must be 8 byte aligned
*   b = register holding the value to and with
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0b1100),
* 	mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(0b1010),
* 	mizu.Opcode(&atomicFetchAndPointer, mizu.Registers.t(3), mizu.Registers.t(1), mizu.Registers.t(2)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(3)] == 0b1100);
* assert(environment.memory[mizu.Registers.t(0)] == 0b1000);
* ---
*/
void* atomicFetchAndPointer(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = fetchCombine!((current, operand) => current & operand)(pointee(registers, programCounter.a), registers[programCounter.b]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically ors a register's value into the memory a register points at.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value the memory held before in
*   a = register holding the address to update, which must be 8 byte aligned
*   b = register holding the value to or with
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0b1100),
* 	mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(0b1010),
* 	mizu.Opcode(&atomicFetchOrPointer, mizu.Registers.t(3), mizu.Registers.t(1), mizu.Registers.t(2)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(3)] == 0b1100);
* assert(environment.memory[mizu.Registers.t(0)] == 0b1110);
* ---
*/
void* atomicFetchOrPointer(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = fetchCombine!((current, operand) => current | operand)(pointee(registers, programCounter.a), registers[programCounter.b]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically exclusive-ors a register's value into the memory a register points at.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value the memory held before in
*   a = register holding the address to update, which must be 8 byte aligned
*   b = register holding the value to exclusive-or with
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(0b1100),
* 	mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(0b1010),
* 	mizu.Opcode(&atomicFetchXorPointer, mizu.Registers.t(3), mizu.Registers.t(1), mizu.Registers.t(2)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(3)] == 0b1100);
* assert(environment.memory[mizu.Registers.t(0)] == 0b0110);
* ---
*/
void* atomicFetchXorPointer(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = fetchCombine!((current, operand) => current ^ operand)(pointee(registers, programCounter.a), registers[programCounter.b]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically replaces the memory a register points at with the smaller of it and a register's value, comparing both as unsigned.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value the memory held before in
*   a = register holding the address to update, which must be 8 byte aligned
*   b = register holding the value to compare with
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(7),
* 	mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(3),
* 	mizu.Opcode(&atomicFetchMinPointer, mizu.Registers.t(3), mizu.Registers.t(1), mizu.Registers.t(2)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(3)] == 7);
* assert(environment.memory[mizu.Registers.t(0)] == 3);
* ---
*/
void* atomicFetchMinPointer(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = fetchCombine!((current, operand) => current < operand ? current : operand)(pointee(registers, programCounter.a), registers[programCounter.b]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically replaces the memory a register points at with the larger of it and a register's value, comparing both as unsigned.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value the memory held before in
*   a = register holding the address to update, which must be 8 byte aligned
*   b = register holding the value to compare with
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(3),
* 	mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(7),
* 	mizu.Opcode(&atomicFetchMaxPointer, mizu.Registers.t(3), mizu.Registers.t(1), mizu.Registers.t(2)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(3)] == 3);
* assert(environment.memory[mizu.Registers.t(0)] == 7);
* ---
*/
void* atomicFetchMaxPointer(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = fetchCombine!((current, operand) => current > operand ? current : operand)(pointee(registers, programCounter.a), registers[programCounter.b]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically replaces the memory a register points at with the smaller of it and a register's value, comparing both as signed.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value the memory held before in
*   a = register holding the address to update, which must be 8 byte aligned
*   b = register holding the value to compare with
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(3),
* 	mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&atomicFetchMinSignedPointer, mizu.Registers.t(3), mizu.Registers.t(1), mizu.Registers.t(2)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(2)] = -7L;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(3)] == 3);
* assert(cast(long) environment.memory[mizu.Registers.t(0)] == -7);
* ---
*/
void* atomicFetchMinSignedPointer(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = fetchCombine!((current, operand) => cast(long) current < cast(long) operand ? current : operand)(pointee(registers, programCounter.a), registers[programCounter.b]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Atomically replaces the memory a register points at with the larger of it and a register's value, comparing both as signed.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the value the memory held before in
*   a = register holding the address to update, which must be 8 byte aligned
*   b = register holding the value to compare with
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(7),
* 	mizu.Opcode(&atomicFetchMaxSignedPointer, mizu.Registers.t(3), mizu.Registers.t(1), mizu.Registers.t(2)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = -3L;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(cast(long) environment.memory[mizu.Registers.t(3)] == -3);
* assert(environment.memory[mizu.Registers.t(0)] == 7);
* ---
*/
void* atomicFetchMaxSignedPointer(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "b")(*programCounter), "register index out of range");

	registers[programCounter.out_] = fetchCombine!((current, operand) => cast(long) current > cast(long) operand ? current : operand)(pointee(registers, programCounter.a), registers[programCounter.b]);
	mixin(mizu.opcode.nextInstruction);
}

extern(D):

// --- helpers ---

// Register `index` as atomic operations take it.
private shared(ulong)* cell(ulong* registers, size_t index) {
	assert(index < mizu.opcode.registerCount, "atomic register index out of range");

	return &bc.platform.asShared(registers[index]);
}

// The memory register `index` points at, asserted to be aligned as an atomic access requires.
private shared(ulong)* pointee(ulong* registers, size_t index) {
	assert(index < mizu.opcode.registerCount, "atomic address register index out of range");

	immutable address = registers[index];
	assert(address % ulong.sizeof == 0, "atomic access requires 8-byte alignment");
	return &bc.platform.asShared(*cast(ulong*) address);
}

// Atomically replaces `*address` with `combine(old, operand)`, returning `old`.
private ulong fetchCombine(alias combine)(shared(ulong)* address, ulong operand) {
	ulong old = core.atomic.atomicLoad(*address);
	// On failure `cas` stores the value it found in `old`, so each retry combines against fresh data.
	while (!core.atomic.cas(address, &old, combine(old, operand))) {}
	return old;
}
