"""Small structural reader for the CRCGI ReShade FX source, used by port.py.

It does not parse FX in general. It knows the shapes this effect uses: one-line texture / sampler declarations (and the probe-table
macro that declares 4 + 4 of them), UI uniforms with annotation blocks, top-level functions, and preprocessor conditionals, which it
tracks so every declaration keeps the condition it was written under.

The source itself is split by pipeline stage (source/NN_stage.fxh). load_source() joins the stage files in name order into the one
effect every generator works on; the '//!' lines at the top of a stage file (what it runs, writes, reads and depends on) are notes
for whoever edits it and are left out.
"""
import os
import re

IDENT = re.compile(r'[A-Za-z_]\w*')
SOURCE_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'source')


def load_source(directory=SOURCE_DIR):
    """The whole effect: the stage files of 'directory' in name order, joined, without their '//!' stage notes."""
    parts = []
    for name in sorted(os.listdir(directory)):
        if not name.endswith('.fxh'):
            continue
        with open(os.path.join(directory, name), encoding='utf-8') as f:
            lines = f.read().split('\n')
        while lines and lines[0].startswith('//!'):
            lines.pop(0)
        parts.append('\n'.join(lines))
    if not parts:
        raise SystemExit('fxsource: no stage files in ' + directory)
    return ''.join(parts)


def skip_string(text, i):
    """i at an opening quote; returns the index after the closing quote."""
    i += 1
    while text[i] != '"':
        i += 2 if text[i] == '\\' else 1
    return i + 1


def match_brace(text, i, open_ch='{', close_ch='}'):
    """i at open_ch; returns the index of the matching close_ch (comments and strings skipped)."""
    depth = 0
    n = len(text)
    while i < n:
        c = text[i]
        if c == '"':
            i = skip_string(text, i)
            continue
        if text.startswith('//', i):
            i = text.index('\n', i)
            continue
        if text.startswith('/*', i):
            i = text.index('*/', i) + 2
            continue
        if c == open_ch:
            depth += 1
        elif c == close_ch:
            depth -= 1
            if depth == 0:
                return i
        i += 1
    raise ValueError('unbalanced %s at %d' % (open_ch, i))


def split_args(s):
    """Split a macro / call argument list on top-level commas."""
    out, depth, cur = [], 0, ''
    for c in s:
        if c in '([{':
            depth += 1
        elif c in ')]}':
            depth -= 1
        if c == ',' and depth == 0:
            out.append(cur.strip())
            cur = ''
        else:
            cur += c
    if cur.strip():
        out.append(cur.strip())
    return out


class Conditions:
    """The preprocessor condition in force at every line, as an expression the manifest evaluator (and the FX / HLSL preprocessor)
    understands. None = unconditional."""

    def __init__(self, text):
        self.at_line = []
        stack = []          # entries: [current branch expression, list of earlier branch expressions]
        for line in text.split('\n'):
            s = line.strip()
            m = re.match(r'#\s*(if|ifdef|ifndef|elif|else|endif)\b(.*)', s)
            if m:
                kind, rest = m.group(1), re.sub(r'//.*', '', m.group(2)).strip()
                if kind == 'if':
                    stack.append([rest, []])
                elif kind == 'ifdef':
                    stack.append(['defined(%s)' % rest, []])
                elif kind == 'ifndef':
                    stack.append(['!defined(%s)' % rest, []])
                elif kind == 'elif':
                    top = stack[-1]
                    top[1].append(top[0])
                    top[0] = rest
                elif kind == 'else':
                    top = stack[-1]
                    top[1].append(top[0])
                    top[0] = None
                else:
                    stack.pop()
                self.at_line.append(None)          # directive lines themselves carry no declaration
                continue
            self.at_line.append(self.expr(stack))

    @staticmethod
    def expr(stack):
        parts = []
        for cur, before in stack:
            for b in before:
                parts.append('!(%s)' % b)
            if cur is not None:
                parts.append('(%s)' % cur)
        return ' && '.join(parts) if parts else None


def line_of(text, index):
    return text.count('\n', 0, index)


def parse_attrs(body):
    attrs = {}
    for item in body.split(';'):
        if '=' in item:
            k, v = item.split('=', 1)
            attrs[k.strip()] = v.strip()
    return attrs


def parse_uniforms(text):
    """Every 'uniform TYPE NAME <annotations> = DEFAULT;' at line start. Returns dicts with span, type, name, annotations, default."""
    out = []
    for m in re.finditer(r'^uniform\s+(\w+)\s+(\w+)\s*', text, re.M):
        i = m.end()
        annotations = ''
        if text[i] == '<':
            j = i + 1
            while text[j] != '>':
                j = skip_string(text, j) if text[j] == '"' else j + 1
            annotations = text[i + 1:j]
            i = j + 1
        k = i
        depth = 0
        while not (text[k] == ';' and depth == 0):
            if text[k] in '([{':
                depth += 1
            elif text[k] in ')]}':
                depth -= 1
            k += 1
        rest = text[i:k].strip()
        default = rest[1:].strip() if rest.startswith('=') else None
        out.append(dict(start=m.start(), end=k + 1, type=m.group(1), name=m.group(2), annotations=annotations, default=default))
    return out


def function_spans(text):
    """Top-level function definitions: name -> list of (start incl. leading comment block, end after closing brace)."""
    spans = {}
    for m in re.finditer(r'^(?:(?:rc_)?float[234]?|int[234]?|uint|bool|void|ProbeInfo)\s+(\w+)\s*\(', text, re.M):
        name = m.group(1)
        paren = text.index('(', m.start())
        close = match_brace(text, paren, '(', ')')
        j = close + 1
        while text[j] in ' \t\r\n' or text.startswith(':', j) or text.startswith('//', j):
            if text[j] == ':':                      # return semantic
                j = text.index('\n', j) if text.find('{', j) > text.find('\n', j) else text.index('{', j)
                continue
            if text.startswith('//', j):            # a comment after the signature
                j = text.index('\n', j)
                continue
            j += 1
        if text[j] != '{':
            continue                                # a declaration, not a definition
        end = match_brace(text, j) + 1
        start = m.start()
        # take the comment lines directly above
        while True:
            prev_end = text.rfind('\n', 0, start - 1)
            prev_line = text[prev_end + 1:start - 1] if start > 0 else ''
            if prev_line.strip().startswith('//'):
                start = prev_end + 1
            else:
                break
        spans.setdefault(name, []).append((start, end))
    return spans


def replace_once(text, old, new):
    """Replaces the one occurrence of old; anything else means the source changed under the edit, which stops the generator."""
    if text.count(old) != 1:
        raise ValueError('expected exactly one occurrence of ' + repr(old[:80]))
    return text.replace(old, new)


def edit_function(text, name, edit):
    start, end = function_spans(text)[name][0]
    return text[:start] + edit(text[start:end]) + text[end:]
