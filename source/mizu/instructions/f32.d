/**
* 32 bit floating point instructions.
*
* Mizu registers are raw 64 bit blobs, so a "float register" is just a register whose bits are being read as an `f32`.
* Convert with `convertToF32`/`convertFromF32` before and after doing float math on a value that arrived as an integer.
*
* An `f32` lives in a register's low 32 bits, and an instruction writing one leaves the upper 32 bits as they were.
*/
module mizu.instructions.f32;

static import core.math;
static import mizu.opcode;
static import std.math.traits;

@nogc nothrow:

/**
* Reinterprets register `index` as a floating-point value of type `Float`; an `f32` occupies the register's low 32 bits.
*
* Params:
*   Float = floating-point type (`float` or `double`)
*   registers = pointer to the environment's register file
*   index = register index, strictly less than `mizu.opcode.registerCount`
* Returns: a mutable reference to the register reinterpreted as `Float`.
*
* Examples:
* ---
* mizu.RegistersAndStack environment;
* floatRegister!double(environment.memory.ptr, mizu.Registers.t(0)) = 1.5;
* assert(environment.memory[mizu.Registers.t(0)] == 0x3FF8_0000_0000_0000);
* ---
*/
ref Float floatRegister(Float)(ulong* registers, mizu.opcode.Register index) @trusted if (is(Float == float) || is(Float == double)) {
	assert(index < mizu.opcode.registerCount, "register index out of range");

	static if (is(Float == float)) {
		version(BigEndian) return (cast(float*)&registers[index])[1];
		else return *cast(float*)&registers[index];
	} else
		return *cast(double*)&registers[index];
}

extern(C):

/**
* Converts an unsigned integer register to `f32`.
*
* Params:
*   out_ = register to store the `f32` in
*   a = register holding the `u64` to convert
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&convertToF32, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = 42;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(floatRegister!float(environment.memory.ptr, mizu.Registers.t(1)) == 42);
* ---
*/
void* convertToF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a")(*programCounter), "register index out of range");

	floatRegister!float(registers, programCounter.out_) = cast(float) registers[programCounter.a];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Converts a signed integer register to `f32`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the `f32` in
*   a = register holding the `i64` to convert
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&convertSignedToF32, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* environment.memory[mizu.Registers.t(0)] = -42;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(floatRegister!float(environment.memory.ptr, mizu.Registers.t(1)) == -42);
* ---
*/
void* convertSignedToF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a")(*programCounter), "register index out of range");

	floatRegister!float(registers, programCounter.out_) = cast(float)*cast(long*)&registers[programCounter.a];
	mixin(mizu.opcode.nextInstruction);
}

/**
* Truncates an `f32` register to an unsigned integer.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the `u64` in
*   a = register holding the `f32` to convert
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&convertFromF32, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = 42.75f;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 42);
* ---
*/
void* convertFromF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = cast(ulong) floatRegister!float(registers, programCounter.a);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Truncates an `f32` register to a signed integer.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the `i64` in
*   a = register holding the `f32` to convert
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[2] program = [
* 	mizu.Opcode(&convertSignedFromF32, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = -42.75f;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(cast(long) environment.memory[mizu.Registers.t(1)] == -42);
* ---
*/
void* convertSignedFromF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	*cast(long*)&registers[programCounter.out_] = cast(long) floatRegister!float(registers, programCounter.a);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Adds two `f32` numbers.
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
* 	mizu.Opcode(&addF32, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = 40.5f;
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(1)) = 1.5f;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(floatRegister!float(environment.memory.ptr, mizu.Registers.t(2)) == 42);
* ---
*/
void* addF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	floatRegister!float(registers, programCounter.out_) = floatRegister!float(registers, programCounter.a) + floatRegister!float(registers, programCounter.b);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Subtracts two `f32` numbers.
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
* 	mizu.Opcode(&subtractF32, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = 43.5f;
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(1)) = 1.5f;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(floatRegister!float(environment.memory.ptr, mizu.Registers.t(2)) == 42);
* ---
*/
void* subtractF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	floatRegister!float(registers, programCounter.out_) = floatRegister!float(registers, programCounter.a) - floatRegister!float(registers, programCounter.b);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Multiplies two `f32` numbers.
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
* 	mizu.Opcode(&multiplyF32, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = 10.5f;
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(1)) = 4f;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(floatRegister!float(environment.memory.ptr, mizu.Registers.t(2)) == 42);
* ---
*/
void* multiplyF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	floatRegister!float(registers, programCounter.out_) = floatRegister!float(registers, programCounter.a) * floatRegister!float(registers, programCounter.b);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Divides two `f32` numbers.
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
* 	mizu.Opcode(&divideF32, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = 84f;
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(1)) = 2f;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(floatRegister!float(environment.memory.ptr, mizu.Registers.t(2)) == 42);
* ---
*/
void* divideF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	floatRegister!float(registers, programCounter.out_) = floatRegister!float(registers, programCounter.a) / floatRegister!float(registers, programCounter.b);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Finds the larger of two `f32` numbers; if either is nan, the result is `a`.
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
* 	mizu.Opcode(&maxF32, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = -1f;
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(1)) = 42f;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(floatRegister!float(environment.memory.ptr, mizu.Registers.t(2)) == 42);
* ---
*/
void* maxF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	immutable left = floatRegister!float(registers, programCounter.a);
	immutable right = floatRegister!float(registers, programCounter.b);
	floatRegister!float(registers, programCounter.out_) = left < right ? right : left;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Finds the smaller of two `f32` numbers; if either is nan, the result is `a`.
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
* 	mizu.Opcode(&minF32, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = 42f;
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(1)) = 100f;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(floatRegister!float(environment.memory.ptr, mizu.Registers.t(2)) == 42);
* ---
*/
void* minF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	immutable left = floatRegister!float(registers, programCounter.a);
	immutable right = floatRegister!float(registers, programCounter.b);
	floatRegister!float(registers, programCounter.out_) = right < left ? right : left;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Finds the square root of an `f32` number.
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
* 	mizu.Opcode(&squareRootF32, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = 1764f;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(floatRegister!float(environment.memory.ptr, mizu.Registers.t(1)) == 42);
* ---
*/
void* squareRootF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	floatRegister!float(registers, programCounter.out_) = core.math.sqrt(floatRegister!float(registers, programCounter.a));
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks if two `f32` registers are equal.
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
* 	mizu.Opcode(&setIfEqualF32, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = 1.5f;
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(1)) = 1.5f;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* ---
*/
void* setIfEqualF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = floatRegister!float(registers, programCounter.a) == floatRegister!float(registers, programCounter.b);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks if two `f32` registers are not equal.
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
* 	mizu.Opcode(&setIfNotEqualF32, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = 1.5f;
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(1)) = 2.5f;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* ---
*/
void* setIfNotEqualF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = floatRegister!float(registers, programCounter.a) != floatRegister!float(registers, programCounter.b);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks if one `f32` register is less than another.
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
* 	mizu.Opcode(&setIfLessF32, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = -1.5f;
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(1)) = 1.5f;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* ---
*/
void* setIfLessF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = floatRegister!float(registers, programCounter.a) < floatRegister!float(registers, programCounter.b);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks if one `f32` register is greater than or equal to another.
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
* 	mizu.Opcode(&setIfGreaterEqualF32, mizu.Registers.t(2), mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = 1.5f;
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(1)) = 1.5f;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 1);
* ---
*/
void* setIfGreaterEqualF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = floatRegister!float(registers, programCounter.a) >= floatRegister!float(registers, programCounter.b);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks if an `f32` register is negative.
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
* 	mizu.Opcode(&setIfNegativeF32, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = -0.0f;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 1);
* ---
*/
void* setIfNegativeF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = std.math.traits.signbit(floatRegister!float(registers, programCounter.a)) != 0;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks if an `f32` register is positive.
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
* 	mizu.Opcode(&setIfPositiveF32, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = 0.0f;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 1);
* ---
*/
void* setIfPositiveF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = std.math.traits.signbit(floatRegister!float(registers, programCounter.a)) == 0;
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks if an `f32` register is an infinity.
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
* 	mizu.Opcode(&setIfInfiniteF32, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = -float.infinity;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 1);
* ---
*/
void* setIfInfiniteF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = std.math.traits.isInfinity(floatRegister!float(registers, programCounter.a));
	mixin(mizu.opcode.nextInstruction);
}

/**
* Checks if an `f32` register is nan.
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
* 	mizu.Opcode(&setIfNanF32, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* floatRegister!float(environment.memory.ptr, mizu.Registers.t(0)) = float.nan;
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 1);
* ---
*/
void* setIfNanF32(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	registers[programCounter.out_] = std.math.traits.isNaN(floatRegister!float(registers, programCounter.a));
	mixin(mizu.opcode.nextInstruction);
}
