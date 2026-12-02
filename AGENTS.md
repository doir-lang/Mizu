# Agent guidelines for Mizu

`Mizu` (`mizu.*`) is the portable register VM and instruction set built on `libfp` and `bc-threads` under `-betterC` on LDC.
Read `STYLE.md` before writing or reviewing code.

## Commands

| Check | Command |
| --- | --- |
| Unittests (threaded) | `dub test --compiler=ldc2` |
| Unittests (coroutine) | `dub build --build=unittest --config=unittest-coroutine --compiler=ldc2 && ./bin/mizu-tests-coroutine` |
| Documentation examples | `python3 tools/doctest.py` |
| Layering, naming, style | `python3 tools/lint.py` |
| Coverage | `python3 tools/coverage.py` |
| wasm32-wasi (single-threaded) | `python3 tools/wasi.py --node --single-threaded` |
| wasm32-wasi (threaded) | `python3 tools/wasi.py --node` |

Threading is a compile-time choice (`MizuNoHardwareThreads`), so run both `unittest` and `unittest-coroutine`.
Do not use `dub test -c unittest-coroutine`: dub substitutes a druntime `main` that registers nothing under `-betterC`.
Mizu requires an optimizing build (`-O1` or higher) and `libffi` unless built with `-version=MizuNoFFI` or `-version=MizuFFITrampolines`.
`tools/lint.py` and `tools/doctest.py` enforce the mechanical rules (imports, naming (in DDoc examples and README code too), assert messages, member functions and `private` members, `bool` and `out` parameters, test annotations and module order, packed conditionals, tab indentation, layering, 70-line functions, recursion bounds, comment formatting and length, Python docstrings and ordering, and public DDoc examples); `python3 tools/lint.py --review` also lists, without failing, findings that need a reader's judgment.

## Instruction documentation

- Examples in `tools/doctest.py` see their own module unqualified and the rest of Mizu through `static import mizu;`, so they write `mizu.Opcode` and import any UFCS helper they call (`import mizu.opcode : setImmediate;`).
  Module documentation may sketch configuration or user code in a `---` block; doctest does not compile those.
- Every instruction (a function with the `mizu.opcode.Instruction` signature) documents under `Params:` each of `out_`, `a`, and `b` it uses: whether it is a register index or immediate, and whether it is read or written.
  Write `immediate` when `a` and `b` hold one 32-bit value set with `setImmediate`, and say when `b` is a signed offset set with `setBranchImmediate`.
  Document any effect on the stack pointer, program counter, or environment beyond those fields.
- Its `Examples:` block is a short program run with `startFromEnvironment` that asserts on the registers or stack it leaves.

## Toolchain and `-betterC` gotchas

- **LDC only.** `libfp` refuses DMD.
- **`tests/runner.d` is explicit.** `-betterC` has no unittest runner, so add every new module with unittests to `tests/runner.d` or its tests silently do not run.
- **No `Nullable` of a slice.** Return `std.typecons.Nullable` only of a struct or pointer, never a slice or non-aggregate value; otherwise `toHash` pulls in druntime and breaks `-betterC` / MSVC linking.
- **`@nogc nothrow:` propagation.** Do not repeat `@nogc nothrow` on declarations covered by a label (including inside `version` and `static if`), but members of non-template structs/unions and hooks of non-template structs inside functions or `unittest` must state them explicitly.

## Layering

`libfp` is the bottom of the stack; `bc-threads` builds on it; `libdiagnose`, `libECRS`, `Mizu` and `bc-fetch` on those; `DOIRcore` and `DOIR` on all of them.

- Put code in the lowest library that has everything it needs; keep `Mizu` to the VM and instruction set.
- Only `mizu.ffi` (which loads and calls into native libraries) may import `core.sys.*` or `core.stdc.*` or call OS APIs; the rest of Mizu reaches the OS and C runtime through `libfp` and `bc-threads`.
- View a plain field atomically through `bc.platform.asShared`, never a hand-written `cast(shared …)`.
- Hold owned memory in a struct through `fp.lifecycle.Owned`, and compare and hash through `fp.lifecycle.equal` and `fp.lifecycle.contentHash` (never `memcmp` or raw struct bytes).
- When a pattern moves into a lower library, add the old pattern to `PUSHED` in every package's `tools/lint.py` with the replacement as its hint.

## Verification and bugs

- Give every data structure with invariants a `validateInvariants` function asserted at write and read boundaries (`python3 tools/lint.py --report` prints asserts per function).
- Give every stateful structure or input function a seeded test using `fp.algorithms.Random` and `fp.testing.limitAllocations`, checking against a simple model and verifying refused calls leave arguments unchanged.
- Put test-only helpers inside `version(unittest)` in D and in test files in Python; prefer merging new cases into existing tests covering the same section.
- Keep test coverage as close to 100% as possible (`python3 tools/coverage.py`); every uncovered line needs a reason.
- If you find a bug while working, fix it with a test that would have caught it rather than only reporting it, unless the fix would take a long time.
