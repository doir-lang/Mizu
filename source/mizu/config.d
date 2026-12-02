/**
* Compile-time configuration knobs for Mizu.
*
* D has no equivalent of `-DNAME=value`, so numeric knobs live here as plain `enum`s that you can edit or override in your own source tree.
* Boolean knobs are D `version` identifiers that `dub` can set for you:
*
* ---
* "versions": ["MizuNoHardwareThreads", "MizuEnableTracing"]
* ---
*
* $(UL
*   $(LI `MizuNoHardwareThreads`: emulate threads with a cooperative round-robin coroutine scheduler instead of OS threads.
*   Implied automatically on targets where `bc-threads` has no hardware threads, such as single-threaded WebAssembly.)
*   $(LI `MizuEnableTracing`: print every instruction's name and operands to standard output as it executes.)
*   $(LI `MizuNoFFI`: omit the foreign function interface entirely and drop the `libffi` dependency.)
*   $(LI `MizuNoLibFFI`: keep the FFI instructions without binding `libffi`; unless `MizuFFITrampolines` supplies a backend, `createInterface` and foreign calls trap.)
*   $(LI `MizuFFITrampolines`: invoke foreign functions through compile-time C ABI trampolines instead of `libffi`, which is then not bound.
*   Implied on WebAssembly, where `libffi` has no WASI port.)
*   $(LI `MizuAllowDMD`: allow DMD to compile these sources for analysis-only tools such as `dmd -o-` or documentation generators, never for running programs.
*   Pair it with `FpAllowDMD` because `libfp` also rejects DMD.))
*/
module mizu.config;

static import bc.platform;

@nogc nothrow:

/// Total size of a Mizu environment's memory (registers plus stack) in kilobytes.
enum double stackSizeKilobytes = 8.0;

/// Maximum number of arguments a foreign call may take when `ffiTrampolines` is enabled.
/// Each extra argument multiplies the compiled trampoline table by four, so 4 generates 1705 trampolines.
enum size_t maximumTrampolineArguments = 4;

/// Maximum number of instructions `findLabel` scans in either direction when the environment does not know its program bounds.
enum size_t maximumLabelSearch = 1024;

/// Number of instructions a coroutine runs before yielding to the next runnable context under `MizuNoHardwareThreads`.
/// Blocking operations (channels, mutexes, joins, sleeps) always yield immediately regardless of remaining budget.
enum size_t coroutineReductionBudget = 64;

private enum bool isWebAssembly = () {
	version(WebAssembly) return true;
	else version(Emscripten) return true;
	else return false;
}();

/// True when threading instructions use the cooperative coroutine scheduler rather than real OS threads.
enum bool noHardwareThreads = () {
	version(MizuNoHardwareThreads) return true;
	else return !bc.platform.threadingSupported;
}();

/// True when every instruction traces its name and operands to standard output as it runs.
enum bool enableTracing = () {
	version(MizuEnableTracing) return true;
	else return false;
}();

/// True when the foreign function interface is compiled out completely.
enum bool noFFI = () {
	version(MizuNoFFI) return true;
	else return false;
}();

/// True when foreign calls dispatch through the compile-time trampolines in `mizu.ffi.trampoline` instead of `libffi`.
enum bool ffiTrampolines = () {
	version(MizuFFITrampolines) return true;
	else return isWebAssembly;
}();

/// True when FFI instructions are present without `libffi`, either because `ffiTrampolines` replaces it or because no backend is enabled.
enum bool noLibFFI = () {
	version(MizuNoLibFFI) return true;
	else return ffiTrampolines;
}();

/// True when DMD is permitted to analyse Mizu despite being unable to perform tail-call optimization.
enum bool allowDMD = () {
	version(MizuAllowDMD) return true;
	else return false;
}();
