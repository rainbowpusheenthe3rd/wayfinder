"""Parse Lua data files: WoW SavedVariables (copied from wow-market src/wowmarket/lua.py on 1 Dec 2026).

Supports the subset those files use: top-level ``a.b.c = <value>`` assignments (``local`` lines are
skipped), tables with ``[key] =``, ``name =`` and positional entries, strings (quoted and long
brackets), numbers (decimal, hex, exponent), booleans, nil, and comments. A table whose keys are exactly
1..n becomes a list; anything else becomes a dict. A bare identifier used as a value (e.g. a reference
to another constant) is returned as ``LuaRef``.
"""

import re
from dataclasses import dataclass
from typing import Any


class LuaError(ValueError):
    pass


@dataclass(frozen=True)
class LuaRef:
    name: str


_WS = re.compile(r"(?:\s+|--\[(=*)\[.*?\]\1\]|--[^\n]*)+", re.S)
_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
_DOTTED = re.compile(r"[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*")
_NUMBER = re.compile(r"-?(?:0[xX][0-9a-fA-F]+|(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)")
_LONG_OPEN = re.compile(r"\[(=*)\[")
_ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "a": "\a", "b": "\b", "f": "\f", "v": "\v",
            "\\": "\\", '"': '"', "'": "'", "\n": "\n"}


class _Parser:
    def __init__(self, text: str):
        self.s = text
        self.i = 0

    def error(self, msg: str) -> LuaError:
        line = self.s.count("\n", 0, self.i) + 1
        return LuaError(f"line {line}: {msg}: {self.s[self.i:self.i + 40]!r}")

    def ws(self) -> None:
        m = _WS.match(self.s, self.i)
        if m:
            self.i = m.end()

    def peek(self, token: str) -> bool:
        self.ws()
        return self.s.startswith(token, self.i)

    def take(self, token: str) -> None:
        if not self.peek(token):
            raise self.error(f"expected {token!r}")
        self.i += len(token)

    def value(self) -> Any:
        self.ws()
        c = self.s[self.i:self.i + 1]
        if c == "{":
            return self.table()
        if c in "\"'":
            return self.quoted()
        if c == "[" and _LONG_OPEN.match(self.s, self.i):
            return self.long_string()
        m = _NUMBER.match(self.s, self.i)
        if m:
            self.i = m.end()
            text = m.group().lstrip("-")
            sign = -1 if m.group().startswith("-") else 1
            if text[:2].lower() == "0x":
                return sign * int(text, 16)
            return sign * (float(text) if any(ch in text for ch in ".eE") else int(text))
        m = _DOTTED.match(self.s, self.i)
        if m:
            self.i = m.end()
            word = m.group()
            if word in ("true", "false"):
                return word == "true"
            if word == "nil":
                return None
            return LuaRef(word)
        raise self.error("expected a value")

    def quoted(self) -> str:
        quote = self.s[self.i]
        self.i += 1
        out = []
        while True:
            if self.i >= len(self.s):
                raise self.error("unterminated string")
            c = self.s[self.i]
            if c == quote:
                self.i += 1
                return "".join(out)
            if c == "\\":
                nxt = self.s[self.i + 1]
                if nxt.isdigit():
                    m = re.match(r"\d{1,3}", self.s[self.i + 1:])
                    out.append(chr(int(m.group())))
                    self.i += 1 + len(m.group())
                    continue
                if nxt not in _ESCAPES:
                    raise self.error(f"unknown escape \\{nxt}")
                out.append(_ESCAPES[nxt])
                self.i += 2
                continue
            out.append(c)
            self.i += 1

    def long_string(self) -> str:
        m = _LONG_OPEN.match(self.s, self.i)
        close = "]" + m.group(1) + "]"
        end = self.s.find(close, m.end())
        if end < 0:
            raise self.error("unterminated long string")
        body = self.s[m.end():end]
        self.i = end + len(close)
        return body[1:] if body.startswith("\n") else body

    def table(self) -> Any:
        self.take("{")
        items: dict[Any, Any] = {}
        n = 0
        while not self.peek("}"):
            if self.peek("[") and not _LONG_OPEN.match(self.s, self.i):
                self.take("[")
                key = self.value()
                self.take("]")
                self.take("=")
                items[key] = self.value()
            else:
                save = self.i
                m = _NAME.match(self.s, self.i)
                if m and m.group() not in ("true", "false", "nil"):
                    self.i = m.end()
                    if self.peek("=") and not self.peek("=="):
                        self.take("=")
                        items[m.group()] = self.value()
                    else:
                        self.i = save
                        n += 1
                        items[n] = self.value()
                else:
                    n += 1
                    items[n] = self.value()
            if self.peek(",") or self.peek(";"):
                self.i += 1
            elif not self.peek("}"):
                raise self.error("expected ',' or '}'")
        self.take("}")
        if items and list(items) == list(range(1, len(items) + 1)):
            return [items[k] for k in range(1, len(items) + 1)]
        if not items:
            return {}
        return items

    def assignments(self) -> dict[str, Any]:
        out = {}
        while True:
            self.ws()
            if self.i >= len(self.s):
                return out
            if self.s.startswith("local", self.i) and not _NAME.match(self.s, self.i + 5):
                nl = self.s.find("\n", self.i)
                self.i = len(self.s) if nl < 0 else nl
                continue
            m = _DOTTED.match(self.s, self.i)
            if not m:
                raise self.error("expected an assignment")
            self.i = m.end()
            self.take("=")
            out[m.group()] = self.value()


def loads(text: str) -> Any:
    """Parse a single Lua value."""
    p = _Parser(text)
    v = p.value()
    p.ws()
    if p.i != len(text):
        raise p.error("trailing input")
    return v


def load_assignments(text: str) -> dict[str, Any]:
    """Parse a file of ``name = value`` statements, e.g. a SavedVariables file."""
    return _Parser(text).assignments()
