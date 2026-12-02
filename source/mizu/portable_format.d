/**
* Portable program snapshots: a versioned serialized program, a null opcode terminator, and the bytes that belong at the bottom of the program's stack.
*
* Everything is measured in `SerializationOpcode.sizeof` and `BinaryHeader.sizeof` so blobs written on a 64-bit host load cleanly on a 32-bit host (and vice versa).
* `generateSourceFile` emits a standalone D source file importing only the modules the program actually uses.
*/
module mizu.portable_format;

static import fp.dynarray;
static import fp.lifecycle;
static import fp.pointer;
static import fp.string;
static import fp.string.numbers;

static import mizu.lookup;
static import mizu.opcode;
static import mizu.serialize;

static import std.typecons;

version(unittest) static import mizu.instructions.core;

@nogc nothrow:

/// Decoded portable program paired with its pre-populated execution environment.
struct PortableProgram {
	/// Environment with any trailing stack/register snapshot already copied to the bottom of its memory.
	mizu.opcode.RegistersAndStack environment;
	/// Decoded opcodes; release with `fp.dynarray.free`.
	fp.dynarray.DynamicArray!(mizu.opcode.Opcode) program;
}

/**
* Serializes `program` and optional trailing stack `data` into a self-contained portable binary blob.
*
* Params:
*   lookupTable = lookup table assigning instruction IDs (defaults to `mizu.lookup.defaultLookup`)
*   program = opcode slice to serialize
*   data = optional bytes to copy to the bottom of the stack on load (at most `mizu.opcode.memorySizeBytes`)
* Returns: a `Nullable!(fp.dynarray.DynamicArray!ubyte)`, or null if allocation fails.
*
* Examples:
* ---
* static immutable mizu.Opcode[1] program = [mizu.Opcode(&mizu.halt)];
* static immutable ubyte[2] data = [1, 2];
* auto blob = toPortable(program[], data[]).get;
* scope(exit) fp.dynarray.free(blob);
* assert(fp.dynarray.size(blob) == mizu.BinaryHeader.sizeof + 2 * mizu.SerializationOpcode.sizeof + data.length);
* ---
*/
std.typecons.Nullable!(fp.dynarray.DynamicArray!ubyte) toPortable(alias lookupTable = mizu.lookup.defaultLookup)(const(mizu.opcode.Opcode)[] program, const(void)[] data = null) @trusted {
	assert(data.length <= mizu.opcode.memorySizeBytes, "portable stack data exceeds environment memorySizeBytes");

	auto maybeResult = mizu.serialize.toBinary!lookupTable(program);
	if (maybeResult.isNull) return typeof(return).init;
	auto result = maybeResult.get;
	maybeResult.nullify();
	if (data.length == 0) return std.typecons.nullable(result);

	// Ensure an all-zero opcode marks the boundary between program instructions and trailing data.
	immutable terminated = program.length > 0 && program[$ - 1] == mizu.opcode.Opcode.init;
	immutable marker = terminated ? 0 : mizu.serialize.SerializationOpcode.sizeof;
	immutable end = fp.dynarray.size(result);
	if (fp.dynarray.grow(result, marker + data.length) is null) {
		fp.dynarray.free(result);
		return typeof(return).init;
	}
	auto destination = fp.dynarray.slice(result);
	mizu.serialize.SerializationOpcode terminator;
	fp.lifecycle.copy(destination[end .. end + marker], (cast(const(ubyte)*) &terminator)[0 .. marker]);
	fp.lifecycle.copy(destination[end + marker .. end + marker + data.length], cast(const(ubyte)[]) data);

	assert(fp.dynarray.size(result) == end + marker + data.length, "portable blob size disagrees with appended data");
	assert((fp.dynarray.size(result) - mizu.serialize.BinaryHeader.sizeof - data.length) % mizu.serialize.SerializationOpcode.sizeof == 0, "portable data does not start on an opcode boundary");
	return std.typecons.nullable(result);
}

/**
* Snapshots `program` together with all of `environment.memory` (registers and stack) into a portable binary blob.
*
* Params:
*   lookupTable = lookup table assigning instruction IDs
*   program = opcode slice to snapshot
*   environment = environment whose entire memory buffer is captured
* Returns: a `Nullable!(fp.dynarray.DynamicArray!ubyte)`, or null if allocation fails.
*
* Examples:
* ---
* static immutable mizu.Opcode[1] program = [mizu.Opcode(&mizu.halt)];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* auto blob = toPortable(program[], environment).get;
* scope(exit) fp.dynarray.free(blob);
* assert(fp.dynarray.size(blob) == mizu.BinaryHeader.sizeof + 2 * mizu.SerializationOpcode.sizeof + mizu.memorySizeBytes);
* ---
*/
std.typecons.Nullable!(fp.dynarray.DynamicArray!ubyte) toPortable(alias lookupTable = mizu.lookup.defaultLookup)(const(mizu.opcode.Opcode)[] program, ref const mizu.opcode.RegistersAndStack environment) @trusted {
	return toPortable!lookupTable(program, (cast(const(ubyte)*) environment.memory.ptr)[0 .. mizu.opcode.memorySizeBytes]);
}

/**
* Decodes a portable binary blob back into a `PortableProgram`.
*
* Note: call `mizu.opcode.setupEnvironment` on the returned `environment` before executing it so its stack bounds point into its final memory location.
*
* Params:
*   lookupTable = lookup table resolving instruction IDs (must match `toPortable`)
*   binary = raw portable blob bytes
* Returns: a `Nullable!PortableProgram`, or null if header validation, decoding, or allocation fails.
*
* Examples:
* ---
* static immutable mizu.Opcode[1] program = [mizu.Opcode(&mizu.halt)];
* static immutable ubyte[2] data = [1, 2];
* auto blob = toPortable(program[], data[]).get;
* scope(exit) fp.dynarray.free(blob);
* auto restored = fromPortable(fp.dynarray.slice(blob)).get;
* scope(exit) fp.dynarray.free(restored.program);
* assert(fp.dynarray.slice(restored.program)[0].instruction is &mizu.halt);
* assert(fp.dynarray.slice(restored.program)[1].instruction is null);
* ---
*/
std.typecons.Nullable!PortableProgram fromPortable(alias lookupTable = mizu.lookup.defaultLookup)(const(void)[] binary) @trusted {
	if (binary.length < mizu.serialize.BinaryHeader.sizeof)
		return typeof(return).init;

	auto bytes = (cast(const(ubyte)[]) binary)[mizu.serialize.BinaryHeader.sizeof .. $];
	immutable payloadTotal = bytes.length;
	size_t count = 0;

	while (bytes.length >= mizu.serialize.SerializationOpcode.sizeof) {
		mizu.serialize.SerializationOpcode encoded;
		fp.lifecycle.copy((cast(ubyte*) &encoded)[0 .. encoded.sizeof], bytes[0 .. encoded.sizeof]);
		++count;
		bytes = bytes[mizu.serialize.SerializationOpcode.sizeof .. $];

		// An all-zero opcode marks the end of the program and start of trailing stack data.
		if (encoded == mizu.serialize.SerializationOpcode.init)
			break;
	}

	assert(count * mizu.serialize.SerializationOpcode.sizeof + bytes.length == payloadTotal, "portable payload split does not sum to total length");
	if (bytes.length > mizu.opcode.memorySizeBytes)
		return typeof(return).init;

	auto maybeProgram = mizu.serialize.fromBinary!lookupTable(binary[0 .. mizu.serialize.BinaryHeader.sizeof + count * mizu.serialize.SerializationOpcode.sizeof]);
	if (maybeProgram.isNull)
		return typeof(return).init;

	PortableProgram result;
	result.program = maybeProgram.get;
	maybeProgram.nullify();
	if (bytes.length > 0)
		mizu.opcode.fillStackBottom(result.environment, bytes);
	return std.typecons.nullable(result);
}

/**
* Generates a self-contained `-betterC` D source file that runs `program` in a snapshot of `environment`.
*
* Because `mizu.lookup` stores fully qualified instruction names, the generated source imports only the exact modules referenced by `program` (built-in or custom).
*
* Params:
*   lookupTable = lookup table naming the instructions (defaults to `mizu.lookup.defaultLookup`)
*   program = opcode slice to emit; every instruction must exist in `lookupTable`
*   environment = environment snapshot to initialize before execution
*   extraImports = optional extra `import` lines appended after the derived imports
* Returns: a `Nullable!(fp.string.String)` holding the generated D source, or null if allocation fails.
*
* Examples:
* ---
* static immutable mizu.Opcode[1] program = [mizu.Opcode(&mizu.halt)];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* auto source = generateSourceFile(program[], environment).get;
* scope(exit) fp.string.free(source);
* assert(fp.string.contains(source, "&mizu.instructions.core.halt", 0));
* ---
*/
std.typecons.Nullable!(fp.string.String) generateSourceFile(alias lookupTable = mizu.lookup.defaultLookup)(const(mizu.opcode.Opcode)[] program, ref const mizu.opcode.RegistersAndStack environment, scope const(char)[] extraImports = null) @trusted {
	fp.string.String out_;
	bool failed = false;
	void put(scope const(char)[] text) {
		if (!failed) failed = !fp.string.concatenate(out_, text);
	}
	void putUnsigned(ulong value) {
		if (!failed) failed = !fp.string.numbers.appendUnsigned(out_, value);
	}

	// Track which instructions appear so only their declaring modules are imported.
	bool[lookupTable.entryCount] used;
	foreach (ref code; program) {
		immutable id = lookupTable.lookupId(code.instruction);
		assert(lookupTable.validId(id), "program contains an instruction unknown to the lookup table");
		used[id] = true;
	}

	put("static import mizu;\n");
	// Instructions from each module are contiguous in the table, so comparing against `lastModule` deduplicates imports.
	const(char)[] lastModule;
	foreach (id; 0 .. lookupTable.entryCount) {
		if (!used[id]) continue;
		const moduleName = mizu.lookup.moduleOfName(lookupTable.lookupName(id));
		if (moduleName.length == 0 || fp.string.equal(moduleName, lastModule)) continue;
		put("static import ");
		put(moduleName);
		put(";\n");
		lastModule = moduleName;
	}
	if (extraImports.length) put(extraImports);

	put("\nstatic immutable mizu.Opcode[");
	putUnsigned(program.length);
	put("] program = [\n");

	foreach (ref code; program) {
		immutable id = lookupTable.lookupId(code.instruction);
		put("\tmizu.Opcode(");
		// `programEnd` is a null constant rather than a function, so omit `&`.
		if (id != 0) put("&");
		put(lookupTable.lookupName(id));
		put(", ");
		putUnsigned(code.out_);
		put(", ");
		putUnsigned(code.a);
		put(", ");
		putUnsigned(code.b);
		put("),\n");
	}

	put("];\n\nextern(C) int main() {\n"
		~ "\tmizu.RegistersAndStack environment;\n"
		~ "\tstatic immutable ulong[mizu.memorySize] memory = [\n");

	if (!failed) failed = !appendMemoryRows(out_, environment);

	put("\t];\n"
		~ "\tenvironment.memory.ptr[0 .. mizu.memorySize] = memory[];\n"
		~ "\tmizu.setupEnvironment(environment, program[]);\n"
		~ "\n"
		~ "\tcast(void) mizu.startFromEnvironment(program[], environment);\n"
		~ "\treturn 0;\n"
		~ "}\n");

	if (failed) {
		fp.string.free(out_);
		return typeof(return).init;
	}
	return std.typecons.nullable(out_);
}

// --- helpers ---

// How many memory words `appendMemoryRows` writes on each line of the generated array literal.
private enum size_t wordsPerRow = 12;

// Appends `environment.memory` as rows of `wordsPerRow` hex literals forming the body of a D array literal; false if an allocation was refused.
private bool appendMemoryRows(ref fp.string.String out_, ref const mizu.opcode.RegistersAndStack environment) @trusted {
	immutable before = fp.string.size(out_);
	foreach (i, word; environment.memory[0 .. mizu.opcode.memorySize]) {
		if (i % wordsPerRow == 0 && !fp.string.concatenate(out_, "\t\t")) return false;
		if (!fp.string.concatenate(out_, "0x")) return false;
		if (!fp.string.numbers.appendHex(out_, word)) return false;
		if (!fp.string.concatenate(out_, ", ")) return false;
		immutable rowEnds = i % wordsPerRow == wordsPerRow - 1 || i + 1 == mizu.opcode.memorySize;
		if (rowEnds && !fp.string.concatenate(out_, "\n")) return false;
	}

	assert(fp.string.size(out_) - before >= 5 * mizu.opcode.memorySize, "emitted memory rows shorter than minimum hex word width");
	return true;
}

@system unittest {
	static immutable mizu.opcode.Opcode[3] program = [
		mizu.opcode.setImmediate(mizu.opcode.Opcode(&mizu.instructions.core.loadImmediate, mizu.opcode.Registers.t(0)), 40),
		mizu.opcode.Opcode(&mizu.instructions.core.debugPrint, 0, mizu.opcode.Registers.t(0)),
		mizu.opcode.Opcode(&mizu.instructions.core.halt),
	];

	auto bare = toPortable(program[]).get;
	scope(exit) fp.dynarray.free(bare);
	assert(fp.dynarray.size(bare) == mizu.serialize.BinaryHeader.sizeof + 3 * mizu.serialize.SerializationOpcode.sizeof, "bare portable size should match header plus 3 opcodes");

	auto restored = fromPortable(fp.dynarray.slice(bare)).get;
	scope(exit) fp.dynarray.free(restored.program);
	assert(fp.dynarray.size(restored.program) == 3, "restored bare program should have 3 opcodes");
	assert(fp.dynarray.slice(restored.program)[0].instruction is &mizu.instructions.core.loadImmediate, "first opcode should be loadImmediate");
	assert(mizu.opcode.immediate(fp.dynarray.slice(restored.program)[0]) == 40, "first opcode immediate should be 40");
	assert(fp.dynarray.slice(restored.program)[2].instruction is &mizu.instructions.core.halt, "last opcode should be halt");

	// Allocation refusal during `toPortable` returns null cleanly.
	static import fp.testing;
	static immutable ubyte[4] data = [1, 2, 3, 4];
	bool succeeded = false;
	foreach (budget; 0 .. 8) {
		auto previous = fp.testing.limitAllocations(budget);
		auto maybeWithData = toPortable(program[], data[]);
		fp.testing.restoreAllocator(previous);
		if (maybeWithData.isNull) continue;
		auto withData = maybeWithData.get;
		maybeWithData.nullify();
		fp.dynarray.free(withData);
		succeeded = true;
		break;
	}
	assert(succeeded, "toPortable succeeds once its allocations are allowed");
}

@system unittest {
	static immutable mizu.opcode.Opcode[2] program = [
		mizu.opcode.setImmediate(mizu.opcode.Opcode(&mizu.instructions.core.loadImmediate, mizu.opcode.Registers.t(0)), 7),
		mizu.opcode.Opcode(&mizu.instructions.core.halt),
	];
	static immutable ubyte[4] data = [1, 2, 3, 4];

	auto blob = toPortable(program[], data[]).get;
	scope(exit) fp.dynarray.free(blob);
	assert(fp.dynarray.size(blob) == mizu.serialize.BinaryHeader.sizeof + 3 * mizu.serialize.SerializationOpcode.sizeof + data.length, "portable blob with data should insert terminator");

	auto restored = fromPortable(fp.dynarray.slice(blob)).get;
	scope(exit) fp.dynarray.free(restored.program);
	assert(fp.dynarray.size(restored.program) == 3, "restored program should keep terminator");
	assert(fp.dynarray.slice(restored.program)[2].instruction is null, "terminator should decode as null instruction");

	auto bottom = (cast(const(ubyte)*) restored.environment.memory.ptr) + mizu.opcode.memorySizeBytes - data.length;
	foreach (i; 0 .. data.length)
		assert(bottom[i] == data[i], "stack data should land at bottom of environment memory");

	// Program already ending in a terminator does not get a second one.
	static immutable mizu.opcode.Opcode[2] terminated = [mizu.opcode.Opcode(&mizu.instructions.core.halt), mizu.opcode.Opcode.init];
	auto once = toPortable(terminated[], data[]).get;
	scope(exit) fp.dynarray.free(once);
	assert(fp.dynarray.size(once) == mizu.serialize.BinaryHeader.sizeof + 2 * mizu.serialize.SerializationOpcode.sizeof + data.length, "pre-terminated program should not duplicate terminator");

	// Empty program still gets its terminator.
	auto empty = toPortable(program[0 .. 0], data[]).get;
	scope(exit) fp.dynarray.free(empty);
	assert(fp.dynarray.size(empty) == mizu.serialize.BinaryHeader.sizeof + mizu.serialize.SerializationOpcode.sizeof + data.length, "empty program with data should emit terminator");
}

@system unittest {
	static immutable mizu.opcode.Opcode[2] program = [
		mizu.opcode.setImmediate(mizu.opcode.Opcode(&mizu.instructions.core.loadImmediate, mizu.opcode.Registers.t(0)), 40),
		mizu.opcode.Opcode(&mizu.instructions.core.halt),
	];

	mizu.opcode.RegistersAndStack environment;
	mizu.opcode.setupEnvironment(environment, program[]);
	environment.memory[3] = 0xABC;

	auto source = generateSourceFile(program[], environment).get;
	scope(exit) fp.string.free(source);

	assert(fp.string.contains(source, "static import mizu;\n", 0), "generated source should import mizu");
	assert(fp.string.contains(source, "static import mizu.instructions.core;\n", 0), "generated source should import core instructions");
	assert(fp.string.contains(source, "&mizu.instructions.core.loadImmediate", 0), "generated source should reference loadImmediate");
	assert(fp.string.contains(source, "&mizu.instructions.core.halt", 0), "generated source should reference halt");
	assert(fp.string.contains(source, "0xabc", 0), "generated source should include register snapshot");
	assert(fp.string.contains(source, "extern(C) int main()", 0), "generated source should emit extern(C) main");
	assert(!fp.string.contains(source, "static import mizu.instructions.f32;", 0), "generated source should omit unused f32 module");
	assert(!fp.string.contains(source, "static import mizu.ffi.instructions;", 0), "generated source should omit unused ffi module");
}

version(unittest) private extern(C) void* testPortableInstruction(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	return null;
}

@system unittest {
	alias extended = mizu.lookup.Lookup!(mizu.portable_format);

	static immutable mizu.opcode.Opcode[3] program = [
		mizu.opcode.setImmediate(mizu.opcode.Opcode(&mizu.instructions.core.loadImmediate, mizu.opcode.Registers.t(0)), 1),
		mizu.opcode.Opcode(&testPortableInstruction, mizu.opcode.Registers.t(1), mizu.opcode.Registers.t(0)),
		mizu.opcode.Opcode(null),
	];

	mizu.opcode.RegistersAndStack environment;
	mizu.opcode.setupEnvironment(environment, program[]);

	auto source = generateSourceFile!extended(program[], environment, "static import fp.io;\n").get;
	scope(exit) fp.string.free(source);

	immutable derived = fp.string.find(source, "static import mizu.portable_format;\n", 0);
	immutable extra = fp.string.find(source, "static import fp.io;\n", 0);
	assert(derived != fp.pointer.notFound, "generated source should import extension module");
	assert(extra != fp.pointer.notFound, "generated source should include extraImports");
	assert(derived < extra, "derived imports should precede extraImports");
	assert(extra < fp.string.find(source, "static immutable mizu.Opcode[", 0), "extraImports should precede program table");

	assert(fp.string.contains(source, "&mizu.portable_format.testPortableInstruction", 0), "generated source should reference custom instruction");
	assert(testPortableInstruction(null, null, null, null) is null, "testPortableInstruction should return null");
	assert(fp.string.contains(source, "static import mizu.instructions.core;\n", 0), "generated source should import core module");
	assert(fp.string.contains(source, "mizu.Opcode(mizu.instructions.core.programEnd, 0, 0, 0)", 0), "programEnd should be emitted without &");
	assert(!fp.string.contains(source, "&mizu.instructions.core.programEnd", 0), "programEnd must not have address taken");
}

@system unittest {
	static immutable mizu.opcode.Opcode[2] program = [
		mizu.opcode.setImmediate(mizu.opcode.Opcode(&mizu.instructions.core.loadImmediate, mizu.opcode.Registers.t(0)), 5),
		mizu.opcode.Opcode(&mizu.instructions.core.halt),
	];

	mizu.opcode.RegistersAndStack environment;
	mizu.opcode.setupEnvironment(environment, program[]);
	environment.memory[7] = 0xFEEDFACE;

	auto blob = toPortable(program[], environment).get;
	scope(exit) fp.dynarray.free(blob);
	assert(fp.dynarray.size(blob) == mizu.serialize.BinaryHeader.sizeof + 3 * mizu.serialize.SerializationOpcode.sizeof + mizu.opcode.memorySizeBytes, "environment snapshot size should match header + opcodes + memory");

	auto restored = fromPortable(fp.dynarray.slice(blob)).get;
	scope(exit) fp.dynarray.free(restored.program);
	assert(restored.environment.memory[7] == 0xFEEDFACE, "register value should survive environment snapshot");
}

@system unittest {
	// `fromPortable` refuses a blob too short for its header, one whose trailing data outgrows the stack, and one with a corrupt header.
	static immutable mizu.opcode.Opcode[1] program = [mizu.opcode.Opcode(&mizu.instructions.core.halt)];
	static immutable ubyte[4] data = [1, 2, 3, 4];
	auto blob = toPortable(program[], data[]).get;
	scope(exit) fp.dynarray.free(blob);
	auto bytes = fp.dynarray.slice(blob);

	assert(fromPortable(bytes[0 .. mizu.serialize.BinaryHeader.sizeof - 1]).isNull, "a blob shorter than its header is refused");

	static ubyte[mizu.serialize.BinaryHeader.sizeof + 2 * mizu.serialize.SerializationOpcode.sizeof + mizu.opcode.memorySizeBytes + 1] oversized;
	immutable opcodes = mizu.serialize.BinaryHeader.sizeof + 2 * mizu.serialize.SerializationOpcode.sizeof;
	fp.lifecycle.copy(oversized[0 .. opcodes], bytes[0 .. opcodes]);
	assert(fromPortable(oversized[]).isNull, "trailing data larger than the stack is refused");

	static ubyte[mizu.serialize.BinaryHeader.sizeof + 2 * mizu.serialize.SerializationOpcode.sizeof + data.length] corrupt;
	fp.lifecycle.copy(corrupt[], bytes);
	corrupt[8] = 'X';
	assert(fromPortable(corrupt[]).isNull, "a corrupt header is refused");
}

@system unittest {
	// Every allocation `generateSourceFile` makes can be refused, and each refusal returns null without leaking.
	static import fp.testing;
	static immutable mizu.opcode.Opcode[1] program = [mizu.opcode.Opcode(&mizu.instructions.core.halt)];
	mizu.opcode.RegistersAndStack environment;
	mizu.opcode.setupEnvironment(environment, program[]);
	size_t refusals = 0;
	bool generated = false;
	foreach (budget; 0 .. 64) {
		auto previous = fp.testing.limitAllocations(budget);
		auto maybeSource = generateSourceFile(program[], environment);
		fp.testing.restoreAllocator(previous);
		if (maybeSource.isNull) {
			++refusals;
			continue;
		}
		auto source = maybeSource.get;
		maybeSource.nullify();
		fp.string.free(source);
		generated = true;
		break;
	}
	assert(refusals > 0, "generateSourceFile allocates");
	assert(generated, "generateSourceFile succeeds once its allocations are allowed");
}
