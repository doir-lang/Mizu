/**
* Maps Mizu instructions between their fully qualified D names, host function pointers, and stable integer IDs used by serialization.
*
* `-betterC` has no static constructors, and needs none: D enumerates each instruction module at compile time via `__traits(allMembers)`, placing the entire table in read-only data with zero startup work or heap allocation.
*
* $(H3 Qualified names)
*
* The table stores fully qualified names (`mizu.instructions.core.add`, not `add`) so custom extension modules can define instructions without name collisions, and `mizu.portable_format.generateSourceFile` can import exactly the modules a program uses.
* `lookupId` also accepts bare names for convenience.
*
* $(H3 Extending the table)
*
* Pass your own instruction modules to `Lookup!(myproject.instructions)` and pass that alias as the first template argument to `toBinary`, `fromBinary`, `toPortable`, `fromPortable`, `generateSourceFile`, and `verifyProgram`.
* Mizu's built-in IDs stay untouched and your custom instructions follow starting at `builtinCount`.
*
* Every `Lookup` instantiation also computes a 64-bit compile-time `tableHash` over all instruction names in ID order, which `mizu.serialize` embeds in binary headers to reject mismatched builds.
*/
module mizu.lookup;

static import fp.pointer;
static import fp.string;

static import mizu.config;
static import mizu.instructions.atomic;
static import mizu.instructions.core;
static import mizu.instructions.dbg;
static import mizu.instructions.f32;
static import mizu.instructions.f64;
static import mizu.instructions.overflow;
static import mizu.instructions.parallel;
static import mizu.instructions.unsafe;
static import mizu.opcode;

static import std.meta;

static if (!mizu.config.noFFI) static import mizu.ffi.instructions;

@nogc nothrow:

/// Stable integer identifier for one instruction in a `Lookup` table.
alias Id = size_t;

/// One row of a `Lookup` table.
struct Entry {
	/**
	* Fully qualified D name (for example `mizu.instructions.core.add`), null-terminated so `.ptr` can be passed to C APIs.
	*
	* See_Also: `unqualifiedName`, `moduleOfName`
	*/
	string name;
	/// Host function pointer for this instruction, or `null` for `programEnd` (ID 0).
	mizu.opcode.Instruction instruction;
}

/**
* Compile-time instruction table covering Mizu's built-in instructions plus any `Extra` extension modules.
*
* `defaultLookup` is an alias for `Lookup!()`.
* Instantiate `Lookup!(your.module)` to include custom instructions while preserving all built-in IDs.
*
* Params:
*   Extra = zero or more D modules declaring custom `mizu.opcode.Instruction` functions
*
* Examples:
* ---
* alias plain = Lookup!();
* static assert(plain.entryCount == plain.builtinCount);
* assert(plain.lookupPointer(plain.lookupId("add")) is &mizu.add);
* ---
*/
template Lookup(Extra...) {
	static foreach (instructionModule; Extra)
		static assert(__traits(isModule, instructionModule), "Lookup arguments must be D modules declaring custom instructions.");

	private alias allModules = std.meta.AliasSeq!(builtinModules, Extra);

	/// Total number of entries in `table`, including `programEnd` at slot 0.
	enum size_t entryCount = 1 + totalInstructions!allModules;

	/// Number of built-in entries; `Extra` instructions start at this ID.
	enum size_t builtinCount = 1 + totalInstructions!builtinModules;

	private Entry[entryCount] buildTable() {
		Entry[entryCount] result;
		size_t i = 0;
		result[i++] = Entry(__traits(fullyQualifiedName, mizu.instructions.core.programEnd), null);
		static foreach (instructionModule; allModules)
			static foreach (name; instructionsOf!instructionModule)
				result[i++] = Entry(__traits(fullyQualifiedName, __traits(getMember, instructionModule, name)), &__traits(getMember, instructionModule, name));

		assert(i == entryCount, "lookup table entry count disagrees with collected instructions");
		return result;
	}

	/// Every known instruction indexed by ID, constructed at compile time.
	immutable Entry[entryCount] table = buildTable();

	private ulong computeTableHash() {
		ulong hash = fnvOffsetBasis;
		foreach (i; 0 .. entryCount) {
			foreach (character; table[i].name) {
				hash ^= cast(ubyte) character;
				hash *= fnvPrime;
			}
			hash ^= nameSeparator;
			hash *= fnvPrime;
		}
		return hash;
	}

	/// 64-bit FNV-1a fingerprint of every instruction name in ID order; embedded in serialized binaries to detect build mismatches.
	enum ulong tableHash = computeTableHash();

	private Id[entryCount] buildSortedByName(NameForm form)() {
		Id[entryCount] order;
		foreach (i; 0 .. entryCount) order[i] = i;
		foreach (i; 1 .. entryCount) {
			immutable key = order[i];
			const keyName = nameIn!form(table[key].name);
			size_t slot = i;
			while (slot > 0) {
				immutable previous = order[slot - 1];
				const previousName = nameIn!form(table[previous].name);
				if (previousName < keyName) break;
				if (previousName == keyName && previous < key) break;
				order[slot] = previous;
				--slot;
			}
			order[slot] = key;
		}
		return order;
	}

	private immutable Id[entryCount] sortedByName = buildSortedByName!(NameForm.qualified)();
	private immutable Id[entryCount] sortedByShortName = buildSortedByName!(NameForm.unqualified)();

	/// Reports whether `id` is a valid index in `table`.
	///
	/// Params:
	///   id = candidate instruction ID
	/// Returns: true if `id < entryCount`.
	///
	/// Examples:
	/// ---
	/// assert(defaultLookup.validId(0));
	/// assert(!defaultLookup.validId(fp.pointer.notFound));
	/// ---
	bool validId(Id id) { return id < entryCount; }

	/// Reports whether `id` refers to an instruction contributed by one of the `Extra` modules.
	///
	/// Params:
	///   id = candidate instruction ID
	/// Returns: true if `id` is in `[builtinCount, entryCount)`.
	///
	/// Examples:
	/// ---
	/// assert(!defaultLookup.isExtendedId(defaultLookup.lookupId("add")));
	/// ---
	bool isExtendedId(Id id) { return id >= builtinCount && id < entryCount; }

	/// Looks up an instruction's ID by name using binary search.
	///
	/// Accepts either a fully qualified name (`mizu.instructions.core.add`) or a bare name (`add`); when two modules declare the same bare name, the lowest ID wins unless qualified.
	///
	/// Params:
	///   name = qualified or bare instruction name
	/// Returns: the matching `Id`, or `fp.pointer.notFound` if unknown.
	///
	/// Examples:
	/// ---
	/// assert(defaultLookup.lookupId("add") == defaultLookup.lookupId("mizu.instructions.core.add"));
	/// assert(defaultLookup.lookupId("nosuchinstruction") == fp.pointer.notFound);
	/// ---
	Id lookupId(scope const(char)[] name) {
		static assert(entryCount < fp.pointer.allocationRefused, "instruction count must stay below sentinel range");

		immutable unqualified = moduleOfName(name).length == 0;
		auto order = unqualified ? sortedByShortName[] : sortedByName[];
		size_t low = 0;
		size_t high = entryCount;
		while (low < high) {
			immutable middle = low + (high - low) / 2;
			const candidate = unqualified ? unqualifiedName(table[order[middle]].name) : table[order[middle]].name;
			if (candidate < name) low = middle + 1;
			else high = middle;
		}
		if (low < entryCount) {
			const candidate = unqualified ? unqualifiedName(table[order[low]].name) : table[order[low]].name;
			if (fp.string.equal(candidate, name)) return order[low];
		}
		return fp.pointer.notFound;
	}

	/// Looks up an instruction's ID by its host function pointer.
	/// A null pointer maps to ID 0 (`programEnd`).
	///
	/// Params:
	///   instruction = instruction function pointer (or null for `programEnd`)
	/// Returns: the matching `Id`, or `fp.pointer.notFound` if unknown.
	///
	/// Examples:
	/// ---
	/// import mizu.opcode : Instruction;
	/// assert(defaultLookup.lookupId(&mizu.halt) != fp.pointer.notFound);
	/// assert(defaultLookup.lookupId(cast(mizu.opcode.Instruction) null) == 0);
	/// ---
	Id lookupId(mizu.opcode.Instruction instruction) {
		assert(table[0].instruction is null, "lookup slot 0 must be reserved for programEnd");

		foreach (id; 0 .. entryCount)
			if (table[id].instruction is instruction)
				return id;
		return fp.pointer.notFound;
	}

	/// Returns the function pointer for `id`, or null if `id` is out of range (or is ID 0, `programEnd`).
	/// Use `validId` to distinguish `programEnd` from an invalid ID.
	///
	/// Params:
	///   id = instruction ID to resolve
	/// Returns: the `mizu.opcode.Instruction` pointer, or null.
	///
	/// Examples:
	/// ---
	/// assert(defaultLookup.lookupPointer(defaultLookup.lookupId("halt")) is &mizu.halt);
	/// assert(defaultLookup.lookupPointer(fp.pointer.notFound) is null);
	/// ---
	mizu.opcode.Instruction lookupPointer(Id id) {
		if (!validId(id)) return null;

		assert(id == 0 || table[id].instruction !is null, "non-sentinel lookup entry must have a non-null function pointer");
		return table[id].instruction;
	}

	/// Returns the fully qualified name for `id`, or a null slice if `id` is out of range.
	///
	/// Params:
	///   id = instruction ID to resolve
	/// Returns: the null-terminated qualified name, or null.
	///
	/// Examples:
	/// ---
	/// assert(defaultLookup.lookupName(0) == "mizu.instructions.core.programEnd");
	/// assert(defaultLookup.lookupName(fp.pointer.notFound) is null);
	/// ---
	string lookupName(Id id) {
		if (!validId(id)) return null;

		assert(table[id].name.length > 0, "lookup entry must have a non-empty name");
		return table[id].name;
	}

}

/// Default lookup table covering all built-in Mizu instructions.
alias defaultLookup = Lookup!();

/**
* Extracts the bare instruction name after the last `.` in `name` (or all of `name` if unqualified).
*
* Params:
*   name = qualified or bare instruction name
* Returns: slice pointing to the unqualified suffix.
*
* Examples:
* ---
* assert(unqualifiedName("mizu.instructions.core.add") == "add");
* assert(unqualifiedName("add") == "add");
* ---
*/
const(char)[] unqualifiedName(return scope const(char)[] name) {
	foreach_reverse (i, character; name)
		if (character == '.') return name[i + 1 .. $];
	return name;
}

/**
* Extracts the module path before the last `.` in `name` (or an empty slice if unqualified).
*
* Params:
*   name = qualified or bare instruction name
* Returns: slice pointing to the module prefix.
*
* Examples:
* ---
* assert(moduleOfName("mizu.instructions.core.add") == "mizu.instructions.core");
* assert(moduleOfName("add").length == 0);
* ---
*/
const(char)[] moduleOfName(return scope const(char)[] name) {
	foreach_reverse (i, character; name)
		if (character == '.') return name[0 .. i];
	return name[0 .. 0];
}

// --- helpers ---

// Built-in instruction modules in ID order; FFI is appended last so toggling `MizuNoFFI` does not shift core IDs.
private alias ownModules = std.meta.AliasSeq!(
	mizu.instructions.core,
	mizu.instructions.dbg,
	mizu.instructions.f32,
	mizu.instructions.f64,
	mizu.instructions.unsafe,
	mizu.instructions.parallel,
	mizu.instructions.atomic,
	mizu.instructions.overflow,
);

private alias builtinModules = std.meta.AliasSeq!(ownModules, ffiModules!());

// The FFI instruction module, or nothing under `MizuNoFFI`; a template so `builtinModules` may name it before this point.
private template ffiModules() {
	static if (!mizu.config.noFFI)
		alias ffiModules = std.meta.AliasSeq!(mizu.ffi.instructions);
	else
		alias ffiModules = std.meta.AliasSeq!();
}

// True if `instructionModule.name` is a static function declared directly in `instructionModule` matching `mizu.opcode.Instruction`.
private template isInstruction(alias instructionModule, string name) {
	static if (__traits(compiles, __traits(getMember, instructionModule, name)))
		enum bool isInstruction = __traits(compiles, {
			alias symbol = __traits(getMember, instructionModule, name);
			static assert(__traits(isStaticFunction, symbol), "instruction must be a static function");
			// Ignore selective imports; only count functions declared directly by `instructionModule`.
			static assert(__traits(isSame, __traits(parent, symbol), instructionModule), "instruction must be declared directly in module");
			mizu.opcode.Instruction check = &symbol;
		});
	else
		enum bool isInstruction = false;
}

// Enumerates the instruction names declared in `instructionModule` without GC appends (so plain-D `@nogc` CTFE succeeds).
private template instructionsOf(alias instructionModule) {
	private size_t countInstructions() {
		size_t total = 0;
		foreach (name; __traits(allMembers, instructionModule))
			if (isInstruction!(instructionModule, name))
				++total;
		return total;
	}
	private string[countInstructions()] collect() {
		typeof(return) names;
		size_t i = 0;
		foreach (name; __traits(allMembers, instructionModule))
			if (isInstruction!(instructionModule, name))
				names[i++] = name;
		return names;
	}
	private enum collected = collect();

	// Sequence rather than array so `static foreach` does not trigger a GC append.
	private template expand(size_t i) {
		static if (i == collected.length) alias expand = std.meta.AliasSeq!();
		else alias expand = std.meta.AliasSeq!(collected[i], expand!(i + 1));
	}
	alias instructionsOf = expand!0;
}

// The 64-bit FNV-1a offset basis and prime `Lookup.tableHash` hashes with, and the byte it mixes in after each name.
private enum ulong fnvOffsetBasis = 0xcbf29ce484222325UL;
private enum ulong fnvPrime = 0x100000001b3UL;
private enum ulong nameSeparator = 0xFFUL;

// Which spelling of an instruction name a sorted index orders by.
private enum NameForm {
	qualified,
	unqualified,
}

// `name` in `form`: as stored, or with its module prefix removed.
private const(char)[] nameIn(NameForm form)(return scope const(char)[] name) {
	static if (form == NameForm.unqualified)
		return unqualifiedName(name);
	else
		return name;
}

// Counts total instructions across all modules in `Modules`.
private template totalInstructions(Modules...) {
	private enum size_t count = () {
		size_t total = 0;
		static foreach (instructionModule; Modules)
			total += instructionsOf!instructionModule.length;
		return total;
	}();
	alias totalInstructions = count;
}

@system unittest {
	assert(defaultLookup.lookupId(cast(mizu.opcode.Instruction) null) == 0, "null pointer should map to slot 0");
	assert(defaultLookup.lookupPointer(0) is null, "slot 0 should map to null pointer");
	assert(fp.string.equal(defaultLookup.lookupName(0), "mizu.instructions.core.programEnd"), "slot 0 name should be programEnd");

	immutable id = defaultLookup.lookupId("mizu.instructions.core.loadImmediate");
	assert(id != fp.pointer.notFound, "loadImmediate should exist in lookup table");
	assert(defaultLookup.lookupPointer(id) is &mizu.instructions.core.loadImmediate, "lookupPointer should return loadImmediate");
	assert(defaultLookup.lookupId(&mizu.instructions.core.loadImmediate) == id, "lookupId by pointer should match name lookup");
	assert(fp.string.equal(defaultLookup.lookupName(defaultLookup.lookupId(&mizu.instructions.core.loadImmediate)), "mizu.instructions.core.loadImmediate"), "lookup by pointer should return qualified name");
	assert(defaultLookup.lookupPointer(defaultLookup.lookupId("mizu.instructions.core.loadImmediate")) is &mizu.instructions.core.loadImmediate, "lookup by name should return pointer");

	assert(defaultLookup.lookupId("loadImmediate") == id, "bare name should resolve to loadImmediate");
	assert(defaultLookup.lookupPointer(defaultLookup.lookupId("loadImmediate")) is &mizu.instructions.core.loadImmediate, "lookup by bare name should return pointer");
	assert(defaultLookup.lookupId("mizu.instructions.f32.loadImmediate") == fp.pointer.notFound, "wrong module prefix should fail lookup");

	assert(defaultLookup.lookupId("add") != fp.pointer.notFound, "core.add should be registered");
	assert(defaultLookup.lookupId("divideSigned") != fp.pointer.notFound, "core.divideSigned should be registered");
	assert(defaultLookup.lookupId("remainderSigned") != fp.pointer.notFound, "core.remainderSigned should be registered");
	assert(defaultLookup.lookupId("breakpoint") != fp.pointer.notFound, "dbg.breakpoint should be registered");
	assert(defaultLookup.lookupId("addF32") != fp.pointer.notFound, "f32.addF32 should be registered");
	assert(defaultLookup.lookupId("addF64") != fp.pointer.notFound, "f64.addF64 should be registered");
	assert(defaultLookup.lookupId("copyMemory") != fp.pointer.notFound, "unsafe.copyMemory should be registered");
	assert(defaultLookup.lookupId("channelCreate") != fp.pointer.notFound, "parallel.channelCreate should be registered");
	assert(fp.string.equal(defaultLookup.lookupName(defaultLookup.lookupId("add")), "mizu.instructions.core.add"), "add qualified name should match");
	assert(fp.string.equal(defaultLookup.lookupName(defaultLookup.lookupId("breakpoint")), "mizu.instructions.dbg.breakpoint"), "breakpoint qualified name should match");
	assert(fp.string.equal(defaultLookup.lookupName(defaultLookup.lookupId("addF32")), "mizu.instructions.f32.addF32"), "addF32 qualified name should match");
	assert(fp.string.equal(defaultLookup.lookupName(defaultLookup.lookupId("addF64")), "mizu.instructions.f64.addF64"), "addF64 qualified name should match");
	assert(fp.string.equal(defaultLookup.lookupName(defaultLookup.lookupId("copyMemory")), "mizu.instructions.unsafe.copyMemory"), "copyMemory qualified name should match");
	assert(fp.string.equal(defaultLookup.lookupName(defaultLookup.lookupId("channelCreate")), "mizu.instructions.parallel.channelCreate"), "channelCreate qualified name should match");
	static if (!mizu.config.noFFI) {
		assert(fp.string.equal(defaultLookup.lookupName(defaultLookup.lookupId("createInterface")), "mizu.ffi.instructions.createInterface"), "createInterface qualified name should match");
		assert(defaultLookup.lookupId("pushTypeI8") != fp.pointer.notFound, "ffi.pushTypeI8 should be registered");
	}

	assert(defaultLookup.lookupId("floatRegister") == fp.pointer.notFound, "non-instruction helper must not be registered");
	assert(defaultLookup.lookupId("labelToImmediate") == fp.pointer.notFound, "labelToImmediate must not be registered");
	assert(defaultLookup.lookupId("newThread") == fp.pointer.notFound, "private helper must not be registered");
	assert(defaultLookup.lookupId("nosuchinstruction") == fp.pointer.notFound, "unknown name should return notFound");

	assert(defaultLookup.builtinCount == defaultLookup.entryCount, "default lookup builtinCount should equal entryCount");
	foreach (i; 0 .. defaultLookup.entryCount)
		assert(!defaultLookup.isExtendedId(i), "default lookup should contain no extended IDs");

	foreach (i; 0 .. defaultLookup.entryCount)
		foreach (other; i + 1 .. defaultLookup.entryCount) {
			assert(!fp.string.equal(defaultLookup.table[i].name, defaultLookup.table[other].name), "duplicate instruction names in lookup table");
			assert(defaultLookup.table[i].instruction !is defaultLookup.table[other].instruction, "duplicate instruction pointers in lookup table");
		}
}

@system unittest {
	static extern(C) void* stranger(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) @nogc nothrow {
		return null;
	}

	assert(stranger(null, null, null, null) is null, "stranger helper should return null");
	assert(defaultLookup.lookupId(cast(mizu.opcode.Instruction) &stranger) == fp.pointer.notFound, "unregistered pointer should return notFound");
	assert(defaultLookup.lookupName(defaultLookup.lookupId(cast(mizu.opcode.Instruction) &stranger)) is null, "unregistered pointer name lookup should return null");
	assert(!defaultLookup.validId(fp.pointer.notFound), "notFound sentinel should not be validId");
	assert(defaultLookup.lookupName(fp.pointer.notFound) is null, "out-of-range lookupName should return null");
	assert(defaultLookup.lookupPointer(fp.pointer.notFound) is null, "out-of-range lookupPointer should return null");

	auto rebuilt = defaultLookup.buildTable();
	foreach (i; 0 .. defaultLookup.entryCount) {
		assert(fp.string.equal(rebuilt[i].name, defaultLookup.table[i].name), "rebuilt table name should match immutable table");
		assert(rebuilt[i].instruction is defaultLookup.table[i].instruction, "rebuilt table pointer should match immutable table");
	}
}

version(unittest) private extern(C) void* testExtraInstruction(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	return null;
}

@system unittest {
	alias extended = Lookup!(mizu.lookup);

	assert(extended.builtinCount == defaultLookup.entryCount, "extended lookup should preserve builtinCount");
	assert(extended.entryCount > defaultLookup.entryCount, "extended lookup should append custom instructions");
	assert(extended.tableHash != defaultLookup.tableHash, "extended lookup should have a distinct tableHash");
	foreach (i; 0 .. defaultLookup.entryCount) {
		assert(fp.string.equal(extended.lookupName(i), defaultLookup.lookupName(i)), "extended lookup should keep built-in names");
		assert(extended.lookupPointer(i) is defaultLookup.lookupPointer(i), "extended lookup should keep built-in pointers");
	}

	immutable id = extended.lookupId("mizu.lookup.testExtraInstruction");
	assert(id != fp.pointer.notFound, "custom instruction should be registered by qualified name");
	assert(extended.lookupId("testExtraInstruction") == id, "custom instruction should be registered by bare name");
	assert(fp.string.equal(extended.lookupName(id), "mizu.lookup.testExtraInstruction"), "custom instruction name should match");
	assert(id >= extended.builtinCount, "custom instruction ID should start at builtinCount");
	assert(extended.isExtendedId(id), "custom instruction should report isExtendedId");
	assert(extended.lookupPointer(id) is cast(mizu.opcode.Instruction) &testExtraInstruction, "custom pointer should resolve");
	assert(extended.lookupId(cast(mizu.opcode.Instruction) &testExtraInstruction) == id, "custom pointer should map to ID");

	assert(defaultLookup.lookupId("mizu.lookup.testExtraInstruction") == fp.pointer.notFound, "default lookup must not see custom instruction");
	assert(defaultLookup.lookupId("testExtraInstruction") == fp.pointer.notFound, "default lookup must not see bare custom name");
	assert(defaultLookup.lookupId(cast(mizu.opcode.Instruction) &testExtraInstruction) == fp.pointer.notFound, "default lookup must not see custom pointer");
	assert(testExtraInstruction(null, null, null, null) is null, "testExtraInstruction should return null");
}

@system unittest {
	foreach (i; 0 .. defaultLookup.entryCount) {
		const name = defaultLookup.table[i].name;
		assert(moduleOfName(name).length > 0, "stored name must include module prefix");
		assert(unqualifiedName(name).length > 0, "stored name must include unqualified suffix");
		assert(name.ptr[name.length] == '\0', "stored name must be null-terminated");
	}

	assert(fp.string.equal(moduleOfName("mizu.instructions.core.add"), "mizu.instructions.core"), "moduleOfName should extract module path");
	assert(fp.string.equal(unqualifiedName("mizu.instructions.core.add"), "add"), "unqualifiedName should extract instruction name");
	assert(moduleOfName("add").length == 0, "moduleOfName on bare name should be empty");
	assert(fp.string.equal(unqualifiedName("add"), "add"), "unqualifiedName on bare name should return input");
	assert(moduleOfName("").length == 0, "moduleOfName on empty string should be empty");
	assert(unqualifiedName("").length == 0, "unqualifiedName on empty string should be empty");
}
