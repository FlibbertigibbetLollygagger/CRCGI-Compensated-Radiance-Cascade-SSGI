"""Reads a *.compute.ini manifest in Python, for the test tools (the add-on has its own reader, addon/Manifest/ManifestLoader.cpp).

Expressions are the manifest's C-like integer / float expressions: + - * / % ( ) ?: comparisons, && || !, defined(NAME). They are
evaluated here by translating them to Python; division of two integers truncates toward zero like the C preprocessor.
"""
import re


def read_manifest(path):
    sections = []           # [(name, [(key, value)])]
    cur = None
    with open(path, encoding='utf-8') as f:
        for raw in f:
            line = raw.split(';', 1)[0].strip() if not raw.lstrip().startswith('"') else raw.strip()
            if not line:
                continue
            if line.startswith('[') and line.endswith(']'):
                cur = (line[1:-1].strip(), [])
                sections.append(cur)
                continue
            k, v = line.split('=', 1)
            cur[1].append((k.strip(), v.strip()))
    return sections


class Int(int):
    pass


def cdiv(a, b):
    if isinstance(a, int) and isinstance(b, int):
        q = abs(a) // abs(b)
        return q if (a >= 0) == (b >= 0) else -q
    return a / b


def cmod(a, b):
    return a - cdiv(a, b) * b


_TOKEN = re.compile(r'\s*(?:(\d+\.\d*(?:[eE][-+]?\d+)?|\.\d+(?:[eE][-+]?\d+)?|\d+[eE][-+]?\d+)|(\d+)|([A-Za-z_]\w*)|(&&|\|\||==|!=|<=|>=|[-+*/%()<>!?:,]))')


class Evaluator:
    """Recursive descent over the token stream, the same grammar as addon/Core/ExprEval.cpp."""

    def __init__(self, lookup):
        self.lookup = lookup

    def eval(self, text):
        self.toks = []
        pos = 0
        text = text.strip()
        while pos < len(text):
            m = _TOKEN.match(text, pos)
            if not m or m.end() == pos:
                raise ValueError('bad token in %r at %d' % (text, pos))
            pos = m.end()
            if m.group(1):
                self.toks.append(('num', float(m.group(1))))
            elif m.group(2):
                self.toks.append(('num', int(m.group(2))))
            elif m.group(3):
                self.toks.append(('id', m.group(3)))
            else:
                self.toks.append(('op', m.group(4)))
        self.i = 0
        self.skip = 0           # > 0 while parsing a branch that is not taken: no errors, no lookups
        v = self.ternary()
        if self.i != len(self.toks):
            raise ValueError('trailing tokens in %r' % text)
        return v

    def peek(self):
        return self.toks[self.i] if self.i < len(self.toks) else ('end', None)

    def take(self, op=None):
        t = self.peek()
        if op is not None and t != ('op', op):
            raise ValueError('expected %s' % op)
        self.i += 1
        return t

    def ternary(self):
        c = self.lor()
        if self.peek() == ('op', '?'):
            self.take('?')
            self.skip += 0 if c else 1
            a = self.ternary()
            self.skip -= 0 if c else 1
            self.take(':')
            self.skip += 1 if c else 0
            b = self.ternary()
            self.skip -= 1 if c else 0
            return a if c else b
        return c

    def lor(self):
        v = self.land()
        while self.peek() == ('op', '||'):
            self.take()
            self.skip += 1 if v else 0
            r = self.land()
            self.skip -= 1 if v else 0
            v = int(bool(v) or bool(r))
        return v

    def land(self):
        v = self.cmp()
        while self.peek() == ('op', '&&'):
            self.take()
            self.skip += 0 if v else 1
            r = self.cmp()
            self.skip -= 0 if v else 1
            v = int(bool(v) and bool(r))
        return v

    def cmp(self):
        v = self.add()
        while self.peek()[0] == 'op' and self.peek()[1] in ('==', '!=', '<', '>', '<=', '>='):
            op = self.take()[1]
            r = self.add()
            v = int({'==': v == r, '!=': v != r, '<': v < r, '>': v > r, '<=': v <= r, '>=': v >= r}[op])
        return v

    def add(self):
        v = self.mul()
        while self.peek() in (('op', '+'), ('op', '-')):
            op = self.take()[1]
            r = self.mul()
            v = v + r if op == '+' else v - r
        return v

    def mul(self):
        v = self.unary()
        while self.peek() in (('op', '*'), ('op', '/'), ('op', '%')):
            op = self.take()[1]
            r = self.unary()
            if op != '*' and r == 0:
                if self.skip:
                    v = 0
                    continue
                raise ZeroDivisionError('division by zero')
            v = v * r if op == '*' else (cdiv(v, r) if op == '/' else cmod(v, r))
        return v

    def unary(self):
        t = self.peek()
        if t == ('op', '-'):
            self.take()
            return -self.unary()
        if t == ('op', '+'):
            self.take()
            return self.unary()
        if t == ('op', '!'):
            self.take()
            return int(not self.unary())
        return self.primary()

    def primary(self):
        t = self.take()
        if t[0] == 'num':
            return t[1]
        if t == ('op', '('):
            v = self.ternary()
            self.take(')')
            return v
        if t[0] == 'id':
            if t[1] == 'defined':
                paren = self.peek() == ('op', '(')
                if paren:
                    self.take('(')
                name = self.take()[1]
                if paren:
                    self.take(')')
                try:
                    self.lookup(name)
                    return 1
                except KeyError:
                    return 0
            if self.skip:
                try:
                    return self.lookup(t[1])
                except KeyError:
                    return 0
            return self.lookup(t[1])
        raise ValueError('unexpected %r' % (t,))


def parse_value(s):
    s = s.strip()
    if re.fullmatch(r'-?\d+', s):
        return int(s)
    return float(s)


class Config:
    """The macro values of one configuration: [Preprocessor] defaults overridden by 'defines', then [Derived]."""

    def __init__(self, sections, defines, uniforms=None):
        self.values = {}
        sec = dict(sections_by_name(sections))
        for k, v in sec.get('Preprocessor', []):
            self.values[k] = parse_value(defines.get(k, v))
        for k, v in defines.items():
            if k not in self.values:
                try:
                    self.values[k] = parse_value(v)
                except ValueError:
                    pass
        self.uniforms = uniforms or {}
        ev = Evaluator(self.lookup)
        for k, v in sec.get('Derived', []):
            self.values[k] = ev.eval(v)

    def lookup(self, name):
        if name in self.values:
            return self.values[name]
        if name in self.uniforms:
            return self.uniforms[name]
        raise KeyError(name)

    def eval(self, expr):
        return Evaluator(self.lookup).eval(expr)


def sections_by_name(sections):
    out = {}
    for name, items in sections:
        out.setdefault(name, []).extend(items)
    return out.items()


def textures_and_passes(sections):
    textures = {}
    passes = []
    for name, items in sections:
        if name.startswith('Texture.'):
            textures[name[8:]] = dict(items)
        elif name.startswith('Pass.'):
            d = {}
            conds = []
            for k, v in items:
                if k == 'Condition':
                    conds.append(v)
                else:
                    d[k] = v
            d['Conditions'] = conds
            d['Name'] = name[5:]
            passes.append(d)
    return textures, passes
