/**
* Pulls in every built-in instruction module with one import.
*
* The FFI instructions are deliberately $(I not) here: they are an optional extra with a libffi dependency, so `import mizu.ffi;` separately.
*/
module mizu.instructions;

public import mizu.instructions.atomic;
public import mizu.instructions.core;
public import mizu.instructions.dbg;
public import mizu.instructions.f32;
public import mizu.instructions.f64;
public import mizu.instructions.overflow;
public import mizu.instructions.parallel;
public import mizu.instructions.unsafe;
