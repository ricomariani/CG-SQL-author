%option noyywrap yylineno case-insensitive never-interactive

%x at_inc

%{

/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

// In case there is any doubt, 'cql.l' is included in the license as well as
// the code flex generates from it.

#include "cql.y.h"
#include <stdint.h>
#include <stdarg.h>
#include <string.h>
#include <stdio.h>
#include <cql.h>
#include <charbuf.h>
#include <encoders.h>
#include <symtab.h>

#ifndef _MSC_VER

#include <libgen.h>

// standard shim for most linux builds

static char *Realpath(const char *relpath, char *absPathBuffer) {
  return realpath(relpath, absPathBuffer);
}

#else

// MSC has no useful realpath

static char *Realpath(const char *relpath, char *absPathBuffer) {
  // Check if the file exists before resolving
  if (_access(relpath, 0) != 0) {
    return NULL;  // File does not exist
  }

  // Resolve absolute path
  return _fullpath(absPathBuffer, relpath, _MAX_PATH);
}

#endif

// The APPLE version of dirname has different behavior than
// the Linux version and Windows doesn't have one.  This is
// used infrequently so we may as well just use a portable
// version.

cql_noexport char *Dirname(char *path) {
  if (path == NULL || *path == '\0') {
    return ".";  // Return current directory for empty paths
  }

  // Find last backslash or forward slash
  char *lastSlash = strrchr(path, '\\');
  if (!lastSlash) {
    lastSlash = strrchr(path, '/');
  }

  if (lastSlash) {
    if (lastSlash == path) {  // If the only slash is at the start (e.g., "/home")
      *(lastSlash + 1) = '\0';
    } else {
      *lastSlash = '\0';  // Truncate path at last slash
    }
  } else {
    return ".";  // No slash found, return current directory
  }

  return path;
}

void yyerror(const char *s, ...);
void line_directive(const char *);
char *Strdup(const char *);
int yylex_destroy(void);
void yyrestart(FILE *);
static CSTR last_doc_comment = NULL;

static bool_t cql_already_processed_file(CSTR);
static void cql_record_processed_file(CSTR);
static void cql_setup_ambient_path(CSTR);

#ifndef CQL_AMALGAM
// already in the headers in the amalgam
int fileno(FILE *);
#endif

// the lexer has unused functions and implicit conversions, not easily removed

#ifndef _MSC_VER

#pragma clang diagnostic ignored "-Wunused-function"
#pragma clang diagnostic ignored "-Wconversion"
#pragma clang diagnostic ignored "-Wmisleading-indentation"

#endif

// This gives us access to text of the last thing that looked like a doc
// comment.  We store these as the comments are processed and by the time we are
// reducing the procedure/table/column/view this is attached to the comment is long gone.
// Importantly the places these are used must ensure that a "reduce" happens
// before the next doc comment or it will be lost. In particular, the comment
// that is a associated with a table must be absorbed into the AST before
// the comments that are associated with columns.  In principle a doc comment can
// go anywhere a misc attribute can go because that's what it turns into.  In practice
// we only capture them for tables, columns, procedures, and views.
cql_noexport CSTR get_last_doc_comment() {
  CSTR result = last_doc_comment;
  last_doc_comment = NULL;
  return result;
}

static bool cql_builtins_processing = false;
// A caller-installed Flex buffer is borrowed. Buffers created for --in or
// stdin are ours, independently of whether the underlying FILE is borrowed.
static bool cql_delete_main_buffer = false;
static YY_BUFFER_STATE cql_main_buffer;
// Only files opened by --in transfer ownership here; never close yyin blindly,
// since it may be stdin, a caller's stream, or the most recent include stream.
static FILE *cql_owned_main_file;

// this remembers the directory in which we found the most recent file
// later paths are relative to this by default.  It points into the string
// pool (or is NULL); there is no fixed-size buffer here so include paths of
// any length are handled safely.
static CSTR ambient_path;

// Here we store the original input source, saving it in cql_main_buffer and
// then we set up the lexer to read from the text returned by cql_builtin_text()
// when that ends we will switch to the main buffer.
//
// There are many declarations in the builtin stream and it is much more
// economical to process those as text than to record the various ast fragments
// we would need (and they might change over time).
cql_noexport void cql_setup_for_builtins() {
  // Preserve the ownership captured before command parsing: an existing buffer
  // may be borrowed from the caller or owned because --in created it.
  if (YY_CURRENT_BUFFER) {
    cql_main_buffer = YY_CURRENT_BUFFER;
  }
  else {
    // The FILE is borrowed, but this newly allocated Flex buffer is ours.
    cql_main_buffer = yy_create_buffer(yyin ? yyin : stdin, YY_BUF_SIZE);
    cql_delete_main_buffer = true;
  }

  // add the builtin declares before we process the real input
  yy_scan_string(cql_builtin_text());
  cql_builtins_processing = true;

  // use the path part of the initial input file as the starting ambient path
  // this is the path that later @include directive paths will be relative to.
  if (!strcmp("<stdin>", current_file)) {
     ambient_path = NULL;
  }
  else {
    cql_setup_ambient_path(current_file);
  }
}

#define MAX_INCLUDES 10

typedef struct {
  // buf is the suspended parent; file is the owned child stream, not buf's
  // stream. Keep both so an early exit can release the entire include chain.
  YY_BUFFER_STATE buf;
  FILE *file;
  int32_t line_saved;
  char *filename_saved;
  CSTR ambient_saved;
} cql_include_state;

static cql_include_state cql_includes[MAX_INCLUDES];
static int cql_include_index = 0;

static symtab *processed_files;

// Called before command parsing so even a bad command line preserves a
// caller-installed buffer. With no --in, that buffer must remain borrowed.
// Cleanup also calls this after detaching/releasing the scanner buffers.
cql_noexport void cql_reset_open_includes() {
  ambient_path = NULL;
  cql_include_index = 0;
  cql_builtins_processing = false;
  cql_main_buffer = YY_CURRENT_BUFFER;
  cql_delete_main_buffer = false;
  // This points into the previous compilation's string pool.
  last_doc_comment = NULL;
  memset(cql_includes, 0, sizeof(cql_includes));
  if (processed_files) {
    symtab_delete(processed_files);
    processed_files = NULL;
  }
}

// Includes and builtins suspend buffers outside Flex's own stack. Consequently
// yylex_destroy alone leaks those parents, while blindly deleting every buffer
// would free the caller's borrowed input. Account for each role explicitly.
cql_noexport void cql_cleanup_open_includes() {
  YY_BUFFER_STATE current_buffer = YY_CURRENT_BUFFER;
  YY_BUFFER_STATE borrowed_buffer = cql_delete_main_buffer ? NULL : cql_main_buffer;

  // Detach the active buffer first. We delete owned buffers ourselves below;
  // this prevents Flex from deleting either a borrowed buffer or an owned one
  // a second time when we destroy its bookkeeping.
  if (current_buffer) {
    YY_CURRENT_BUFFER_LVALUE = NULL;
  }

  for (int32_t i = 0; i < cql_include_index; i++) {
     cql_include_state *inc = &cql_includes[i];
     // A failed include open leaves its saved parent as the current buffer.
     // Skip that alias and any borrowed main buffer; neither is ours to free
     // here. All other suspended parents were created by this compilation.
     if (inc->buf && inc->buf != current_buffer && inc->buf != borrowed_buffer) {
       if (inc->buf == cql_main_buffer) {
         // The main buffer can also be an include's parent. Consume that role
         // now so the separate main-buffer cleanup cannot delete it again.
         cql_main_buffer = NULL;
       }
       yy_delete_buffer(inc->buf);
     }
  }

  // An unused owned main buffer is not necessarily an include parent.
  if (cql_delete_main_buffer && cql_main_buffer && cql_main_buffer != current_buffer) {
    yy_delete_buffer(cql_main_buffer);
  }
  cql_main_buffer = NULL;

  // The current buffer may be an include, builtins, or main input. Only the
  // caller-installed main buffer survives; its caller can still delete it.
  if (current_buffer && current_buffer != borrowed_buffer) {
    yy_delete_buffer(current_buffer);
  }

  // No buffers remain on Flex's active stack. Release its stack allocation and
  // reset lexer state (including an interrupted @include start condition).
  yylex_destroy();

  // EOF already closed completed includes. Only interrupted child streams
  // remain in these frames; their buffers have now all been released.
  for (int32_t i = 0; i < cql_include_index; i++) {
    cql_include_state *inc = &cql_includes[i];
    if (inc->file) {
      fclose(inc->file);
      inc->file = NULL;
    }
  }

  if (cql_owned_main_file) {
    // This is separate from yyin, which may have changed during include lookup.
    fclose(cql_owned_main_file);
    cql_owned_main_file = NULL;
  }
  cql_reset_open_includes();
}

// --in transfers the opened FILE to the scanner, but does not transfer an
// already-installed caller buffer. yyrestart reuses that buffer when present.
cql_noexport void cql_set_input_file(FILE *file) {
  FILE *previous_file = cql_owned_main_file;
  if (!YY_CURRENT_BUFFER) {
    // yyrestart will create a buffer, so this compilation must release it.
    cql_delete_main_buffer = true;
  }
  // Restart before closing the previous stream so Flex cannot retain it as the
  // input backing the reused buffer. Repeated --in must not leak earlier files.
  yyrestart(file);
  cql_main_buffer = YY_CURRENT_BUFFER;
  cql_owned_main_file = file;

  // Replacing a stream ends our ownership of the old one. Reinstalling the
  // same stream must not close the file we have just selected.
  if (previous_file && previous_file != file) {
    fclose(previous_file);
  }
}

// Set the ambient path (the directory used to resolve later relative
// @include paths) to the directory portion of the given path.  The value is
// copied into the string pool (Strdup) so there is no fixed-size buffer to
// overflow; pool memory lives until the end of the run.  Dirname mutates its
// argument in place, so we operate on the pool copy.
static void cql_setup_ambient_path(CSTR path) {
  ambient_path = Dirname(Strdup(path));
}

// we're starting a new @include directive.  We'll need
// to record that this file has been seen (we don't allowed
// a file to be processed more than once).  We'll issue an
// error if we are nesting too deeply.  Otherwise we're going
// to update the stack of includes and set a new ambient path.

static void cql_setup_for_include(CSTR str) {
  if (!processed_files) {
    processed_files = symtab_new();
  }

  if (cql_include_index >= MAX_INCLUDES) {
    cql_error("%s:%d includes nested too deeply.\n", current_file, yylineno);
    cql_cleanup_and_exit(4);
  }

  cql_include_state *inc = &cql_includes[cql_include_index];

  inc->buf = YY_CURRENT_BUFFER;
  // Include lookup can fail or skip an already-processed file before opening
  // anything. Those frames must never inherit a FILE from an earlier include.
  inc->file = NULL;
  inc->line_saved = yylineno;
  inc->filename_saved = current_file;
  inc->ambient_saved = ambient_path;
  cql_include_index++;

  CHARBUF_OPEN(name);
  CHARBUF_OPEN(path);
  char resolved_path[PATH_MAX];  // PATH_MAX is defined in limits.h

  // first get the path as specified
  cg_decode_c_string_literal(str, &name);

  yyin = NULL;

  // second, prepend the ambient path if there is one
  bclear(&path);
  if (ambient_path && ambient_path[0]) {
    bprintf(&path, "%s/%s", ambient_path, name.ptr);
  }
  else {
    bprintf(&path, "%s", name.ptr);
  }

  // Next call Realpath to resolve the pathname to an absolute path

  CSTR opened_name = path.ptr;
  char *abspath = Realpath(path.ptr, resolved_path);
  if (abspath) {

    // skip the file if it's already been processed
    // the input is set to empty so we will just pop instantly
    if (cql_already_processed_file(abspath)) {
      yy_switch_to_buffer(yy_scan_string(""));
      goto done;
    }

    cql_setup_ambient_path(path.ptr);
    yyin = fopen(abspath, "r");
  }

  // if the path we tried, the ambient path, did not result in
  // a viable include stream then we try all the paths that were
  // specified on the command line.

  if (!yyin) {
     for (int i = 0; i < options.include_paths_count; i++) {
        bclear(&path);
        bprintf(&path, "%s/%s", options.include_paths[i], name.ptr);
        abspath = Realpath(path.ptr, resolved_path);
        if (abspath) {
          // as above, pop instantly if the file has already been processed.
          if (cql_already_processed_file(abspath)) {
            yy_switch_to_buffer(yy_scan_string(""));
            goto done;
          }

          cql_setup_ambient_path(path.ptr);
          yyin = fopen(path.ptr, "r");
          if (yyin) {
            opened_name = path.ptr;
            break;
          }
        }
     }
  }

  // if we got this far there's nothing to do, can't find the file
  // time to report an error.
  if (!yyin) {
     cql_error("%s:%d unable to open %s\n", current_file, yylineno, str);
     cql_cleanup_and_exit(1);
  }

  // we have a file and path now, so mark it as processed and make the buffer
  cql_record_processed_file(abspath);
  // Record ownership before switching buffers so cleanup can find this stream
  // independently of Flex's mutable yyin and the saved parent buffer.
  inc->file = yyin;
  yy_switch_to_buffer(yy_create_buffer(yyin, YY_BUF_SIZE));

done:

  // we have some buffer here, it may be empty.
  yylineno = 1;
  current_file = Strdup(opened_name);

  CHARBUF_CLOSE(path);
  CHARBUF_CLOSE(name);
}

// The builtin stream is ending, switch to the stored main buffer.
static void cql_finish_builtin_stream() {
  // when we read the end of the temporary buffer we switch to the main buffer
  cql_builtins_processing = false;
  yy_delete_buffer(YY_CURRENT_BUFFER);
  yy_switch_to_buffer(cql_main_buffer);
}

// stores absolute paths of the processed files
static void cql_record_processed_file(CSTR str) {
  Contract(processed_files);
  symtab_add(processed_files, Strdup(str), NULL);
}

// true if we've already scanned this file
static bool_t cql_already_processed_file(CSTR str) {
  Contract(processed_files);
  return !!symtab_find(processed_files, str);
}

#define INTEGER_LITERAL_DEFAULT    0
#define INTEGER_LITERAL_HEX        1
#define INTEGER_LITERAL_FORCE_LONG 2

static char *cql_numeric_literal_text(CSTR text) {
  char *result = Strdup(text);
  char *out = strchr(result, '_');
  if (out) {
    for (CSTR in = out; *in; in++) {
      if (*in != '_') {
        *out++ = *in;
      }
    }
    *out = 0;
  }
  return result;
}

// Decimal INT64_MAX+1 is retained so semantic analysis can recognize INT64_MIN.
// Hexadecimal literals describe unsigned 64-bit patterns, not magnitudes.
static int32_t cql_integer_literal_token(char *text, uint32_t flags) {
  bool_t is_hex = !!(flags & INTEGER_LITERAL_HEX);
  bool_t force_long = !!(flags & INTEGER_LITERAL_FORCE_LONG);

  if (force_long) {
    text[strlen(text) - 1] = 0;
  }

  uint64_t value = 0;
  uint32_t base = is_hex ? 16 : 10;
  CSTR digits = is_hex ? text + 2 : text;

  for (CSTR p = digits; *p; p++) {
    uint32_t digit;
    if (*p >= '0' && *p <= '9') {
      digit = (uint32_t)(*p - '0');
    }
    else if (*p >= 'a' && *p <= 'f') {
      digit = (uint32_t)(*p - 'a' + 10);
    }
    else {
      Contract(*p >= 'A' && *p <= 'F');
      digit = (uint32_t)(*p - 'A' + 10);
    }

    if (value > (UINT64_MAX - digit) / base) {
      yylval.sval = text;
      yyerror("integer literal out of range");
      return LONGLIT;
    }
    value = value * base + digit;
  }

  if (!is_hex && value > (uint64_t)INT64_MAX + 1) {
    yylval.sval = text;
    yyerror("integer literal out of range");
    return LONGLIT;
  }

  if (!is_hex && value == (uint64_t)INT64_MAX + 1) {
    // The existing unary-minus handlers recognize this exact spelling.
    text = Strdup("9223372036854775808");
  }

  yylval.sval = text;
  return !force_long && value <= INT32_MAX ? INTLIT : LONGLIT;
}

%}

stop [^A-Z_0-9]
sp [ \t]+
hex [0-9A-F]
d [0-9]

id [_A-Z][A-Z0-9_]*
qid `(``|[^`\n])*`
cstrlit \"(\\.|[^\\"\n])*\"
strlit '(''|[^']|\n)*'
digits {d}(_?{d})*
hexdigits {hex}(_?{hex})*
realexp E("+"|"-")?{digits}
reallit (({digits}"."({digits})?|"."{digits})({realexp})?|{digits}{realexp})

baddigits {d}[0-9_]*
badexp E("+"|"-")?[0-9_]+
badreal (({baddigits}"."[0-9_]*|"."{baddigits})({badexp})?|{baddigits}{badexp})

%%

@INCLUDE                         {
                                   BEGIN(at_inc);
                                   return BEGIN_INCLUDE;
                                 }
<at_inc>{sp}*
<at_inc>{cstrlit}                {
                                   cql_setup_for_include(yytext);
                                   BEGIN(INITIAL);
                                 }

@IFDEF                           { return AT_IFDEF; }
@IFNDEF                          { return AT_IFNDEF; }
@ELSE                            { return AT_ELSE; }
@ENDIF                           { return AT_ENDIF; }

@@BEGIN_INCLUDE@@                { return BEGIN_INCLUDE; }
@@END_INCLUDE@@                  { return END_INCLUDE; }
@ATTRIBUTE                       { return AT_ATTRIBUTE; }
@BEGIN_SCHEMA_REGION             { return AT_BEGIN_SCHEMA_REGION; }
@COLUMNS                         { return AT_COLUMNS; }
@CREATE                          { return AT_CREATE; }
@DECLARE_DEPLOYABLE_REGION       { return AT_DECLARE_DEPLOYABLE_REGION; }
@DECLARE_SCHEMA_REGION           { return AT_DECLARE_SCHEMA_REGION; }
@DELETE                          { return AT_DELETE; }
@DUMMY_DEFAULTS                  { return AT_DUMMY_DEFAULTS; }
@DUMMY_NULLABLES                 { return AT_DUMMY_NULLABLES; }
@DUMMY_SEED                      { return AT_DUMMY_SEED; }
@ECHO                            { return AT_ECHO; }
@EMIT_CONSTANTS                  { return AT_EMIT_CONSTANTS; }
@EMIT_ENUMS                      { return AT_EMIT_ENUMS; }
@EMIT_GROUP                      { return AT_EMIT_GROUP; }
@END_SCHEMA_REGION               { return AT_END_SCHEMA_REGION; }
@ENFORCE_NORMAL                  { return AT_ENFORCE_NORMAL; }
@ENFORCE_POP                     { return AT_ENFORCE_POP; }
@ENFORCE_PUSH                    { return AT_ENFORCE_PUSH; }
@ENFORCE_RESET                   { return AT_ENFORCE_RESET; }
@ENFORCE_STRICT                  { return AT_ENFORCE_STRICT; }
@EPONYMOUS                       { return AT_EPONYMOUS; }
@FILE                            { return AT_FILE; }
@ID                              { return AT_ID; }
@KEEP_TABLE_NAME_IN_ALIASES      { return AT_KEEP_TABLE_NAME_IN_ALIASES; }
@LINE                            { return AT_LINE; }
@MACRO_FILE                      { return AT_MACRO_FILE; }
@MACRO_LINE                      { return AT_MACRO_LINE; }
@MACRO                           { return AT_MACRO; }
@OP                              { return AT_OP; }
@PREVIOUS_SCHEMA                 { return AT_PREVIOUS_SCHEMA; }
@PROC                            { return AT_PROC; }
@RC                              { return AT_RC; }
@RECREATE                        { return AT_RECREATE; }
@SCHEMA_AD_HOC_MIGRATION         { return AT_SCHEMA_AD_HOC_MIGRATION; }
@SCHEMA_UPGRADE_SCRIPT           { return AT_SCHEMA_UPGRADE_SCRIPT; }
@SCHEMA_UPGRADE_VERSION          { return AT_SCHEMA_UPGRADE_VERSION; }
@SENSITIVE                       { return AT_SENSITIVE; }
@TEXT                            { return AT_TEXT; }
@TMP                             { return AT_TMP; }
@UNSUB                           { return AT_UNSUB; }
ABORT                            { return ABORT; }
ACTION                           { return ACTION; }
ADD                              { return ADD; }
AFTER                            { return AFTER; }
ALL                              { return ALL; }
ALTER                            { return ALTER; }
AND                              { return AND; }
ARGUMENTS                        { return ARGUMENTS; }
AS                               { return AS; }
ASC                              { return ASC; }
AUTOINCREMENT                    { return AUTOINCREMENT; }
BEFORE                           { return BEFORE; }
BEGIN                            { return BEGIN_; }
BETWEEN                          { return BETWEEN; }
BLOB                             { return BLOB; }
BOOL                             { return BOOL_; }
BY                               { return BY; }
CALL                             { return CALL; }
CASCADE                          { return CASCADE; }
CASE                             { return CASE; }
CAST                             { return CAST; }
CATCH                            { return CATCH; }
CHECK                            { return CHECK; }
CLOSE                            { return CLOSE; }
COLLATE                          { return COLLATE; }
COLUMN                           { return COLUMN; }
COMMIT                           { return COMMIT; }
CONST                            { return CONST; }
CONSTRAINT                       { return CONSTRAINT; }
CONTEXT{sp}COLUMN/{stop}         { return CONTEXT_COLUMN; }
CONTEXT{sp}TYPE/{stop}           { return CONTEXT_TYPE; }
CONTINUE                         { return CONTINUE; }
CREATE                           { return CREATE; }
CROSS                            { return CROSS; }
CTE_TABLES                       { return CTE_TABLES; }
CURRENT{sp}ROW/{stop}            { return CURRENT_ROW; }
CURSOR                           { return CURSOR; }
CURSOR{sp}HAS{sp}ROW/{stop}      { return CURSOR_HAS_ROW; }
DECLARE                          { return DECLARE; }
DEFAULT                          { return DEFAULT; }
DEFERRABLE                       { return DEFERRABLE; }
DEFERRED                         { return DEFERRED; }
DELETE                           { return DELETE; }
DESC                             { return DESC; }
DISTINCT                         { return DISTINCT; }
DISTINCTROW                      { return DISTINCTROW; }
DO                               { return DO; }
DROP                             { return DROP; }
ELSE                             { return ELSE; }
ELSE{sp}IF/{stop}                { return ELSE_IF; }
ENCODE                           { return ENCODE; }
END                              { return END; }
ENUM                             { return ENUM; }
EXCEPT                           { return EXCEPT; }
EXCLUDE{sp}CURRENT{sp}ROW/{stop} { return EXCLUDE_CURRENT_ROW; }
EXCLUDE{sp}GROUP/{stop}          { return EXCLUDE_GROUP; }
EXCLUDE{sp}NO{sp}OTHERS/{stop}   { return EXCLUDE_NO_OTHERS; }
EXCLUDE{sp}TIES/{stop}           { return EXCLUDE_TIES; }
EXCLUSIVE                        { return EXCLUSIVE; }
EXISTS                           { return EXISTS; }
EXPLAIN                          { return EXPLAIN; }
EXPR                             { return EXPR; }
FAIL                             { return FAIL; }
FALSE                            { return FALSE_; }
FETCH                            { return FETCH; }
FILTER                           { return FILTER; }
FIRST                            { return FIRST; }
FOLLOWING                        { return FOLLOWING; }
FOR                              { return FOR; }
FOREIGN                          { return FOREIGN; }
FOR{sp}EACH{sp}ROW/{stop}        { return FOR_EACH_ROW; }
FROM                             { return FROM; }
FUNC                             { return FUNC; }
FUNCTION                         { return FUNCTION; }
GLOB                             { return GLOB; }
GROUP                            { return GROUP; }
GROUPS                           { return GROUPS; }
HAVING                           { return HAVING; }
HIDDEN                           { return HIDDEN; }
IF                               { return IF; }
IGNORE                           { return IGNORE; }
IMMEDIATE                        { return IMMEDIATE; }
IN                               { return IN; }
INDEX                            { return INDEX; }
INITIALLY                        { return INITIALLY; }
INNER                            { return INNER; }
INOUT                            { return INOUT; }
INSERT                           { return INSERT; }
INSTEAD                          { return INSTEAD; }
INT                              { return INT_; }
INTEGER                          { return INTEGER; }
INTERFACE                        { return INTERFACE; }
INTERSECT                        { return INTERSECT; }
INTO                             { return INTO; }
IS                               { return IS; }
ISNULL                           { return ISNULL; }
IS{sp}FALSE/{stop}               { return IS_FALSE; }
IS{sp}NOT/{stop}                 { return IS_NOT; }
IS{sp}NOT{sp}FALSE/{stop}        { return IS_NOT_FALSE; }
IS{sp}NOT{sp}TRUE/{stop}         { return IS_NOT_TRUE; }
IS{sp}TRUE/{stop}                { return IS_TRUE; }
JOIN                             { return JOIN; }
KEY                              { return KEY; }
LAST                             { return LAST; }
LEAVE                            { return LEAVE; }
LEFT                             { return LEFT; }
LET                              { return LET; }
LIKE                             { return LIKE; }
LIMIT                            { return LIMIT; }
LONG                             { return LONG_; }
LONG_INT                         { return LONG_INT; }
LONG_INTEGER                     { return LONG_INTEGER; }
LOOP                             { return LOOP; }
MATCH                            { return MATCH; }
NO                               { return NO; }
NOT                              { return NOT; }
NOTHING                          { return NOTHING; }
NOTNULL                          { return NOTNULL; }
NOT{sp}BETWEEN/{stop}            { return NOT_BETWEEN; }
NOT{sp}DEFERRABLE/{stop}         { return NOT_DEFERRABLE; }
NOT{sp}GLOB/{stop}               { return NOT_GLOB; }
NOT{sp}IN/{stop}                 { return NOT_IN; }
NOT{sp}LIKE/{stop}               { return NOT_LIKE; }
NOT{sp}MATCH/{stop}              { return NOT_MATCH; }
NOT{sp}REGEXP/{stop}             { return NOT_REGEXP; }
NULL                             { return NULL_; }
NULLS                            { return NULLS; }
OBJECT                           { return OBJECT; }
OF                               { return OF; }
OFFSET                           { return OFFSET; }
ON                               { return ON; }
ON{sp}CONFLICT/{stop}            { return ON_CONFLICT; }
OR                               { return OR; }
ORDER                            { return ORDER; }
OUT                              { return OUT; }
OUTER                            { return OUTER; }
OVER                             { return OVER; }
PARTITION                        { return PARTITION; }
PRECEDING                        { return PRECEDING; }
PRIMARY                          { return PRIMARY; }
PRIVATE                          { return PRIVATE; }
PROC                             { return PROC; }
PROCEDURE                        { return PROCEDURE; }
QUERY_PARTS                      { return QUERY_PARTS; }
QUERY{sp}PLAN/{stop}             { return QUERY_PLAN; }
RAISE                            { return RAISE; }
RANGE                            { return RANGE; }
REAL                             { return REAL; }
RECURSIVE                        { return RECURSIVE; }
REFERENCES                       { return REFERENCES; }
REGEXP                           { return REGEXP; }
RELEASE                          { return RELEASE; }
RENAME                           { return RENAME; }
REPLACE                          { return REPLACE; }
RESTRICT                         { return RESTRICT; }
RETURN                           { return RETURN; }
RETURNING                        { return RETURNING; }
RIGHT                            { return RIGHT; }
ROLLBACK                         { return ROLLBACK; }
ROWID                            { return ROWID; }
ROWS                             { return ROWS; }
SAVEPOINT                        { return SAVEPOINT; }
SELECT                           { return SELECT; }
SELECT_CORE                      { return SELECT_CORE; }
SELECT_EXPR                      { return SELECT_EXPR; }
SET                              { return SET; }
SIGN{sp}FUNCTION/{stop}          { return SIGN_FUNCTION; }
STATEMENT                        { return STATEMENT; }
STMT_LIST                        { return STMT_LIST; }
SWITCH                           { return SWITCH; }
TABLE                            { return TABLE; }
TEMP                             { return TEMP; }
TEXT                             { return TEXT; }
THEN                             { return THEN; }
THROW                            { return THROW; }
TO                               { return TO; }
TRANSACTION                      { return TRANSACTION; }
TRIGGER                          { return TRIGGER; }
TRUE                             { return TRUE_; }
TRY                              { return TRY; }
TYPE                             { return TYPE; }
TYPE_CHECK                       { return TYPE_CHECK; }
UNBOUNDED                        { return UNBOUNDED; }
UNION                            { return UNION; }
UNION{sp}ALL/{stop}              { return UNION_ALL; }
UNIQUE                           { return UNIQUE; }
UPDATE                           { return UPDATE; }
UPSERT                           { return UPSERT; }
USING                            { return USING; }
VALUES                           { return VALUES; }
VAR                              { return VAR; }
VIEW                             { return VIEW; }
VIRTUAL                          { return VIRTUAL; }
WHEN                             { return WHEN; }
WHERE                            { return WHERE; }
WHILE                            { return WHILE; }
WINDOW                           { return WINDOW; }
WITH                             { return WITH; }
WITHOUT                          { return WITHOUT; }

"->"                             { return JEX1; }
"->>"                            { return JEX2; }
"!="                             { return NE_; }
"%="                             { return MOD_EQ; }
"&="                             { return AND_EQ; }
"*="                             { return MUL_EQ; }
"+="                             { return ADD_EQ; }
"-="                             { return SUB_EQ; }
"/="                             { return DIV_EQ; }
":="                             { return ASSIGN; }
"<<"                             { return LS; }
"<<="                            { return LS_EQ; }
"<="                             { return LE; }
"<>"                             { return NE; }
"=="                             { return EQEQ; }
">="                             { return GE; }
">>"                             { return RS; }
">>="                            { return RS_EQ; }
"|="                             { return OR_EQ; }
"||"                             { return CONCAT; }

0x{hexdigits}                    { return cql_integer_literal_token(cql_numeric_literal_text(yytext), INTEGER_LITERAL_HEX); }

0x{hexdigits}L                   { return cql_integer_literal_token(cql_numeric_literal_text(yytext), INTEGER_LITERAL_HEX | INTEGER_LITERAL_FORCE_LONG); }

{digits}                         { return cql_integer_literal_token(cql_numeric_literal_text(yytext), INTEGER_LITERAL_DEFAULT); }

{digits}L                        { return cql_integer_literal_token(cql_numeric_literal_text(yytext), INTEGER_LITERAL_FORCE_LONG); }

{reallit}                        { yylval.sval = cql_numeric_literal_text(yytext); return REALLIT; }
(0x[0-9A-F_]+L?|{baddigits}L?|{badreal}){id}? {
                                   yylval.sval = Strdup(yytext);
                                   yyerror("invalid numeric literal");
                                   return INTLIT;
                                 }
{qid}                            { yylval.sval = Strdup(yytext); return QID; }
{cstrlit}                        { yylval.sval = Strdup(yytext); return CSTRLIT; }
{strlit}                         { yylval.sval = Strdup(yytext); return STRLIT; }
X'({hex}{hex})*'                 { yylval.sval = Strdup(yytext); return BLOBLIT; }

[-+&~|^/%*(),.;!<>:=]            { return yytext[0]; }
\[                               { return yytext[0]; }
\]                               { return yytext[0]; }
\{                               { return yytext[0]; }
\}                               { return yytext[0]; }
{id}                             { yylval.sval = Strdup(yytext); return ID; }
[ \t\r\n]                        { YY_BREAK; }
\-\-.*                           { YY_BREAK; }

.                                { yyerror("Unexpected %s\n", yytext); }

^#\ {d}+\ \"[^"]*\".*            { line_directive(yytext); }
^\ *#line\ {d}+\ \"[^"]*\".*     { line_directive(yytext); }

"/*"                             { // sqlite supports C style comments... ignore those
                                   CHARBUF_OPEN(tmp);
                                   int c1 = 0, c2 = input();
                                   bool_t save_comment = false;
                                   if (c2 == '!' || c2 == '*') {
                                     save_comment = true;
                                     bputc(&tmp, '/');
                                     bputc(&tmp, '*');
                                   }
                                   for (;;) {
                                     if (c2 == EOF) break;
                                     if (save_comment) {
                                       bputc(&tmp, c2);
                                     }
                                     if (c1 == '*' && c2 == '/') break;
                                     c1 = c2;
                                     c2 = input();
                                   }
                                   if (save_comment) {
                                     CHARBUF_OPEN(strlit);
                                     cg_encode_c_string_literal(tmp.ptr, &strlit);
                                     last_doc_comment = Strdup(strlit.ptr);
                                     CHARBUF_CLOSE(strlit);
                                   }
                                   CHARBUF_CLOSE(tmp);
                                 }

<<EOF>>                          {
                                   if (cql_builtins_processing)  {
                                     cql_finish_builtin_stream();
                                   }
                                   else if (!cql_include_index) {
                                     // Defer main-buffer disposal to cleanup,
                                     // which knows whether it is owned or borrowed.
                                     yyterminate();
                                   }
                                   else {
                                     yy_delete_buffer(YY_CURRENT_BUFFER);
                                     cql_include_state *inc = &cql_includes[--cql_include_index];
                                     // The child buffer is gone, so close its
                                     // owned stream before restoring the parent.
                                     // Skipped duplicate includes have no FILE.
                                     if (inc->file) {
                                       fclose(inc->file);
                                       inc->file = NULL;
                                     }
                                     yy_switch_to_buffer(inc->buf);
                                     yylineno = inc->line_saved;
                                     current_file = inc->filename_saved;
                                     ambient_path = inc->ambient_saved;
                                     return END_INCLUDE;
                                   }
                                 }
