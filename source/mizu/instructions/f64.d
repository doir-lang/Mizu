/**
* 64 bit floating point instructions.
*
* The mirror image of `mizu.instructions.f32`, plus the two instructions that move a value between the two widths.
*/
module mizu.instructions.f64;

static import core.math;
static import mizu.instructions.f32;
static import mizu.opcode;
static import std.math.traits;

@nogc nothrow extern(C):

/**
* Widens an `f32` register to `f64`.
*
* Params:
*   out_ = register to store the `f64` in
*   a = register holding the `f32` to convert
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&convertF32ToF64, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = 1.5f;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(1)) == 1.5);
* ---
*/
void* convertF32ToF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	mizu.instructions.f32.floatRegister!double(registers, programCounter.out_) = mizu.instructions.f32.floatRegister!float(registers, programCounter.a);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Narrows an `f64` register to `f32`, rounding it.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register whose low 32 bits are overwritten with the `f32`
*   a = register holding the `f64` to convert
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&convertF64ToF32, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = 1.5;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(mizu.floatRegister!float(environment.memory.ptr, mizu.Registers.t(1)) == 1.5f);
* ---
*/
void* convertF64ToF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	mizu.instructions.f32.floatRegister!float(registers, programCounter.out_) = cast(float) mizu.instructions.f32.floatRegister!double(registers, programCounter.a);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Converts an unsigned integer register to `f64`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the `f64` in
*   a = register holding the `u64` to convert
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&convertToF64, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 42;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(1)) == 42);
* ---
*/
void* convertToF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a")(*programCounter), "register index out of range");

	mizu.instructions.f32.floatRegister!double(registers, programCounter.out_) = cast(double) registers[programCounter.a];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Converts a signed integer register to `f64`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the `f64` in
*   a = register holding the `i64` to convert
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&convertSignedToF64, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = -42;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(1)) == -42);
* ---
*/
void* convertSignedToF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a")(*programCounter), "register index out of range");

	mizu.instructions.f32.floatRegister!double(registers, programCounter.out_) = cast(double)*cast(long*)&registers[programCounter.a];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Truncates an `f64` register to an unsigned integer.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the `u64` in
*   a = register holding the `f64` to convert
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&convertFromF64, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = 42.75;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 42);
* ---
*/
void* convertFromF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = cast(ulong) mizu.instructions.f32.floatRegister!double(registers, programCounter.a);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Truncates an `f64` register to a signed integer.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the `i64` in
*   a = register holding the `f64` to convert
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&convertSignedFromF64, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = -42.75;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(cast(long) environment.memory[mizu.Registers.t(1)] == -42);
* ---
*/
void* convertSignedFromF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	*cast(long*)&registers[programCounter.out_] = cast(long) mizu.instructions.f32.floatRegister!double(registers, programCounter.a);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Adds two `f64` numbers.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `a + b` in
*   a = register holding the first value
*   b = register holding the second value
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&addF64, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = 40.5;
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(1)) = 1.5;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(2)) == 42);
* ---
*/
void* addF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	mizu.instructions.f32.floatRegister!double(registers, programCounter.out_) = mizu.instructions.f32.floatRegister!double(registers, programCounter.a) + mizu.instructions.f32.floatRegister!double(registers, programCounter.b);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Subtracts two `f64` numbers.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `a - b` in
*   a = register holding the first value
*   b = register holding the second value
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&subtractF64, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = 43.5;
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(1)) = 1.5;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(2)) == 42);
* ---
*/
void* subtractF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	mizu.instructions.f32.floatRegister!double(registers, programCounter.out_) = mizu.instructions.f32.floatRegister!double(registers, programCounter.a) - mizu.instructions.f32.floatRegister!double(registers, programCounter.b);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Multiplies two `f64` numbers.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `a * b` in
*   a = register holding the first value
*   b = register holding the second value
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&multiplyF64, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = 10.5;
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(1)) = 4;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(2)) == 42);
* ---
*/
void* multiplyF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	mizu.instructions.f32.floatRegister!double(registers, programCounter.out_) = mizu.instructions.f32.floatRegister!double(registers, programCounter.a) * mizu.instructions.f32.floatRegister!double(registers, programCounter.b);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Divides two `f64` numbers.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `a / b` in
*   a = register holding the first value
*   b = register holding the second value
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&divideF64, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = 84;
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(1)) = 2;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(2)) == 42);
* ---
*/
void* divideF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	mizu.instructions.f32.floatRegister!double(registers, programCounter.out_) = mizu.instructions.f32.floatRegister!double(registers, programCounter.a) / mizu.instructions.f32.floatRegister!double(registers, programCounter.b);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Finds the larger of two `f64` numbers; if either is nan, the result is `a`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `max(a, b)` in
*   a = register holding the first value
*   b = register holding the second value
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&maxF64, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = -1;
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(1)) = 42;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(2)) == 42);
* ---
*/
void* maxF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	immutable left = mizu.instructions.f32.floatRegister!double(registers, programCounter.a);
	immutable right = mizu.instructions.f32.floatRegister!double(registers, programCounter.b);
	mizu.instructions.f32.floatRegister!double(registers, programCounter.out_) = left < right ? right : left;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Finds the smaller of two `f64` numbers; if either is nan, the result is `a`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `min(a, b)` in
*   a = register holding the first value
*   b = register holding the second value
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&minF64, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = 42;
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(1)) = 100;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(2)) == 42);
* ---
*/
void* minF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	immutable left = mizu.instructions.f32.floatRegister!double(registers, programCounter.a);
	immutable right = mizu.instructions.f32.floatRegister!double(registers, programCounter.b);
	mizu.instructions.f32.floatRegister!double(registers, programCounter.out_) = right < left ? right : left;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Finds the square root of an `f64` number.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store `sqrt(a)` in
*   a = register holding the value
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&squareRootF64, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = 1764;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(1)) == 42);
* ---
*/
void* squareRootF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	mizu.instructions.f32.floatRegister!double(registers, programCounter.out_) = core.math.sqrt(mizu.instructions.f32.floatRegister!double(registers, programCounter.a));
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks if two `f64` registers are equal.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a == b`, zero otherwise
*   a = register holding the first value to compare
*   b = register holding the second value to compare
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&setIfEqualF64, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = 1.5;
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(1)) = 1.5;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* ---
*/
void* setIfEqualF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = mizu.instructions.f32.floatRegister!double(registers, programCounter.a) == mizu.instructions.f32.floatRegister!double(registers, programCounter.b);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks if two `f64` registers are not equal.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a != b`, zero otherwise
*   a = register holding the first value to compare
*   b = register holding the second value to compare
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&setIfNotEqualF64, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = 1.5;
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(1)) = 2.5;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* ---
*/
void* setIfNotEqualF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = mizu.instructions.f32.floatRegister!double(registers, programCounter.a) != mizu.instructions.f32.floatRegister!double(registers, programCounter.b);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks if one `f64` register is less than another.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a < b`, zero otherwise
*   a = register holding the first value to compare
*   b = register holding the second value to compare
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&setIfLessF64, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = -1.5;
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(1)) = 1.5;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* ---
*/
void* setIfLessF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = mizu.instructions.f32.floatRegister!double(registers, programCounter.a) < mizu.instructions.f32.floatRegister!double(registers, programCounter.b);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks if one `f64` register is greater than or equal to another.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a >= b`, zero otherwise
*   a = register holding the first value to compare
*   b = register holding the second value to compare
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&setIfGreaterEqualF64, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = 1.5;
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(1)) = 1.5;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* ---
*/
void* setIfGreaterEqualF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = mizu.instructions.f32.floatRegister!double(registers, programCounter.a) >= mizu.instructions.f32.floatRegister!double(registers, programCounter.b);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks if an `f64` register is negative.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a`'s sign bit is set, as for `-0.0`, zero otherwise
*   a = register holding the value to check
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&setIfNegativeF64, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = -0.0;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 1);
* ---
*/
void* setIfNegativeF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = std.math.traits.signbit(mizu.instructions.f32.floatRegister!double(registers, programCounter.a)) != 0;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks if an `f64` register is positive.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a`'s sign bit is clear, as for `0.0`, zero otherwise
*   a = register holding the value to check
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&setIfPositiveF64, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = 0.0;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 1);
* ---
*/
void* setIfPositiveF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = std.math.traits.signbit(mizu.instructions.f32.floatRegister!double(registers, programCounter.a)) == 0;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks if an `f64` register is an infinity.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a` is positive or negative infinity, zero otherwise
*   a = register holding the value to check
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&setIfInfiniteF64, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = -double.infinity;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 1);
* ---
*/
void* setIfInfiniteF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = std.math.traits.isInfinity(mizu.instructions.f32.floatRegister!double(registers, programCounter.a));
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks if an `f64` register is nan.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to one if `a` is nan, zero otherwise
*   a = register holding the value to check
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&setIfNanF64, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* mizu.floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = double.nan;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 1);
* ---
*/
void* setIfNanF64(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = std.math.traits.isNaN(mizu.instructions.f32.floatRegister!double(registers, programCounter.a));
	mixin(mizu.opcode.nextInstruction);
}
