#!/usr/bin/env python3

# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under the MIT license found in the
# LICENSE file in the root directory of this source tree.

"""Cross-check named Flex token returns against replacement source rules."""

import argparse
import pathlib
import re
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[2]
LEXER_PATH = ROOT / "sources/cql.l"
REPLACEMENTS_PATH = ROOT / "scripts/grammar_utils/replacements.l"
C_LITERAL_OR_COMMENT = r'''"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|/\*.*?\*/|//[^\n]*'''


def c_code(source):
    return re.sub(C_LITERAL_OR_COMMENT, " ", source, flags=re.S)


def closing_brace(source, start):
    depth = 0
    for match in re.finditer(C_LITERAL_OR_COMMENT + r"|[{}]", source[start:], re.S):
        if match.group() == "{":
            depth += 1
        elif match.group() == "}":
            depth -= 1
            if not depth:
                return start + match.end()
    raise ValueError("unclosed Flex action or helper function")


def flex_rules(source):
    rules = re.split(r"^[ \t]*%%[ \t]*$", source, flags=re.M)[1]
    pattern = re.compile(
        r"^[ \t]*/\*.*?\*/|^[ \t]*//[^\n]*|"
        r"^(?P<pattern>\S[^\n]*?)[ \t]+(?P<brace>\{)(?=\s|/)",
        re.M | re.S,
    )
    cursor = 0
    while match := pattern.search(rules, cursor):
        if match.group("pattern") is None:
            cursor = match.end()
            continue
        cursor = closing_brace(rules, match.start("brace"))
        yield match.group("pattern"), rules[match.start("brace"):cursor]


def lexer_tokens(source):
    prologue = c_code(source.split("%}", 1)[0])
    tokens = set()
    helpers = set()

    def collect_returns(code):
        for expression in re.findall(r"\breturn\b\s*([^;]+);", c_code(code)):
            tokens.update(re.findall(
                r"(?:^|[?:])\s*\(*([A-Z][A-Z_0-9]*)\)*\s*(?=[:?]|$)",
                expression,
            ))
            call = re.match(r"\s*\(*([a-z_][A-Za-z_0-9]*)\s*\(", expression)
            if call and call.group(1) not in helpers:
                name = call.group(1)
                helpers.add(name)
                function = re.search(
                    rf"\b{re.escape(name)}\s*\([^;{{}}]*\)\s*(\{{)", prologue
                )
                if not function:
                    raise ValueError(f"cannot find lexer token helper {name}")
                start = function.start(1)
                collect_returns(prologue[start:closing_brace(prologue, start)])

    for _, action in flex_rules(source):
        collect_returns(action)
    return tokens


def replacement_tokens(source):
    return {
        pattern for pattern, _ in flex_rules(source)
        if re.fullmatch(r"[A-Z][A-Z_0-9]*", pattern)
    }


class TokenReplacements(unittest.TestCase):
    def test_lexer_reader(self):
        source = """
%{
static int number_token(int flag) {
  return flag <= INT32_MAX ? INTLIT : LONGLIT;
}
static void *unrelated() { return NULL; }
%}
%%
/* FAKE { return COMMENT_TOKEN; } */
NEW_FEATURE                 { return NEW_FEATURE; }
{digits}                    { return number_token(flag); }
{id}                        {
  const char *s = "return STRING_TOKEN; }";
  // return COMMENT_TOKEN;
  if (flag) { return ID; }
}
"/*"                        { /* return COMMENT_TOKEN; */ }
[-+]                        { return yytext[0]; }
%%
"""
        self.assertEqual(lexer_tokens(source), {
            "NEW_FEATURE", "INTLIT", "LONGLIT", "ID",
        })

    def test_replacement_reader(self):
        source = """
%{
void helper() { put_quoted("NOT_A_RULE"); }
%}
%%
/* FAKE { put_quoted("NOT_A_RULE"); } */
NEW_FEATURE                 { put_quoted("NEW FEATURE"); }
ID                          { put_quoted("ID"); }
STRING_LITERAL              { printf("%s", yytext); }
[a-zA-Z_][a-zA-Z_0-9]*       { printf("%s", yytext); }
.                           { putc(*yytext, stdout); }
%%
"""
        self.assertEqual(
            replacement_tokens(source), {"NEW_FEATURE", "ID", "STRING_LITERAL"}
        )

    def test_all_lexer_tokens_have_replacements(self):
        tokens = lexer_tokens(LEXER_PATH.read_text())
        mappings = replacement_tokens(REPLACEMENTS_PATH.read_text())
        self.assertTrue(tokens, "no named lexer tokens found")
        self.assertTrue(mappings, "no replacement rules found")
        missing = sorted(tokens - mappings)
        self.assertFalse(
            missing,
            f"Missing {REPLACEMENTS_PATH.name} mappings for: " + ", ".join(missing),
        )


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--lexer", type=pathlib.Path, default=LEXER_PATH)
    parser.add_argument(
        "--replacements", type=pathlib.Path, default=REPLACEMENTS_PATH
    )
    args, remaining = parser.parse_known_args()
    LEXER_PATH = args.lexer.resolve()
    REPLACEMENTS_PATH = args.replacements.resolve()
    unittest.main(argv=[__file__, *remaining])
