#!/usr/bin/env python3
"""Builds the unittests for wasm32-wasi with threads and runs them in a browser, or headlessly under Node, through @bjorn3/browser_wasi_shim's WASI and @emnapi/wasi-threads.

Threads need atomics and a shared memory, so the build targets wasip1-threads unless --single-threaded asks for plain wasip1, which tests the coroutine scheduler instead.
It asks `dub describe` for the sources and import paths, compiling bc-threads and libfp in alongside.
Mizu dispatches by tail call, so the build is optimized and targets wasm's tail-call feature, which every current browser and Node support.
The build links against a wasi-sdk sysroot and compiler-rt builtins, downloaded once into bin/wasi-sdk unless WASI_SYSROOT and WASI_BUILTINS name local copies.
It links with `wasm-ld` from PATH (or WASM_LD), falling back to LDC's internal linker.

Usage:
  tools/wasi.py                      build bin/wasi/mizu-tests.wasm and the page that runs it
  tools/wasi.py --serve              ... then serve bin/wasi on http://localhost:8000 to open in a browser
  tools/wasi.py --node               ... then run the same page script under Node, exiting with the tests' status
  tools/wasi.py --single-threaded    build (and serve or run) without threads
"""
import argparse, functools, glob, http.server, os, shutil, subprocess, sys, tarfile, urllib.request

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
out = os.path.join(root, 'bin', 'wasi')
sdk = os.path.join(root, 'bin', 'wasi-sdk')
page = os.path.join(root, 'tests', 'wasi')
compiler = os.environ.get('DC', 'ldc2')
wasm = os.path.join(out, 'mizu-tests.wasm')

sdk_version = '34'
release = f'https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-{sdk_version}/'
packages = ['@bjorn3/browser_wasi_shim@0.4.2', '@emnapi/wasi-threads@2.2.0']
threaded_target = 'wasm32-wasip1-threads'
single_threaded_target = 'wasm32-wasip1'
# Keep in step with `initialPages` and `maximumPages` in tests/wasi/main.mjs.
initial_memory = 256 * 65536
maximum_memory = 16384 * 65536


def fetch(name):
	"""Downloads and unpacks a wasi-sdk release archive into bin/wasi-sdk, unless already there, and returns where it unpacked."""
	destination = os.path.join(sdk, name)
	if not os.path.isdir(destination):
		os.makedirs(sdk, exist_ok=True)
		archive = destination + '.tar.gz'
		print(f'downloading {name}', file=sys.stderr)
		urllib.request.urlretrieve(release + name + '.tar.gz', archive)
		with tarfile.open(archive) as tar:
			tar.extractall(sdk, filter='data')
		os.remove(archive)
	return destination


def describe(*flags):
	"""Runs `dub describe` with `flags` and returns its non-empty output lines; exits with dub's output if it fails."""
	result = subprocess.run(['dub', 'describe', *flags, '-c', 'unittest', '--compiler=' + compiler],
		cwd=root, capture_output=True, text=True)
	if result.returncode != 0:
		sys.exit(result.stdout + result.stderr)
	return [line.strip() for line in result.stdout.splitlines() if line.strip()]


def check_thread_locals():
	"""Exits with an explanation if the compiler emits D's thread-locals on wasm as ordinary globals, as LDC 1.43 and earlier do, which every thread would share."""
	probe = os.path.join(out, 'tlsprobe')
	with open(probe + '.d', 'w') as source:
		source.write('int perThread;\n')
	subprocess.run([compiler, '-mtriple=wasm32-unknown-wasi', '-mattr=+atomics,+bulk-memory', '-betterC',
		'-output-ll', '-of=' + probe + '.ll', probe + '.d'], check=True)
	with open(probe + '.ll') as assembly:
		if 'thread_local' not in assembly.read():
			sys.exit(f'{compiler} gives wasm no thread-local storage, so threads would share every thread-local; '
				'use an LDC with ldc-developers/ldc#5268 (newer than 1.43), or pass --single-threaded.')


def install():
	"""Installs the WASI packages beside the page scripts, which import them by relative path in the browser and Node alike."""
	if not all(os.path.isdir(os.path.join(out, 'node_modules', *package.rpartition('@')[0].split('/'))) for package in packages):
		subprocess.run(['npm', 'install', '--no-save', '--no-package-lock', '--prefix', out, *packages],
			check=True, shell=os.name == 'nt')


def build(target):
	"""Builds the wasm test binary for `target` (`threaded_target` or `single_threaded_target`) into bin/wasi and copies the page scripts beside it."""
	threads = target == threaded_target
	sysroot = os.environ.get('WASI_SYSROOT') or fetch(f'wasi-sysroot-{sdk_version}.0')
	builtins = os.environ.get('WASI_BUILTINS') or os.path.join(
		fetch(f'libclang_rt-{sdk_version}.0'), 'wasm32-unknown-' + target.removeprefix('wasm32-'), 'libclang_rt.builtins.a')
	libraries = os.path.join(sysroot, 'lib', target)

	import_paths = describe('--import-paths')
	sources = describe('--data=source-files', '--data-list')
	# dub lists only Mizu's own modules; bc-threads and libfp must be compiled in too, or they would not link.
	for path in import_paths:
		try:
			outside = os.path.commonpath([root, os.path.abspath(path)]) != root
		except ValueError:
			outside = True
		if outside:
			sources += sorted(glob.glob(os.path.join(path, '**', '*.d'), recursive=True))
	os.makedirs(out, exist_ok=True)
	if threads:
		check_thread_locals()
	# Debug and optimized, like dub.json's `unittest` build type; dispatch overflows the stack without tail calls.
	# `bc.platform` turns threads on exactly when the target has atomics, and `mizu.config` follows it.
	features = '+tail-call,+atomics,+bulk-memory' if threads else '+tail-call'
	compile = [compiler, '-mtriple=wasm32-unknown-wasi', '-mattr=' + features, '-betterC', '-checkaction=C', '-unittest', '-d-debug', '-O',
		*('-I' + path for path in import_paths), '-od=' + out, *sources]
	# The long-double archive replaces libc's printf, so it must come first; D's `real` is a 128-bit long double here.
	link_arguments = [os.path.join(libraries, 'crt1-command.o'), '-L' + libraries, '-lc-printscan-long-double', '-lc', builtins]
	# Every thread's instance imports the one memory, which the host creates to the same limits; @emnapi/wasi-threads allocates spawn results with malloc.
	if threads:
		link_arguments += ['--shared-memory', '--import-memory', '--export-memory', f'--initial-memory={initial_memory}', f'--max-memory={maximum_memory}',
			'--export=malloc', '--export=free']

	linker = os.environ.get('WASM_LD') or shutil.which('wasm-ld')
	if linker:
		object_file = os.path.join(out, 'mizu-tests.o')
		subprocess.run([*compile, '-c', '-of=' + object_file], cwd=root, check=True)
		subprocess.run([linker, '-o', wasm, *link_arguments, object_file], cwd=root, check=True)
	else:
		subprocess.run([*compile, '--link-internally', '-of=' + wasm, *('-L' + argument for argument in link_arguments)], cwd=root, check=True)

	for name in os.listdir(page):
		shutil.copy(os.path.join(page, name), out)
	install()


class IsolatedHandler(http.server.SimpleHTTPRequestHandler):
	"""Serves with the headers that make a page cross-origin isolated, without which a browser offers no shared memory."""
	def end_headers(self):
		"""Adds the cross-origin isolation headers, then ends the header block."""
		self.send_header('Cross-Origin-Opener-Policy', 'same-origin')
		self.send_header('Cross-Origin-Embedder-Policy', 'require-corp')
		super().end_headers()


def serve(port):
	"""Serves bin/wasi on `port` until interrupted."""
	handler = functools.partial(IsolatedHandler, directory=out)
	with http.server.ThreadingHTTPServer(('localhost', port), handler) as server:
		print(f'open http://localhost:{port}/ to run the tests (Ctrl+C stops the server)', file=sys.stderr)
		try:
			server.serve_forever()
		except KeyboardInterrupt:
			pass


def run_node():
	"""Runs the page script under Node and returns the tests' exit status."""
	return subprocess.run(['node', os.path.join(out, 'node.mjs'), wasm]).returncode


def main():
	"""Parses the command line, builds, then serves or runs the tests as asked."""
	parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
	mode = parser.add_mutually_exclusive_group()
	mode.add_argument('--serve', nargs='?', const=8000, type=int, metavar='PORT', help='serve the test page for a browser')
	mode.add_argument('--node', action='store_true', help='run the tests under Node')
	parser.add_argument('--single-threaded', action='store_true', help='build for plain wasip1, without threads')
	options = parser.parse_args()

	build(single_threaded_target if options.single_threaded else threaded_target)
	if options.serve:
		serve(options.serve)
	elif options.node:
		sys.exit(run_node())


if __name__ == '__main__':
	main()
