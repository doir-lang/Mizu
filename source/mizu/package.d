/// `import mizu;` pulls in the VM core, every built-in instruction, the verifier, lookup tables, and serializers.
module mizu;

public import mizu.config;
public import mizu.instructions;
public import mizu.lookup;
public import mizu.opcode;
public import mizu.portable_format;
public import mizu.serialize;
public import mizu.verify;
