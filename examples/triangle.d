/**
* A Mizu program that opens a window and draws a triangle, without a single line of D doing any of the work: GLFW is `dlopen`ed, every entry point is resolved by name, and each call goes out through `mizu.ffi`.
*
* Mizu never links against GLFW or OpenGL, and the host executable knows nothing about either: the running Mizu program describes each signature with the `pushType*` instructions, turns it into an interface, and calls the resolved pointer with `call`, exactly the way it would `jumpTo` one of its own labels.
*
* The triangle is drawn with OpenGL 1.1 immediate mode (`glBegin`/`glVertex2f`/`glEnd`) rather than a core-profile VAO and shader pair.
* That is not how anyone should write OpenGL today, but this example is about the FFI: immediate mode is seven opcodes per vertex, where compiling a shader would bury the FFI under a hundred opcodes of string juggling.
* GLFW hands out a compatibility context by default, so the legacy entry points are there.
*
* Run with: `dub run -c example-triangle --compiler=ldc2`
*
* Requires GLFW at run time (`libglfw.so.3`, `libglfw.3.dylib`, `glfw3.dll`) and a display to open a window on.
* When either is missing the program says so and halts rather than crashing.
*/
module examples.triangle;

static import fp.io;

static import mizu;
static import mizu.ffi;
static import mizu.ffi.instructions;
import mizu.opcode : setHostPointerLowerImmediate, setHostPointerUpperImmediate, setImmediate, setImmediateF32;

/// How many frames to draw before closing the window on our own.
enum uint frameCount = 240;

/// `GL_COLOR_BUFFER_BIT`, the only bit this example clears.
enum uint GL_COLOR_BUFFER_BIT = 0x0000_4000;
/// `GL_TRIANGLES`, the primitive `glBegin` is asked for.
enum uint GL_TRIANGLES = 0x0004;

/// Registers holding the GLFW entry points, plus libc's `puts` for the error paths; the high registers serve as globals, so the program names each function readably.
enum : mizu.Register {
	initFunction = 100,         /// `int glfwInit(void)`
	createWindowFunction,       /// `GLFWwindow* glfwCreateWindow(int, int, const char*, void*, void*)`
	makeContextCurrentFunction, /// `void glfwMakeContextCurrent(GLFWwindow*)`
	swapIntervalFunction,       /// `void glfwSwapInterval(int)`
	windowShouldCloseFunction,  /// `int glfwWindowShouldClose(GLFWwindow*)`
	swapBuffersFunction,        /// `void glfwSwapBuffers(GLFWwindow*)`
	pollEventsFunction,         /// `void glfwPollEvents(void)`
	terminateFunction,          /// `void glfwTerminate(void)`
	getProcAddressFunction,     /// `void* glfwGetProcAddress(const char*)`
	getFramebufferSizeFunction, /// `void glfwGetFramebufferSize(GLFWwindow*, int*, int*)`
	putsFunction,               /// `int puts(const char*)`
}

/// Registers holding the OpenGL entry points, resolved via `glfwGetProcAddress`.
enum : mizu.Register {
	clearColorFunction = 120, /// `void glClearColor(float, float, float, float)`
	clearFunction,            /// `void glClear(uint)`
	beginFunction,            /// `void glBegin(uint)`
	color3fFunction,          /// `void glColor3f(float, float, float)`
	vertex2fFunction,         /// `void glVertex2f(float, float)`
	endFunction,              /// `void glEnd(void)`
	viewportFunction,         /// `void glViewport(i32, i32, i32, i32)`
}

/// Registers holding the interfaces `createInterface` prepares.
enum : mizu.Register {
	voidInterface = 140,            /// `void()`
	i32Interface,                   /// `i32()`
	voidFromPointerInterface,       /// `void(void*)`
	i32FromPointerInterface,        /// `i32(void*)`
	pointerFromPointerInterface,    /// `void*(void*)`
	voidFromI32Interface,           /// `void(i32)`
	createWindowInterface,          /// `void*(i32, i32, void*, void*, void*)`
	voidFromU32Interface,           /// `void(u32)`
	voidFromFourF32Interface,       /// `void(f32, f32, f32, f32)`
	voidFromThreeF32Interface,      /// `void(f32, f32, f32)`
	voidFromTwoF32Interface,        /// `void(f32, f32)`
	voidFromThreePointersInterface, /// `void(void*, void*, void*)`
	voidFromFourI32Interface,       /// `void(i32, i32, i32, i32)`
}

/// Registers holding the program's state.
enum : mizu.Register {
	drawLabel = 160,         /// Address of the `draw` label.
	doneLabel = 161,         /// Address of the `done` label.
	failLabel = 162,         /// Address of the `fail` label.
	library = 163,           /// The `Library*` GLFW was loaded from.
	window = 164,            /// The `GLFWwindow*` being drawn into.
	frame = 165,             /// Frames drawn so far.
	frameLimit = 166,        /// `frameCount`, to compare `frame` against.
	one = 167,               /// The constant one, for incrementing `frame`.
	framebufferWidth = 168,  /// Framebuffer width, as of this frame.
	framebufferHeight = 169, /// Framebuffer height, as of this frame.
}

// Symbol and string constants, named because each pointer loads in two 32 bit halves that must describe the same address.
private {
	immutable libraryNames = ["libglfw.so.3", "libglfw.3.dylib", "glfw3.dll", "glfw"];

	immutable initName = "glfwInit";
	immutable createWindowName = "glfwCreateWindow";
	immutable makeContextCurrentName = "glfwMakeContextCurrent";
	immutable swapIntervalName = "glfwSwapInterval";
	immutable windowShouldCloseName = "glfwWindowShouldClose";
	immutable swapBuffersName = "glfwSwapBuffers";
	immutable pollEventsName = "glfwPollEvents";
	immutable terminateName = "glfwTerminate";
	immutable getProcAddressName = "glfwGetProcAddress";
	immutable getFramebufferSizeName = "glfwGetFramebufferSize";
	immutable putsName = "puts";

	immutable clearColorName = "glClearColor";
	immutable clearName = "glClear";
	immutable beginName = "glBegin";
	immutable color3fName = "glColor3f";
	immutable vertex2fName = "glVertex2f";
	immutable endName = "glEnd";
	immutable viewportName = "glViewport";

	immutable title = "Mizu, through libffi";
	immutable errorLibrary = "[mizu] could not load GLFW; install it and try again.";
	immutable errorInit = "[mizu] glfwInit() failed; is there a display to open?";
	immutable errorWindow = "[mizu] glfwCreateWindow() failed.";
}

extern(C) int main() {
	cast(void) fp.io.print("Drawing a triangle from Mizu; the window closes after ", frameCount, " frames.\n");

	// Every pointer below is a host address, so unlike `examples/fib.d` this program is assembled at run time.
	mizu.Opcode[218] program = [
		mizu.Opcode(&mizu.findLabel, drawLabel).setImmediate(mizu.labelToImmediate("draw")),
		mizu.Opcode(&mizu.findLabel, doneLabel).setImmediate(mizu.labelToImmediate("done")),
		mizu.Opcode(&mizu.findLabel, failLabel).setImmediate(mizu.labelToImmediate("fail")),

		// --- Describe every signature: the first type pushed is the return type, and `createInterface` consumes the stack, so these run back to back.

		// void()
		mizu.Opcode(&mizu.ffi.pushTypeVoid),
		mizu.Opcode(&mizu.ffi.createInterface, voidInterface),
		// i32()
		mizu.Opcode(&mizu.ffi.pushTypeI32),
		mizu.Opcode(&mizu.ffi.createInterface, i32Interface),
		// void(void*)
		mizu.Opcode(&mizu.ffi.pushTypeVoid),
		mizu.Opcode(&mizu.ffi.pushTypePointer),
		mizu.Opcode(&mizu.ffi.createInterface, voidFromPointerInterface),
		// i32(void*)
		mizu.Opcode(&mizu.ffi.pushTypeI32),
		mizu.Opcode(&mizu.ffi.pushTypePointer),
		mizu.Opcode(&mizu.ffi.createInterface, i32FromPointerInterface),
		// void*(void*)
		mizu.Opcode(&mizu.ffi.pushTypePointer),
		mizu.Opcode(&mizu.ffi.pushTypePointer),
		mizu.Opcode(&mizu.ffi.createInterface, pointerFromPointerInterface),
		// void(i32)
		mizu.Opcode(&mizu.ffi.pushTypeVoid),
		mizu.Opcode(&mizu.ffi.pushTypeI32),
		mizu.Opcode(&mizu.ffi.createInterface, voidFromI32Interface),
		// void*(i32, i32, void*, void*, void*)
		mizu.Opcode(&mizu.ffi.pushTypePointer),
		mizu.Opcode(&mizu.ffi.pushTypeI32),
		mizu.Opcode(&mizu.ffi.pushTypeI32),
		mizu.Opcode(&mizu.ffi.pushTypePointer),
		mizu.Opcode(&mizu.ffi.pushTypePointer),
		mizu.Opcode(&mizu.ffi.pushTypePointer),
		mizu.Opcode(&mizu.ffi.createInterface, createWindowInterface),
		// void(u32)
		mizu.Opcode(&mizu.ffi.pushTypeVoid),
		mizu.Opcode(&mizu.ffi.pushTypeU32),
		mizu.Opcode(&mizu.ffi.createInterface, voidFromU32Interface),
		// void(f32, f32, f32, f32)
		mizu.Opcode(&mizu.ffi.pushTypeVoid),
		mizu.Opcode(&mizu.ffi.pushTypeF32),
		mizu.Opcode(&mizu.ffi.pushTypeF32),
		mizu.Opcode(&mizu.ffi.pushTypeF32),
		mizu.Opcode(&mizu.ffi.pushTypeF32),
		mizu.Opcode(&mizu.ffi.createInterface, voidFromFourF32Interface),
		// void(f32, f32, f32)
		mizu.Opcode(&mizu.ffi.pushTypeVoid),
		mizu.Opcode(&mizu.ffi.pushTypeF32),
		mizu.Opcode(&mizu.ffi.pushTypeF32),
		mizu.Opcode(&mizu.ffi.pushTypeF32),
		mizu.Opcode(&mizu.ffi.createInterface, voidFromThreeF32Interface),
		// void(f32, f32)
		mizu.Opcode(&mizu.ffi.pushTypeVoid),
		mizu.Opcode(&mizu.ffi.pushTypeF32),
		mizu.Opcode(&mizu.ffi.pushTypeF32),
		mizu.Opcode(&mizu.ffi.createInterface, voidFromTwoF32Interface),
		// void(void*, void*, void*)
		mizu.Opcode(&mizu.ffi.pushTypeVoid),
		mizu.Opcode(&mizu.ffi.pushTypePointer),
		mizu.Opcode(&mizu.ffi.pushTypePointer),
		mizu.Opcode(&mizu.ffi.pushTypePointer),
		mizu.Opcode(&mizu.ffi.createInterface, voidFromThreePointersInterface),
		// void(i32, i32, i32, i32)
		mizu.Opcode(&mizu.ffi.pushTypeVoid),
		mizu.Opcode(&mizu.ffi.pushTypeI32),
		mizu.Opcode(&mizu.ffi.pushTypeI32),
		mizu.Opcode(&mizu.ffi.pushTypeI32),
		mizu.Opcode(&mizu.ffi.pushTypeI32),
		mizu.Opcode(&mizu.ffi.createInterface, voidFromFourI32Interface),

		// --- Find GLFW: the first candidate in the argument registers that opens, with or without the platform's extension.
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setHostPointerLowerImmediate(libraryNames[0].ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(0)).setHostPointerUpperImmediate(libraryNames[0].ptr),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(1)).setHostPointerLowerImmediate(libraryNames[1].ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(1)).setHostPointerUpperImmediate(libraryNames[1].ptr),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(2)).setHostPointerLowerImmediate(libraryNames[2].ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(2)).setHostPointerUpperImmediate(libraryNames[2].ptr),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(3)).setHostPointerLowerImmediate(libraryNames[3].ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(3)).setHostPointerUpperImmediate(libraryNames[3].ptr),
		mizu.Opcode(&mizu.ffi.instructions.loadFirstFound, library).setImmediate(cast(uint) libraryNames.length),

		// `puts` comes out of the host process itself (library zero), and is how the failure paths below report what went wrong.
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setHostPointerLowerImmediate(putsName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(0)).setHostPointerUpperImmediate(putsName.ptr),
		mizu.Opcode(&mizu.ffi.loadLibraryFunction, putsFunction, 0, mizu.Registers.t(0)),

		// if (library == null) fail("could not load GLFW")
		mizu.Opcode(&mizu.setIfEqual, mizu.Registers.t(0), library, 0),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setHostPointerLowerImmediate(errorLibrary.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(0)).setHostPointerUpperImmediate(errorLibrary.ptr),
		mizu.Opcode(&mizu.branchTo, 0, mizu.Registers.t(0), failLabel),

		// --- Resolve the GLFW entry points ----------------------------------
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setHostPointerLowerImmediate(initName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(0)).setHostPointerUpperImmediate(initName.ptr),
		mizu.Opcode(&mizu.ffi.loadLibraryFunction, initFunction, library, mizu.Registers.t(0)),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setHostPointerLowerImmediate(createWindowName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(0)).setHostPointerUpperImmediate(createWindowName.ptr),
		mizu.Opcode(&mizu.ffi.loadLibraryFunction, createWindowFunction, library, mizu.Registers.t(0)),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setHostPointerLowerImmediate(makeContextCurrentName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(0)).setHostPointerUpperImmediate(makeContextCurrentName.ptr),
		mizu.Opcode(&mizu.ffi.loadLibraryFunction, makeContextCurrentFunction, library, mizu.Registers.t(0)),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setHostPointerLowerImmediate(swapIntervalName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(0)).setHostPointerUpperImmediate(swapIntervalName.ptr),
		mizu.Opcode(&mizu.ffi.loadLibraryFunction, swapIntervalFunction, library, mizu.Registers.t(0)),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setHostPointerLowerImmediate(windowShouldCloseName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(0)).setHostPointerUpperImmediate(windowShouldCloseName.ptr),
		mizu.Opcode(&mizu.ffi.loadLibraryFunction, windowShouldCloseFunction, library, mizu.Registers.t(0)),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setHostPointerLowerImmediate(swapBuffersName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(0)).setHostPointerUpperImmediate(swapBuffersName.ptr),
		mizu.Opcode(&mizu.ffi.loadLibraryFunction, swapBuffersFunction, library, mizu.Registers.t(0)),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setHostPointerLowerImmediate(pollEventsName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(0)).setHostPointerUpperImmediate(pollEventsName.ptr),
		mizu.Opcode(&mizu.ffi.loadLibraryFunction, pollEventsFunction, library, mizu.Registers.t(0)),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setHostPointerLowerImmediate(terminateName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(0)).setHostPointerUpperImmediate(terminateName.ptr),
		mizu.Opcode(&mizu.ffi.loadLibraryFunction, terminateFunction, library, mizu.Registers.t(0)),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setHostPointerLowerImmediate(getProcAddressName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(0)).setHostPointerUpperImmediate(getProcAddressName.ptr),
		mizu.Opcode(&mizu.ffi.loadLibraryFunction, getProcAddressFunction, library, mizu.Registers.t(0)),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.t(0)).setHostPointerLowerImmediate(getFramebufferSizeName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.t(0)).setHostPointerUpperImmediate(getFramebufferSizeName.ptr),
		mizu.Opcode(&mizu.ffi.loadLibraryFunction, getFramebufferSizeFunction, library, mizu.Registers.t(0)),

		// --- Bring up the window: if (!glfwInit()) fail("glfwInit() failed")
		mizu.Opcode(&mizu.ffi.callWithReturn, mizu.Registers.t(0), initFunction, i32Interface),
		mizu.Opcode(&mizu.setIfEqual, mizu.Registers.t(0), mizu.Registers.t(0), 0),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setHostPointerLowerImmediate(errorInit.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(0)).setHostPointerUpperImmediate(errorInit.ptr),
		mizu.Opcode(&mizu.branchTo, 0, mizu.Registers.t(0), failLabel),

		// window = glfwCreateWindow(640, 480, title, null, null)
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediate(640),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(1)).setImmediate(480),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(2)).setHostPointerLowerImmediate(title.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(2)).setHostPointerUpperImmediate(title.ptr),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(3)).setImmediate(0),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(4)).setImmediate(0),
		mizu.Opcode(&mizu.ffi.callWithReturn, window, createWindowFunction, createWindowInterface),

		// if (window == null) fail("glfwCreateWindow() failed")
		mizu.Opcode(&mizu.setIfEqual, mizu.Registers.t(0), window, 0),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setHostPointerLowerImmediate(errorWindow.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(0)).setHostPointerUpperImmediate(errorWindow.ptr),
		mizu.Opcode(&mizu.branchTo, 0, mizu.Registers.t(0), failLabel),

		// glfwMakeContextCurrent(window); glfwSwapInterval(1)
		mizu.Opcode(&mizu.add, mizu.Registers.a(0), window, 0),
		mizu.Opcode(&mizu.ffi.call, 0, makeContextCurrentFunction, voidFromPointerInterface),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediate(1),
		mizu.Opcode(&mizu.ffi.call, 0, swapIntervalFunction, voidFromI32Interface),

		// --- Resolve OpenGL through GLFW, now that a context is current, since the driver decides where these live.
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setHostPointerLowerImmediate(clearColorName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(0)).setHostPointerUpperImmediate(clearColorName.ptr),
		mizu.Opcode(&mizu.ffi.callWithReturn, clearColorFunction, getProcAddressFunction, pointerFromPointerInterface),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setHostPointerLowerImmediate(clearName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(0)).setHostPointerUpperImmediate(clearName.ptr),
		mizu.Opcode(&mizu.ffi.callWithReturn, clearFunction, getProcAddressFunction, pointerFromPointerInterface),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setHostPointerLowerImmediate(beginName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(0)).setHostPointerUpperImmediate(beginName.ptr),
		mizu.Opcode(&mizu.ffi.callWithReturn, beginFunction, getProcAddressFunction, pointerFromPointerInterface),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setHostPointerLowerImmediate(color3fName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(0)).setHostPointerUpperImmediate(color3fName.ptr),
		mizu.Opcode(&mizu.ffi.callWithReturn, color3fFunction, getProcAddressFunction, pointerFromPointerInterface),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setHostPointerLowerImmediate(vertex2fName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(0)).setHostPointerUpperImmediate(vertex2fName.ptr),
		mizu.Opcode(&mizu.ffi.callWithReturn, vertex2fFunction, getProcAddressFunction, pointerFromPointerInterface),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setHostPointerLowerImmediate(endName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(0)).setHostPointerUpperImmediate(endName.ptr),
		mizu.Opcode(&mizu.ffi.callWithReturn, endFunction, getProcAddressFunction, pointerFromPointerInterface),

		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setHostPointerLowerImmediate(viewportName.ptr),
		mizu.Opcode(&mizu.loadUpperImmediate, mizu.Registers.a(0)).setHostPointerUpperImmediate(viewportName.ptr),
		mizu.Opcode(&mizu.ffi.callWithReturn, viewportFunction, getProcAddressFunction, pointerFromPointerInterface),

		// glClearColor(0.06, 0.07, 0.11, 1.0); an f32 argument is the float's bit pattern in an argument register's low half.
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediateF32(0.06f),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(1)).setImmediateF32(0.07f),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(2)).setImmediateF32(0.11f),
		mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(3)).setImmediateF32(1.0f),
		mizu.Opcode(&mizu.ffi.call, 0, clearColorFunction, voidFromFourF32Interface),

		mizu.Opcode(&mizu.loadImmediate, frame).setImmediate(0),
		mizu.Opcode(&mizu.loadImmediate, frameLimit).setImmediate(frameCount),
		mizu.Opcode(&mizu.loadImmediate, one).setImmediate(1),

		// --- The draw loop ---------------------------------------------------
		mizu.Opcode(&mizu.label).setImmediate(mizu.labelToImmediate("draw")),
			// if (glfwWindowShouldClose(window)) goto done
			mizu.Opcode(&mizu.add, mizu.Registers.a(0), window, 0),
			mizu.Opcode(&mizu.ffi.callWithReturn, mizu.Registers.t(0), windowShouldCloseFunction, i32FromPointerInterface),
			mizu.Opcode(&mizu.branchTo, 0, mizu.Registers.t(0), doneLabel),
			// if (frame >= frameCount) goto done
			mizu.Opcode(&mizu.setIfGreaterEqual, mizu.Registers.t(0), frame, frameLimit),
			mizu.Opcode(&mizu.branchTo, 0, mizu.Registers.t(0), doneLabel),

			// glfwGetFramebufferSize(window, &width, &height), writing 32 bit ints into the low halves of two cleared Mizu registers.
			mizu.Opcode(&mizu.loadImmediate, framebufferWidth).setImmediate(0),
			mizu.Opcode(&mizu.loadImmediate, framebufferHeight).setImmediate(0),
			mizu.Opcode(&mizu.add, mizu.Registers.a(0), window, 0),
			mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.a(1), framebufferWidth),
			mizu.Opcode(&mizu.pointerToRegister, mizu.Registers.a(2), framebufferHeight),
			mizu.Opcode(&mizu.ffi.call, 0, getFramebufferSizeFunction, voidFromThreePointersInterface),
			// glViewport(0, 0, width, height), since the window manager may resize the window at any time.
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediate(0),
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(1)).setImmediate(0),
			mizu.Opcode(&mizu.add, mizu.Registers.a(2), framebufferWidth, 0),
			mizu.Opcode(&mizu.add, mizu.Registers.a(3), framebufferHeight, 0),
			mizu.Opcode(&mizu.ffi.call, 0, viewportFunction, voidFromFourI32Interface),

			// glClear(GL_COLOR_BUFFER_BIT)
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediate(GL_COLOR_BUFFER_BIT),
			mizu.Opcode(&mizu.ffi.call, 0, clearFunction, voidFromU32Interface),

			// glBegin(GL_TRIANGLES)
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediate(GL_TRIANGLES),
			mizu.Opcode(&mizu.ffi.call, 0, beginFunction, voidFromU32Interface),

			// glColor3f(0.96, 0.32, 0.30); glVertex2f(0.0, 0.7)
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediateF32(0.96f),
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(1)).setImmediateF32(0.32f),
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(2)).setImmediateF32(0.30f),
			mizu.Opcode(&mizu.ffi.call, 0, color3fFunction, voidFromThreeF32Interface),
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediateF32(0.0f),
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(1)).setImmediateF32(0.7f),
			mizu.Opcode(&mizu.ffi.call, 0, vertex2fFunction, voidFromTwoF32Interface),

			// glColor3f(0.35, 0.78, 0.52); glVertex2f(-0.7, -0.5)
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediateF32(0.35f),
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(1)).setImmediateF32(0.78f),
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(2)).setImmediateF32(0.52f),
			mizu.Opcode(&mizu.ffi.call, 0, color3fFunction, voidFromThreeF32Interface),
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediateF32(-0.7f),
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(1)).setImmediateF32(-0.5f),
			mizu.Opcode(&mizu.ffi.call, 0, vertex2fFunction, voidFromTwoF32Interface),

			// glColor3f(0.36, 0.55, 0.96); glVertex2f(0.7, -0.5)
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediateF32(0.36f),
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(1)).setImmediateF32(0.55f),
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(2)).setImmediateF32(0.96f),
			mizu.Opcode(&mizu.ffi.call, 0, color3fFunction, voidFromThreeF32Interface),
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(0)).setImmediateF32(0.7f),
			mizu.Opcode(&mizu.loadImmediate, mizu.Registers.a(1)).setImmediateF32(-0.5f),
			mizu.Opcode(&mizu.ffi.call, 0, vertex2fFunction, voidFromTwoF32Interface),

			// glEnd()
			mizu.Opcode(&mizu.ffi.call, 0, endFunction, voidInterface),

			// glfwSwapBuffers(window); glfwPollEvents(); ++frame
			mizu.Opcode(&mizu.add, mizu.Registers.a(0), window, 0),
			mizu.Opcode(&mizu.ffi.call, 0, swapBuffersFunction, voidFromPointerInterface),
			mizu.Opcode(&mizu.ffi.call, 0, pollEventsFunction, voidInterface),
			mizu.Opcode(&mizu.add, frame, frame, one),
			mizu.Opcode(&mizu.jumpTo, 0, drawLabel),

		// --- Shut down: `glfwTerminate` destroys the window, leaving only the interfaces Mizu allocated to release.
		mizu.Opcode(&mizu.label).setImmediate(mizu.labelToImmediate("done")),
		mizu.Opcode(&mizu.ffi.call, 0, terminateFunction, voidInterface),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, voidInterface, 0),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, i32Interface, 0),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, voidFromPointerInterface, 0),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, i32FromPointerInterface, 0),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, pointerFromPointerInterface, 0),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, voidFromI32Interface, 0),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, createWindowInterface, 0),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, voidFromU32Interface, 0),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, voidFromFourF32Interface, 0),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, voidFromThreeF32Interface, 0),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, voidFromTwoF32Interface, 0),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, voidFromThreePointersInterface, 0),
		mizu.Opcode(&mizu.ffi.freeInterface, 0, voidFromFourI32Interface, 0),
		mizu.Opcode(&mizu.debugPrint, 0, frame),
		mizu.Opcode(&mizu.halt),

		// Every failure path arrives here with `a0` already pointing at the message explaining what went wrong.
		mizu.Opcode(&mizu.label).setImmediate(mizu.labelToImmediate("fail")),
		mizu.Opcode(&mizu.ffi.call, 0, putsFunction, i32FromPointerInterface),
		mizu.Opcode(&mizu.halt),
	];

	mizu.RegistersAndStack environment;
	mizu.setupEnvironment(environment, program[]);
	cast(void) mizu.startFromEnvironment(program[], environment);

	return 0;
}
