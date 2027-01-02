#!/usr/bin/env python3

# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under the MIT license found in the
# LICENSE file in the root directory of this source tree.

import json
import pathlib
import subprocess
import sys
import tempfile
import unittest


class NumericLexemes(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        generator = pathlib.Path(__file__).with_name("tree_sitter.py")
        with tempfile.TemporaryDirectory() as directory:
            source = pathlib.Path(directory) / "grammar.txt"
            source.write_text(
                'num ::= "integer-literal" | "long-literal" | "real-literal"\n'
            )
            cls.grammar = subprocess.check_output(
                [sys.executable, str(generator), str(source)], text=True
            )

    def check_literals(self, cases):
        # Evaluate the emitted regexes in JavaScript, not Python's regex dialect.
        script = r"""
const vm = require('vm');
let input = '';
process.stdin.on('data', chunk => input += chunk);
process.stdin.on('end', () => {
  const {grammar, cases} = JSON.parse(input);
  const context = {
    module: {exports: {}},
    grammar: definition => definition,
    choice: (...patterns) => patterns
  };
  vm.runInNewContext(grammar, context);
  const rules = context.module.exports.rules;
  for (const [literal, expected] of cases) {
    const actual = ['INT_LIT', 'LONG_LIT', 'REAL_LIT'].filter(name => {
      const result = rules[name]({});
      const patterns = Array.isArray(result) ? result : [result];
      return patterns.some(pattern =>
        new RegExp('^(?:' + pattern.source + ')$').test(literal));
    });
    if (JSON.stringify(actual) !== JSON.stringify(expected)) {
      throw new Error(literal + ': expected ' + expected + ', got ' + actual);
    }
  }
});
"""
        subprocess.run(
            ["node", "-e", script],
            input=json.dumps({"grammar": self.grammar, "cases": cases}),
            text=True,
            check=True,
        )

    def test_valid_numeric_lexemes(self):
        cases = []
        for literal in ("0", "123", "1_2_3", "0xAB_CD", "0Xab_cd"):
            cases.append((literal, ["INT_LIT"]))
        for literal in ("123L", "1_2l", "0xAB_CDL", "0Xab_cdl"):
            cases.append((literal, ["LONG_LIT"]))
        for literal in (
            "2.1", "2.", ".1", "2e3", "2E+3", "2e-3",
            "1_2.3_4", "1_2.", ".1_2", "1_2e3_4", "1_2E+3_4",
            "1_2e-3_4", "1_2.e3_4", ".1_2E+3", "1_2.3_4e+5_6",
        ):
            cases.append((literal, ["REAL_LIT"]))
        self.check_literals(cases)

    def test_invalid_numeric_lexemes(self):
        self.check_literals([
            (literal, []) for literal in (
                "1__2", "123_", "1_L", "0x_AB", "0xAB_", "0xA__B",
                "1._0", "1_.0", "1e_2", "1_e2", "1e+_2", "1e2_",
                "1e", "1e+", "12foo", "1_2e", "0xA_BG", "_123",
            )
        ])


if __name__ == "__main__":
    unittest.main()
