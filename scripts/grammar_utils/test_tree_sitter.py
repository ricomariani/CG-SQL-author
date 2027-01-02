#!/usr/bin/env python3

# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under the MIT license found in the
# LICENSE file in the root directory of this source tree.

"""Check emitted numeric regexes and the actual parse tree of test.sql.

The generation scripts pass their freshly emitted JavaScript via --grammar.
Include and macro directives are parsed as written, not preprocessed. The XML
tree is retained beside that JavaScript in the ignored scripts/out directory.
"""

import argparse
import json
import os
import pathlib
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET


ROOT = pathlib.Path(__file__).resolve().parents[2]
GRAMMAR_PATH = ROOT / "scripts/out/cql_grammar.tree_sitter.js"


class NumericLexemes(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.grammar = GRAMMAR_PATH.read_text()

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


class ParsedStatements(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        directory = tempfile.TemporaryDirectory(prefix="cql-tree-sitter-")
        cls.addClassCleanup(directory.cleanup)
        cls.build = pathlib.Path(directory.name) / "tree-sitter-cql"
        cls.build.mkdir()
        (cls.build / "grammar.js").write_bytes(GRAMMAR_PATH.read_bytes())
        (cls.build / "tree-sitter.json").write_text(json.dumps({
            "grammars": [{
                "name": "cql",
                "scope": "source.cql.regression",
                "path": ".",
                "file-types": ["sql"],
            }],
            "metadata": {"version": "0.0.0", "license": "MIT"},
            "bindings": {},
        }))
        (cls.build / "config.json").write_text(json.dumps({
            "parser-directories": [directory.name],
        }))
        cls.env = dict(os.environ, XDG_CACHE_HOME=str(cls.build / "cache"))
        cls.run_tree_sitter("generate")
        cls.source = (ROOT / "sources/test/test.sql").read_bytes()
        cls.offsets = [0]
        for line in cls.source.splitlines(keepends=True):
            cls.offsets.append(cls.offsets[-1] + len(line))
        output = cls.run_tree_sitter(
            "parse", "--xml", "--rebuild",
            "--config-path", str(cls.build / "config.json"),
            "--scope", "source.cql.regression",
            str(ROOT / "sources/test/test.sql"),
        )
        cls.tree = ET.fromstring(output)
        GRAMMAR_PATH.with_suffix(".test.xml").write_text(output)

    @classmethod
    def run_tree_sitter(cls, *arguments):
        result = subprocess.run(
            ["tree-sitter", *arguments],
            cwd=cls.build,
            env=cls.env,
            text=True,
            capture_output=True,
            timeout=120,
        )
        if result.returncode:
            raise AssertionError(
                f"tree-sitter {' '.join(arguments)} failed:\n"
                + result.stderr + result.stdout[-2000:]
            )
        return result.stdout

    @classmethod
    def source_text(cls, node):
        start = cls.offsets[int(node.get("srow"))] + int(node.get("scol"))
        end = cls.offsets[int(node.get("erow"))] + int(node.get("ecol"))
        return " ".join(cls.source[start:end].decode().split())

    def find_statement(self, kind, prefix):
        nodes = [
            node for node in self.tree.iter(kind)
            if self.source_text(node).startswith(prefix)
        ]
        self.assertTrue(nodes, f"missing {kind} for {prefix!r}")
        return nodes[0]

    def test_complete_parse(self):
        self.assertEqual(self.tree.tag, "program")
        self.assertEqual((self.tree.get("srow"), self.tree.get("scol")), ("0", "0"))
        end = (
            self.offsets[int(self.tree.get("erow"))] + int(self.tree.get("ecol"))
        )
        self.assertEqual(end, len(self.source))
        for node in self.tree.iter():
            self.assertNotIn(node.tag, ("ERROR", "MISSING"), node.attrib)
            self.assertNotIn("missing", node.attrib, node.attrib)

    def test_statement_types(self):
        cases = [
            ("schema_upgrade_version_stmt", "@schema_upgrade_version (112)"),
            ("include_stmt", '@include "macro_basic_parse_test.sql"'),
            ("create_table_stmt", "create table foo(id int)"),
            ("create_index_stmt", "create index thread_key_contact_id on participants"),
            ("create_view_stmt", "create view a as select b from c"),
            ("create_virtual_table_stmt", "create virtual table foo using bar"),
            ("create_trigger_stmt", "create temp trigger if not exists trigger1"),
            ("create_proc_stmt", "create procedure a()"),
            ("declare_proc_stmt", "declare proc decl1(id integer)"),
            ("declare_func_stmt", "declare function foo(x integer, y text not null)"),
            ("declare_select_func_stmt", "declare select function foo(id integer)"),
            ("declare_vars_stmt", "declare a, b, c int"),
            ("declare_forward_read_cursor_stmt", "declare a cursor for select b from c"),
            ("declare_enum_stmt", "declare enum things integer"),
            ("declare_interface_stmt", "declare interface decl5"),
            ("declare_type_stmt", "declare fbid type text @sensitive"),
            ("declare_const_stmt", "declare const group foo"),
            ("declare_group_stmt", "declare group foo begin"),
            ("select_stmt", "select 2 * 3"),
            ("with_select_stmt", "with x(a, b) as (select 1,2)"),
            ("insert_stmt", "insert into _sync_status values"),
            ("update_stmt", "update a set b = 1"),
            ("delete_stmt", "delete from a"),
            ("upsert_stmt", "insert into foo select C11 from T1"),
            ("alter_table_add_column_stmt", "alter table foo add column bar"),
            ("drop_table_stmt", "drop table foo"),
            ("drop_index_stmt", "drop index foo"),
            ("drop_view_stmt", "drop view foo"),
            ("drop_trigger_stmt", "drop trigger foo"),
            ("call_stmt", "call foo()"),
            ("if_stmt", "if x > 20 then"),
            ("guard_stmt", "if x is not null commit return"),
            ("loop_stmt", "loop fetch a into b begin"),
            ("for_stmt", "for x < 5;"),
            ("switch_stmt", "switch x when 1, 3 then"),
            ("trycatch_stmt", "begin try select 'try'"),
            ("set_stmt", "set zz := 123"),
            ("let_stmt", "let z := 1 + 2"),
            ("const_stmt", "const a_const_variable := 1"),
            ("fetch_values_stmt", "fetch C from values(1,2,3)"),
            ("out_union_parent_child_stmt", "out union call foo(a,b,c) JOIN"),
            ("op_stmt", "@OP object<foo> : get bar as foo_get_bar"),
            ("macro_def_stmt", "@macro(stmt_list) c!()"),
            ("ifdef_stmt", "@ifdef goo"),
            ("select_nothing_stmt", "select nothing"),
            ("update_cursor_stmt", "update cursor d(a, b) from values"),
            ("proc_savepoint_stmt", "proc savepoint begin"),
            ("expr_stmt", "add := add + 1"),
        ]
        for kind, prefix in cases:
            with self.subTest(statement=kind):
                self.find_statement(kind, prefix)

    def test_feature_subtrees(self):
        cases = [
            ("for_stmt", "for x < 5;",
             {"misc_attrs", "expr_stmt", "stmt_list"}),
            ("macro_def_stmt", "@macro(stmt_list) test_big_all!",
             {"macro_formals", "macro_ref", "if_stmt", "with_select_stmt"}),
            ("insert_stmt", "insert into foo values(1) returning",
             {"returning_suffix", "select_expr_list"}),
            ("upsert_stmt", "insert into `a table`",
             {"QID", "conflict_target", "basic_update_stmt", "returning_suffix"}),
            ("window_func_inv", "row_number() filter (where 1)",
             {"opt_filter_clause", "frame_boundary_start", "frame_exclude"}),
            ("out_union_parent_child_stmt", "out union call foo(a,b,c) JOIN",
             {"call_stmt"}),
        ]
        for kind, prefix, expected in cases:
            with self.subTest(feature=kind):
                node = self.find_statement(kind, prefix)
                self.assertTrue(expected <= {child.tag for child in node.iter()})


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--grammar", type=pathlib.Path, default=GRAMMAR_PATH)
    args, remaining = parser.parse_known_args()
    GRAMMAR_PATH = args.grammar.resolve()
    unittest.main(argv=[__file__, *remaining])
