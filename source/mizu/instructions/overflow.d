/**
* Instructions that check whether `mizu.instructions.core`'s integer operations would overflow, without performing them.
*
* Each sets `out_` to one if the matching core instruction, given the same `a` and `b`, would produce a result that does not fit in 64 bits, and to zero otherwise, so the result can feed a branch.
* The `Signed` variants treat both operands as two's complement.
*
* Unsigned `divide` and `remainder` cannot overflow (only trap on zero); signed `divideSigned` and `remainderSigned` trap on `long.min / -1`.
* Right shifts discard bits by design, so they have no check either.
*/
module mizu.instructions.overflow;

static import core.checkedint;

static import mizu.opcode;

@nogc nothrow extern(C):

/**
* Checks whether adding two numbers would overflow, treating both as unsigned.
*
* Params:
*   out_ = register set to one if `a + b` would overflow, zero otherwise
*   a = register holding the first value
*   b = register holding the second value
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&addWouldOverflow, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&addWouldOverflow, mizu.Registers.t(3), mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = ulong.max;
* environment.memory[mizu.Registers.t(1)] = 1;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* assert(environment.memory[mizu.Registers.t(3)] == 0);
* ---
*/
void* addWouldOverflow(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	// Assigned separately because dscanner does not see `ref` mutation by `core.checkedint`.
	bool overflow;
	overflow = false;
	cast(void) core.checkedint.addu(registers[programCounter.a], registers[programCounter.b], overflow);
	registers[programCounter.out_] = overflow;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks whether adding two numbers would overflow, treating both as signed.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a + b` would overflow, zero otherwise
*   a = register holding the first value
*   b = register holding the second value
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&addWouldOverflowSigned, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&addWouldOverflowSigned, mizu.Registers.t(3), mizu.Registers.t(1), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = long.max;
* environment.memory[mizu.Registers.t(1)] = 1;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* assert(environment.memory[mizu.Registers.t(3)] == 0);
* ---
*/
void* addWouldOverflowSigned(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	// Assigned separately because dscanner does not see `ref` mutation by `core.checkedint`.
	bool overflow;
	overflow = false;
	cast(void) core.checkedint.adds(cast(long) registers[programCounter.a], cast(long) registers[programCounter.b], overflow);
	registers[programCounter.out_] = overflow;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks whether subtracting two numbers would overflow, treating both as unsigned.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a - b` would overflow, zero otherwise
*   a = register holding the first value
*   b = register holding the second value
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&subtractWouldOverflow, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&subtractWouldOverflow, mizu.Registers.t(3), mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 1;
* environment.memory[mizu.Registers.t(1)] = 2;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* assert(environment.memory[mizu.Registers.t(3)] == 0);
* ---
*/
void* subtractWouldOverflow(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	// Assigned separately because dscanner does not see `ref` mutation by `core.checkedint`.
	bool overflow;
	overflow = false;
	cast(void) core.checkedint.subu(registers[programCounter.a], registers[programCounter.b], overflow);
	registers[programCounter.out_] = overflow;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks whether subtracting two numbers would overflow, treating both as signed.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a - b` would overflow, zero otherwise
*   a = register holding the first value
*   b = register holding the second value
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&subtractWouldOverflowSigned, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&subtractWouldOverflowSigned, mizu.Registers.t(3), mizu.Registers.zero, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = long.min;
* environment.memory[mizu.Registers.t(1)] = 1;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* assert(environment.memory[mizu.Registers.t(3)] == 0);
* ---
*/
void* subtractWouldOverflowSigned(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	// Assigned separately because dscanner does not see `ref` mutation by `core.checkedint`.
	bool overflow;
	overflow = false;
	cast(void) core.checkedint.subs(cast(long) registers[programCounter.a], cast(long) registers[programCounter.b], overflow);
	registers[programCounter.out_] = overflow;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks whether multiplying two numbers would overflow, treating both as unsigned.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a * b` would overflow, zero otherwise
*   a = register holding the first value
*   b = register holding the second value
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&multiplyWouldOverflow, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(0)),
* 	mizu.Opcode(&multiplyWouldOverflow, mizu.Registers.t(3), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 1UL << 32;
* environment.memory[mizu.Registers.t(1)] = 2;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* assert(environment.memory[mizu.Registers.t(3)] == 0);
* ---
*/
void* multiplyWouldOverflow(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	// Assigned separately because dscanner does not see `ref` mutation by `core.checkedint`.
	bool overflow;
	overflow = false;
	cast(void) core.checkedint.mulu(registers[programCounter.a], registers[programCounter.b], overflow);
	registers[programCounter.out_] = overflow;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks whether multiplying two numbers would overflow, treating both as signed.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a * b` would overflow, zero otherwise
*   a = register holding the first value
*   b = register holding the second value
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&multiplyWouldOverflowSigned, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&multiplyWouldOverflowSigned, mizu.Registers.t(3), mizu.Registers.t(1), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = long.min;
* environment.memory[mizu.Registers.t(1)] = -1L;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* assert(environment.memory[mizu.Registers.t(3)] == 0);
* ---
*/
void* multiplyWouldOverflowSigned(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	// Assigned separately because dscanner does not see `ref` mutation by `core.checkedint`.
	bool overflow;
	overflow = false;
	cast(void) core.checkedint.muls(cast(long) registers[programCounter.a], cast(long) registers[programCounter.b], overflow);
	registers[programCounter.out_] = overflow;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks whether shifting one number left by another would lose set bits, treating the value as unsigned.
*
* A shift amount of 64 or more loses every bit, so overflows whenever `a` is non-zero.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a << b` would overflow, zero otherwise
*   a = register holding the value to shift
*   b = register holding the shift amount
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(63),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(62),
* 	mizu.Opcode(&shiftLeftWouldOverflow, mizu.Registers.t(3), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&shiftLeftWouldOverflow, mizu.Registers.t(4), mizu.Registers.t(0), mizu.Registers.t(2)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 3;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(3)] == 1);
* assert(environment.memory[mizu.Registers.t(4)] == 0);
* ---
*/
void* shiftLeftWouldOverflow(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	immutable value = registers[programCounter.a];
	immutable amount = registers[programCounter.b];
	// D leaves a shift by the full width or more undefined, so it never reaches `<<`.
	registers[programCounter.out_] = amount >= mizu.opcode.registerBits ? value != 0 : (value << amount) >> amount != value;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks whether shifting one number left by another would change its value as a signed number, by losing set bits or flipping its sign.
*
* A shift amount of 64 or more overflows whenever `a` is non-zero.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a << b` would overflow, zero otherwise
*   a = register holding the value to shift
*   b = register holding the shift amount
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(62),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(61),
* 	mizu.Opcode(&shiftLeftWouldOverflowSigned, mizu.Registers.t(3), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&shiftLeftWouldOverflowSigned, mizu.Registers.t(4), mizu.Registers.t(0), mizu.Registers.t(2)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = -3L;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(3)] == 1);
* assert(environment.memory[mizu.Registers.t(4)] == 0);
* ---
*/
void* shiftLeftWouldOverflowSigned(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a", "b")(*programCounter), "register index out of range");

	immutable value = cast(long) registers[programCounter.a];
	immutable amount = registers[programCounter.b];
	// Shifting back arithmetically restores `value` exactly when no bit, sign included, was lost.
	registers[programCounter.out_] = amount >= mizu.opcode.registerBits ? value != 0 : (value << amount) >> amount != value;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks whether converting a register to a 32 bit integer would lose bits, treating it as unsigned.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a` does not fit in 32 bits, zero otherwise
*   a = register holding the value to convert
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&convertToU32WouldOverflow, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&convertToU32WouldOverflow, mizu.Registers.t(2), mizu.Registers.zero),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 1UL << 32;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 1);
* assert(environment.memory[mizu.Registers.t(2)] == 0);
* ---
*/
void* convertToU32WouldOverflow(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	registers[programCounter.out_] = registers[programCounter.a] > uint.max;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks whether converting a register to a 16 bit integer would lose bits, treating it as unsigned.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a` does not fit in 16 bits, zero otherwise
*   a = register holding the value to convert
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(ushort.max + 1),
* 	mizu.Opcode(&convertToU16WouldOverflow, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&convertToU16WouldOverflow, mizu.Registers.t(2), mizu.Registers.zero),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 1);
* assert(environment.memory[mizu.Registers.t(2)] == 0);
* ---
*/
void* convertToU16WouldOverflow(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	registers[programCounter.out_] = registers[programCounter.a] > ushort.max;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks whether converting a register to an 8 bit integer would lose bits, treating it as unsigned.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a` does not fit in 8 bits, zero otherwise
*   a = register holding the value to convert
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(ubyte.max + 1),
* 	mizu.Opcode(&convertToU8WouldOverflow, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&convertToU8WouldOverflow, mizu.Registers.t(2), mizu.Registers.zero),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 1);
* assert(environment.memory[mizu.Registers.t(2)] == 0);
* ---
*/
void* convertToU8WouldOverflow(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	registers[programCounter.out_] = registers[programCounter.a] > ubyte.max;
	mixin(mizu.opcode.nextInstruction);
}
