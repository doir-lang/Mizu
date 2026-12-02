/**
* Compile-time FFI trampoline backend for targets without `libffi` (especially WebAssembly).
*
* Generates a typed C-ABI call trampoline lazily per `maxArguments` for every signature up to `maxArguments` parameters.
* Argument types collapse to four ABI classes (32-bit integer, 64-bit integer, `float`, `double`), and return types collapse to five (`void`, 32-bit integer, 64-bit integer, `float`, `double`) with narrow integer sign- or zero-extension applied after the call.
* On WebAssembly, a function pointer is a table index invoked via `call_indirect`, which traps cleanly if a signature does not match.
*/
module mizu.ffi.trampoline;

static import fp.algorithms;

static import mizu.config;

@nogc nothrow:

/// Scalar C-ABI type pushed onto the FFI type stack by `pushType*` instructions.
enum Kind : ubyte {
	void_,   /// `void` (valid only as the return type)
	i8,      /// `int8_t`
	u8,      /// `uint8_t`
	i16,     /// `int16_t`
	u16,     /// `uint16_t`
	i32,     /// `int32_t`
	u32,     /// `uint32_t`
	i64,     /// `int64_t`
	u64,     /// `uint64_t`
	f32,     /// `float`
	f64,     /// `double`
	pointer, /// `void*`
}

/// Compiled trampoline handle returned by `find` and passed to `invoke`; packs into one 64-bit Mizu register via `pack`/`unpack`.
struct Handle {
	/// 1-based index into the compiled trampoline table, or zero for an invalid handle.
	uint index;
	/// Original return `Kind`, used by `invoke` to sign- or zero-extend narrow integer results.
	Kind returnKind;
}

/// Invokes `callee` with the trampoline's signature, reading arguments from `arguments` and writing the raw return value into `*result`.
alias Trampoline = void function(const(void)* callee, const(ulong)* arguments, ulong* result) @nogc nothrow;

/**
* Encodes `handle` into a 64-bit register value; `Handle.init` encodes to zero and every valid handle encodes to a non-zero value.
*
* Params:
*   handle = trampoline handle to encode
* Returns: the packed 64-bit representation.
*
* Examples:
* ---
* immutable handle = Handle(3, Kind.i16);
* assert(unpack(pack(handle)) == handle);
* assert(pack(Handle.init) == 0);
* ---
*/
ulong pack(Handle handle) {
	return (cast(ulong) handle.returnKind << 32) | handle.index;
}

/**
* Decodes a 64-bit register value previously produced by `pack`.
*
* Params:
*   bits = packed 64-bit representation
* Returns: the decoded `Handle`.
*
* Examples:
* ---
* assert(unpack(0) == Handle.init);
* assert(unpack(pack(Handle(7, Kind.f32))) == Handle(7, Kind.f32));
* ---
*/
Handle unpack(ulong bits) {
	return Handle(cast(uint) bits, cast(Kind)(bits >> 32));
}

/**
* Checks whether `handle` names a valid entry in the trampoline table for `maxArguments`.
*
* Params:
*   maxArguments = maximum parameter count of the trampoline table (defaults to `mizu.config.maximumTrampolineArguments`)
*   handle = trampoline handle to validate
* Returns: true if `handle` can be passed to `invoke!maxArguments`.
*
* Examples:
* ---
* static immutable Kind[2] signature = [Kind.i32, Kind.i32];
* assert(isValid!1(find!1(signature[])));
* assert(!isValid!1(Handle.init));
* ---
*/
bool isValid(size_t maxArguments = mizu.config.maximumTrampolineArguments)(Handle handle) {
	return handle.index > 0
		&& handle.index <= blockStart(maxArguments + 1)
		&& handle.returnKind <= Kind.max;
}

/**
* Looks up the compiled trampoline handle for a signature whose return type is `kinds[0]` and whose parameter types are `kinds[1 .. $]`.
*
* Params:
*   maxArguments = maximum parameter count included in this trampoline table (defaults to `mizu.config.maximumTrampolineArguments`)
*   kinds = non-empty slice of types with the return type first followed by each parameter type
* Returns: a valid `Handle`, or `Handle.init` if any parameter is `Kind.void_` or the parameter count exceeds `maxArguments`.
*
* Examples:
* ---
* static extern(C) int negate(int value) @nogc nothrow { return -value; }
* static immutable Kind[2] signature = [Kind.i32, Kind.i32];
* immutable handle = find!1(signature[]);
* ulong[1] arguments = [5];
* ulong result;
* invoke!1(handle, &negate, arguments.ptr, &result);
* assert(cast(long) result == -5);
* static immutable Kind[2] voidArgument = [Kind.i32, Kind.void_];
* assert(find!1(voidArgument[]).index == 0);
* ---
*/
Handle find(size_t maxArguments = mizu.config.maximumTrampolineArguments)(scope const(Kind)[] kinds) {
	immutable count = kinds.length;
	assert(count > 0, "signature must include at least its return type");
	immutable arguments = count - 1;
	if (arguments > maxArguments) return Handle.init;

	size_t code = returnClass(kinds[0]);
	foreach (kind; kinds[1 .. $]) {
		immutable class_ = argumentClass(kind);
		if (class_ < 0) return Handle.init;
		code = code * argumentTypes.length + class_;
	}
	immutable index = blockStart(arguments) + code;

	assert(index < blockStart(arguments + 1), "computed trampoline index exceeds block bounds");
	return Handle(cast(uint)(index + 1), kinds[0]);
}

/**
* Invokes `callee` through the compiled trampoline identified by `handle`, extending narrow integer return values according to `handle.returnKind`.
*
* The trampoline table for `maxArguments` is instantiated lazily on first call, so builds that use `libffi` pay nothing for it.
*
* Params:
*   maxArguments = maximum parameter count matching the `find!maxArguments` call (defaults to `mizu.config.maximumTrampolineArguments`)
*   handle = valid `Handle` returned by `find!maxArguments`
*   callee = host C function pointer to call
*   arguments = pointer to the 64-bit argument register array
*   result = destination for the extended return value (unused when `handle.returnKind == Kind.void_`)
*
* Examples:
* ---
* static extern(C) byte negateByte(byte value) @nogc nothrow { return cast(byte) -value; }
* static immutable Kind[2] signature = [Kind.i8, Kind.i8];
* ulong[1] arguments = [5];
* ulong result;
* invoke!1(find!1(signature[]), &negateByte, arguments.ptr, &result);
* assert(cast(long) result == -5);
* ---
*/
void invoke(size_t maxArguments = mizu.config.maximumTrampolineArguments)(Handle handle, const(void)* callee, const(ulong)* arguments, ulong* result) {
	assert(isValid!maxArguments(handle), "trampoline handle must be valid");
	assert(table!maxArguments.entries[handle.index - 1] !is null, "trampoline table entry must not be null");

	table!maxArguments.entries[handle.index - 1](callee, arguments, result);
	if (handle.returnKind != Kind.void_)
		*result = extendReturn(handle.returnKind, *result);
}

// --- helpers ---

// D types used for each argument and return ABI class, in table index order.
private immutable string[4] argumentTypes = ["uint", "ulong", "float", "double"];
private immutable string[5] returnTypes = ["void", "uint", "ulong", "float", "double"];

// What `argumentClass` returns for `Kind.void_`, which no parameter may have.
private enum int notAnArgument = -1;

// Maps `kind` to its index in `argumentTypes`, or `notAnArgument` for `void_`.
private int argumentClass(Kind kind) {
	final switch (kind) {
		case Kind.void_: return notAnArgument;
		case Kind.i8, Kind.u8, Kind.i16, Kind.u16, Kind.i32, Kind.u32: return 0;
		case Kind.i64, Kind.u64: return 1;
		case Kind.f32: return 2;
		case Kind.f64: return 3;
		case Kind.pointer: return size_t.sizeof == uint.sizeof ? 0 : 1;
	}
}

// Maps `kind` to its index in `returnTypes`.
private int returnClass(Kind kind) {
	final switch (kind) {
		case Kind.void_: return 0;
		case Kind.i8, Kind.u8, Kind.i16, Kind.u16, Kind.i32, Kind.u32: return 1;
		case Kind.i64, Kind.u64: return 2;
		case Kind.f32: return 3;
		case Kind.f64: return 4;
		case Kind.pointer: return size_t.sizeof == uint.sizeof ? 1 : 2;
	}
}

// Sign- or zero-extends a narrow integer return value stored in `raw` to 64 bits.
private ulong extendReturn(Kind returnKind, ulong raw) {
	final switch (returnKind) {
		case Kind.i8: return cast(long) cast(byte) raw;
		case Kind.u8: return cast(ubyte) raw;
		case Kind.i16: return cast(long) cast(short) raw;
		case Kind.u16: return cast(ushort) raw;
		case Kind.i32: return cast(long) cast(int) raw;
		case Kind.u32: return cast(uint) raw;
		case Kind.void_, Kind.i64, Kind.u64, Kind.f32, Kind.f64, Kind.pointer:
			return raw;
	}
}

// Starting index in `table` for all signatures taking `arguments` parameters.
private size_t blockStart(size_t arguments) {
	size_t start = 0;
	size_t signatures = returnTypes.length;
	foreach (_; 0 .. arguments) {
		start += signatures;
		signatures *= argumentTypes.length;
	}

	assert(arguments == 0 || start >= returnTypes.length, "trampoline block offset overlaps earlier block");
	return start;
}

// Calls `callee` as an `extern(C) Return function(Parameters)`, converting each register in `arguments` to its parameter type.
private void trampoline(Return, Parameters...)(const(void)* callee, const(ulong)* arguments, ulong* result) {
	assert(callee !is null, "foreign function pointer must not be null");
	assert(arguments !is null || Parameters.length == 0, "arguments pointer must not be null when parameters exist");

	alias Function = extern(C) Return function(Parameters) @nogc nothrow;
	Parameters values;
	static foreach (i, Parameter; Parameters) {
		static if (is(Parameter == float))
			values[i] = fp.algorithms.floatFromBits(cast(uint) arguments[i]);
		else static if (is(Parameter == double))
			values[i] = fp.algorithms.floatFromBits(arguments[i]);
		else
			values[i] = cast(Parameter) arguments[i];
	}

	static if (is(Return == void))
		(cast(Function) callee)(values);
	else static if (is(Return == float))
		*result = fp.algorithms.floatToBits((cast(Function) callee)(values));
	else static if (is(Return == double))
		*result = fp.algorithms.floatToBits((cast(Function) callee)(values));
	else
		*result = (cast(Function) callee)(values);
}

// Generates the compile-time trampoline array literal (return class most significant, last argument least).
private string tableSource(size_t maxArguments) {
	string source = "[";
	foreach (arguments; 0 .. maxArguments + 1) {
		size_t combinations = 1;
		foreach (_; 0 .. arguments) combinations *= argumentTypes.length;
		foreach (returned; returnTypes) {
			foreach (code; 0 .. combinations) {
				source ~= "&trampoline!(" ~ returned;
				size_t place = combinations;
				foreach (_; 0 .. arguments) {
					place /= argumentTypes.length;
					source ~= ", " ~ argumentTypes[code / place % argumentTypes.length];
				}
				source ~= "),";
			}
		}
	}
	return source ~ "]";
}

// Lazily instantiated per `maxArguments` so unused trampoline tables are never compiled.
private template table(size_t maxArguments) {
	private enum string source = tableSource(maxArguments);
	private immutable Trampoline[blockStart(maxArguments + 1)] entries = mixin(source);
}

@system unittest {
	__gshared uint sunk;
	static extern(C) void sink(uint value) @nogc nothrow { sunk = value; }
	static extern(C) byte negateByte(byte value) @nogc nothrow { return cast(byte) -value; }
	static extern(C) ubyte incrementUbyte(ubyte value) @nogc nothrow { return cast(ubyte)(value + 1); }
	static extern(C) short negateShort(short value) @nogc nothrow { return cast(short) -value; }
	static extern(C) ushort incrementUshort(ushort value) @nogc nothrow { return cast(ushort)(value + 1); }
	static extern(C) int negate(int value) @nogc nothrow { return -value; }
	static extern(C) uint twice(uint value) @nogc nothrow { return 2 * value; }
	static extern(C) ulong add(long left, ulong right) @nogc nothrow { return left + right; }
	static extern(C) float half(float value) @nogc nothrow { return value / 2; }
	static extern(C) double sum(double left, float right) @nogc nothrow { return left + right; }
	static extern(C) void* identity(void* pointer) @nogc nothrow { return pointer; }

	ulong result;
	ulong[2] arguments;
	Handle handle;

	static immutable Kind[2] sinkKinds = [Kind.void_, Kind.u32];
	arguments[0] = 7;
	handle = find!2(sinkKinds[]);
	invoke!2(handle, &sink, arguments.ptr, &result);
	assert(sunk == 7, "void trampoline should pass u32 argument");
	assert(unpack(pack(handle)) == handle, "pack and unpack should round-trip a handle");
	assert(isValid!2(handle), "found handle should be valid");
	assert(!isValid!2(Handle.init), "default handle should be invalid");

	static immutable Kind[2] i8Kinds = [Kind.i8, Kind.i8];
	arguments[0] = 5;
	invoke!2(find!2(i8Kinds[]), &negateByte, arguments.ptr, &result);
	assert(cast(long) result == -5, "i8 return should sign-extend");

	static immutable Kind[2] u8Kinds = [Kind.u8, Kind.u8];
	arguments[0] = 250;
	invoke!2(find!2(u8Kinds[]), &incrementUbyte, arguments.ptr, &result);
	assert(result == 251, "u8 return should zero-extend");

	static immutable Kind[2] i16Kinds = [Kind.i16, Kind.i16];
	arguments[0] = 300;
	invoke!2(find!2(i16Kinds[]), &negateShort, arguments.ptr, &result);
	assert(cast(long) result == -300, "i16 return should sign-extend");

	static immutable Kind[2] u16Kinds = [Kind.u16, Kind.u16];
	arguments[0] = 60_000;
	invoke!2(find!2(u16Kinds[]), &incrementUshort, arguments.ptr, &result);
	assert(result == 60_001, "u16 return should zero-extend");

	static immutable Kind[2] negateKinds = [Kind.i32, Kind.i32];
	arguments[0] = 5;
	invoke!2(find!2(negateKinds[]), &negate, arguments.ptr, &result);
	assert(cast(long) result == -5, "i32 return should sign-extend");

	static immutable Kind[2] twiceKinds = [Kind.u32, Kind.u32];
	arguments[0] = 0x8000_0001;
	invoke!2(find!2(twiceKinds[]), &twice, arguments.ptr, &result);
	assert(result == 2, "u32 return should wrap and zero-extend");

	static immutable Kind[3] addKinds = [Kind.u64, Kind.i64, Kind.u64];
	arguments = [3, 4];
	invoke!2(find!2(addKinds[]), &add, arguments.ptr, &result);
	assert(result == 7, "u64 return should sum 64-bit args");

	static immutable Kind[2] halfKinds = [Kind.f32, Kind.f32];
	*cast(float*) &arguments[0] = 3;
	invoke!2(find!2(halfKinds[]), &half, arguments.ptr, &result);
	assert(*cast(float*) &result == 1.5f, "f32 trampoline should return half");

	static immutable Kind[3] sumKinds = [Kind.f64, Kind.f64, Kind.f32];
	*cast(double*) &arguments[0] = 1.25;
	*cast(float*) &arguments[1] = 2;
	invoke!2(find!2(sumKinds[]), &sum, arguments.ptr, &result);
	assert(*cast(double*) &result == 3.25, "f64 trampoline should sum f64 and f32");

	static immutable Kind[2] identityKinds = [Kind.pointer, Kind.pointer];
	arguments[0] = cast(size_t) &sunk;
	invoke!2(find!2(identityKinds[]), &identity, arguments.ptr, &result);
	assert(result == cast(size_t) &sunk, "pointer trampoline should round-trip address");

	static immutable Kind[2] voidArgument = [Kind.i32, Kind.void_];
	assert(find!2(voidArgument[]).index == 0, "void parameter should return invalid handle");
	Kind[4] tooMany = Kind.i32;
	assert(find!2(tooMany[]).index == 0, "too many arguments should return invalid handle");
}
