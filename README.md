![Mizu's Mascot](docs/mizu.svg)

# Mizu

[![Unlicensed](https://flat.badgen.net/github/license/joshuadahlunr/mizuvm)](LICENSE) [![DOI](https://flat.badgen.net/static/DOI/10.5281%2Fzenodo.15578022/cyan)](https://doi.org/10.5281/zenodo.15578021)

A lightweight, extensible `-betterC` D virtual machine loosely modeled after RISC-V assembly, with tail-call-threaded dispatch, built-in FFI, threading/coroutines, and portable binary snapshots.

Read the [documentorial](docs/index.md) for a walkthrough of Mizu's instruction set and execution model.

## Mental model and constraints

- **Register-and-stack VM:** Programs are arrays of `Opcode` values operating on virtual registers and a virtual stack, with zero GC, druntime, or static constructors (`-betterC`, `@nogc nothrow`).
- **Tail-call dispatch (LDC + `-O1` or higher required):** Every instruction tail-calls the next via `mixin(nextInstruction)`.
  DMD is rejected at compile time because it does not eliminate tail calls, and LDC at `-O0` overflows the stack on loops; see [Tail calls](#tail-calls).
- **Extensible at compile time:** Downstream packages add custom instructions with `Lookup!(my.module)` without modifying Mizu.
- **FFI and threading:** Calls native libraries through `libffi` (or compile-time trampolines via `-version=MizuFFITrampolines`, implied on WASI; drop FFI with `-version=MizuNoFFI`).
  Threading uses [bc-threads](https://github.com/doir-lang/bc-threads) or falls back to a round-robin coroutine scheduler (`-version=MizuNoHardwareThreads`).

## Quick start

```d
static import mizu;
import mizu.opcode : setImmediate;

static immutable mizu.Opcode[3] program = [
	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(40),
	mizu.Opcode(&mizu.debugPrint, 0, mizu.Registers.t(0)),
	mizu.Opcode(&mizu.halt),
];

extern(C) int main() {
	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	// `halt` returns null; a trap aborts unless `environment.errorHandler` is set.
	cast(void) mizu.startFromEnvironment(program[], environment);
	return 0;
}
```

## File map

Files are listed in recommended reading order: VM core and dispatch first, then instruction sets, FFI, concurrency, compile-time lookup, serialization, and the umbrella re-export.

### Library (`source/mizu/`)

| Path | Module | Role |
| --- | --- | --- |
| [source/mizu/config.d](source/mizu/config.d) | `mizu.config` | Compile-time knobs (`stackSizeKilobytes`, `maximumLabelSearch`, `maximumTrampolineArguments`, `coroutineReductionBudget`). |
| [source/mizu/opcode.d](source/mizu/opcode.d) | `mizu.opcode` | `Opcode`, `Registers`, `RegistersAndStack`, `Trap`, `TrapCode`, `ErrorHandler`, `CoroutineScheduler`, `nextInstruction`, and environment setup/entry. |
| [source/mizu/instructions/core.d](source/mizu/instructions/core.d) | `mizu.instructions.core` | Integer arithmetic (signed and unsigned), masked shifts, control flow, labels, unaligned-safe stack moves, and register moves. |
| [source/mizu/instructions/dbg.d](source/mizu/instructions/dbg.d) | `mizu.instructions.dbg` | Debug `breakpoint` instruction. |
| [source/mizu/instructions/f32.d](source/mizu/instructions/f32.d) | `mizu.instructions.f32` | 32-bit IEEE 754 floating-point instructions. |
| [source/mizu/instructions/f64.d](source/mizu/instructions/f64.d) | `mizu.instructions.f64` | 64-bit IEEE 754 floating-point instructions. |
| [source/mizu/instructions/overflow.d](source/mizu/instructions/overflow.d) | `mizu.instructions.overflow` | Checked arithmetic overflow predicates. |
| [source/mizu/instructions/unsafe.d](source/mizu/instructions/unsafe.d) | `mizu.instructions.unsafe` | Raw host heap allocation and unaligned-safe pointer memory instructions. |
| [source/mizu/instructions/atomic.d](source/mizu/instructions/atomic.d) | `mizu.instructions.atomic` | Sequentially consistent 64-bit atomic operations. |
| [source/mizu/ffi/libffi.d](source/mizu/ffi/libffi.d) | `mizu.ffi.libffi` | Minimal `libffi` declarations and per-target ABI constants. |
| [source/mizu/ffi/trampoline.d](source/mizu/ffi/trampoline.d) | `mizu.ffi.trampoline` | CTFE-generated C ABI call trampolines for WASI and libffi-free builds. |
| [source/mizu/ffi/instructions.d](source/mizu/ffi/instructions.d) | `mizu.ffi.instructions` | VM instructions for building call interfaces (`void`, `i8`/`u8`..`i64`/`u64`, `f32`/`f64`, `pointer`) and invoking foreign functions. |
| [source/mizu/ffi/package.d](source/mizu/ffi/package.d) | `mizu.ffi` | Public re-export of the FFI layer. |
| [source/mizu/instructions/parallel.d](source/mizu/instructions/parallel.d) | `mizu.instructions.parallel` | Threading, bounded channels, and shared read/write mutexes (OS threads or coroutine scheduler). |
| [source/mizu/instructions/package.d](source/mizu/instructions/package.d) | `mizu.instructions` | Re-export of all built-in instruction groups. |
| [source/mizu/lookup.d](source/mizu/lookup.d) | `mizu.lookup` | Compile-time `Lookup` template mapping instructions to IDs, qualified names, function pointers, and `tableHash`. |
| [source/mizu/verify.d](source/mizu/verify.d) | `mizu.verify` | Pre-execution static bytecode verifier (`verifyProgram`). |
| [source/mizu/serialize.d](source/mizu/serialize.d) | `mizu.serialize` | Versioned binary serialization (`BinaryHeader`, `toBinary`, `fromBinary`). |
| [source/mizu/portable_format.d](source/mizu/portable_format.d) | `mizu.portable_format` | Portable binary snapshots (`toPortable`, `fromPortable`) and D source generation (`generateSourceFile`). |
| [source/mizu/package.d](source/mizu/package.d) | `mizu` | Public re-export of the VM, instructions, verifier, lookup, and serializers. |

### Docs, examples, tests, and tools

| Path | Role |
| --- | --- |
| [docs/index.md](docs/index.md) | Documentorial covering Mizu programs and instructions. |
| [examples/](examples/) | Runnable demos: `fib.d`, `bubble.d`, `threads.d`, `triangle.d` (GLFW/OpenGL over FFI). |
| [tests/vm_tests.d](tests/vm_tests.d) | End-to-end VM execution tests. |
| [tests/runner.d](tests/runner.d) | `-betterC` unittest runner (add new modules with unittests here). |
| [tools/lint.py](tools/lint.py) | Enforces the rules in [AGENTS.md](AGENTS.md). |
| [tools/doctest.py](tools/doctest.py) | Compiles and runs every DDoc example and reports missing docs. |
| [tools/coverage.py](tools/coverage.py) | Merges `-cov=ctfe` line coverage across both threaded and coroutine builds. |
| [tools/wasi.py](tools/wasi.py) | Builds and runs WASI tests (`--node`, `--serve`, `--single-threaded`). |
| [tests/wasi/](tests/wasi/) | Browser and Node WASI worker harness. |
| [tools/vcpkg-libffi.ps1](tools/vcpkg-libffi.ps1) | Stages `libffi` into `.vcpkg/lib/ffi.lib` on Windows. |

## Integrating Mizu

Add Mizu to `dub.json` pinned by commit hash (working around dub's git branch bug, [dub#2697](https://github.com/dlang/dub/issues/2697) / [dub#3047](https://github.com/dlang/dub/issues/3047)), and keep optimization enabled even in `debug`:

```json
{
	"dependencies": {
		"mizu": {
			"repository": "git+https://github.com/joshuadahlunr/MizuVM.git",
			"version": "<commit hash>"
		}
	},
	"dflags-ldc": ["-betterC", "-checkaction=C"],
	"buildTypes": {
		"debug": { "buildOptions": ["debugMode", "debugInfo", "optimize"] }
	}
}
```

### Adding custom instructions

Define instructions in your own module and instantiate `Lookup!(your.module)` so serializers resolve both built-in and custom instructions at compile time:

```d
module myproject.instructions;

static import mizu.lookup;
static import mizu.opcode;

extern(C) void* myInstruction(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) @nogc nothrow {
	registers[programCounter.out_] = registers[programCounter.a] + 1;
	// `nextInstruction` names `mizu.opcode`, so the module mixing it in must import it.
	mixin(mizu.opcode.nextInstruction);
}

alias myLookup = mizu.lookup.Lookup!(myproject.instructions);
```

Pass `myLookup` as the first template argument to `toPortable!myLookup`, `fromPortable!myLookup`, and `generateSourceFile!myLookup` (they default to `Lookup!()`).

## Building and testing

Requires [dub](https://dub.pm), LDC, and `libffi` (`apt install libffi-dev`, `brew install libffi`, or `tools/vcpkg-libffi.ps1` on Windows) unless building with `-version=MizuNoFFI` or `-version=MizuFFITrampolines`.

```sh
dub build --config=library --compiler=ldc2    # static library
dub test --compiler=ldc2                      # unit + end-to-end tests (OS threads)
dub build -c unittest-coroutine --build=unittest --compiler=ldc2 && ./bin/mizu-tests-coroutine
dub run -c example-fib --compiler=ldc2        # recursive Fibonacci
dub run -c example-bubble --compiler=ldc2     # bubble sort on Mizu's stack
dub run -c example-threads --compiler=ldc2    # thread + channel + FFI
dub run -c example-triangle --compiler=ldc2   # GLFW/OpenGL triangle over FFI
python3 tools/doctest.py                      # compile and run all DDoc examples
python3 tools/lint.py                         # check AGENTS.md rules
python3 tools/coverage.py                     # merged coverage (-v for uncovered lines)
```

Do not use `dub test -c unittest-coroutine`: for non-default configurations, dub substitutes its own druntime `main` instead of [tests/runner.d](tests/runner.d).
Build and run `./bin/mizu-tests-coroutine` directly as shown above.

### WebAssembly

```sh
python3 tools/wasi.py --node                     # threaded wasm32-wasip1-threads (+tail-call)
python3 tools/wasi.py --node --single-threaded   # coroutine scheduler fallback
python3 tools/wasi.py --serve                    # threaded browser test runner
```

Threaded WASI builds require an LDC newer than 1.43 (with [ldc-developers/ldc#5268](https://github.com/ldc-developers/ldc/pull/5268)); set `DC` or pass `--single-threaded`.
WASI uses the CTFE trampoline backend automatically and skips dynamic-loader and `abort`-trap tests.

### Profiling

```sh
DFLAGS="--frame-pointer=all" dub build -c example-fib --compiler=ldc2 --build=release-debug
perf record -F max --call-graph fp -e cpu_core/cycles/ -- ./bin/fib
perf script --no-inline > perf.script
```

Expect a flat flame graph because each instruction tail-calls the next.
Use `-e cycles` on non-hybrid CPUs, set `sudo sysctl kernel.perf_event_paranoid=1` if kernel frames are unresolved, and drop `--no-inline` when inspecting inlined helpers.

## Tail calls

Mizu dispatches each instruction by tail-calling the next so loops run in a single stack frame.
D has no `__attribute__((musttail))`, so Mizu relies on LLVM's tail-call optimization:

| Compiler | Optimization | Result |
| --- | --- | --- |
| LDC | `-O1` and above (`-g` is fine) | works |
| LDC | `-O0` | **stack overflow** |
| DMD | any | **stack overflow** (rejected at compile time) |

`dub.json` enables `optimize` in its `debug` and `unittest` build types.
WebAssembly also requires `-mattr=+tail-call`, and multi-exit instructions must funnel tail calls through a single return site.

## Configuration

Boolean knobs are D `version` identifiers:

| Version | Effect |
| --- | --- |
| `MizuNoHardwareThreads` | Use the round-robin coroutine scheduler (implied without OS threads). |
| `MizuEnableTracing` | Print every instruction's name and operands as it runs. |
| `MizuNoFFI` | Omit the FFI entirely and drop the `libffi` dependency. |
| `MizuNoLibFFI` | Keep FFI instructions without binding `libffi` (aborts on call unless `MizuFFITrampolines` is set). |
| `MizuFFITrampolines` | Use CTFE-generated C ABI trampolines instead of `libffi` (implied on WASM, capped at `maximumTrampolineArguments`, default 4). |
| `MizuAllowDMD` | Lower DMD rejection to a warning for analysis-only tools (pair with `FpAllowDMD`). |

Numeric knobs (`stackSizeKilobytes`, `maximumLabelSearch`, `maximumTrampolineArguments`) are `enum`s in [source/mizu/config.d](source/mizu/config.d).

## Notes on the C++ port

- **Naming:** APIs and instructions use camelCase (`loadImmediate`, `setupEnvironment`), `Opcode.out_` avoids the D keyword, and the register namespace is `Registers`.
- **Compile-time lookup:** `mizu.lookup` replaces C++ static initializers with `__traits(allMembers)` tables in read-only data; names are fully qualified (`mizu.instructions.core.add`).
- **Immediates:** `setImmediate` packs `a`/`b` with shifts so constant programs live in read-only data; programs embedding host pointers are built at run time.
- **No exceptions:** `MIZU_THROW` becomes `mizu.opcode.recordTrap` (invoking `environment.errorHandler` or aborting via `fp.io.abort` when null); `fp.io.library.loadShared` returns `null` and records `lastError`.
- **Other deltas:** `unsafe.allocateFatPointer` takes a byte count, `generateSourceFile` emits D, `calculateProgramEnd` scans forward (`programCounter + maximumLabelSearch`), and `stack_load_f32`/`f64` are omitted (use `stackLoadU64`).

## License

MIT.
See [LICENSE](LICENSE).
