#!/bin/bash

set -o errexit -o nounset -o pipefail

readonly SCRIPT_DIR_RELATIVE=$(dirname "$0")
readonly OUT=$SCRIPT_DIR_RELATIVE/out
readonly CQL_ROOT_DIR=$SCRIPT_DIR_RELATIVE/../sources
readonly CQL_OUT_DIR=$CQL_ROOT_DIR/out
readonly CQL_DOC_DIR=$SCRIPT_DIR_RELATIVE/../docs

(mkdir -p "$CQL_OUT_DIR"; cd "$CQL_ROOT_DIR"; make --quiet out/replacements) >&2
python3 "$SCRIPT_DIR_RELATIVE/grammar_utils/test_replacements.py" \
  --lexer "$CQL_ROOT_DIR/cql.l" \
  --replacements "$SCRIPT_DIR_RELATIVE/grammar_utils/replacements.l"
mkdir -p $OUT
debug() { echo $@ >&2; }


debug "Cleanup remaining artifacts"
rm -f $OUT/cql_grammar.*


debug "Building CQL Grammar"

cat $CQL_ROOT_DIR/cql.y \
  | $SCRIPT_DIR_RELATIVE/grammar_utils/remove_c_code_from_yacc_output.awk \
  | sed -e "/^  *$/d" \
  | $CQL_OUT_DIR/replacements \
  | sed -e "s/  *$//" \
  | tee $OUT/cql_grammar_for_markdown.txt \
  | cat <(echo "// @nolint") - \
  | awk 'BEGIN { FS="\n"; RS="" } { gsub("\n","",$0); print }' \
  | sed \
      -e 's/:/ ::= /' \
      -e 's/;$//' \
      -e 's/  */ /g' \
      -e 's/  *$//' \
  | $SCRIPT_DIR_RELATIVE/grammar_utils/grammar_inline.py \
  > $OUT/cql_grammar.txt
ls $OUT/cql_grammar.txt


debug "Building CQL Grammar Railroad diagram"

  # | sed -f $SCRIPT_DIR_RELATIVE/grammar_utils/diagram_tweaks.txt \
cat $OUT/cql_grammar.txt \
  | $SCRIPT_DIR_RELATIVE/grammar_utils/compile_bottlecaps_railroad_diagram.sh \
  > $OUT/cql_grammar.railroad.html
ls $OUT/cql_grammar.railroad.html


debug "Building CQL Grammar Javascript Tree Sitter"

$SCRIPT_DIR_RELATIVE/grammar_utils/tree_sitter.py $OUT/cql_grammar.txt \
  > $OUT/cql_grammar.tree_sitter.js
python3 "$SCRIPT_DIR_RELATIVE/grammar_utils/test_tree_sitter.py" \
  --grammar "$OUT/cql_grammar.tree_sitter.js"
ls $OUT/cql_grammar.tree_sitter.js


debug "Building CQL Grammar Markdown article"

function operators_and_literals_section() {
  # use whole word match on these small replacements LS, RS, GE, LE, NE, EQEQ
  cat $CQL_ROOT_DIR/cql.y \
    | egrep "^%left|^%right|^%nonassoc" \
    | sed -e 's/%left //' -e 's/%right //' -e 's/%nonassoc //' -e 's/  *$//' \
    | $CQL_OUT_DIR/replacements
}

function statement_type_keywords_section() {
  cat $CQL_ROOT_DIR/cql.y |
  grep '%token [^<]' |        # Get only the lines starting with %token
  sed 's/%token //g' |        # Remove '%token ' from the start of each line
  tr ' ' '\n' |               # Put each token on a new line
  $CQL_OUT_DIR/replacements | # Apply our usual replacements
  sort |                      # Sort the tokens
  uniq |                      # Remove duplicates resulting from explicit string
                              # declarations (e.g., `%token NULL_ "NULL"`)
  grep '^"[A-Z@]' |           # Filter out operators present due to explicit
                              # string declarations (e.g., `%token EQEQ "=="`)
  tr '\n' ' ' |               # Group all tokens into a single line
  grep '' |                   # Restore the trailing newline
  fold -w 60 -s |             # Rewrap to a 60-column width
  sed 's/  *$//'              # Remove trailing spaces left by fold
}

function rules_section() {
  cat $OUT/cql_grammar_for_markdown.txt
}


cat <<EOF > $OUT/cql_grammar.md
---
title: "Appendix 2: CQL Grammar"
weight: 2
---
$(cat $SCRIPT_DIR_RELATIVE/grammar_utils/meta_licence_header.template.html)

What follows is taken from a grammar snapshot with the tree building rules removed.
It should give a fair sense of the syntax of CQL (but not semantic validation).


### Operators and Literals

These are in order of priority lowest to highest

\`\`\`
$(operators_and_literals_section)
\`\`\`

NOTE: The above varies considerably from the C binding order!!!

Literals:
\`\`\`
ID        /* a name */
STRLIT    /* a string literal in SQL format e.g. 'it''s sql' */
CSTRLIT   /* a string literal in C format e.g. "hello, world\n" */
BLOBLIT   /* a blob literal in SQL format e.g. x'12ab' */
INTLIT    /* decimal or hexadecimal integer literal, e.g. 123, 0xAB_CD */
LONGLIT   /* integer literal ending in L, or requiring a long, e.g. 1_000L */
REALLIT   /* decimal point or exponent, e.g. .5, 2., 2e3, 1_2.3_4e+5_6 */
\`\`\`

Numeric lexemes use the following patterns. Matching is case-insensitive, so
the hexadecimal prefix, hexadecimal digits, exponent marker, and long suffix
also accept their other case.

\`\`\`text
digit       = [0-9]
hex-digit   = [0-9A-F]
digits      = digit (_? digit)*
hex-digits  = hex-digit (_? hex-digit)*
exponent    = E [+-]? digits
integer     = digits | 0x hex-digits
long        = (digits | 0x hex-digits) L
real        = (digits "." digits? | "." digits) exponent? | digits exponent
\`\`\`

Spaces above separate pattern components; they are not part of the lexeme.
Unsuffixed integer magnitudes above 2147483647 are also returned as LONGLIT.
Integer range and signed hexadecimal bit-pattern rules are described in
[Numeric Literals](../03_expressions_fundamentals/#numeric-literals).

A single underscore is allowed only between adjacent digits. The lexer removes
these separators before conversion or storage in the AST. Consecutive or
misplaced underscores, incomplete exponents, and directly attached identifier
suffixes report \`invalid numeric literal\`; for example, \`1__2\`, \`0x_AB\`,
\`1e+_2\`, and \`12foo\` are invalid. Whitespace-separated aliases remain valid,
as in \`SELECT 12 foo;\`. An underscore-prefixed name such as \`_123\` is an
identifier, not a numeric literal.

### Statement/Type Keywords

\`\`\`
$(statement_type_keywords_section)
\`\`\`

### Rules

Note that in many cases the grammar is more generous than the overall language
and errors have to be checked on top of this, often this is done on purpose because
even when it's possible it might be very inconvenient to do checks with syntax.
For example the grammar cannot enforce non-duplicate ids in id lists,
but it could enforce non-duplicate attributes in attribute lists.
It chooses to do neither as they are easily done with semantic validation.
Thus the grammar is not the final authority on what constitutes a valid program but it's a good start.

\`\`\`
$(rules_section)
\`\`\`
EOF

rm -f $OUT/cql_grammar_for_markdown.txt >&2

debug "grammar output at $OUT/cql_grammar.md"

ls $OUT/cql_grammar.md

debug ""
