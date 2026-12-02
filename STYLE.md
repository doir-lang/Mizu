# Style guide

These conventions apply to D (`-betterC` on LDC), Python 3, and Markdown across the stack.
Mechanical checks (imports, naming (in DDoc examples and README code too), assert messages, member functions and `private` members, `bool` and `out` parameters, test annotations and module order, packed conditionals, tab indentation, layering, 70-line functions, recursion bounds, comment formatting and length, Python docstrings and ordering, and public DDoc examples) are enforced by `tools/lint.py` and `tools/doctest.py`; `tools/lint.py --review` also lists, without failing, findings that need a reader's judgment.

## Interfaces and API design

- Interfaces always side toward simple, typed, and readable; internal implementations may optimize for performance behind a clean boundary.
- Prefer plain-data structs operated on by free functions taking them by `ref` (`array.pushBack(x)`, `free(array)`), rather than methods or RAII destructors.
  Release resources explicitly with `scope(exit) free(...)`.
  A destructor is allowed only on a value that cannot outlive its declaration, such as a scoped lock guard (`bc.monitor.ReadGuard`) or stack storage (`fp.pointer.Array`).
  Use member functions only for operator overloads (`opIndex`, `opSlice`, `opDollar`), `@property` accessors that name part of a field (`isNull`), language or lifecycle protocol hooks (`empty`, `front`, `popFront`, `finalize`, `moveTo`, `copyTo`, `equal`, `contentHash`), and the methods a view protocol requires (`keyOf`, `hash`, `children`, `parent`, `left`, `right`, `height`, `weight`, `retain`, `release`, `makeLeaf`, `makeBinaryNode`, `appendChild`, `removeNode`), the static functions a lock protocol requires of the scope declaring a lock (`lockForReading`, `unlockForReading`, `lockForWriting`, `unlockForWriting`), or the static hooks a component protocol requires of a component type (`remapEntities`, `serialize`, `deserialize`).
  Python is not ported, so it uses classes and methods where they are idiomatic.
- Use typed container handles (`fp.dynarray.DynamicArray!T`, `fp.string.String`, `fp.hashtable.HashTable!T`) at container API boundaries so ownership and container kind are visible in the type; reserve raw `T*` for borrowed pointers and low-level allocation.
- Use named alias types (`EntityId`, `ComponentId`) instead of raw `uint` or `size_t` whenever an integer identifies a domain handle.
- Keep typed and untyped overloads, and mutable and `const` (or `inout`) read-only overloads, symmetric across a module; read-only queries (`find`, `isLocked`, `validateInvariants`) accept `const` receivers.
- Prefer small named enums over `bool` flag parameters (`GrowthPolicy.exact`, `KeyUniqueness.deduplicate`) so call sites read without looking up the callee.
- Do not return a result in an `out` parameter (`bool find(…, out T x)`): return `std.typecons.Nullable!T` or a small result struct so the value cannot be read without checking.
- Avoid one-line wrappers that only forward a call or reach into a field.
  Before keeping a wrapper, see whether renaming what it wraps would make the direct call read as well.
  Mark a protocol-required wrapper `// wrapper: <reason>` above its DDoc comment.

## Imports and naming

- Keep `static import` as the default so layer provenance stays clear, and keep all types, enums, constants, and non-UFCS calls fully qualified (`fp.dynarray.DynamicArray!T`, `fp.string.clone`, `fp.dynarray.free(array)`, or a short canonical module alias for deep multi-segment paths such as `import ast = doir.core.components.ast;`).
- Prefer UFCS (`array.pushBack(x)`, `text.slice.trim.startsWith("a")`) for operations on typed handles and value-transformation pipelines, selectively importing only functions called via UFCS (`import fp.string : slice, trim, startsWith;`) so provenance stays explicit at the top of the file; never alias symbols inside a selective import (`import mod : local = name;`).
- Never use bare unqualified `import module;`; the exception is a `public import` re-exporting names as part of the module's API.
- Keep imports within each block sorted alphabetically.
- In Python, import the module and call qualified (`pathlib.Path`) rather than aliasing or importing names directly; the exception is `from __future__ import …`.
- Name D in `camelCase` and Python in `snake_case`, with Python classes in `PascalCase`.
  Add a trailing underscore only when the plain name is a keyword (`out_`, `in_`, `with_`, `null_`, `string_`).
- Make names document themselves:
  - Spell words out: no C-heritage abbreviations (`allocate` not `malloc`, `context` not `ctx`, `array` not `da`).
  - Name the effect or result, not the mechanism (`lockForReading` not `readLock`, `wordEnd` for where a word ends).
  - Do not repeat what the module path or receiver type already says (`fp.pointer.allocate` needs no `Memory`).
  - Name sentinels for what they mean and split overloaded ones (`notInterned` and `refused`, not one `none`).
  - Use `ForReading` / `ForWriting` purpose suffixes (`lockForWriting`, `getForWriting`, `mapForWriting`).
  - Keep standard verbs readers expect: `free`, `size`, `find`, `insert`, `hash`, `create`, `contains`, `pushBack`, `pushFront`, `removeAt`.

## Layout and readability

- Indent with tabs.
- Order every D module **top-down** so a reader sees the interface before the machinery:
  1. Public types, enums, and constants.
     Order fields of hot or array-stored structs by descending alignment to avoid wasted interior padding.
  2. Public functions, grouped into sections separated by blank lines in reader order: lifecycle (`create`, `free`), then core operations and mutations (pairing `begin*`/`end*` in order), then queries and `validateInvariants`.
  3. `package` helper types and functions, then `private` helpers, below the public API under `// --- package helpers ---` / `// --- helpers ---` banners.
     Never mark a struct member `private`: member access control does not exist at the C/DOIR level.
  4. All `unittest` blocks consolidated at the bottom, explicitly annotated `@safe` or `@system`, in the same order as the sections they test.
- Order Python scripts bottom-up, ending with `main`.
- Declare local variables `immutable` or `const` whenever they are never modified.
  dscanner wrongly flags a variable passed by `ref` or moved from; declare it on one line and assign it on the next (`T x; x = …;`).
- Avoid horizontal compression: do not pack nested `if` statements onto one line or stack multi-condition ternaries into long expressions.
  Prefer named `immutable` intermediates and early returns so each line makes one clear step.
- Keep functions to 70 lines (`FN-size` in `tools/lint.py`): let the caller decide the cases and move straight-line work into helpers below it.

## Failure and invariants

- Every function that can fail documents how it reports failure (null, `false`, empty `Nullable`, `fp.pointer.notFound`, `fp.pointer.allocationRefused`, `None`, or exception) and what state it leaves its arguments in; prefer leaving them unchanged.
- Never drop the result of a call that can fail: check it, or discard it explicitly (`cast(void)` in D, `_ = …` in Python).
  Tests assert on it.
- Inject failures in tests only through `fp.testing.limitAllocations`, never a package's own failure switch.
  An acquisition that is not an allocation, such as creating an OS object, asks `fp.testing.acquisitionRefused` under `debug` so the same budget refuses it.
- Derive dependent limits from one named constant and `assert` the limit where values are accepted.
- Bound every recursion and loop over input with a named limit, asserted where depth or count grows; mark recursive functions `// bounded: <bound>` above their DDoc (`REC-Bound`), and prefer a worklist when it is no longer than recursion.
  External input (source text, network bytes, documents, programs) must meet a named limit and report failure, never stack-overflow or hang.
- Make contracts visible with plain `assert` in a three-part rhythm:
  1. Preconditions at the top, followed by a blank line.
  2. Uninterrupted body logic in the middle.
  3. A blank line, then postconditions and `validateInvariants(...)` checks, then `return`.
- Name every public invariant validator `validateInvariants` (never `validate`).
  Take small value handles by `const T` (so rvalues like `T.init` work) and large or locked structs by `ref const T`.
  For concurrent structures, keep `validateInvariants` race-free: never assert a cross-field invariant across two independent atomics outside exclusive ownership.
- Put one condition per `assert` (`assert(a);` then `assert(b);`) so failures pinpoint the exact clause.
- Give every `assert` a short explanatory message; omit redundant `"module.func: "` prefixes.
- Assert real contracts and invariants rather than tautologies that restate the preceding line.

## Comments, documentation, and Markdown

- Keep free-standing comments minimal and capped at 25 words: write one only for a non-obvious invariant, subtle lifetime rule, compiler workaround, or why a simpler approach fails.
  Never leave commented-out code or change logs in comments.
  A test case may open with one short line naming its scenario.
- Put a DDoc comment (`///` or `/** */`) on every public and `package` definition, including struct fields; `private` helpers do not need one.
  Document public functions' parameters and return values with DDoc `Params:` and `Returns:` sections.
  Public functions and templates include a short, `-betterC`-runnable `Examples:` `---` block (`tools/doctest.py`).
  `package` definitions need only a brief summary, not `Examples:`.
  Examples see their own module unqualified; everything else uses its full name.
  Example asserts follow the one-condition rule but need no message, since the example around them says what they show.
  When a platform `static if` or `version` gives several implementations, document only the first branch.
- Give every Python module, public function, and public class a docstring; a tool's module docstring includes a usage line.
- Put each sentence of every comment, docstring, and Markdown file on its own line (a list item's or block quote's later sentences continuing under its marker), with a blank line between paragraphs; never hard-wrap a sentence.
