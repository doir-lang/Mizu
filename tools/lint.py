#!/usr/bin/env python3
"""Checks D and Python sources against STYLE.md's and AGENTS.md's mechanical rules, reporting each finding as `file:line: TAG: message; hint`.

The rules are shared by libfp and every library built on it; each repository keeps a copy of this tool, with its own `CONFIG` below and the same `PUSHED` registry.
When code moves into a lower library, add the pattern it replaced to `PUSHED` in every copy, with the replacement as the hint.

Tags:
- `NAME-Cryptic`: a C-heritage or abbreviated identifier.
- `WRAP-OneLine`: a function whose whole body forwards to one call or field; mark a wrapper a protocol requires with `// wrapper: <reason>` on the line above its documentation comment.
- `LAYER-Platform`: an OS API or C runtime binding (`core.sys.*`, `core.stdc.*`) outside the modules allowed to use one, tests aside.
- `LAYER-Pushed`: a pattern a lower library replaced.
- `LAYER-Import`: an import of a module `CONFIG['forbidden_imports']` names, such as one of a package built on this one.
- `E-Remap`: a hand-written `remap[` lookup outside libECRS.
- `ECRS-Write`: a write through a component pointer from a read accessor; use `getForWriting`, `findForWriting` or `setComponent`.
- `FN-size`: a function outside the tests whose body is longer than `CONFIG['max_function_lines']`, in a file `CONFIG['any_size']` does not match; let the caller branch and move the straight-line parts into helpers.
- `REC-Bound`: a function that calls itself (a call another overload in the file could take does not count) without `// bounded: <the bound>` on the line above its documentation comment.
- `CMT-Sentence`: a comment line, of any kind, holding more than one sentence; put each on its own line.
- `CMT-Wrap`: a sentence hard-wrapped onto the next line of its comment; editors here soft-wrap.
- `CMT-Words`: a line of a plain `//` comment longer than `CONFIG['max_comment_words']` words, a code span counting as one.
- `IMP-SelectiveAlias`: a selective import that renames a symbol (`import mod : alias = symbol;`).
- `ASSERT-Message`: an assert, outside the DDoc examples, without a message.
- `ASSERT-Prefix`: an assert message opening with a `name:` prefix.
- `ASSERT-Compound`: an assert, examples included, whose condition joins clauses with `&&` (an implication written with `||` is one condition).
- `NAME-Case`: a declared D name that is not camelCase (a trailing underscore only after a keyword), or a Python name that is not snake_case; C declarations aside.
- `NAME-Short`: a declared name that is one letter (loop indices `i`, `j`, `k` aside) or an abbreviation in `SHORT_NAMES`, unless `CONFIG['allowed_names']` lists it.
- `PARAM-Out`: a function returning a result through an `out` parameter.
- `PARAM-Bool`: a function, neither `private` nor `extern`, taking a `bool` flag.
- `MEMBER-Function`: a struct or union member function that is not an operator, `@property` accessor or protocol hook, unless `CONFIG['allowed_names']` lists it.
- `TEST-Annotation`: a `unittest` not marked `@safe` or `@system`.
- `IMP-Bare`: a bare `import module;`, neither `static`, selective nor a `public` re-export.
- `INDENT-Spaces`: a line of code indented with spaces rather than tabs.
- `ORDER-Tests`: a declaration after a library module's first `unittest`, outside the tests.
- `MEMBER-Private`: a `private` member of a struct, union or mixin template.
- `NAME-Validate`: a function named `validate` rather than `validateInvariants`.
- `CMT-Block`: a run of plain `//` comment lines longer than `CONFIG['max_comment_words']` words in all, `wrapper:` and `bounded:` markers aside.
- `NAME-Short` and `NAME-Case` also cover names declared in DDoc `---` examples and in the `d` code blocks of `CONFIG['markdown']` files.
- `TERN-Compound`: a ternary whose condition joins clauses.
- `IF-Packed`: an `if` or loop nested in another on one line, a loop packed onto an `else`, or a `case` arm and its `break` or `return` packed onto one line.
- `PY-Doc`, `PY-Import`, `PY-Order`: a Python module, public function or class without a docstring (a tool's naming its usage), a `from` or aliased import, and a script not ordered bottom-up ending with `main`.
- `DUP-Across` (report-only, with `--across`): a function body identical to one in another repository.

`--review` also prints, without failing, findings that need a reader's judgment:
- `REVIEW-Rhythm`: no blank line after a function's preconditions or before its postconditions.
- `REVIEW-Tautology`: an assert restating the assignment on the line before it.
- `REVIEW-Placeholder`: an assert message saying only that something is as expected.
- `REVIEW-Changelog`: a comment reading as a to-do, a change log, or commented-out code.
- `REVIEW-CommentName`: a comment naming a one- or two-letter identifier the file does not declare and `CONFIG['allowed_names']` does not list.
- `REVIEW-Dropped`: a statement that may drop the result of a call that can fail.
- `REVIEW-UfcsImport`: a selectively imported name that is a type or called bare, not through UFCS.

`--report` prints, for information, how many asserts each module has per function outside its tests.

Usage: python3 tools/lint.py [--report] [--review] [--across dir...] [file.d|file.py|file.md...]   (default sources: CONFIG['sources'], CONFIG['python'] and CONFIG['markdown']; exits 1 on any finding but DUP-Across)
"""
import ast
import collections
import fnmatch
import glob
import hashlib
import os
import re
import shutil
import subprocess
import sys


# --- per-repository configuration ---------------------------------------------

CONFIG = {
	'sources': ['source/**/*.d', 'examples/**/*.d'],
	'python': ['tools/*.py'],
	# Markdown files whose `d` code blocks are checked for names like the sources.
	'markdown': ['README.md', 'docs/**/*.md'],
	'platform': ['source/mizu/ffi/*.d'],
	'remap_allowed': False,
	'check_ecrs_writes': False,
	'max_function_lines': 70,
	'max_comment_words': 25,
	# Files whose functions may be any size: generated code, and example or benchmark programs read top to bottom.
	'any_size': ['examples/*.d'],
	'exempt': {
		'hand-written-shared-cast': [],
		'posix-yield': [],
		'raw-memcmp': [],
		'raw-byte-hash': [],
		'snprintf-buffer': [],
		'hand-written-take-front': [],
	},
	# Names STYLE.md's naming and member-function rules accept in this repository, each with the reason in a comment.
	# RISC-V's register names (`Registers.x`, `t`, `a`), the opcode operand fields `a` and `b`, and the OpenGL constants the triangle example mirrors.
	'allowed_names': ['x', 't', 'a', 'b', 'GL_COLOR_BUFFER_BIT', 'GL_TRIANGLES'],
	# Regular expressions matching dscanner output lines this repository accepts, each with the reason in a comment.
	'dscanner_ignore': [
		# Instructions document their opcode operands (`out_`, `a`, `b`, `immediate`) under `Params:` instead of the dispatch signature.
		r'^source/mizu/(?:instructions/|ffi/instructions\.d).*(?:Parameter (?:programCounter|registers|environment|stackPointer) isn\'t documented in the `Params` section\.|Documented parameter (?:out_|a|b|immediate) isn\'t a function parameter\.)$',
		# `mizu.ffi.libffi` keeps `<ffi.h>`'s C ABI names (`ffi_type`, `ffi_status`).
		r'^source/mizu/ffi/libffi\.d.*does not match style guidelines\.$',
	],
}


# --- shared registry (identical in every copy) ---------------------------------

CRYPTIC = {
	'malloc': 'allocate', 'realloc': 'resize', 'calloc': 'allocate', 'alloca': 'allocateOnStack',
	'ctx': 'context', 'mgr': 'manager', 'diag': 'diagnostic', 'fn': 'function or step', 'tok': 'token',
	'loc': 'location', 'cp': 'codepoint', 'decl': 'declaration', 'da': 'array', 'str': 'text',
	'outp': 'output', 'srcP': 'source', 'tableP': 'table', 'buf': 'buffer', 'len': 'size',
	'idx': 'index', 'tmp': 'a name for what it holds', 'cnt': 'count', 'msg': 'message', 'ch': 'channel or character',
}

# (id, pattern, message, hint)
PUSHED = [
	('hand-written-shared-cast', r'\*\s*cast\s*\(\s*shared\s*\(', 'field viewed as shared through a hand-written cast', 'use bc.platform.asShared'),
	('posix-yield', r'\bsched_yield\b|\bnanosleep\b|\bclock_gettime\b', 'direct scheduler or clock call', 'use bc.thread.yield, bc.thread.sleep or bc.thread.monotonicMicroseconds'),
	('millisecond-clock', r'monotonicMicroseconds\s*\(\s*\)\s*/\s*1_?000', 'milliseconds derived from the microsecond clock', 'use bc.thread.monotonicMilliseconds'),
	('raw-memcmp', r'\bmemcmp\s*\(\s*&', 'struct compared by its raw bytes, padding included', 'use fp.lifecycle.equal'),
	('raw-byte-hash', r'\b(murmur|hashBytes)\s*\(\s*\(\s*cast\s*\(\s*const\s*\(\s*ubyte\s*\)\s*\*\s*\)\s*&', 'struct hashed by its raw bytes, padding included', 'use fp.lifecycle.contentHash'),
	('make-dynamic', r'\bmakeDynamic\b', 'makeDynamic', 'use fp.string.clone'),
	('size-max-sentinel', r'[!=]=\s*size_t\.max\b', 'raw size_t.max sentinel', 'compare against fp.pointer.notFound'),
	('qsort', r'\bqsort\b|\bextern\s*\(\s*C\s*\)\s*int\s+compare', 'qsort with a C comparator', 'use std.algorithm.sorting.sort'),
	('snprintf-buffer', r'\bsnprintf\s*\(', 'snprintf into a local buffer', 'use fp.string.format or fp.string.numbers.appendUnsigned'),
	('fp-string-ascii', r'\bfp\.string\.(isDigit|isOctalDigit|isHexDigit|isAsciiAlpha|equalIgnoringAsciiCase)\b', 'character class or case-insensitive comparison through fp.string', 'use fp.string.ascii (isDigit, isHexDigit, isLetter, equalIgnoringCase)'),
	('fp-string-numbers', r'\bfp\.string\.(maxDecimalLength|formatUnsigned|formatSigned|appendUnsigned|appendSigned|appendHex|appendFloat|hexDigitValue|parseUnsigned|parseFloat|Unsigned|Float)\b', 'number formatting or parsing through fp.string', 'use fp.string.numbers'),
	('fp-string-utf', r'\bfp\.string\.(Utf8Error|encodeUtf8|decodeUtf8|utf8SequenceLength|utf16Length|appendCodepoint|inCodepointRanges|codepoints|utf16|fromCodepoints|fromUtf16)\b', 'UTF-8 or UTF-16 through fp.string', 'use fp.string.utf (EncodeError, encode, decode, sequenceSize, utf16Size, append, inRanges, codepoints, utf16, fromCodepoints, fromUtf16)'),
	('renamed-replace-hash', r'\bfp\.string\.replace\s*\(|\bhashBytesFast\b', 'fp.string.replace or fp.algorithms.hashBytesFast, since renamed', 'use fp.string.replaceAll or fp.algorithms.hashShortBytes'),
	('hand-written-line-break', r'==\s+\|\|\s*\(\s*[\w.]+\[[^\]]+\]\s*==\s+&&\s*\(', 'line break (\\n, \\r\\n or lone \\r) tested by hand', 'use fp.string.breaksLine, lineOf, lineStart or lineEnd'),
	('hand-written-trim', r'while\s*\(\s*([\w.]+)\.size\s*&&\s*\(\s*\1\[\s*(0|\$\s*-\s*1)\s*\]\s*==', 'leading or trailing characters trimmed by hand', 'use fp.string.trim, trimStart or trimEnd'),
	('renamed-fp-file', r'\bfp\.file\b', 'fp.file, since renamed', 'use fp.io'),
	('inline-generator', r'\*\s*1103515245\b|\*\s*6364136223846793005\b', 'random numbers from a hand-written generator', 'use fp.algorithms.Random'),
	('hash-table-byte-hooks', r'\bfp\.hashtable\.Config\s*\(\s*&|\.(hashFunction|equalFunction|copyFunction)\s*=', 'hash table slots hashed or compared through byte-level hooks', 'pass an fp.hashtable view (keyOf, hash, equal)'),
	('fix-from-hint', r'\bstartsWith\s*\(\s*hint\b', 'quick fix parsed back out of a hint\'s text', 'attach a diagnose.Diagnostic.Fix where the diagnostic is made'),
	('hand-written-rewind', r'\b_?lseek\s*\(\s*\w+\s*,\s*0\s*,\s*([\w.]*SEEK_SET|0)\s*\)', 'descriptor moved back to its start by hand', 'use fp.io.rewind'),
	('hand-written-take-front', r'\bremoveRange\s*\(\s*[\w.]+\s*,\s*0\s*,\s*[\w.]*head\s*\)', 'taken queue front compacted by hand', 'use fp.dynarray.takeFrontAmortized'),
	('moved-to-core', r'\bdoir\.engine\.positions\b|\bdoir\.components\.effects\b|\bdoir\.engine\.logs\.(?:Entry|Log|removeOwnerEntries|ownerHash)\b', 'order keys, log entries or effect components reached through the DOIR modules they moved out of', 'use doir.core.positions, doir.core.logs and doir.core.components.effects'),
	('inline-breakpoint', r'\basm\b[^{]*\{[^}]*\bint\s+3\b', 'inline int 3 breakpoint', 'use fp.testing.breakpoint'),
]

PLATFORM = re.compile(r'\bcore\s*\.\s*(?:sys|stdc)\s*\.')

PROTOCOL_HOOKS = {
	'remapEntities', 'finalize', 'moveTo', 'copyTo', 'opCall', 'compute', 'empty', 'front', 'popFront', 'back', 'popBack', 'save',
	'opIndex', 'opSlice', 'opDollar', 'opEquals', 'opCmp', 'opAssign', 'opApply', 'opUnary', 'opBinary', 'opCast', 'toHash',
	'contentHash', 'equal', 'serialize', 'deserialize', 'keyEqual', 'keyHash', 'valueEqual', 'cycleFallback', 'describeKey', 'main', 'keyOf', 'hash',
}

CONTROL = {
	'if', 'else', 'for', 'foreach', 'foreach_reverse', 'while', 'do', 'switch', 'case', 'default', 'with', 'try', 'catch', 'finally',
	'synchronized', 'scope', 'version', 'debug', 'unittest', 'struct', 'union', 'class', 'interface', 'enum', 'template', 'mixin',
	'in', 'out', 'body', 'do', 'static', 'return', 'assert', 'import', 'module', 'alias', 'new', 'delete', 'cast', 'typeof', 'is',
	'__traits', 'invariant', 'this', 'extern', 'pragma', 'align', 'deprecated', 'const', 'immutable', 'inout', 'shared',
}

LEADING_ATTRIBUTE = re.compile(r'^\s*(?:(?:private|public|protected|export|static|override|final|abstract|nothrow|pure|inout|const|immutable|shared|auto|ref|scope|return|__gshared)\b|package(?:\s*\([^)]*\))?|extern\s*\([^)]*\)|pragma\s*\([^)]*\)|deprecated(?:\s*\([^)]*\))?|@\w+(?:\s*\([^)]*\))?)\s*')

FUNCTION_HEADER = re.compile(r'^(?P<prefix>[\w.!*\[\]()\s,]*?)\b(?P<name>[A-Za-z_]\w*)\s*(?:\([^()]*(?:\([^()]*\)[^()]*)*\)\s*)?\((?P<params>.*)\)[\w@\s()]*?(?:\bif\s*\(.*\))?\s*$', re.S)


# --- reading sources -----------------------------------------------------------

def _blank(match):
	return re.sub(r'[^\n]', ' ', match.group(0))


def strip_code(text):
	"""Returns `text` with comments and string and character literals blanked to spaces, keeping every offset and newline."""
	pattern = re.compile(r'//[^\n]*|/\*.*?\*/|/\+.*?\+/|r"[^"]*"|`[^`]*`|q\{.*?\}|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])+\'', re.S)
	return pattern.sub(_blank, text)


def line_of(text, offset):
	"""The 1-based line number of `offset` in `text`."""
	return text.count('\n', 0, offset) + 1


def matching_brace(code, open_at):
	"""The offset of the `}` closing the `{` at `open_at` in stripped `code`, or None if it never closes."""
	depth = 0
	for i in range(open_at, len(code)):
		if code[i] == '{':
			depth += 1
		elif code[i] == '}':
			depth -= 1
			if depth == 0:
				return i
	return None


def test_ranges(code):
	"""The (start, end) offsets of every `unittest` block and `version(unittest)` block in stripped `code`."""
	ranges = []
	for match in re.finditer(r'\bversion\s*\(\s*unittest\s*\)\s*\{|\bunittest\s*\{', code):
		end = matching_brace(code, match.end() - 1)
		if end is not None:
			ranges.append((match.start(), end))
	for match in re.finditer(r'\bversion\s*\(\s*unittest\s*\)\s*:', code):
		ranges.append((match.start(), len(code)))
	return ranges


def inside(ranges, offset):
	"""Whether `offset` falls in any of `ranges`."""
	return any(start <= offset <= end for start, end in ranges)


# --- functions -------------------------------------------------------------------

Function = collections.namedtuple('Function', 'name start body body_start parameters header')


def functions(code):
	"""Yields each function definition in stripped `code` with a braced or `=>` body, as a `Function`."""
	for match in re.finditer(r'\{', code):
		open_at = match.start()
		head_start = max(code.rfind(';', 0, open_at), code.rfind('{', 0, open_at), code.rfind('}', 0, open_at)) + 1
		header = code[head_start:open_at]
		label = re.search(r'^[^()]*:\s*$', header, re.M)
		while label:
			header = header[label.end():]
			label = re.search(r'^[^()]*:\s*$', header, re.M)
		while True:
			stripped = LEADING_ATTRIBUTE.sub('', header, count=1)
			if stripped == header:
				break
			header = stripped
		# A header that closes a parenthesis it did not open is the tail of a `foreach (i; 0 .. f(x))`, not a function.
		if '(' not in header or '=' in header.split('(', 1)[0] or header.count(')') != header.count('('):
			continue
		first_word = re.match(r'\s*(\w+)', header)
		if not first_word or first_word.group(1) in CONTROL:
			continue
		found = FUNCTION_HEADER.match(header.strip())
		if not found or found.group('name') in CONTROL or not found.group('prefix').strip():
			continue
		close_at = matching_brace(code, open_at)
		if close_at is None:
			continue
		name_at = code.rfind(found.group('name'), head_start, open_at - len(header.strip()) + header.strip().find(found.group('name')) + len(found.group('name')))
		yield Function(found.group('name'), name_at, code[open_at + 1:close_at], open_at + 1, found.group('params'), code[head_start:open_at])


def _top_level(expression):
	depth = 0
	out = []
	for character in expression:
		if character in '([':
			depth += 1
		elif character in ')]':
			depth -= 1
		elif depth == 0:
			out.append(character)
	return ''.join(out)


def forwards_only(body):
	"""Whether `body`, a stripped function body, is one statement that only calls a function or reads a field: no check, loop, operator or second statement."""
	statements = [statement.strip() for statement in body.split(';') if statement.strip()]
	if len(statements) != 1 or '{' in body or body.strip()[-1:] != ';':
		return False
	expression = re.sub(r'^return\b', '', statements[0]).strip()
	if not expression or re.search(r'==|!=|<=|>=|&&|\|\||\?|=>|\+|-|/|%|\^|~|<|>|\bnew\b|\bassert\b|\bif\b|\bfor', expression):
		return False
	if re.search(r'(?<![\w)\]])=(?!=)|[\w)\]]\s*=(?!=)', expression):
		return False
	if re.fullmatch(r'[\w.!*&\s]*(?:cast)?[\w.!*&\s]*', _top_level(expression)) is None:
		return False
	# A body that combines the results of two or more calls adds something.
	return len(re.findall(r'(?<!cast)\b(?!cast\b)\w+\s*(?:!\s*\(?[\w.,\s]*\)?\s*)?\(', expression)) <= 2


# --- comments ----------------------------------------------------------------------

ABBREVIATIONS = {'e.g.', 'i.e.', 'cf.', 'vs.', 'al.', 'etc.', 'approx.', 'resp.', 'viz.'}

SENTENCE_END = re.compile(r'[.!?:][*_"\')]*$')

CommentLine = collections.namedtuple('CommentLine', 'line prose own comment')


def comment_lines(text):
	"""Yields a `CommentLine` per line of each comment in `text`: its 1-based line, its text without the comment marker, whether the comment starts its line, and which comment it is part of (`'///'` or `'//'` for a run of line comments, a block's offset)."""
	pattern = re.compile(r'(//[^\n]*)|(/\*.*?\*/|/\+.*?\+/)|r"[^"]*"|`[^`]*`|q\{.*?\}|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])+\'', re.S)
	for match in pattern.finditer(text):
		if not match.group(1) and not match.group(2):
			continue
		first = line_of(text, match.start())
		own = not text[text.rfind('\n', 0, match.start()) + 1:match.start()].strip()
		if match.group(1):
			yield CommentLine(first, re.sub(r'^//+ ?', '', match.group(1)), own, '///' if match.group(1).startswith('///') else '//')
			continue
		for index, line in enumerate(match.group(2)[2:-2].split('\n')):
			yield CommentLine(first + index, re.sub(r'^\s*[*+]+(?=\s|$) ?', '', line) if index else re.sub(r'^[*+]+ ?', '', line), own, match.start())


def sentence_breaks(prose):
	"""The offsets in comment text `prose` where a new sentence starts, skipping code spans, parentheses, ellipses and abbreviations such as `e.g.`; a DDoc macro such as `$(LI …)` is read through."""
	out, open_brackets, i = [], [], 0
	while i < len(prose):
		character = prose[i]
		if character == '`':
			ticks = re.match(r'`+', prose[i:]).group(0)
			end = prose.find(ticks, i + len(ticks))
			i = end + len(ticks) if end >= 0 else i + len(ticks)
			continue
		if character in '([':
			open_brackets.append('macro' if character == '(' and prose[i - 1:i] == '$' else 'bracket')
		elif character in ')]':
			if open_brackets:
				open_brackets.pop()
		elif character in '.!?' and 'bracket' not in open_brackets and not (character == '.' and '.' in (prose[i - 1:i], prose[i + 1:i + 2])):
			start = re.compile(r'[*_"\']*( +)([A-Z`*\[("_\'$])').match(prose, i + 1)
			word = prose[:i + 1].rsplit(' ', 1)[-1].lstrip('(*_`')
			if start and word not in ABBREVIATIONS and not re.fullmatch(r'[A-Z]\.|\d+\.', word):
				out.append(start.start(2))
		i += 1
	return out


def _starts_part(prose):
	stripped = prose.strip()
	return prose[:1] in (' ', '\t') or re.match(r'([-*+]|\d+[.)])\s|\$\(|\)|[A-Z][\w ]*:(\s|$)|Ditto\b|\w+ = ', stripped) is not None


def word_count(prose):
	"""The words in comment text `prose`, a code span counting as one."""
	return len(re.sub(r'`[^`]*`', 'code', prose).split())


def check_comments(path, text, config):
	"""Yields a `CMT-Sentence` finding per comment line holding more than one sentence, a `CMT-Wrap` finding per line whose sentence runs on to the next line of its comment, and a `CMT-Words` finding per plain `//` comment line over the word cap; DDoc `---` examples are code and skipped."""
	example, last, open_sentence = False, None, None
	for line in comment_lines(text):
		if line.comment == '//' and word_count(line.prose) > config['max_comment_words']:
			yield Finding(path, line.line, 'CMT-Words', 'comment line of %d words, over the cap of %d' % (word_count(line.prose), config['max_comment_words']), 'say only the non-obvious point, or move the explanation into the documentation')
		continues = last is not None and line.own and line.line == last.line + 1 and line.comment == last.comment
		last = line
		prose = line.prose.strip()
		example = continues and example
		if prose.startswith('---'):
			example = not example
		if example or prose.startswith('---'):
			open_sentence = None
			continue
		if sentence_breaks(prose):
			yield Finding(path, line.line, 'CMT-Sentence', 'comment line holds more than one sentence', 'put each sentence on its own line')
		if continues and open_sentence is not None and prose and not _starts_part(line.prose):
			yield Finding(path, open_sentence, 'CMT-Wrap', 'sentence hard-wrapped onto the next comment line', 'join the lines, since editors here soft-wrap')
		open_sentence = line.line if line.own and prose and not SENTENCE_END.search(prose) and not re.match(r'(wrapper|bounded):|\)+$|`[^`]*`$', prose) else None


# --- checks ------------------------------------------------------------------------

Finding = collections.namedtuple('Finding', 'path line tag message hint')


def _exempt(config, rule, path):
	return any(fnmatch.fnmatch(path, pattern) for pattern in config['exempt'].get(rule, []))


def check_names(path, code):
	"""Yields one `NAME-Cryptic` finding per cryptic identifier in stripped `code`, at its first use, other than a qualified call into druntime's C bindings."""
	uses = collections.OrderedDict()
	for match in re.finditer(r'(?<![\w.])(?:[A-Za-z_]\w*\s*\.\s*)*([A-Za-z_]\w*)\b', code):
		name = match.group(1)
		if name in CRYPTIC and not re.match(r'core\s*\.', match.group(0)) and not re.search(r'pragma\s*\(\s*$', code[max(0, match.start() - 16):match.start()]):
			first, count = uses.get(name, (match.start(1), 0))
			uses[name] = (first, count + 1)
	for name, (first, count) in uses.items():
		yield Finding(path, line_of(code, first), 'NAME-Cryptic', '`%s` is cryptic (%d uses in this file)' % (name, count), 'name it %s' % CRYPTIC[name])


def _marked(lines, line, name, marker):
	above = line - 2
	while above >= 0 and (lines[above].strip().startswith(('//', '/*', '*')) or lines[above].strip().startswith('pragma(') or re.match(r'\s*template\s+%s\b' % re.escape(name), lines[above])):
		if lines[above].strip().startswith(marker):
			return True
		above -= 1
	return False


def check_wrappers(path, text, code):
	"""Yields a `WRAP-OneLine` finding for each function outside the tests whose whole body only forwards, unless it is a protocol hook or marked `// wrapper:`."""
	tests = test_ranges(code)
	lines = text.split('\n')
	for function in functions(code):
		if function.name in PROTOCOL_HOOKS or inside(tests, function.start) or not forwards_only(function.body):
			continue
		# Another overload of the same operation, or the constructor of a template struct D cannot infer, is API, not a wrapper.
		target = re.search(r'(?:return\s+)?\*?\s*(?:cast\s*\([^)]*\)\s*)?\.?([A-Za-z_]\w*)\s*(?:!\s*(?:\w+|\([^()]*\)))?\s*\(', function.body)
		if target and (target.group(1) == function.name or target.group(1).startswith(function.name[:1].upper() + function.name[1:])):
			continue
		line = line_of(code, function.start)
		if _marked(lines, line, function.name, '// wrapper:'):
			continue
		yield Finding(path, line, 'WRAP-OneLine', '`%s` only forwards to another call or field' % function.name, 'inline it, or rename what it wraps so the direct call reads as well; mark one a protocol requires with `// wrapper: <reason>`')


def check_size(path, code, config):
	"""Yields an `FN-size` finding for each function outside the tests whose body has more lines than `config['max_function_lines']`."""
	if any(fnmatch.fnmatch(path, pattern) for pattern in config['any_size']):
		return
	tests = test_ranges(code)
	for function in functions(code):
		size = max(0, function.body.count('\n') - 1)
		if size > config['max_function_lines'] and not inside(tests, function.start):
			yield Finding(path, line_of(code, function.start), 'FN-size', '`%s` is %d lines long, over the limit of %d' % (function.name, size, config['max_function_lines']), 'let it decide the cases and move each straight-line part into a helper defined above it')


def _arguments(code, open_at):
	depth = 0
	for i in range(open_at, len(code)):
		if code[i] in '([{':
			depth += 1
		elif code[i] in ')]}':
			depth -= 1
			if depth == 0:
				return code[open_at + 1:i]
	return ''


def _split(items):
	depth = 0
	parts = ['']
	for character in items:
		if character in '([{':
			depth += 1
		elif character in ')]}':
			depth -= 1
		if character == ',' and depth == 0:
			parts.append('')
		else:
			parts[-1] += character
	return [part for part in parts if part.strip()]


def _takes(function, given):
	parameters = _split(function.parameters)
	return '...' in function.parameters or sum(1 for parameter in parameters if '=' not in _top_level(parameter)) <= given <= len(parameters)


def _calls_itself(function, overloads):
	for call in re.finditer(r'(?<![.\w])%s\s*(?:!\s*(?:\w+|\([^()]*\)))?\s*\(' % re.escape(function.name), function.body):
		given = len(_split(_arguments(function.body, call.end() - 1)))
		# A call another overload could take is read as a call to that overload.
		if _takes(function, given) and not any(_takes(other, given) for other in overloads if other.start != function.start):
			return True
	return False


def check_recursion(path, text, code):
	"""Yields a `REC-Bound` finding for each function outside the tests that calls itself, by an unqualified call that its parameters fit and no other overload's do, unless marked `// bounded:`."""
	tests = test_ranges(code)
	lines = text.split('\n')
	found = list(functions(code))
	for function in found:
		if inside(tests, function.start) or not _calls_itself(function, [other for other in found if other.name == function.name]):
			continue
		line = line_of(code, function.start)
		if not _marked(lines, line, function.name, '// bounded:'):
			yield Finding(path, line, 'REC-Bound', '`%s` calls itself with no stated bound' % function.name, 'use a worklist, or say what bounds the depth with `// bounded: <the bound>` above its documentation comment')


def report(paths, root):
	"""Prints, per source in `paths` under `root`, the asserts and functions outside its tests, then the totals."""
	asserts_in_all = functions_in_all = 0
	for path in paths:
		with open(os.path.join(root, path), encoding='utf-8') as source:
			code = strip_code(source.read())
		tests = test_ranges(code)
		bodies = [function.body for function in functions(code) if not inside(tests, function.start)]
		asserts = sum(len(re.findall(r'\bassert\s*\(', body)) for body in bodies)
		asserts_in_all += asserts
		functions_in_all += len(bodies)
		print('%s: %d asserts in %d functions (%.2f each)' % (path, asserts, len(bodies), asserts / max(len(bodies), 1)))
	print('total: %d asserts in %d functions (%.2f each)' % (asserts_in_all, functions_in_all, asserts_in_all / max(functions_in_all, 1)))


def check_layers(path, code, config):
	"""Yields `LAYER-Platform` and `LAYER-Pushed` findings in stripped `code`."""
	tests = test_ranges(code)
	if not any(fnmatch.fnmatch(path, pattern) for pattern in config['platform']):
		for match in PLATFORM.finditer(code):
			if inside(tests, match.start()):
				continue  # a test may provoke the OS directly, as with a signal
			yield Finding(path, line_of(code, match.start()), 'LAYER-Platform', 'OS API or C runtime used above the platform libraries', 'reach it through libfp, bc-threads, bc-fetch or mizu.ffi (as fp.lifecycle.copy and fill, fp.string.sliceTerminated, fp.string.numbers.parseFloat, fp.io.print and abort), adding the call there if it is missing')
	for rule, pattern, message, hint in PUSHED:
		if _exempt(config, rule, path):
			continue
		for match in re.finditer(pattern, code):
			yield Finding(path, line_of(code, match.start()), 'LAYER-Pushed', message, hint)
	for pattern, hint in config.get('forbidden_imports', []):
		for match in re.finditer(r'\bimport\s+' + pattern, code):
			yield Finding(path, line_of(code, match.start()), 'LAYER-Import', 'import of a module this package may not depend on', hint)


def check_remap(path, code, config):
	"""Yields an `E-Remap` finding for each hand-written `remap[` lookup, unless this repository is libECRS."""
	if config['remap_allowed']:
		return
	for match in re.finditer(r'\bremap\s*\[', code):
		yield Finding(path, line_of(code, match.start()), 'E-Remap', 'hand-written entity remap', 'mix in ecrs.relation.Relates or RelatesEach and call its remapEntities')


def check_ecrs_writes(path, code, config):
	"""Yields an `ECRS-Write` finding for each write through a component reached by a read accessor (`findComponent`, `getComponent`)."""
	if not config['check_ecrs_writes']:
		return
	reader = r'\b(?:findComponent|getComponent)\s*!'
	hint = 'use ecrs.context.getForWriting, findForWriting or setComponent, which count the change and journal it'
	for match in re.finditer(reader + r'[^;\n]*?\)\s*(?:\.\s*\w+\s*)*(?:=(?!=)|\+\+|--|[+\-*/~|&]=)', code):
		yield Finding(path, line_of(code, match.start()), 'ECRS-Write', 'write through a read accessor', hint)
	for function in functions(code):
		names = set(re.findall(r'\b(?:auto|const|ref)?\s*(\w+)\s*=\s*&?\s*(?:ecrs\s*\.\s*context\s*\.\s*)?(?:findComponent|getComponent)\s*!', function.body))
		names |= set(re.findall(r'\bif\s*\(\s*auto\s+(\w+)\s*=\s*(?:ecrs\s*\.\s*context\s*\.\s*)?(?:findComponent|getComponent)\s*!', function.body))
		for name in names:
			for write in re.finditer(r'(?:\b%s\s*(?:\.\s*\w+\s*|\[[^\]]*\]\s*)+|\*\s*%s\s*)(?:=(?!=)|\+\+|--|[+\-*/~|&]=)' % (name, name), function.body):
				yield Finding(path, line_of(code, function.body_start + write.start()), 'ECRS-Write', 'write through `%s`, from a read accessor' % name, hint)


def check_imports(path, code):
	"""Yields an `IMP-SelectiveAlias` finding for each selective import that renames a symbol (`import mod : alias = symbol;`)."""
	for match in re.finditer(r'\bimport\s+[^;]*?:([^;]*);', code):
		if '=' in match.group(1):
			yield Finding(path, line_of(code, match.start()), 'IMP-SelectiveAlias', 'symbol aliased inside a selective import', 'import the symbol under its real name without `=`')


# --- contracts, declarations and members -------------------------------------------

MEMBER_FUNCTIONS = PROTOCOL_HOOKS | {
	'opBinaryRight', 'opIndexAssign', 'opOpAssign', 'opIndexOpAssign', 'opSliceAssign',
	'children', 'parent', 'left', 'right', 'height', 'weight', 'retain', 'release', 'makeLeaf', 'makeBinaryNode', 'appendChild', 'removeNode',
	'lockForReading', 'unlockForReading', 'lockForWriting', 'unlockForWriting',
}

D_KEYWORDS = CONTROL | {
	'function', 'delegate', 'ref', 'lazy', 'null', 'true', 'false', 'string', 'super', 'typeid', 'goto', 'throw', 'break', 'continue',
	'pure', 'nothrow', 'override', 'final', 'abstract', 'private', 'protected', 'public', 'package', 'export', 'auto', 'int', 'uint',
	'long', 'ulong', 'short', 'ushort', 'byte', 'ubyte', 'char', 'wchar', 'dchar', 'bool', 'float', 'double', 'real', 'void', 'init', 'sizeof',
}

# Abbreviations spelled out under STYLE.md's naming rule, beyond `CRYPTIC`; one-letter names other than loop indices count too.
SHORT_NAMES = {
	'num', 'src', 'dst', 'dest', 'val', 'arr', 'err', 'res', 'ret', 'cur', 'prev', 'nxt', 'elem', 'addr', 'attr', 'cfg', 'lhs', 'rhs',
	'func', 'cb', 'obj', 'iter', 'req', 'resp', 'arg', 'args', 'param', 'params', 'op', 'rng', 'prog', 'seq', 'pred', 'lo', 'hi', 'mid',
	'tbl', 'hdr', 'env', 'pc', 'sp', 'iface', 'impl', 'sz', 'ln', 'fmt', 'sep', 'desc',
}

LOOP_INDICES = {'i', 'j', 'k'}

# A type (a name, a template instance, `const(T)`, with any `*` or `[]` attached) followed by the name it declares.
DECLARATION = re.compile(r'(?<![\w.!@])((?:[A-Za-z_][\w.]*(?:!\s*(?:\w+|\([^()]*\)))?|\b(?:const|immutable|inout|shared)\s*\([^()]*\))(?:\*|\[[^\]]*\])*)\s+([A-Za-z_]\w*)\s*(?==(?!=)|;|,|\)|\(|\.\.\.)')

NOT_TYPES = (CONTROL | {'goto', 'throw', 'else', 'return', 'case', 'in', 'out', 'is', 'new', 'delete', 'cast', 'alias', 'lazy'}) - {'const', 'immutable', 'inout', 'shared', 'static', 'enum', 'scope'}


def _top_level_comma(arguments):
	depth = 0
	for index, character in enumerate(arguments):
		if character in '([{':
			depth += 1
		elif character in ')]}':
			depth -= 1
		elif character == ',' and depth == 0:
			return index
	return -1


def _compound(condition):
	top = _top_level(condition)
	return '&&' in top and '||' not in top


def example_code(text):
	"""`text` with everything but the code of its DDoc `---` examples blanked, keeping every line number."""
	lines = [''] * (text.count('\n') + 1)
	example, last = False, None
	for line in comment_lines(text):
		continues = last is not None and line.own and line.line == last.line + 1 and line.comment == last.comment
		last = line
		example = continues and example
		if line.prose.strip().startswith('---'):
			example = not example
		elif example:
			lines[line.line - 1] = line.prose
	return '\n'.join(lines)


def check_asserts(path, text, code):
	"""Yields `ASSERT-Message`, `ASSERT-Prefix` and `ASSERT-Compound` findings for the asserts in stripped `code`, and `ASSERT-Compound` for those in its DDoc examples."""
	for match in re.finditer(r'(?<![\w.])(?:static\s+)?assert\s*\(', code):
		open_at = match.end() - 1
		arguments = _arguments(code, open_at)
		comma = _top_level_comma(arguments)
		line = line_of(code, match.start())
		if comma < 0:
			yield Finding(path, line, 'ASSERT-Message', 'assert without a message', 'say in a few words what should hold')
		elif re.match(r'"[\w.]+\s*:\s', text[open_at + comma + 2:open_at + 1 + len(arguments)].strip()):
			yield Finding(path, line, 'ASSERT-Prefix', 'assert message starts with a `name:` prefix', 'drop the prefix; the failure already names the file and line')
		if _compound(arguments if comma < 0 else arguments[:comma]):
			yield Finding(path, line, 'ASSERT-Compound', 'assert checks more than one condition', 'put each condition in its own assert')
	examples = strip_code(example_code(text))
	for match in re.finditer(r'(?<![\w.])(?:static\s+)?assert\s*\(', examples):
		arguments = _arguments(examples, match.end() - 1)
		comma = _top_level_comma(arguments)
		if _compound(arguments if comma < 0 else arguments[:comma]):
			yield Finding(path, line_of(examples, match.start()), 'ASSERT-Compound', 'example assert checks more than one condition', 'put each condition in its own assert')


def external_lines(code):
	"""The 1-based lines of stripped `code` that declare C names: an `extern(C)` declaration, block or label, less the D-written function bodies inside it (their names, which C callers dictate, stay exempt)."""
	lines = set()
	for match in re.finditer(r'\bextern\s*\(\s*(?:C|C\+\+|Windows|System)\s*\)', code):
		after = re.match(r'[^;{}:]*([;{:])', code[match.end():])
		if not after:
			continue
		end_at = match.end() + after.end()
		if after.group(1) == '{':
			close_at = matching_brace(code, end_at - 1)
			end_at = close_at if close_at is not None else len(code)
		elif after.group(1) == ':':
			end_at = len(code)
		lines.update(range(line_of(code, match.start()), line_of(code, end_at) + 1))
	for function in functions(code):
		lines.difference_update(range(line_of(code, function.body_start) + 1, line_of(code, function.body_start + len(function.body)) + 1))
	return lines


def declarations(code):
	"""Yields `(name, offset)` for each variable, parameter, field, function and `foreach` variable declared in stripped `code`, outside C declarations."""
	external = external_lines(code)
	for match in DECLARATION.finditer(code):
		kind = re.match(r'\w+', match.group(1))
		if (kind and kind.group(0) in NOT_TYPES) or match.group(2) in D_KEYWORDS or line_of(code, match.start(2)) in external:
			continue
		yield match.group(2), match.start(2)
	for match in re.finditer(r'\bforeach(?:_reverse)?\s*\(([^;()]*(?:\([^()]*\)[^;()]*)*);', code):
		at = match.start(1)
		for variable in match.group(1).split(','):
			words = re.findall(r'[A-Za-z_]\w*', variable)
			if words:
				yield words[-1], at + variable.rfind(words[-1])
			at += len(variable) + 1


def check_declared_names(path, code, config):
	"""Yields one `NAME-Case` finding per declared name that is not camelCase, and one `NAME-Short` finding per short or abbreviated declared name, at its first declaration."""
	allowed = set(config.get('allowed_names', []))
	first = collections.OrderedDict()
	for name, offset in declarations(code):
		first.setdefault(name, [offset, 0])[1] += 1
	for name, (offset, count) in first.items():
		if name in allowed or name == '_':
			continue
		base = name[:-1] if name.endswith('_') and name[:-1] in D_KEYWORDS else name
		if not re.fullmatch(r'[A-Za-z][A-Za-z0-9]*', base):
			yield Finding(path, line_of(code, offset), 'NAME-Case', '`%s` is not camelCase' % name, 'use camelCase, with a trailing underscore only when the plain name is a keyword')
		elif name in SHORT_NAMES or (len(name) == 1 and name.islower() and name not in LOOP_INDICES):
			yield Finding(path, line_of(code, offset), 'NAME-Short', '`%s` is short or abbreviated (%d declarations in this file)' % (name, count), 'spell out what it holds')


def check_parameters(path, code):
	"""Yields a `PARAM-Out` finding for each function taking an `out` parameter, and a `PARAM-Bool` finding for each non-private D function taking a `bool` one, tests aside."""
	tests = test_ranges(code)
	for function in functions(code):
		if inside(tests, function.start):
			continue
		parameters = _split(function.parameters)
		if any(re.match(r'\s*(?:(?:ref|scope|return|const)\s+)*out\s', parameter + ' ') for parameter in parameters):
			yield Finding(path, line_of(code, function.start), 'PARAM-Out', '`%s` returns a result through an `out` parameter' % function.name, 'return a std.typecons.Nullable or a small result struct')
		private = re.search(r'\bprivate\b|\bextern\s*\(', function.header)
		if not private and any(re.match(r'\s*(?:(?:const|immutable|in|scope)\s+)*bool\s+\w+', parameter) for parameter in parameters):
			yield Finding(path, line_of(code, function.start), 'PARAM-Bool', '`%s` takes a `bool` flag' % function.name, 'take a small named enum so the call site reads without looking up the callee')


def check_members(path, code, config):
	"""Yields a `MEMBER-Function` finding for each struct or union member function, tests aside, that is not an operator, `@property`, hook STYLE.md allows, or name `config['allowed_names']` keeps."""
	allowed = set(config.get('allowed_names', []))
	tests = test_ranges(code)
	aggregates = []
	for match in re.finditer(r'\b(?:struct|union|mixin\s+template)\s+\w+[^;{}]*\{', code):
		close_at = matching_brace(code, match.end() - 1)
		if close_at is not None:
			aggregates.append((match.end(), close_at))
	found = list(functions(code))
	for function in found:
		enclosing = [aggregate for aggregate in aggregates if aggregate[0] <= function.start <= aggregate[1]]
		if not enclosing or inside(tests, function.start):
			continue
		innermost = max(enclosing)
		nested = any(innermost[0] < other.body_start <= function.start <= other.body_start + len(other.body) for other in found)
		if nested or function.name in MEMBER_FUNCTIONS or function.name in allowed or re.match(r'op[A-Z]', function.name) or '@property' in function.header:
			continue
		yield Finding(path, line_of(code, function.start), 'MEMBER-Function', '`%s` is a member function' % function.name, 'make it a free function taking the struct by `ref`; members are only operators, `@property` accessors and protocol hooks')


def check_compression(path, code):
	"""Yields `TEST-Annotation` for a unittest not marked `@safe` or `@system`, `TERN-Compound` for a ternary whose condition joins clauses, and `IF-Packed` for an `if`, loop or `case` packed onto one line with another statement."""
	for match in re.finditer(r'(?<![\w(])unittest\s*\{', code):
		header = code[max(code.rfind(';', 0, match.start()), code.rfind('{', 0, match.start()), code.rfind('}', 0, match.start())) + 1:match.start()]
		if not re.search(r'@(?:safe|system)\b', header):
			yield Finding(path, line_of(code, match.start()), 'TEST-Annotation', 'unittest not annotated `@safe` or `@system`', 'mark it `@safe`, or `@system` if it needs to be')
	for match in re.finditer(r'\?', code):
		at = match.start() - 1
		depth = 0
		while at >= 0:
			character = code[at]
			if character in ')]':
				depth += 1
			elif character in '([':
				if depth == 0:
					break
				depth -= 1
			elif depth == 0 and (character in ';{},?:' or (character == '=' and code[at - 1] not in '=!<>' and code[at + 1] != '=')):
				break
			at -= 1
		condition = _top_level(code[at + 1:match.start()])
		if '&&' in condition or '||' in condition:
			yield Finding(path, line_of(code, match.start()), 'TERN-Compound', 'ternary on a compound condition', 'name the condition in an `immutable` first, or use an if/else')
	for match in re.finditer(r'\b(if|foreach|foreach_reverse|while|for)\s*\(', code):
		after = code[match.end() - 1 + len(_arguments(code, match.end() - 1)) + 2:]
		inner = re.match(r'[ \t]*(if|foreach|foreach_reverse|while|for)\s*\(', after)
		if inner:
			yield Finding(path, line_of(code, match.start()), 'IF-Packed', '`%s` nested in `%s` on one line' % (inner.group(1), match.group(1)), 'put the inner `%s` on its own line, in braces' % inner.group(1))
	for match in re.finditer(r'\belse[ \t]+(foreach|foreach_reverse|while|for)\s*\(', code):
		yield Finding(path, line_of(code, match.start()), 'IF-Packed', '`%s` packed onto one line with `else`' % match.group(1), 'put the loop on its own line, in braces')
	for match in re.finditer(r'(?m)^[ \t]*case [^:\n]+:[ \t]*\S[^\n]*;[ \t]*(?:break|continue|return[^;\n]*);[ \t]*$', code):
		yield Finding(path, line_of(code, match.start()), 'IF-Packed', '`case` arm packed onto one line with its `break` or `return`', 'put each statement on its own line')


# --- Python --------------------------------------------------------------------------

def _python_names(tree):
	for node in ast.walk(tree):
		if isinstance(node, ast.arg):
			yield node.arg, node.lineno
		elif isinstance(node, ast.Name) and isinstance(node.ctx, ast.Store):
			yield node.id, node.lineno
		elif isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
			yield node.name, node.lineno


def _python_documentation(path, tree):
	documentation = ast.get_docstring(tree)
	if not documentation:
		yield Finding(path, 1, 'PY-Doc', 'module without a docstring', 'say what the module does')
	elif any(isinstance(node, ast.If) and 'name' in ast.dump(node.test) for node in tree.body) and 'usage' not in documentation.lower():
		yield Finding(path, 1, 'PY-Doc', 'tool docstring without a usage line', 'add a `Usage:` line')
	scopes = [tree] + [node for node in tree.body if isinstance(node, ast.ClassDef)]
	for scope in scopes:
		for node in scope.body:
			if isinstance(node, (ast.FunctionDef, ast.ClassDef)) and not node.name.startswith('_') and not ast.get_docstring(node):
				yield Finding(path, node.lineno, 'PY-Doc', '`%s` has no docstring' % node.name, 'say what it does and returns')


def _python_order(path, tree):
	defined = {node.name: node.lineno for node in tree.body if isinstance(node, (ast.FunctionDef, ast.ClassDef))}
	functions = [node for node in tree.body if isinstance(node, ast.FunctionDef)]
	runs = any(isinstance(node, ast.If) and '__main__' in ast.dump(node.test) for node in tree.body)
	if runs and functions and functions[-1].name != 'main':
		yield Finding(path, functions[-1].lineno, 'PY-Order', 'script ends with `%s`, not `main`' % functions[-1].name, 'order it bottom-up, ending with `main`')
	for node in tree.body:
		if not isinstance(node, (ast.FunctionDef, ast.ClassDef)):
			continue
		used = {inner.id for inner in ast.walk(node) if isinstance(inner, ast.Name) and defined.get(inner.id, 0) > node.lineno}
		for name in sorted(used):
			yield Finding(path, node.lineno, 'PY-Order', '`%s` uses `%s`, defined below it' % (node.name, name), 'move `%s` above its first user' % name)


def lint_python(path, root, config):
	"""All findings for the Python source at `path`, relative to repository `root`."""
	with open(os.path.join(root, path), encoding='utf-8') as source:
		tree = ast.parse(source.read())
	findings = list(_python_documentation(path, tree))
	findings.extend(_python_order(path, tree))
	for node in ast.walk(tree):
		if isinstance(node, ast.ImportFrom) and node.module != '__future__':
			findings.append(Finding(path, node.lineno, 'PY-Import', 'names imported from a module', 'import the module and call qualified'))
		elif isinstance(node, ast.Import) and any(alias.asname for alias in node.names):
			findings.append(Finding(path, node.lineno, 'PY-Import', 'module imported under another name', 'import it under its own name'))
	constants = {target.id for node in tree.body if isinstance(node, ast.Assign) for target in node.targets if isinstance(target, ast.Name)}
	classes = {node.name for node in ast.walk(tree) if isinstance(node, ast.ClassDef)}
	allowed = set(config.get('allowed_names', []))
	seen = set()
	for name, line in _python_names(tree):
		# Dunder methods such as `__init__` are names Python dictates.
		if name in seen or name in allowed or name in classes or re.fullmatch(r'__\w+__', name):
			continue
		seen.add(name)
		if not re.fullmatch(r'_?[a-z][a-z0-9_]*|_', name) and not (name in constants and re.fullmatch(r'[A-Z][A-Z0-9_]*|[A-Z][A-Za-z0-9]*', name)) and not re.fullmatch(r'do_[A-Z]+', name):
			findings.append(Finding(path, line, 'NAME-Case', '`%s` is not snake_case' % name, 'use snake_case, with PascalCase classes'))
		elif name in SHORT_NAMES or (len(name) == 1 and name not in LOOP_INDICES | {'_'}):
			findings.append(Finding(path, line, 'NAME-Short', '`%s` is short or abbreviated' % name, 'spell out what it holds'))
	return findings


def check_imports_bare(path, code):
	"""Yields an `IMP-Bare` finding for each import that is neither `static`, selective, renamed nor a `public` re-export."""
	for match in re.finditer(r'(?<![\w.])import\s+([\w.\s,]+);', code):
		before = code[:match.start()].rstrip()
		if before.endswith(('static', 'public')):
			continue
		yield Finding(path, line_of(code, match.start()), 'IMP-Bare', 'bare `import %s;`' % match.group(1).strip(), 'use `static import` and qualify, or import the UFCS functions selectively')


def check_indentation(path, text, code):
	"""Yields an `INDENT-Spaces` finding for each line indented with spaces whose first character is code, not part of a comment or string."""
	for number, (line, stripped) in enumerate(zip(text.split('\n'), code.split('\n')), 1):
		first = len(line) - len(line.lstrip())
		if line.startswith(' ') and first < len(stripped) and not stripped[first].isspace():
			yield Finding(path, number, 'INDENT-Spaces', 'line indented with spaces', 'indent with tabs')


def _test_code(code):
	"""`code` with every test block and `version(unittest)` declaration blanked, newlines kept."""
	blanked = list(code)
	ranges = list(test_ranges(code))
	for match in re.finditer(r'\bversion\s*\(\s*unittest\s*\)\s*(?![{:\s])', code):
		semicolon = code.find(';', match.end())
		brace = code.find('{', match.end())
		if brace != -1 and (semicolon == -1 or brace < semicolon):
			end = matching_brace(code, brace)
			ranges.append((match.start(), end if end is not None else len(code)))
		elif semicolon != -1:
			ranges.append((match.start(), semicolon))
	for start, end in ranges:
		for at in range(start, min(end + 1, len(code))):
			if blanked[at] != '\n':
				blanked[at] = ' '
	return ''.join(blanked)


def check_test_order(path, code):
	"""Yields an `ORDER-Tests` finding for a library module's first declaration after its first `unittest`; files outside `source/` are test or example programs."""
	if not path.replace(os.sep, '/').startswith('source/'):
		return
	first = re.search(r'(?<![\w(])unittest\s*\{', code)
	if not first:
		return
	after = _test_code(code)[first.start():]
	after = re.sub(r'\b(?:static\s+if|version|debug)\s*\((?:[^()]|\([^()]*\))*\)|@(?:safe|system|trusted)\b|\belse\b|[{}]', ' ', after)
	leftover = re.search(r'\S', after)
	if leftover:
		yield Finding(path, line_of(code, first.start() + leftover.start()), 'ORDER-Tests', 'declaration after the first unittest', 'move it above the tests, into its section; only unittests come last')


def check_private_members(path, code):
	"""Yields a `MEMBER-Private` finding for each `private` member of a struct, union or mixin template, function bodies aside."""
	bodies = [(function.body_start, function.body_start + len(function.body)) for function in functions(code)]
	for match in re.finditer(r'\b(?:struct|union|mixin\s+template)\s+\w+[^;{}]*\{', code):
		close_at = matching_brace(code, match.end() - 1)
		if close_at is None:
			continue
		for private in re.finditer(r'\bprivate\b', code[match.end():close_at]):
			at = match.end() + private.start()
			if not inside(bodies, at):
				yield Finding(path, line_of(code, at), 'MEMBER-Private', '`private` struct member', 'drop `private`; member access control does not exist at the C or DOIR level')


def check_validate_name(path, code):
	"""Yields a `NAME-Validate` finding for each function named `validate`."""
	for function in functions(code):
		if function.name == 'validate':
			yield Finding(path, line_of(code, function.start), 'NAME-Validate', 'invariant checker named `validate`', 'name it `validateInvariants`')


def check_comment_blocks(path, text, config):
	"""Yields a `CMT-Block` finding for each run of own-line `//` comment lines over `config['max_comment_words']` words in all."""
	run, words, first = None, 0, None
	for line in list(comment_lines(text)) + [None]:
		marker = line is not None and re.match(r'\s*(?:wrapper|bounded):', line.prose)
		joins = line is not None and line.comment == '//' and line.own and not marker and run is not None and line.line == run + 1
		if not joins:
			if run is not None and words > config['max_comment_words']:
				yield Finding(path, first, 'CMT-Block', 'comment of %d words, over the cap of %d' % (words, config['max_comment_words']), 'say only the non-obvious point, or move the explanation into the documentation')
			run, words, first = None, 0, None
			if line is not None and line.comment == '//' and line.own and not marker:
				run, words, first = line.line, word_count(line.prose), line.line
			continue
		run, words = line.line, words + word_count(line.prose)


def markdown_code(text):
	"""Markdown `text` with only the lines of its `d` code blocks kept, everything else blanked."""
	kept = []
	inside_block = False
	for line in text.split('\n'):
		if line.startswith('```'):
			inside_block = not inside_block and line.strip() == '```d'
			kept.append('')
		else:
			kept.append(line if inside_block else '')
	return '\n'.join(kept)


def lint_markdown(path, root, config):
	"""Naming findings for the `d` code blocks of the Markdown file at `path`, relative to repository `root`."""
	with open(os.path.join(root, path), encoding='utf-8') as source:
		code = strip_code(markdown_code(source.read()))
	return list(check_declared_names(path, code, config))


def lint(path, root, config):
	"""All findings for the D source at `path`, relative to repository `root`."""
	with open(os.path.join(root, path), encoding='utf-8') as source:
		text = source.read()
	code = strip_code(text)
	findings = []
	findings.extend(check_names(path, code))
	findings.extend(check_wrappers(path, text, code))
	findings.extend(check_size(path, code, config))
	findings.extend(check_recursion(path, text, code))
	findings.extend(check_layers(path, code, config))
	findings.extend(check_remap(path, code, config))
	findings.extend(check_ecrs_writes(path, code, config))
	findings.extend(check_imports(path, code))
	findings.extend(check_comments(path, text, config))
	findings.extend(check_asserts(path, text, code))
	findings.extend(check_declared_names(path, code, config))
	findings.extend(check_parameters(path, code))
	findings.extend(check_members(path, code, config))
	findings.extend(check_compression(path, code))
	findings.extend(check_imports_bare(path, code))
	findings.extend(check_indentation(path, text, code))
	findings.extend(check_test_order(path, code))
	findings.extend(check_private_members(path, code))
	findings.extend(check_validate_name(path, code))
	findings.extend(check_comment_blocks(path, text, config))
	findings.extend(check_declared_names(path, strip_code(example_code(text)), config))
	return findings


# --- review (report-only) ------------------------------------------------------------

PLACEHOLDER = re.compile(r'\bexpected\b|condition holds|behaved|invariants hold|as intended|works|is correct|succeeded as')

CHANGELOG = re.compile(r'\b(?:TODO|FIXME|XXX|HACK)\b|\b(?:previously (?:was|were|did|had|used)|used to (?:be|have|include|call|live|take)|was renamed|changed (?:to|from)|no longer)\b', re.I)

# Calls that report failure through their result, whose result a statement must not drop.
FALLIBLE = re.compile(r'(?:pushBack|pushFront|insert|reserve|growToSize|clone\w*|copyInto|writeAll|writeFile|rehash|create|append\w*|concatenate|format\w*|allocate\w*|openFile|readFile|removeFile|splice|shrinkToFit|grow)')

CONTRACT = re.compile(r'\s*(?:foreach\s*\([^;)]*;[^)]*\)\s*)?(?:static\s+)?assert\s*\(|\s*validateInvariants\s*\(|\s*version\s*\(\s*assert\s*\)\s*assert')

COMMON_SHORT_WORDS = {'i', 'in', 'is', 'to', 'ok', 'on', 'of', 'or', 'if', 'id', 'do', 'bc', 'fp', 'js'}


def _statements(numbered_lines):
	"""Top-level statements of a function body as `[line, text]`, with continuation lines, and the body of a brace-less loop, folded into the line that opens them."""
	result = []
	depth = 0
	folding = False
	for number, line in numbered_lines:
		if depth == 0 and not folding:
			result.append([number, line])
		else:
			result[-1][1] += '\n' + line
		depth += sum(line.count(opening) - line.count(closing) for opening, closing in ('()', '{}', '[]'))
		depth = max(depth, 0)
		folding = depth == 0 and re.match(r'\s*(?:foreach|foreach_reverse|for)\s*\(.*\)\s*$', line) is not None
	return result


def _contract(part):
	"""Whether statement `part` is an assert, a `validateInvariants` check, or a loop over one; an unreachable `assert(0)` is none."""
	loop = re.match(r'\s*(?:foreach|foreach_reverse|for)\s*\(.*\)\s*\n', part)
	body = part[loop.end():] if loop else part
	return CONTRACT.match(body) is not None and not re.match(r'\s*assert\s*\(\s*(?:0|false)\s*[,)]', body)


def _comment(part):
	return part.strip().startswith(('//', '/*', '*'))


def _review_rhythm(path, text, code, function):
	raw = text.split('\n')
	first = line_of(code, function.body_start)
	last = line_of(code, function.body_start + len(function.body))
	parts = _statements([(number, raw[number - 1]) for number in range(first + 1, last)])
	index = 0
	while index < len(parts) and (_contract(parts[index][1]) or _comment(parts[index][1])):
		index += 1
	contracts = any(_contract(part[1]) for part in parts[:index])
	if contracts and index < len(parts) and parts[index][1].strip() and not parts[index][1].strip().startswith(('return', '}')):
		yield Finding(path, parts[index][0], 'REVIEW-Rhythm', '`%s` has no blank line after its preconditions' % function.name, 'separate the preconditions from the body')
	end = len(parts)
	while end > 0 and not parts[end - 1][1].strip():
		end -= 1
	if end > 0 and parts[end - 1][1].strip().startswith('return'):
		end -= 1
	start = end
	while start > 0 and (_contract(parts[start - 1][1]) or _comment(parts[start - 1][1])):
		start -= 1
	contracts = any(_contract(part[1]) for part in parts[start:end])
	if contracts and index < start < end and parts[start - 1][1].strip():
		yield Finding(path, parts[start][0], 'REVIEW-Rhythm', '`%s` has no blank line before its postconditions' % function.name, 'separate the postconditions from the body')


def _review_asserts(path, text, code):
	raw = text.split('\n')
	for match in re.finditer(r'(?<![\w.])assert\s*\(', code):
		open_at = match.end() - 1
		arguments = _arguments(code, open_at)
		comma = _top_level_comma(arguments)
		line = line_of(code, match.start())
		if comma >= 0 and PLACEHOLDER.search(text[open_at + comma + 2:open_at + 1 + len(arguments)]):
			yield Finding(path, line, 'REVIEW-Placeholder', 'assert message says only that something is as expected', 'say what should hold')
		assignment = re.match(r'\s*(?:auto |const |immutable |\w+ )?([\w.]+) = (.+);\s*$', raw[line - 2]) if line > 1 else None
		if assignment and re.match(r'\s*assert\(\s*' + re.escape(assignment.group(1)) + r'\s*==\s*' + re.escape(assignment.group(2)) + r'\s*[,)]', raw[line - 1]):
			yield Finding(path, line, 'REVIEW-Tautology', 'assert restates the assignment before it', 'assert a real contract, or drop it')


def _review_comments(path, text, code):
	for line in comment_lines(text):
		if CHANGELOG.search(line.prose):
			yield Finding(path, line.line, 'REVIEW-Changelog', 'comment reads as a to-do or change log', 'say what is true now, or track the work elsewhere')
		if line.comment == '//' and re.search(r'(?:;|\)\s*\{)\s*$', line.prose) and not re.match(r'\s*(?:wrapper|bounded):', line.prose):
			yield Finding(path, line.line, 'REVIEW-Changelog', 'comment looks like commented-out code', 'delete it')
		for name in re.finditer(r'`([a-z]{1,2})(?:\[[^`]*\]|\.[\w.]+)?`', line.prose):
			declared = re.search(r'[\w\])*]\s+%s\s*[;=,)]|foreach\s*\(\s*(?:\w+\s*,\s*)?%s\s*;|enum\s+\w+\s*\{[^}]*\b%s\b' % ((re.escape(name.group(1)),) * 3), code)
			if name.group(1) not in COMMON_SHORT_WORDS and name.group(1) not in CONFIG.get('allowed_names', []) and not declared:
				yield Finding(path, line.line, 'REVIEW-CommentName', 'comment names `%s`, which this file does not declare' % name.group(1), 'name what it refers to')


def _review_calls(path, code):
	tests = test_ranges(code)
	void_only = {}
	for statement in re.finditer(r'(?m)^[ \t]*((?:[\w.\[\]]+\.)?(' + FALLIBLE.pattern + r')(?:!\S+?)?\s*\([^;]*\)\s*;)', code):
		name = statement.group(2)
		if name not in void_only:
			kinds = set(re.findall(r'(?m)^[ \t]*(?:(?:static|package|private)[ \t]+)*(\S+)[ \t]+%s[ \t]*(?:\([^)]*\)[ \t]*)?\(' % re.escape(name), code))
			void_only[name] = kinds - {'else', 'return', 'do'} == {'void'}
		if not void_only[name] and not inside(tests, statement.start()):
			yield Finding(path, line_of(code, statement.start()), 'REVIEW-Dropped', 'result of `%s`, which can fail, may be dropped' % name, 'check it, or discard it with `cast(void)` if it is not fallible here')
	for match in re.finditer(r'(?m)^[ \t]*(?:version\s*\([^)]*\)\s*)?import\s+([\w.]+)\s*:\s*([^;]+);', code):
		for name in (part.strip() for part in match.group(2).split(',')):
			calls = len(re.findall(r'(?<![\w.])%s\s*(?:\(|!\s*[\w(])' % re.escape(name), code))
			declared = len(re.findall(r'\b\w[\w!()\[\]*.]*\s+%s\s*(?:\(|!)' % re.escape(name), code))
			if name[:1].isupper() or calls > declared:
				yield Finding(path, line_of(code, match.start()), 'REVIEW-UfcsImport', '`%s` is imported selectively but not called through UFCS' % name, 'qualify it and drop it from the selective import')


def review(path, root):
	"""Findings for the D source at `path`, relative to `root`, that need a reader's judgment; `--review` prints them without failing."""
	with open(os.path.join(root, path), encoding='utf-8') as source:
		text = source.read()
	code = strip_code(text)
	tests = test_ranges(code)
	findings = []
	for function in functions(code):
		if not inside(tests, function.start):
			findings.extend(_review_rhythm(path, text, code, function))
	findings.extend(_review_asserts(path, text, code))
	findings.extend(_review_comments(path, text, code))
	findings.extend(_review_calls(path, code))
	return findings


# --- duplicates across repositories -------------------------------------------------

def _shape(body):
	tokens = re.findall(r'[A-Za-z_]\w*|\d+|\S', body)
	keywords = CONTROL | {'return', 'foreach', 'break', 'continue', 'null', 'true', 'false'}
	return [token if token in keywords or not re.match(r'[A-Za-z_\d]', token) else ('N' if token[0].isdigit() else 'I') for token in tokens]


def duplicates(roots, minimum_tokens=40):
	"""Groups of functions, across repository `roots`, whose bodies have the same shape once identifiers and numbers are normalized, each group spanning more than one repository."""
	seen = collections.defaultdict(list)
	for root in roots:
		for path in sorted(glob.glob(os.path.join(root, 'source', '**', '*.d'), recursive=True)):
			with open(path, encoding='utf-8') as source:
				text = source.read()
			code = strip_code(text)
			tests = test_ranges(code)
			for function in functions(code):
				shape = _shape(function.body)
				if len(shape) < minimum_tokens or inside(tests, function.start):
					continue
				digest = hashlib.sha1(' '.join(shape).encode()).hexdigest()
				seen[digest].append((root, os.path.relpath(path, root), line_of(code, function.start), function.name))
	return [group for group in seen.values() if len({entry[0] for entry in group}) > 1]


def run_dscanner(root, paths):
	"""Runs `dscanner --styleCheck` with `dscanner.ini` when both are available, printing the findings `CONFIG['dscanner_ignore']` does not accept and returning whether any remain."""
	tool = shutil.which('dscanner')
	config = os.path.join(root, 'dscanner.ini')
	if not tool or not os.path.exists(config) or not paths:
		return False
	result = subprocess.run([tool, '--styleCheck', '--config', config, *paths], cwd=root, capture_output=True, text=True)
	accepted = [re.compile(pattern) for pattern in CONFIG.get('dscanner_ignore', [])]
	lines = [line for line in (result.stdout + result.stderr).splitlines() if line.strip() and not any(pattern.search(line) for pattern in accepted)]
	if lines:
		print('\n'.join(lines))
	return bool(lines)


def main():
	"""Lints the sources named on the command line, or `CONFIG['sources']`, and prints each finding."""
	root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
	arguments = sys.argv[1:]
	reporting = '--report' in arguments
	reviewing = '--review' in arguments
	arguments = [argument for argument in arguments if argument not in ('--report', '--review')]
	across = []
	while '--across' in arguments:
		at = arguments.index('--across')
		del arguments[at]
		while at < len(arguments) and not arguments[at].startswith('-') and not arguments[at].endswith('.d'):
			across.append(arguments.pop(at))
	paths = [os.path.relpath(os.path.abspath(argument), root) for argument in arguments]
	if not paths:
		patterns = CONFIG['sources'] + CONFIG.get('python', []) + CONFIG.get('markdown', [])
		paths = sorted({os.path.relpath(found, root) for pattern in patterns for found in glob.glob(os.path.join(root, pattern), recursive=True)})
	scripts = [path for path in paths if path.endswith('.py')]
	documents = [path for path in paths if path.endswith('.md')]
	paths = [path for path in paths if path.endswith('.d')]
	if reporting:
		report(paths, root)
	failed = False
	for path in scripts:
		for finding in lint_python(path, root, CONFIG):
			failed = True
			print('%s:%d: %s: %s; %s' % finding)
	for path in documents:
		for finding in lint_markdown(path, root, CONFIG):
			failed = True
			print('%s:%d: %s: %s; %s' % finding)
	for path in paths:
		for finding in lint(path, root, CONFIG):
			failed = True
			print('%s:%d: %s: %s; %s' % finding)
		if reviewing:
			for finding in review(path, root):
				print('%s:%d: %s: %s; %s' % finding)
	if run_dscanner(root, paths):
		failed = True
	if across:
		for group in duplicates([root] + [os.path.abspath(other) for other in across]):
			first = group[0]
			others = ', '.join('%s:%d (%s)' % (os.path.join(os.path.basename(repository), path), line, name) for repository, path, line, name in group[1:])
			print('%s:%d: DUP-Across: `%s` has the same body as %s; keep one, in the lowest library that has everything it needs' % (os.path.join(os.path.basename(first[0]), first[1]), first[2], first[3], others))
	sys.exit(1 if failed else 0)


if __name__ == '__main__':
	main()
