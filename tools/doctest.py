#!/usr/bin/env python3
"""Compiles and runs every DDoc `---` example under -betterC, and reports public definitions missing documentation or an example.
Set DC to use a compiler other than ldc2.

Usage: tools/doctest.py
"""
import glob, os, platform, re, subprocess, sys

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
out = os.path.join(root, 'bin', 'doctest')
compiler = os.environ.get('DC', 'ldc2')
executable = os.path.join(out, 'doctests' + ('.exe' if os.name == 'nt' else ''))


def describe(*flags):
	"""Runs `dub describe` with `flags` and returns its non-empty output lines; exits with dub's output if it fails."""
	result = subprocess.run(['dub', 'describe', *flags, '--compiler=' + compiler], cwd=root, capture_output=True, text=True)
	if result.returncode != 0:
		sys.exit(result.stdout + result.stderr)
	return [line.strip() for line in result.stdout.splitlines() if line.strip()]


# Conditions a public definition may sit under; `version(unittest)` holds test-only code, so it is not one.
conditional = re.compile(r'(?!version\s*\(\s*unittest\s*\))(?:(version|static\s+if)\s*\((?:[^()]|\([^()]*\))*\)|debug\b(?!\s*=))\s*')


def strip_conditions(declaration):
	"""Returns `declaration` without the `version`, `static if` and `debug` conditions in front of it."""
	while (match := conditional.match(declaration)):
		declaration = declaration[match.end():]
	return declaration


def ddoc_blocks(lines):
	"""Yields, for each DDoc comment, the index of the line after it and its (line number, text) pairs."""
	index = 0
	while index < len(lines):
		stripped = lines[index].strip()
		if stripped.startswith('///'):
			body = []
			while index < len(lines) and lines[index].strip().startswith('///'):
				text = lines[index].strip()[3:]
				body.append((index + 1, text[1:] if text.startswith(' ') else text))
				index += 1
			yield index, body
		elif stripped.startswith('/**') and not stripped.startswith('/**/'):
			body = []
			first = stripped[3:]
			if first.endswith('*/'):
				yield index + 1, [(index + 1, first[:-2].strip())]
				index += 1
				continue
			if first.strip():
				body.append((index + 1, first.strip()))
			index += 1
			while index < len(lines) and '*/' not in lines[index]:
				body.append((index + 1, re.sub(r'^\s*\*\s?', '', lines[index])))
				index += 1
			yield index + 1, body
			index += 1
		else:
			index += 1


def is_function(declaration):
	"""Whether the declaration `declaration` starts a function or function template, which must have an example."""
	if declaration.startswith(('struct', 'enum', 'alias', 'module', 'package struct', 'package enum')):
		return declaration.startswith('struct') and '(' in declaration.split('{')[0]
	if '=' in declaration.split('(')[0]:
		return False
	return declaration.startswith(('mixin template', 'pragma(inline')) or bool(
		re.match(r'(package\s+|extern\s*\(C\)\s*)?[\w!().\[\]* ]+?\s+\w+(\([^)]*\))?\(', declaration))


def check(path, lines, problems, examples):
	"""Appends to `problems` each definition in `lines` missing documentation, or an example if it is a function, and to `examples` each `---` example as (first line, code lines, whether it documents a `package` definition)."""
	documented = set()
	for end, body in ddoc_blocks(lines):
		declared = end
		while declared < len(lines) and not lines[declared].strip():
			declared += 1
		documented.add(declared)
		declaration = strip_conditions(lines[declared].strip()) if declared < len(lines) else ''
		after_pragmas = declared
		while after_pragmas < len(lines) and lines[after_pragmas].strip().startswith('pragma('):
			after_pragmas += 1
		package = after_pragmas < len(lines) and strip_conditions(lines[after_pragmas].strip()).startswith('package')
		found = []
		code = None
		for line, text in body:
			if text.strip() == '---':
				if code is None:
					code = (line + 1, [], package)
				else:
					found.append(code)
					code = None
			elif code is not None:
				code[1].append(text)
		ditto = any(text.strip().lower().startswith('ditto') for _, text in body)
		if is_function(declaration) and not package and not found and not ditto:
			problems.append(f'{path}:{declared + 1}: documented without an example: {declaration}')
		# Module documentation sketches configuration and user code, which need not compile on its own.
		if not declaration.startswith('module'):
			examples += found

	# Flags top-level declarations with no DDoc directly above; conditional blocks do not count as nesting.
	skip = ('mixin(', '//', '/*', '*', 'import', 'static import', 'public import', 'module', 'unittest', '}', '@nogc', 'version', 'debug',
		'private', 'else', '{', '~', '"', ')', ';', 'pragma(inline', 'pragma(msg', 'static assert', 'shared static')
	opened = []
	previous = ''
	for number, line in enumerate(lines):
		declaration = re.sub(r'^extern\s*\(\w+\)\s*', '', strip_conditions(line.strip()))
		depth = opened.count(False)
		continues = previous and not previous.endswith((';', '{', '}', ':', '*/')) and not previous.startswith('//')
		if depth == 0 and declaration and not continues and not declaration.startswith(skip) and re.match(r'[\w(]', declaration) and number not in documented:
			above_index = number - 1
			while above_index >= 0 and lines[above_index].strip().startswith('pragma('):
				above_index -= 1
			above = lines[above_index].strip() if above_index >= 0 else ''
			if not (above.startswith('///') or above.endswith('*/')):
				problems.append(f'{path}:{number + 1}: undocumented: {declaration}')
		if line.strip():
			previous = line.strip() if strip_conditions(line.strip()) else ''
		head = line.strip().lstrip('}').strip()
		transparent = line.rstrip().endswith('{') and strip_conditions(head) == '{'
		braces = [character for character in line if character in '{}']
		for position, brace in enumerate(braces):
			if brace == '{':
				opened.append(transparent and position == len(braces) - 1)
			elif opened:
				opened.pop()


def link_flags():
	"""Mirrors dub.json's `libs-*` and `lflags-*`; the FFI examples' callbacks need the executable's symbols exported."""
	if os.name == 'nt':
		# tools/vcpkg-libffi.ps1 stages libffi here; a missing LIBPATH is ignored, so one on LIB still resolves.
		return ['-L=/LIBPATH:' + os.path.join(root, '.vcpkg', 'lib'), '-L=ffi.lib']
	system = platform.system()
	if system == 'Darwin':
		return ['-L-export_dynamic', '-L-lffi']
	if system == 'Linux':
		return ['-L--export-dynamic', '-L-lffi', '-L-ldl']
	return ['-L--export-dynamic', '-L-lffi']


def modules_in(sources):
	"""Returns the module name each file in `sources` declares."""
	return [re.search(r'^module\s+([\w.]+);', open(path, encoding='utf-8').read(), re.M).group(1) for path in sources]


def inside_root(path):
	"""Whether `path` lies inside this package's root; paths on different Windows drives do not."""
	try:
		return os.path.commonpath([root, os.path.abspath(path)]) == root
	except ValueError:
		# Windows raises this for paths on different drives, which cannot share a root.
		return False


def add_readme_examples(generated, reachable):
	"""Extracts fenced ```d blocks from README.md into generated test modules (running main() blocks and compiling module blocks)."""
	readme = os.path.join(root, 'README.md')
	if not os.path.isfile(readme):
		return
	text = open(readme, encoding='utf-8').read()
	main_pattern = re.compile(r'\bextern\s*\(\s*C\s*\)\s+int\s+main\s*\(\s*\)')
	module_pattern = re.compile(r'^\s*module\s+([\w.]+)\s*;', re.M)
	for block, match in enumerate(re.finditer(r'^```d\b[^\n]*\n(.*?)^```', text, re.M | re.S)):
		line = text[:match.start()].count('\n') + 2
		code = match.group(1)
		if module_pattern.search(code):
			lines = code.splitlines()
			module_line = next(index for index, text_line in enumerate(lines) if module_pattern.match(text_line))
			lines.insert(module_line + 1, f'#line {line + module_line + 1} "README.md"')
			open(os.path.join(out, f'doctest_readme_{block}.d'), 'w', encoding='utf-8').write('\n'.join(lines) + '\n')
		elif main_pattern.search(code):
			name = f'doctest_readme_{block}'
			generated.append(name)
			rewritten = main_pattern.sub('int doctest_readme_main()', code, count=1)
			body = [f'module {name};', f'#line {line} "README.md"', rewritten.rstrip(),
				f'#line {200000 + 1000 * block} "doctest"', 'unittest {', '\tassert(doctest_readme_main() == 0);', '}']
			open(os.path.join(out, name + '.d'), 'w', encoding='utf-8').write('\n'.join(body) + '\n')
		else:
			name = f'doctest_readme_{block}'
			generated.append(name)
			body = [f'module {name};'] + [f'static import {module};' for module in reachable]
			body += [f'#line {200000 + 1000 * block} "doctest"', 'unittest {', f'#line {line} "README.md"', code.rstrip(), '}']
			open(os.path.join(out, name + '.d'), 'w', encoding='utf-8').write('\n'.join(body) + '\n')


def main():
	"""Generates a unittest module per documented module, builds them with the sources under -betterC and runs them, then reports the documentation problems; returns the exit status."""
	os.makedirs(out, exist_ok=True)
	for old in glob.glob(os.path.join(out, '*.d')):
		os.remove(old)

	sources = sorted(glob.glob(os.path.join(root, 'source', 'mizu', '**', '*.d'), recursive=True))
	# Import paths outside the root are bc-threads' and libfp's, whose modules must be compiled in too, or they would not link.
	import_paths = describe('--import-paths')
	dependencies = sorted(file_path for import_path in import_paths if not inside_root(import_path)
		for file_path in glob.glob(os.path.join(import_path, '**', '*.d'), recursive=True))
	reachable = [module for file_path, module in zip(sources + dependencies, modules_in(sources + dependencies))
		if os.path.basename(file_path) != 'package.d']
	problems = []
	generated = []
	for path in sources:
		text = open(path, encoding='utf-8').read()
		module = re.search(r'^module\s+([\w.]+);', text, re.M).group(1)
		relative = os.path.relpath(path, root).replace(os.sep, '/')
		examples = []
		check(relative, text.split('\n'), problems, examples)
		# `package` definitions are visible only inside their own package, so their examples are compiled there.
		for package, prefix in ((False, 'doctest_'), (True, module.rpartition('.')[0] + '.doctest_')):
			chosen = [(line, code) for line, code, inside in examples if inside == package]
			if not chosen:
				continue
			name = prefix + module.replace('.', '_')
			generated.append(name)
			# Examples read like user code: their own module unqualified, the rest of Mizu through `static import mizu;`.
			body = [f'module {name};', 'static import mizu;', f'import {module};']
			body += [f'static import {other};' for other in reachable if other != module]
			for position, (line, code) in enumerate(chosen):
				# A distinct line per unittest keeps their generated names apart.
				body.append(f'#line {100000 + 1000 * position} "doctest"')
				body.append('unittest {')
				body.append(f'#line {line} "{relative}"')
				body += code
				body.append('}')
			open(os.path.join(out, name.replace('.', '_') + '.d'), 'w', encoding='utf-8').write('\n'.join(body) + '\n')

	add_readme_examples(generated, reachable)
	runner = ['module doctest_runner;', 'import core.stdc.stdio : printf;']
	runner += [f'static import {name};' for name in generated]
	runner += ['extern(C) int main() {', '\tint total = 0;']
	runner += [f'\tforeach (test; __traits(getUnitTests, {name})) {{ test(); ++total; }}' for name in generated]
	runner += ['\tprintf("doctest: all %d examples passed.\\n", total);', '\treturn 0;', '}']
	open(os.path.join(out, 'doctest_runner.d'), 'w', encoding='utf-8').write('\n'.join(runner) + '\n')

	for problem in problems:
		print(problem)

	dmd = 'dmd' in os.path.basename(compiler)
	# Optimized, since dispatch relies on tail calls and an unoptimized build overflows the stack.
	command = [compiler, '-betterC', '-checkaction=C', '-unittest', '-debug' if dmd else '-d-debug', '-O' if dmd else '-O2',
		*('-I' + path for path in import_paths), '-I' + out, *link_flags(), '-of=' + executable] + sources + dependencies + sorted(glob.glob(os.path.join(out, '*.d')))
	if subprocess.run(command, cwd=root).returncode != 0:
		return 1
	if subprocess.run([executable], cwd=root).returncode != 0:
		return 1
	if problems:
		print(f'doctest: {len(problems)} documentation problems')
		return 1
	return 0


if __name__ == '__main__':
	sys.exit(main())
