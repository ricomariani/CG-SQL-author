# Summary

These files illustrate the usage of an the generation of Lua from CQL.  CQL can generate
C or Lua natively.

* `demo.sh` -- test and demo output script
* `demo.sql` -- simple Lua demo
* `lua_upgrade0.ref` -- referendce output for schema upgrade with Lua (baseline)
* `lua_upgrade1.ref` -- referendce output for schema upgrade with Lua (0 to 1)
* `lua_upgrade2.ref` -- referendce output for schema upgrade with Lua (1 to 2)
* `lua_upgrade3.ref` -- referendce output for schema upgrade with Lua (2 to 3)
* `lua_upgrade4.ref` -- referendce output for schema upgrade with Lua (3 to 4)
* `prepare_run_test.sh` -- build the run test and test helpers in lua, concat them to make buildable artifacts
* `qp.sql` -- a simple test for query plan output
* `run_test.sh` -- build and execute the standard run tests for Lua (`test/run_test.sql`)
* `run_test_lua.ref` -- reference output for the run tests
* `t[1-5].sql` -- assorted small test cases for easy debugging of basics
* `test_helpers.lua` -- lua version of test helpers, these are simple runtime function used by test cases
* `upgrade_harness.cql` -- runs the upgrade steps in sequence and verifies as we go along

# Usage

* `demo.sh` can be run from this directory
* `run_test.sh` should be run from the main sources directory

the main test script does not execute lua code because that would require assumptions about
lua install that we are not yet willing to make

# Backing-store blob formats

The default test registrations use the `cql_bcreatekey`, `cql_bgetkey`,
`cql_bupdatekey` (and corresponding value/type) callbacks from `cqlrt.lua`.
They read and write the established C backing-store format.

**Deprecated and unsupported:** the original Lua-only `bcreatekey`, `bgetkey`,
`bupdatekey` and value/type callbacks in `test_helpers.lua` originated as
illustrative test scaffolding, not a supported codec in the main runtime.
Their format is incompatible with C, and they have known correctness bugs:
call-order-dependent value corruption, returning BLOB fields as SQL TEXT, and
inconsistent invalid-input handling (SQL NULL or Lua exceptions rather than
SQL errors). They remain unchanged as compatibility references, not recommended
codecs.

An in-place migration of existing data to a supported backing-store format is
recommended. JSON is a solid choice; the C-compatible callbacks in `cqlrt.lua`
are the default binary option. If this particular legacy format is genuinely
required, fork the helpers and fix the issues above before relying on them.

Backing-table functions are configurable, so existing legacy data can select
its original codec explicitly. The tests register the original callbacks under
`legacy_b*` SQL names and retain fixed legacy-format fixtures; these tests do not
establish general correctness of the deprecated implementation.

The two layouts share a header and cannot be reliably auto-detected. Selecting
different functions does not migrate stored data.

# License

This source code is licensed under the MIT license found in the
LICENSE file in the root directory of this source tree.