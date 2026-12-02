/**
* Concurrency instructions: thread forking and joining, microsecond sleeps, bounded channels, and read/write mutexes.
*
* Two backends are selected at compile time:
*
* $(UL
*   $(LI By default, real OS threads, channels, and read/write mutexes from $(LINK2 https://github.com/doir-lang/bc-threads, bc-threads).)
*   $(LI With `MizuNoHardwareThreads` set (implied on single-threaded WebAssembly), `mizu.opcode.CoroutineScheduler`'s cooperative round-robin scheduler.
*   Blocking instructions rewind `programCounter` by one and call `requestYield` so the scheduler switches immediately to another runnable coroutine.))
*/
module mizu.instructions.parallel;

static import bc.channel;
static if (!mizu.config.noHardwareThreads) static import bc.mutex;
static import bc.thread;

static import fp.dynarray;
static import fp.lifecycle;
static import fp.pointer;

static import mizu.config;
static import mizu.ffi.instructions;
static import mizu.opcode;

@nogc nothrow:

extern(C):

/**
* Forks a new thread or coroutine starting at signed instruction offset `a` relative to this instruction.
* The child receives a snapshot copy of the current registers and stack; failure traps via `environment.errorHandler` (or aborts if unset).
*
* Params:
*   out_ = register to store the thread handle in, for `joinThread`
*   a = register holding the signed instruction offset where the child starts
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[11] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(1),
* 	mizu.Opcode(&channelCreate, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(2)).setImmediate(5),
* 	mizu.Opcode(&forkRelative, mizu.Registers.t(3), mizu.Registers.t(2)),
* 	mizu.Opcode(&channelReceive, mizu.Registers.t(4), mizu.Registers.t(1)),
* 	mizu.Opcode(&joinThread, 0, mizu.Registers.t(3)),
* 	mizu.Opcode(&channelClose, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* 	// The forked thread starts here, sending 42 back.
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(5)).setImmediate(42),
* 	mizu.Opcode(&channelSend, 0, mizu.Registers.t(1), mizu.Registers.t(5)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(4)] == 42);
* ---
*/
void* forkRelative(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	auto threadProgramCounter = programCounter + *cast(long*) &registers[programCounter.a];
	immutable handle = newThread(programCounter, threadProgramCounter, environment, stackPointer);
	immutable bool trapped = handle == noThread;
	if (!trapped)
		registers[programCounter.out_] = handle;
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Forks a new thread or coroutine starting at a signed 32-bit immediate instruction offset relative to this instruction.
* The child receives a snapshot copy of the current registers and stack; failure traps via `environment.errorHandler` (or aborts if unset).
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the thread handle in, for `joinThread`
*   immediate = signed instruction offset set with `setImmediateSigned`
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediateSigned;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&forkRelativeImmediate, mizu.Registers.t(0)).setImmediateSigned(3),
* 	mizu.Opcode(&joinThread, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 0);
* ---
*/
void* forkRelativeImmediate(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	auto threadProgramCounter = programCounter + mizu.opcode.immediateSigned(*programCounter);
	immutable handle = newThread(programCounter, threadProgramCounter, environment, stackPointer);
	immutable bool trapped = handle == noThread;
	if (!trapped)
		registers[programCounter.out_] = handle;
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Forks a new thread or coroutine starting at absolute instruction address `a` (typically from `findLabel`).
* The child receives a snapshot copy of the current registers and stack; failure traps via `environment.errorHandler` (or aborts if unset).
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the thread handle in, for `joinThread`
*   a = register holding the destination `Opcode*` where the child begins
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&mizu.findLabel, mizu.Registers.t(0)).setImmediate(mizu.labelToImmediate("work")),
* 	mizu.Opcode(&forkTo, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&joinThread, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* 	mizu.Opcode(&mizu.label).setImmediate(mizu.labelToImmediate("work")),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 0);
* ---
*/
void* forkTo(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	auto threadProgramCounter = cast(mizu.opcode.Opcode*) registers[programCounter.a];
	immutable handle = newThread(programCounter, threadProgramCounter, environment, stackPointer);
	immutable bool trapped = handle == noThread;
	if (!trapped)
		registers[programCounter.out_] = handle;
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Waits for thread `a` to finish, releases its resources, and overwrites register `a` with register `b`.
* Joining zero (the main thread) is a no-op.
* Under `MizuNoHardwareThreads`, yields immediately while the target coroutine is still running.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   a = register holding the thread handle to join, overwritten with `b` once joined
*   b = register holding the replacement value for `a` (usually `Registers.zero`)
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediateSigned;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&forkRelativeImmediate, mizu.Registers.t(0)).setImmediateSigned(3),
* 	mizu.Opcode(&joinThread, 0, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&mizu.halt),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 0);
* ---
*/
void* joinThread(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a", "b")(*programCounter), "register index out of range");

	static if (!mizu.config.noHardwareThreads) {
		auto thread = cast(bc.thread.Thread*) registers[programCounter.a];
		if (thread !is null) {
			bc.thread.join(*thread);
			fp.pointer.free(thread);
			registers[programCounter.a] = registers[programCounter.b];
		}
	} else {
		immutable contextId = cast(size_t) registers[programCounter.a];
		if (contextId) {
			auto context = &environment.scheduler.contexts[contextId];
			if (context.programCounter !is null) {
				--programCounter;
				mizu.opcode.requestYield(*environment.scheduler);
			} else {
				if (context.ownership == mizu.opcode.Ownership.owned && context.environment !is null) {
					context.environment.scheduler = null;
					fp.pointer.free(context.environment);
					context.environment = null;
					context.ownership = mizu.opcode.Ownership.borrowed;
				}
				registers[programCounter.a] = registers[programCounter.b];
			}
		}
	}
	mixin(mizu.opcode.nextInstruction);
}

/**
* Sleeps for `a` microseconds; under `MizuNoHardwareThreads`, yields cooperatively until that duration has elapsed.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = scratch register used by the coroutine backend to track the start timestamp (reset to zero once finished)
*   a = register holding the duration in microseconds
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(100),
* 	mizu.Opcode(&sleepMicroseconds, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 0);
* ---
*/
void* sleepMicroseconds(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	cast(void) delay(registers[programCounter.a], environment, programCounter, registers[programCounter.out_]);
	mixin(mizu.opcode.nextInstruction);
}

/**
* Creates a bounded inter-thread communication channel carrying 64-bit values.
* A requested capacity of zero creates a single-slot channel; allocation failure traps via `environment.errorHandler`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the channel handle in
*   a = register holding the buffer capacity (zero becomes 1)
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[4] program = [
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setImmediate(4),
* 	mizu.Opcode(&channelCreate, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&channelClose, 0, mizu.Registers.t(1)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 0);
* ---
*/
void* channelCreate(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	immutable requested = registers[programCounter.a] < 1 ? 1 : registers[programCounter.a];
	// The channel stays bounded: a capacity reaching `dynamicExtent`, which would mean unbounded, clamps below it and then fails to allocate.
	immutable capacity = requested >= bc.channel.dynamicExtent ? bc.channel.dynamicExtent - 1 : cast(size_t) requested;
	static if (!mizu.config.noHardwareThreads) auto channel = bc.channel.create!ulong(capacity);
	else auto channel = bc.channel.createLocal!ulong(capacity);
	bool trapped = false;
	if (channel is null) {
		mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.allocationFailed, "Failed to allocate a channel.");
		trapped = true;
	} else
		registers[programCounter.out_] = cast(size_t) channel;
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Closes and frees channel `a`, then overwrites register `a` with register `b`.
* No thread may use the channel after closing; a zero handle traps with `TrapCode.invalidHandle`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   a = register holding the channel handle to close, overwritten with `b` afterward
*   b = register holding the replacement value for `a` (usually `Registers.zero`)
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&channelCreate, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&channelClose, 0, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 0);
* ---
*/
void* channelClose(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a", "b")(*programCounter), "register index out of range");

	auto channel = resolveChannel(environment, programCounter, registers[programCounter.a]);
	immutable bool trapped = channel is null;
	if (!trapped) {
		bc.channel.close(channel);
		bc.channel.free(channel);
		registers[programCounter.a] = registers[programCounter.b];
	}
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Receives the next 64-bit value from channel `a`, blocking (or yielding under `MizuNoHardwareThreads`) until an item arrives or the channel closes.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the received value in, or zero if the channel was closed while empty
*   a = register holding the channel handle
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&channelCreate, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(42),
* 	mizu.Opcode(&channelSend, 0, mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&channelReceive, mizu.Registers.t(2), mizu.Registers.t(0)),
* 	mizu.Opcode(&channelClose, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 42);
* ---
*/
void* channelReceive(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	auto channel = resolveChannel(environment, programCounter, registers[programCounter.a]);
	immutable bool trapped = channel is null;
	if (!trapped) {
		static if (!mizu.config.noHardwareThreads) {
			const received = bc.channel.receive(channel);
			registers[programCounter.out_] = received.isNull ? 0 : received.get;
		} else {
			const received = bc.channel.receive(channel);
			if (received.isNull) {
				if (bc.channel.isClosed(channel)) registers[programCounter.out_] = 0;
				else {
					--programCounter;
					mizu.opcode.requestYield(*environment.scheduler);
				}
			} else registers[programCounter.out_] = received.get;
		}
	}
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Sends 64-bit value `b` into channel `a`, blocking (or yielding under `MizuNoHardwareThreads`) while the buffer is full.
* Sending to a closed channel silently drops the value.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   a = register holding the channel handle
*   b = register holding the 64-bit value to send
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* import mizu.opcode : setImmediate;
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&channelCreate, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(1)).setImmediate(42),
* 	mizu.Opcode(&channelSend, 0, mizu.Registers.t(0), mizu.Registers.t(1)),
* 	mizu.Opcode(&channelReceive, mizu.Registers.t(2), mizu.Registers.t(0)),
* 	mizu.Opcode(&channelClose, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(2)] == 42);
* ---
*/
void* channelSend(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a", "b")(*programCounter), "register index out of range");

	auto channel = resolveChannel(environment, programCounter, registers[programCounter.a]);
	immutable bool trapped = channel is null;
	if (!trapped) {
		static if (!mizu.config.noHardwareThreads)
			cast(void) bc.channel.send(channel, registers[programCounter.b]);
		else {
			// A closed channel drops what is sent to it, as the threaded channel does.
			if (!bc.channel.isClosed(channel)) {
				if (bc.channel.size(channel) >= bc.channel.capacity(channel)) {
					--programCounter;
					mizu.opcode.requestYield(*environment.scheduler);
				} else
					cast(void) bc.channel.send(channel, registers[programCounter.b]);
			}
		}
	}
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Allocates a shared read/write mutex handle.
* Both OS threads and forked coroutines share the same lock when they inherit the handle; allocation failure traps via `environment.errorHandler`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register to store the mutex handle in
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&mutexCreate, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexTryWriteLock, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexWriteUnlock, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexFree, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 1);
* ---
*/
void* mutexCreate(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_")(*programCounter), "register index out of range");

	bool trapped = false;
	static if (!mizu.config.noHardwareThreads) {
		auto mutex = bc.mutex.create();
		if (mutex is null) {
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.allocationFailed, "Failed to allocate a mutex.");
			trapped = true;
		} else
			registers[programCounter.out_] = cast(size_t) mutex;
	} else {
		auto state = fp.pointer.allocate!long(1);
		if (state is null) {
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.allocationFailed, "Failed to allocate a mutex.");
			trapped = true;
		} else {
			*state = 0;
			registers[programCounter.out_] = cast(size_t) state;
		}
	}
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Releases mutex `a`, which no thread may hold, and overwrites register `a` with register `b`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   a = register holding the mutex handle to free, overwritten with `b` afterward
*   b = register holding the replacement value for `a` (usually `Registers.zero`)
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[3] program = [
* 	mizu.Opcode(&mutexCreate, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexFree, 0, mizu.Registers.t(0), mizu.Registers.zero),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(0)] == 0);
* ---
*/
void* mutexFree(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a", "b")(*programCounter), "register index out of range");

	auto mutex = resolveMutex(environment, programCounter, registers[programCounter.a]);
	immutable bool trapped = mutex is null;
	if (!trapped) {
		static if (!mizu.config.noHardwareThreads)
			bc.mutex.free(mutex);
		else
			fp.pointer.free(mutex);
		registers[programCounter.a] = registers[programCounter.b];
	}
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Acquires an exclusive (write) lock on mutex `a`, blocking (or yielding under `MizuNoHardwareThreads`) until no reader or writer holds it.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   a = register holding the mutex handle
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&mutexCreate, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexWriteLock, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexTryReadLock, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexWriteUnlock, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexFree, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 0);
* ---
*/
void* mutexWriteLock(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a")(*programCounter), "register index out of range");

	auto mutex = resolveMutex(environment, programCounter, registers[programCounter.a]);
	immutable bool trapped = mutex is null;
	if (!trapped) {
		static if (!mizu.config.noHardwareThreads)
			bc.mutex.lockForWriting(mutex);
		else {
			if (*mutex != 0) {
				--programCounter;
				mizu.opcode.requestYield(*environment.scheduler);
			} else *mutex = -1;
		}
	}
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Attempts to acquire an exclusive (write) lock on mutex `a` without blocking.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to 1 if the lock was acquired, or 0 if already held
*   a = register holding the mutex handle
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&mutexCreate, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexTryWriteLock, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexTryWriteLock, mizu.Registers.t(2), mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexWriteUnlock, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexFree, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 1);
* assert(environment.memory[mizu.Registers.t(2)] == 0);
* ---
*/
void* mutexTryWriteLock(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	auto mutex = resolveMutex(environment, programCounter, registers[programCounter.a]);
	immutable bool trapped = mutex is null;
	if (!trapped) {
		static if (!mizu.config.noHardwareThreads)
			registers[programCounter.out_] = bc.mutex.tryLockForWriting(mutex);
		else {
			if (*mutex == 0) {
				*mutex = -1;
				registers[programCounter.out_] = 1;
			} else registers[programCounter.out_] = 0;
		}
	}
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Releases an exclusive (write) lock on mutex `a`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   a = register holding the mutex handle
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[7] program = [
* 	mizu.Opcode(&mutexCreate, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexWriteLock, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexWriteUnlock, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexTryWriteLock, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexWriteUnlock, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexFree, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 1);
* ---
*/
void* mutexWriteUnlock(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a")(*programCounter), "register index out of range");

	auto mutex = resolveMutex(environment, programCounter, registers[programCounter.a]);
	immutable bool trapped = mutex is null;
	if (!trapped) {
		static if (!mizu.config.noHardwareThreads)
			bc.mutex.unlockForWriting(mutex);
		else {
			if (*mutex == -1)
				*mutex = 0;
		}
	}
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Acquires a shared (read) lock on mutex `a`, blocking (or yielding under `MizuNoHardwareThreads`) while a writer holds it.
* Multiple readers may hold the lock simultaneously.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   a = register holding the mutex handle
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[6] program = [
* 	mizu.Opcode(&mutexCreate, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexReadLock, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexTryWriteLock, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexReadUnlock, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexFree, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 0);
* ---
*/
void* mutexReadLock(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a")(*programCounter), "register index out of range");

	auto mutex = resolveMutex(environment, programCounter, registers[programCounter.a]);
	immutable bool trapped = mutex is null;
	if (!trapped) {
		static if (!mizu.config.noHardwareThreads)
			bc.mutex.lockForReading(mutex);
		else {
			if (*mutex < 0) {
				--programCounter;
				mizu.opcode.requestYield(*environment.scheduler);
			} else ++(*mutex);
		}
	}
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Attempts to acquire a shared (read) lock on mutex `a` without blocking.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   out_ = register set to 1 if the lock was acquired, or 0 if a writer holds it
*   a = register holding the mutex handle
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[5] program = [
* 	mizu.Opcode(&mutexCreate, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexTryReadLock, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexReadUnlock, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexFree, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 1);
* ---
*/
void* mutexTryReadLock(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("out_", "a")(*programCounter), "register index out of range");

	auto mutex = resolveMutex(environment, programCounter, registers[programCounter.a]);
	immutable bool trapped = mutex is null;
	if (!trapped) {
		static if (!mizu.config.noHardwareThreads)
			registers[programCounter.out_] = bc.mutex.tryLockForReading(mutex);
		else {
			if (*mutex >= 0) {
				++(*mutex);
				registers[programCounter.out_] = 1;
			} else registers[programCounter.out_] = 0;
		}
	}
	mixin(mizu.opcode.nextOrTrap);
}

/**
* Releases a shared (read) lock on mutex `a`.
*
* Params:
*   programCounter = this instruction's opcode, whose fields name its operands
*   registers = the register file
*   environment = the execution environment holding the registers and stack
*   stackPointer = the current top of the stack
*   a = register holding the mutex handle
*
* Returns: whatever the program's final instruction returned (`null` for `halt` or a caught trap).
*
* Examples:
* ---
* static immutable mizu.Opcode[7] program = [
* 	mizu.Opcode(&mutexCreate, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexReadLock, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexReadUnlock, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexTryWriteLock, mizu.Registers.t(1), mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexWriteUnlock, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mutexFree, 0, mizu.Registers.t(0)),
* 	mizu.Opcode(&mizu.halt),
* ];
* mizu.RegistersAndStack environment;
* mizu.setupEnvironment(environment, program[]);
* cast(void) mizu.startFromEnvironment(program[], environment);
* assert(environment.memory[mizu.Registers.t(1)] == 1);
* ---
*/
void* mutexReadUnlock(mizu.opcode.Opcode* programCounter, ulong* registers, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) {
	assert(mizu.opcode.registersValid!("a")(*programCounter), "register index out of range");

	auto mutex = resolveMutex(environment, programCounter, registers[programCounter.a]);
	immutable bool trapped = mutex is null;
	if (!trapped) {
		static if (!mizu.config.noHardwareThreads)
			bc.mutex.unlockForReading(mutex);
		else {
			if (*mutex > 0)
				--(*mutex);
		}
	}
	mixin(mizu.opcode.nextOrTrap);
}

extern(D):

// --- helpers ---

// Nanoseconds in one microsecond, the unit `sleepMicroseconds` takes.
private enum ulong nanosecondsPerMicrosecond = 1_000;

static if (!mizu.config.noHardwareThreads) {
	private alias Channel = bc.channel.Channel!ulong;

	// Payload passed to a freshly forked OS thread.
	private struct ThreadStart {
		mizu.opcode.RegistersAndStack environment;
		mizu.opcode.Opcode* programCounter;
		size_t stackPointerOffset;
	}

	private extern(C) void* threadTrampoline(void* argument) @trusted {
		auto start = cast(ThreadStart*) argument;
		auto programCounter = start.programCounter;
		mizu.opcode.setupEnvironment(start.environment, start.environment.programStart, start.environment.programEnd);
		auto result = programCounter.instruction(programCounter, start.environment.memory.ptr, &start.environment, start.environment.stackBottom - start.stackPointerOffset);
		fp.pointer.free(start);
		// The FFI type stack is thread-local, so release it before this OS thread exits.
		mizu.ffi.instructions.releaseTypeStack();
		return result;
	}
} else {
	private alias Channel = bc.channel.LocalChannel!ulong;
}

// Resolves a channel handle from a register, or traps with `invalidHandle` if zero.
private Channel* resolveChannel(mizu.opcode.RegistersAndStack* environment, const(mizu.opcode.Opcode)* programCounter, ulong value) @trusted {
	auto channel = cast(Channel*) value;
	if (channel is null) {
		mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.invalidHandle, "Channel does not exist.");
		return null;
	}
	return channel;
}

static if (!mizu.config.noHardwareThreads) {
	// Resolves a hardware mutex handle from a register, or traps with `invalidHandle` if zero.
	private bc.mutex.Mutex* resolveMutex(mizu.opcode.RegistersAndStack* environment, const(mizu.opcode.Opcode)* programCounter, ulong value) @trusted {
		auto mutex = cast(bc.mutex.Mutex*) value;
		if (mutex is null) {
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.invalidHandle, "Mutex does not exist.");
			return null;
		}
		return mutex;
	}
} else {
	// Resolves a heap-allocated coroutine mutex state (`0` unlocked, `-1` write-locked, `> 0` reader count), or traps if zero.
	private long* resolveMutex(mizu.opcode.RegistersAndStack* environment, const(mizu.opcode.Opcode)* programCounter, ulong value) @trusted {
		auto state = cast(long*) value;
		if (state is null) {
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.invalidHandle, "Mutex does not exist.");
			return null;
		}
		return state;
	}
}

// What `newThread` returns after reporting a trap; no spawned thread or coroutine has this handle, as the main context's is 0 too.
private enum ulong noThread = 0;

// Spawns a thread or coroutine starting at `threadProgramCounter` with a copy of `environment`'s memory; returns its handle, or `noThread` after trapping.
private ulong newThread(mizu.opcode.Opcode* programCounter, mizu.opcode.Opcode* threadProgramCounter, mizu.opcode.RegistersAndStack* environment, ubyte* stackPointer) @trusted {
	immutable stackPointerOffset = cast(size_t)(environment.stackBottom - stackPointer);
	static if (!mizu.config.noHardwareThreads) {
		auto start = fp.pointer.allocate!ThreadStart(1);
		if (start is null) {
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.allocationFailed, "Failed to allocate a thread environment.");
			return noThread;
		}
		start.programCounter = threadProgramCounter;
		start.stackPointerOffset = stackPointerOffset;
		fp.lifecycle.copy(start.environment.memory[0 .. mizu.opcode.memorySize], environment.memory[0 .. mizu.opcode.memorySize]);
		start.environment.programStart = environment.programStart;
		start.environment.programEnd = environment.programEnd;
		start.environment.errorHandler = environment.errorHandler;

		auto thread = fp.pointer.allocate!(bc.thread.Thread)(1);
		if (thread is null) {
			fp.pointer.free(start);
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.allocationFailed, "Failed to allocate a thread handle.");
			return noThread;
		}
		const created = bc.thread.create(&threadTrampoline, start);
		if (created.isNull) {
			fp.pointer.free(thread);
			fp.pointer.free(start);
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.threadError, "Failed to start a thread.");
			return noThread;
		}
		*thread = created.get;
		return cast(ulong) thread;
	} else {
		auto newEnvironment = fp.pointer.allocate!(mizu.opcode.RegistersAndStack)(1);
		if (newEnvironment is null) {
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.allocationFailed, "Failed to allocate a thread environment.");
			return noThread;
		}
		*newEnvironment = mizu.opcode.RegistersAndStack.init;
		fp.lifecycle.copy(newEnvironment.memory[0 .. mizu.opcode.memorySize], environment.memory[0 .. mizu.opcode.memorySize]);
		newEnvironment.errorHandler = environment.errorHandler;
		mizu.opcode.setupEnvironment(*newEnvironment, environment.programStart, environment.programEnd);
		if (!mizu.opcode.spawn(*environment.scheduler, threadProgramCounter, newEnvironment, newEnvironment.stackBottom - stackPointerOffset, mizu.opcode.Ownership.owned)) {
			fp.pointer.free(newEnvironment);
			mizu.opcode.recordTrap(environment, programCounter, mizu.opcode.TrapCode.allocationFailed, "Failed to allocate an execution context.");
			return noThread;
		}
		return fp.dynarray.size(environment.scheduler.contexts) - 1;
	}
}

// Sleeps `microseconds`; under `MizuNoHardwareThreads`, records a start timestamp in `storageRegister`, rewinds `programCounter`, and yields until the deadline elapses.
pragma(inline, false) // Inlined clock reads would leave escaped locals that forbid the instruction's tail call.
private bool delay(ulong microseconds, mizu.opcode.RegistersAndStack* environment, ref mizu.opcode.Opcode* programCounter, ref ulong storageRegister) @trusted {
	immutable nanoseconds = microseconds > ulong.max / nanosecondsPerMicrosecond ? ulong.max : microseconds * nanosecondsPerMicrosecond;
	static if (!mizu.config.noHardwareThreads) {
		immutable slept = bc.thread.sleep(nanoseconds);
		assert(slept, "the host sleep accepts any duration");
		return true;
	} else {
		immutable now = bc.thread.monotonicNanoseconds();
		if (storageRegister == 0) {
			storageRegister = now == 0 ? 1 : now; // Zero means "not started yet".
			--programCounter;
			mizu.opcode.requestYield(*environment.scheduler);
			return false;
		}
		if (now - storageRegister < nanoseconds) {
			--programCounter;
			mizu.opcode.requestYield(*environment.scheduler);
			return false;
		}
		storageRegister = 0;
		return true;
	}
}
