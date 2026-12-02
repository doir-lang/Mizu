/**
* Serializes Mizu programs to and from a versioned, cross-architecture binary byte stream.
*
* Each binary begins with a 16-byte `BinaryHeader` containing the `"MIZU"` magic tag, the format version, and the 64-bit `Lookup.tableHash` fingerprint of the instruction table that produced it.
* Every opcode stores its `mizu.lookup` ID in a fixed 64-bit little-endian field (`SerializationOpcode`), so 32-bit and 64-bit hosts of either endianness interoperate while mismatched instruction tables or unknown IDs are rejected cleanly.
*/
module mizu.serialize;

static import core.bitop;

static import fp.dynarray;
static import fp.lifecycle;
static import fp.pointer;

static import mizu.lookup;
static import mizu.opcode;

static import std.typecons;

version(unittest) static import mizu.instructions.core;

@nogc nothrow:

/// Four-byte magic tag opening every serialized Mizu binary.
enum char[4] binaryMagic = ['M', 'I', 'Z', 'U'];

/// Current wire format version written into `BinaryHeader.formatVersion`.
enum ushort binaryFormatVersion = 1;

/// 16-byte fixed header prepended to every binary produced by `toBinary` and `toPortable`.
struct BinaryHeader {
	/// 64-bit FNV-1a fingerprint of the `Lookup` table used to assign instruction IDs.
	ulong tableHash;
	/// ASCII magic bytes (`"MIZU"`).
	char[4] magic = binaryMagic;
	/// Wire format version (`binaryFormatVersion`).
	ushort formatVersion = binaryFormatVersion;
	/// Reserved for future flags; must be zero.
	ushort reserved = 0;
}
static assert(BinaryHeader.sizeof == 16, "BinaryHeader must be exactly 16 bytes with no padding");

/// Fixed-size wire representation of `mizu.opcode.Opcode` with a 64-bit instruction ID.
struct SerializationOpcode {
	/// Instruction's `mizu.lookup` ID, always 64 bits wide.
	ulong instruction;
	/// The opcode's `mizu.opcode.Opcode.out_` operand.
	mizu.opcode.Register out_;
	/// The opcode's `mizu.opcode.Opcode.a` operand.
	mizu.opcode.Register a;
	/// The opcode's `mizu.opcode.Opcode.b` operand.
	mizu.opcode.Register b;
}

/**
* Flips the byte order of every integer field of `header` (leaving ASCII `magic` untouched).
*
* Params:
*   header = binary header to byte-swap in place
*
* Examples:
* ---
* auto header = BinaryHeader(1, binaryMagic, 2, 3);
* byteswap(header);
* assert(header.tableHash == 1UL << 56);
* assert(header.formatVersion == 0x200);
* ---
*/
void byteswap(ref BinaryHeader header) {
	version(assert) immutable before = header;
	header.tableHash = core.bitop.bswap(header.tableHash);
	header.formatVersion = core.bitop.byteswap(header.formatVersion);
	header.reserved = core.bitop.byteswap(header.reserved);

	version(assert) assert(core.bitop.bswap(header.tableHash) == before.tableHash, "header tableHash byteswap is not self-inverse");
	version(assert) assert(core.bitop.byteswap(header.formatVersion) == before.formatVersion, "header formatVersion byteswap is not self-inverse");
}

/**
* Flips the byte order of every field of `code`.
*
* Params:
*   code = serialized opcode to byte-swap in place
*
* Examples:
* ---
* auto code = SerializationOpcode(1, 2, 3, 4);
* byteswap(code);
* assert(code.instruction == 1UL << 56);
* assert(code.out_ == 0x200);
* ---
*/
void byteswap(ref SerializationOpcode code) {
	version(assert) immutable before = code;
	code.instruction = core.bitop.bswap(code.instruction);
	code.out_ = core.bitop.byteswap(code.out_);
	code.a = core.bitop.byteswap(code.a);
	code.b = core.bitop.byteswap(code.b);

	version(assert) assert(core.bitop.bswap(code.instruction) == before.instruction, "opcode instruction byteswap is not self-inverse");
	version(assert) assert(core.bitop.byteswap(code.a) == before.a, "opcode field byteswap is not self-inverse");
}

/**
* Serializes a Mizu `program` into a versioned byte array ready for disk or network transport.
*
* Params:
*   lookupTable = lookup table assigning instruction IDs (defaults to `mizu.lookup.defaultLookup`)
*   program = opcode slice to serialize
* Returns: a `Nullable!(fp.dynarray.DynamicArray!ubyte)` containing the header and encoded opcodes, or null if allocation fails.
*
* Examples:
* ---
* static immutable mizu.Opcode[1] program = [mizu.Opcode(&mizu.halt)];
* auto maybeBinary = toBinary(program[]);
* assert(!maybeBinary.isNull);
* auto binary = maybeBinary.get;
* scope(exit) fp.dynarray.free(binary);
* assert(fp.dynarray.size(binary) == BinaryHeader.sizeof + SerializationOpcode.sizeof);
* ---
*/
std.typecons.Nullable!(fp.dynarray.DynamicArray!ubyte) toBinary(alias lookupTable = mizu.lookup.defaultLookup)(const(mizu.opcode.Opcode)[] program) @trusted {
	immutable bytes = BinaryHeader.sizeof + program.length * SerializationOpcode.sizeof;
	fp.dynarray.DynamicArray!ubyte result;
	if (fp.dynarray.growToSize(result, bytes) is null)
		return typeof(return).init;
	auto destination = fp.dynarray.slice(result);
	fp.pointer.fill(destination, ubyte(0));

	auto header = BinaryHeader(lookupTable.tableHash, binaryMagic, binaryFormatVersion, 0);
	version(BigEndian) byteswap(header);
	fp.lifecycle.copy(destination[0 .. BinaryHeader.sizeof], (cast(const(ubyte)*) &header)[0 .. BinaryHeader.sizeof]);

	foreach (i, ref code; program) {
		immutable id = lookupTable.lookupId(code.instruction);
		assert(lookupTable.validId(id), "serializing an instruction unknown to the lookup table");
		auto encoded = SerializationOpcode(id, code.out_, code.a, code.b);
		version(BigEndian) byteswap(encoded);
		immutable at = BinaryHeader.sizeof + i * SerializationOpcode.sizeof;
		fp.lifecycle.copy(destination[at .. at + SerializationOpcode.sizeof], (cast(const(ubyte)*) &encoded)[0 .. SerializationOpcode.sizeof]);
	}

	assert(fp.dynarray.size(result) == bytes, "serialized binary holds the header and every opcode");
	return std.typecons.nullable(result);
}

/**
* Deserializes a versioned byte blob produced by `toBinary` back into a Mizu program.
*
* Rejects blobs with a truncated header, wrong magic bytes, unsupported format version, mismatched `lookupTable.tableHash`, trailing partial opcodes, or unknown instruction IDs.
*
* Params:
*   lookupTable = lookup table resolving instruction IDs (must match the `lookupTable` used by `toBinary`)
*   binary = raw bytes to decode
* Returns: a `Nullable!(fp.dynarray.DynamicArray!(mizu.opcode.Opcode))`, or null if validation or allocation fails.
*
* Examples:
* ---
* static immutable mizu.Opcode[1] program = [mizu.Opcode(&mizu.halt)];
* auto binary = toBinary(program[]).get;
* scope(exit) fp.dynarray.free(binary);
* auto maybeRestored = fromBinary(fp.dynarray.slice(binary));
* assert(!maybeRestored.isNull);
* auto restored = maybeRestored.get;
* scope(exit) fp.dynarray.free(restored);
* assert(fp.dynarray.slice(restored)[0].instruction is &mizu.halt);
* ---
*/
std.typecons.Nullable!(fp.dynarray.DynamicArray!(mizu.opcode.Opcode)) fromBinary(alias lookupTable = mizu.lookup.defaultLookup)(const(void)[] binary) @trusted {
	if (binary.length < BinaryHeader.sizeof) return typeof(return).init;
	immutable payloadBytes = binary.length - BinaryHeader.sizeof;
	if (payloadBytes % SerializationOpcode.sizeof != 0) return typeof(return).init;

	auto bytes = cast(const(ubyte)[]) binary;
	BinaryHeader header;
	fp.lifecycle.copy((cast(ubyte*) &header)[0 .. BinaryHeader.sizeof], bytes[0 .. BinaryHeader.sizeof]);
	version(BigEndian) byteswap(header);
	if (header.magic != binaryMagic || header.formatVersion != binaryFormatVersion || header.reserved != 0 || header.tableHash != lookupTable.tableHash)
		return typeof(return).init;

	immutable count = payloadBytes / SerializationOpcode.sizeof;
	fp.dynarray.DynamicArray!(mizu.opcode.Opcode) result;
	if (count > 0 && fp.dynarray.growToSize(result, count) is null)
		return typeof(return).init;

	auto opcodes = fp.dynarray.slice(result);
	foreach (i; 0 .. count) {
		SerializationOpcode code;
		immutable at = BinaryHeader.sizeof + i * SerializationOpcode.sizeof;
		fp.lifecycle.copy((cast(ubyte*) &code)[0 .. SerializationOpcode.sizeof], bytes[at .. at + SerializationOpcode.sizeof]);
		version(BigEndian) byteswap(code);
		if (code.instruction > mizu.lookup.Id.max || !lookupTable.validId(cast(mizu.lookup.Id) code.instruction)) {
			fp.dynarray.free(result);
			return typeof(return).init;
		}
		opcodes[i] = mizu.opcode.Opcode(lookupTable.lookupPointer(cast(mizu.lookup.Id) code.instruction), code.out_, code.a, code.b);
	}

	assert(fp.dynarray.size(result) == count, "decoded opcode count disagrees with payload length");
	return std.typecons.nullable(result);
}

@system unittest {
	immutable code = SerializationOpcode(0x0123456789ABCDEF, 0x1122, 0x3344, 0x5566);
	SerializationOpcode swapped = code;
	byteswap(swapped);
	assert(swapped.instruction == 0xEFCDAB8967452301, "byteswap should reverse instruction bytes");
	assert(swapped.out_ == 0x2211, "byteswap should reverse out_ bytes");
	assert(swapped.a == 0x4433, "byteswap should reverse a bytes");
	assert(swapped.b == 0x6655, "byteswap should reverse b bytes");
	byteswap(swapped);
	assert(swapped == code, "byteswap applied twice should be identity");

	immutable header = BinaryHeader(0x0123456789ABCDEF, binaryMagic, 0x1122, 0x3344);
	BinaryHeader swappedHeader = header;
	byteswap(swappedHeader);
	assert(swappedHeader.magic == binaryMagic, "byteswap should preserve ASCII magic");
	assert(swappedHeader.tableHash == 0xEFCDAB8967452301, "byteswap should reverse tableHash");
	byteswap(swappedHeader);
	assert(swappedHeader == header, "header byteswap applied twice should be identity");
}

@system unittest {
	static immutable mizu.opcode.Opcode[4] program = [
		mizu.opcode.setImmediate(mizu.opcode.Opcode(&mizu.instructions.core.loadImmediate, mizu.opcode.Registers.t(0)), 40),
		mizu.opcode.Opcode(&mizu.instructions.core.debugPrint, 0, mizu.opcode.Registers.t(0)),
		mizu.opcode.Opcode(&mizu.instructions.core.add, 3, 2, 1),
		mizu.opcode.Opcode(&mizu.instructions.core.halt),
	];

	auto binary = toBinary(program[]).get;
	scope(exit) fp.dynarray.free(binary);
	assert(fp.dynarray.size(binary) == BinaryHeader.sizeof + 4 * SerializationOpcode.sizeof, "binary size should include header and 4 opcodes");

	auto restored = fromBinary(fp.dynarray.slice(binary)).get;
	scope(exit) fp.dynarray.free(restored);
	assert(fp.dynarray.size(restored) == 4, "restored program should have 4 opcodes");

	foreach (i; 0 .. 4)
		assert(fp.dynarray.slice(restored)[i] == program[i], "restored opcode should match original");
	assert(mizu.opcode.immediate(fp.dynarray.slice(restored)[0]) == 40, "restored immediate should equal 40");

	// Null instruction (`programEnd`) survives round-trip as ID 0.
	static immutable mizu.opcode.Opcode[1] terminator = [mizu.opcode.Opcode(null, 0, 0, 0)];
	auto end = toBinary(terminator[]).get;
	scope(exit) fp.dynarray.free(end);
	auto restoredEnd = fromBinary(fp.dynarray.slice(end)).get;
	scope(exit) fp.dynarray.free(restoredEnd);
	assert(fp.dynarray.slice(restoredEnd)[0].instruction is null, "programEnd should round-trip as null instruction");

	// Empty program round-trips cleanly.
	auto none = toBinary(program[0 .. 0]).get;
	scope(exit) fp.dynarray.free(none);
	assert(fp.dynarray.size(none) == BinaryHeader.sizeof, "empty program binary should contain only the header");
	auto restoredNone = fromBinary(fp.dynarray.slice(none)).get;
	scope(exit) fp.dynarray.free(restoredNone);
	assert(fp.dynarray.size(restoredNone) == 0, "empty program should decode to zero opcodes");

	// Corrupt magic, mismatched tableHash, truncated blob, and unknown instruction IDs are rejected.
	auto corrupt = fp.dynarray.slice(binary);
	ubyte[BinaryHeader.sizeof + SerializationOpcode.sizeof] damaged;
	fp.lifecycle.copy(damaged[], corrupt[0 .. damaged.length]);

	assert(fromBinary(damaged[0 .. BinaryHeader.sizeof - 1]).isNull, "truncated header should be rejected");
	assert(fromBinary(damaged[0 .. BinaryHeader.sizeof + 1]).isNull, "unaligned opcode payload should be rejected");

	damaged[8] = 'X';
	assert(fromBinary(damaged[]).isNull, "wrong magic bytes should be rejected");
	damaged[8] = 'M';

	damaged[0] ^= 0xFF;
	assert(fromBinary(damaged[]).isNull, "mismatched tableHash should be rejected");
	damaged[0] ^= 0xFF;

	// Unknown instruction ID in payload is rejected rather than turning into a null instruction.
	SerializationOpcode unknown = SerializationOpcode(mizu.lookup.defaultLookup.entryCount + 10, 0, 0, 0);
	version(BigEndian) byteswap(unknown);
	fp.lifecycle.copy(damaged[BinaryHeader.sizeof .. $], (cast(const(ubyte)*) &unknown)[0 .. SerializationOpcode.sizeof]);
	assert(fromBinary(damaged[]).isNull, "unknown instruction ID should be rejected");

	// Allocation refusal returns null without leaking.
	static import fp.testing;
	auto previous = fp.testing.limitAllocations(0);
	assert(toBinary(program[]).isNull, "toBinary should return null when allocation is refused");
	assert(fromBinary(fp.dynarray.slice(binary)).isNull, "fromBinary should return null when allocation is refused");
	fp.testing.restoreAllocator(previous);
}
