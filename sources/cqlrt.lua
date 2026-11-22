--[[
Copyright (c) Meta Platforms, Inc. and affiliates.

This source code is licensed under the MIT license found in the
LICENSE file in the root directory of this source tree.
--]]

-- the built in version of sqlite is compiled without this enable_load_extenion (via -DOMIT...)
-- so we will get this error
-- dlopen(/usr/local/lib/lua/5.4/lsqlite3.so, 0x0006): symbol not found in flat namespace '_sqlite3_enable_load_extension'
-- use the brew version instead

package.loadlib("/usr/local/opt/sqlite/lib/libsqlite3.dylib","*")
sqlite3 = require('lsqlite3')

-- CQLABI marks entry points callable from CQL, as in cqlrt_common.h.
-- Cursor parameters expand to a row, type string, and field-name table here.
-- Transaction procedures take a database and return the result code first.

-- we know about these codes, everything else is some error
CQL_OK = sqlite3.OK
CQL_ERROR = sqlite3.ERROR
CQL_DONE = sqlite3.DONE
CQL_ROW = sqlite3.ROW

CQL_ENCODED_TYPE_BOOL_NOTNULL = string.byte("F", 1)
CQL_ENCODED_TYPE_INT_NOTNULL = string.byte("I", 1)
CQL_ENCODED_TYPE_LONG_NOTNULL = string.byte("L", 1)
CQL_ENCODED_TYPE_DOUBLE_NOTNULL = string.byte("D", 1)
CQL_ENCODED_TYPE_STRING_NOTNULL = string.byte("S", 1)
CQL_ENCODED_TYPE_BLOB_NOTNULL = string.byte("B", 1)
CQL_ENCODED_TYPE_OBJECT_NOTNULL = string.byte("O", 1)
CQL_ENCODED_TYPE_BOOL = string.byte("f", 1)
CQL_ENCODED_TYPE_INT = string.byte("i", 1)
CQL_ENCODED_TYPE_LONG = string.byte("l", 1)
CQL_ENCODED_TYPE_DOUBLE = string.byte("d", 1)
CQL_ENCODED_TYPE_STRING = string.byte("s", 1)
CQL_ENCODED_TYPE_BLOB = string.byte("b", 1)
CQL_ENCODED_TYPE_OBJECT = string.byte("o", 1)

-- stored box data types that align with the semnatic types
CQL_DATA_TYPE_NULL = 0
CQL_DATA_TYPE_INT32 = 1
CQL_DATA_TYPE_INT64 = 2
CQL_DATA_TYPE_DOUBLE = 3
CQL_DATA_TYPE_BOOL = 4
CQL_DATA_TYPE_STRING = 5
CQL_DATA_TYPE_BLOB = 6
CQL_DATA_TYPE_OBJECT = 7
CQL_DATA_TYPE_CORE = 63
CQL_DATA_TYPE_ENCODED = 64
CQL_DATA_TYPE_NOT_NULL = 128

cql_data_type_decode = {
  [CQL_ENCODED_TYPE_BOOL_NOTNULL] = CQL_DATA_TYPE_BOOL | CQL_DATA_TYPE_NOT_NULL,
  [CQL_ENCODED_TYPE_INT_NOTNULL] = CQL_DATA_TYPE_INT32 | CQL_DATA_TYPE_NOT_NULL,
  [CQL_ENCODED_TYPE_LONG_NOTNULL] = CQL_DATA_TYPE_INT64 | CQL_DATA_TYPE_NOT_NULL,
  [CQL_ENCODED_TYPE_DOUBLE_NOTNULL] = CQL_DATA_TYPE_DOUBLE | CQL_DATA_TYPE_NOT_NULL,
  [CQL_ENCODED_TYPE_STRING_NOTNULL] = CQL_DATA_TYPE_STRING | CQL_DATA_TYPE_NOT_NULL,
  [CQL_ENCODED_TYPE_BLOB_NOTNULL] = CQL_DATA_TYPE_BLOB | CQL_DATA_TYPE_NOT_NULL,
  [CQL_ENCODED_TYPE_OBJECT_NOTNULL] = CQL_DATA_TYPE_OBJECT | CQL_DATA_TYPE_NOT_NULL,
  [CQL_ENCODED_TYPE_BOOL] = CQL_DATA_TYPE_BOOL,
  [CQL_ENCODED_TYPE_INT] = CQL_DATA_TYPE_INT32,
  [CQL_ENCODED_TYPE_LONG] = CQL_DATA_TYPE_INT64,
  [CQL_ENCODED_TYPE_DOUBLE] = CQL_DATA_TYPE_DOUBLE,
  [CQL_ENCODED_TYPE_STRING] = CQL_DATA_TYPE_STRING,
  [CQL_ENCODED_TYPE_BLOB] = CQL_DATA_TYPE_BLOB,
  [CQL_ENCODED_TYPE_OBJECT] = CQL_DATA_TYPE_OBJECT
}

CQL_BLOB_TYPE_BOOL   = 0  -- always big endian format in the blob
CQL_BLOB_TYPE_INT32  = 1  -- always big endian format in the blob
CQL_BLOB_TYPE_INT64  = 2  -- always big endian format in the blob
CQL_BLOB_TYPE_FLOAT  = 3  -- always IEEE 754 "double" (8 bytes) format in the blob
CQL_BLOB_TYPE_STRING = 4  -- string field in a blob
CQL_BLOB_TYPE_BLOB   = 5  -- blob field in a blob
CQL_BLOB_TYPE_ENTITY = 6  -- Reserved in case object support is needed; Currently unused.

-- each statment can have optional data associated with it
cql_stmt_data = {}
cql_stmt_meta = {}
setmetatable(cql_stmt_data, cql_stmt_meta)

-- the keys will be statements, data lives only as long as the statement does
cql_stmt_meta.__mode = "k"

-- The keys will be object ids (numbers) the values are statements
-- Data lives only as long as the statement.  We have to do this
-- two step funny business so that we can go from an object id to a statement
-- and then from the statement to the values for the id with everything
-- weak on the statement
cql_id_binding = {}
cql_id_binding_meta = {}
setmetatable(cql_id_binding, cql_id_binding_meta)
cql_id_binding_meta.__mode = "kv"

-- each binding gets its own id, with 2^64 and at one per ns we would
-- wrap around every 150 years... by which time wrapping is pretty safe
cql_next_id = 0;

-- the whole point of this function is to assign the value to the statement
-- in such a way that it will not be strongly held when when the statement is gone
function cql_set_aux_value_for_stmt(stmt, value)
  -- if we ever want to be multi-threaded this has to be interlocked
  cql_next_id = cql_next_id + 1

  id = cql_next_id
  cql_id_binding[id] = stmt
  if cql_stmt_data[stmt] == nil then
    cql_stmt_data[stmt] = {}
  end
  -- this value will go away when the stmt goes away
  cql_stmt_data[stmt][id] = value
  return id
end

function cql_get_aux_value_for_id(id)
  -- get the statement if it exists, get statement data if it exists
  -- these are weak so it's possible to ask after the statement expired
  -- this isn't fatal but we need to give nil back in those cases
  local stmt = cql_id_binding[id]
  if stmt ~= nil then
     local stmt_data = cql_stmt_data[stmt]
     if stmt_data ~= nil then
        return stmt_data[id]
     end
  end
  return nil
end

-- cql_printf is the SQLite printf and it is far too expensive for general use
-- use only when demanded by printf function calls
-- CQLABI
function printf(...)
  io.write(cql_printf(...))
end

function cql_is(x,y)
   if x == nil and y == nil then
     return true;
   end

   if x == y then
     return true
   end

   -- normalize bools to 0/1 for comparison
   if x == true then x = 1 end;
   if x == false then x = 0 end;
   if y == true then y = 1 end;
   if y == false then y = 0 end;

   return x == y
end

function cql_is_not(x,y)
  return not cql_is(x,y)
end

function cql_eq(x,y)
  if x == nil or y == nil then
    return nil
  else
    return x == y
  end
end

function cql_blob_eq(x,y)
  -- identity comparison for now
  return cql_eq(x,y)
end

function cql_blob_is_eq(x,y)
  -- identity comparison for now
  return x == y
end

-- CQLABI
cql_blob_equal = cql_blob_is_eq

-- Match strcmp's byte order and terminator semantics, independently of locale.
-- CQLABI
function cql_string_compare(s1, s2)
  local i = 1
  while true do
    local b1 = string.byte(s1, i) or 0
    local b2 = string.byte(s2, i) or 0
    if b1 ~= b2 or b1 == 0 then
      return b1 - b2
    end
    i = i + 1
  end
end

-- CQLABI
function cql_string_equal(s1, s2)
  if s1 == nil or s2 == nil then
    return s1 == s2
  end
  return cql_string_compare(s1, s2) == 0
end

function cql_ne(x,y)
  if x == nil or y == nil then
    return nil
  else
    return x ~= y
  end
end

function cql_blob_ne(x,y)
  -- identity comparison for now
  return cql_ne(x,y)
end

function cql_blob_is_ne(x,y)
  -- identity comparison for now
  return x ~= y
end

function cql_ge(x,y)
  if x == nil or y == nil then
    return nil
  else
    return x >= y
  end
end

function cql_gt(x,y)
  if x == nil or y == nil then
    return nil
  else
    return x > y
  end
end

function cql_le(x,y)
  if x == nil or y == nil then
    return nil
  else
    return x <= y
  end
end

function cql_lt(x,y)
  if x == nil or y == nil then
    return nil
  else
    return x < y
  end
end

function cql_logical_and(x,y)
  if cql_is_false(x) or cql_is_false(y) then
    return false;
  elseif x == nil or y == nil then
    return nil
  else
    return true
  end
end

function cql_logical_or(x,y)
  if cql_is_true(x) or cql_is_true(y) then
    return true
  elseif x == nil or y == nil then
    return nil
  else
    return false
  end
end

function cql_shortcircuit_and(x,y)
  if cql_is_false(x) then
    return false
  else
    return cql_logical_and(x, y())
  end
end

function cql_shortcircuit_or(x,y)
  if cql_is_true(x) then
    return true
  else
    return cql_logical_or(x, y())
  end
end

function cql_add(x,y)
  if x == nil or y == nil then
    return nil
  else
    return x + y;
  end
end

function cql_sub(x,y)
  if x == nil or y == nil then
    return nil
  else
    return x - y;
  end
end

function cql_mul(x,y)
  if x == nil or y == nil then
    return nil
  else
    return x * y;
  end
end

function cql_div(x,y)
  if x == nil or y == nil then
    return nil
  else
    return x / y;
  end
end

function cql_idiv(x,y)
  if x == nil or y == nil then
    return nil
  end

  -- Correct floor division toward zero without negating INT64_MIN.
  local quotient = x // y
  if (x < 0) ~= (y < 0) and x % y ~= 0 then
    quotient = quotient + 1
  end
  return quotient
end

function cql_mod(x,y)
  if x == nil or y == nil then
    return nil
  end

  -- Match the dividend's sign without negating INT64_MIN.
  local remainder = x % y
  if remainder ~= 0 and (x < 0) ~= (y < 0) then
    remainder = remainder - y
  end
  return remainder
end

function cql_lshift(x,y)
  if x == nil or y == nil then
    return nil
  else
    return x << y;
  end
end

function cql_rshift(x,y)
  if x == nil or y == nil then
    return nil
  else
    return x >> y;
  end
end

function cql_bin_and(x,y)
  if x == nil or y == nil then
    return nil
  else
    return x & y;
  end
end

function cql_bin_or(x,y)
  if x == nil or y == nil then
    return nil
  else
    return x | y;
  end
end

function cql_is_true(x)
  return x ~= nil and x ~= 0 and x ~= false;
end

function cql_is_not_true(x)
  return x == nil or x == 0 or x == false;
end

function cql_is_false(x)
  return x == 0 or x == false
end

function cql_is_not_false(x)
  return x ~= 0 and x ~= false
end

function cql_not_like(x,y)
  return cql_unary_not(cql_like(x,y))
end

function cql_like(x, y)
  if x == nil or y == nil then
    return nil
  end

  local db = sqlite3.open_memory()
  local stmt = db:prepare("SELECT ? LIKE ?")
  stmt:bind(1, x);
  stmt:bind(2, y);
  stmt:step()
  local result = stmt:get_value(0)
  stmt:finalize()
  db:close()
  return cql_to_bool(result)
end;

-- As in sqlite3_strlike, zero means a match.
-- CQLABI
function cql_string_like(value, pattern)
  return cql_like(value, pattern) and 0 or 1
end

function cql_unary_sign(x)
  if x == nil then return nil end
  if x == true then return 1 end
  if x == false then return 0 end
  if x < 0 then return -1 end
  if x > 0 then return 1 end
  return 0
end

function cql_unary_not(x)
  if x == nil then return nil end
  return not x
end

function cql_unary_uminus(x)
  if x == nil then return nil end
  return -x
end

function cql_unary_abs(x)
  if x == nil then return nil end
  if x == true then return true end
  if x == false then return false end
  if x < 0 then return -x end
  return x
end

function cql_to_num(b)
  if b == nil then return nil; end
  if b then return 1 end;
  return 0
end

function cql_to_bool(n)
  if n == nil then return nil; end
  if n == false then return false end
  return n ~= 0;
end

function cql_clone_row(row)
  local result = {}
  local k
  local v

  for k, v in pairs(row) do
    result[k] = v
  end
  return result
end

local function cql_valid_utf8_sequence(str, i)
  local c = str:byte(i)
  local len
  if c >= 0xc0 and c <= 0xdf then len = 2
  elseif c >= 0xe0 and c <= 0xef then len = 3
  elseif c >= 0xf0 and c <= 0xf7 then len = 4
  else return 0 end

  if i + len - 1 > #str then return 0 end
  local codepoint = c & (0x7f >> len)
  for j = i + 1, i + len - 1 do
    local next_byte = str:byte(j)
    if next_byte < 0x80 or next_byte > 0xbf then return 0 end
    codepoint = (codepoint << 6) | (next_byte & 0x3f)
  end
  local next_byte = str:byte(i + len)
  if next_byte and next_byte >= 0x80 and next_byte <= 0xbf then return 0 end

  if len == 2 and codepoint < 0x80 then return 0 end
  if len == 3 and (codepoint < 0x800 or (codepoint >= 0xd800 and codepoint <= 0xdfff)) then return 0 end
  if len == 4 and (codepoint < 0x10000 or codepoint > 0x10ffff) then return 0 end
  return len
end

local cql_json_escapes = {
  [34] = '\\\"',
  [92] = '\\\\',
  [8] = '\\b',
  [12] = '\\f',
  [10] = '\\n',
  [13] = '\\r',
  [9] = '\\t',
}

-- CQLABI
function cql_create_json_escaped_str(value)
  local result = {}
  local i = 1
  while i <= #value do
    local c = value:byte(i)
    local len = c >= 0x80 and cql_valid_utf8_sequence(value, i) or 0
    if len > 1 then
      result[#result + 1] = value:sub(i, i + len - 1)
      i = i + len
    else
      if cql_json_escapes[c] then
        result[#result + 1] = cql_json_escapes[c]
      elseif c < 32 or c >= 0x80 then
        result[#result + 1] = string.format("\\u%04x", c)
      else
        result[#result + 1] = string.char(c)
      end
      i = i + 1
    end
  end
  return table.concat(result)
end

-- CQLABI
function cql_get_blob_size(blob)
  return #blob
end

-- this needs better error handling
-- the normal SQLite printf is not exposed to lua so we emulate it with a select statement
-- this is not cheap... but it's the only compatible choice
function cql_printf(...)
  args = {...}
  -- no args, empty string result
  if #args == 0 or args[1] == "" then return "" end

  cmd = "select printf(?"
  for i= 2, #args do cmd = cmd .. ",?" end;
  cmd = cmd .. ");"

  -- dummy database
  local db = sqlite3.open_memory()
  local stmt = db:prepare(cmd)
  for i= 1, #args
  do
    stmt:bind(i, args[i])
  end;
  local rc = stmt:step()
  if rc ~= sqlite3.ROW then
    local message = db:errmsg()
    stmt:finalize()
    db:close()
    error(message)
  end
  local result = stmt:get_value(0)
  stmt:finalize()
  db:close()
  -- Some SQLite versions return NULL for an empty formatted result.
  return result or ""
end

function cql_finalize_stmt(stmt)
  if stmt ~= nil then
    stmt:finalize()
  end
end

function cql_prepare(db, sql)
  local stmt = db:prepare(sql)
  return db:errcode(), stmt
end

function cql_get_value(stmt, col)
  return stmt:get_value(col)
end

function cql_no_rows_stmt(db, sql)
  return cql_prepare(db, "select 1 where 0")
end

function cql_step(stmt)
  return stmt:step()
end

function cql_reset_stmt(stmt)
  return stmt:reset()
end

function cql_exec(db, sql)
  return db:exec(sql)
end

function cql_bind_one(stmt, bind_index, value, code)
  if value == nil then
    rc = stmt:bind(bind_index, nil)
  elseif code == CQL_ENCODED_TYPE_OBJECT or code == CQL_ENCODED_TYPE_OBJECT_NOTNULL then
    rc = stmt:bind(bind_index, cql_set_aux_value_for_stmt(stmt, value))
  elseif code == CQL_ENCODED_TYPE_BLOB or code == CQL_ENCODED_TYPE_BLOB_NOTNULL then
    rc = stmt:bind_blob(bind_index, value)
  else
    rc = stmt:bind(bind_index, value)
  end
  return rc;
end

function cql_multibind(db, stmt, types, ...)
  -- values to bind come in as varargs
  local rc = sqlite3.OK
  local count = select('#', ...)
  for i = 1, count
  do
    local code = string.byte(types, i, i)
    local column = select(i,...)
    rc = cql_bind_one(stmt, i, column, code)
    if rc ~= sqlite3.OK then break end
  end;

  return rc
end

function cql_prepare_var(db, frag_count, frag_preds, frags)
  sql = ""
  for i = 1, frag_count
  do
     if frag_preds == nil or frag_preds[i-1] then
       sql = sql .. frags[i]
     end
  end
  local stmt = db:prepare(sql)
  return db:errcode(), stmt
end

function cql_exec_var(db, frag_count, frag_preds, frags)
  sql = ""
  for i = 1, frag_count
  do
     if frag_preds == nil or frag_preds[i-1] then
       sql = sql .. frags[i]
     end
  end
  return db:exec(sql)
end

function cql_multibind_var(db, stmt, bind_count, bind_preds, types, ...)
  -- values to bind come in as varargs
  local bind_index = 1
  local rc = sqlite3.OK
  local count = select('#', ...)
  for i = 1, count
  do
    if bind_preds[i-1] then
      local code = string.byte(types, i, i)
      local column = select(i,...)
      rc = cql_bind_one(stmt, bind_index, column, code)
      if rc ~= sqlite3.OK then break end
      bind_index = bind_index + 1
    end
  end;
  return rc
end

cql_disable_tracing = false

function cql_error_trace(rc, db)
  if cql_disable_tracing then
    return
  end

  if db:errcode() ~= 0 then
    print("err: ", rc, "db info:", db:errcode(), db:errmsg())
  else
    print("err: ", rc, "thrown exception")
  end
end

function cql_empty_cursor(result, types, columns)
  local byte
  local data

  for i = 1, #columns
  do
      byte = string.byte(types, i)
      data = nil;
      if byte == CQL_ENCODED_TYPE_BOOL_NOTNULL then
        data = false
      elseif byte == CQL_ENCODED_TYPE_INT_NOTNULL then
        data = 0
      elseif byte == CQL_ENCODED_TYPE_LONG_NOTNULL then
        data = 0
      elseif byte == CQL_ENCODED_TYPE_DOUBLE_NOTNULL then
        data = 0.0
      end
      result[columns[i]] = data
  end
  result._has_row_ = false
end

function cql_multifetch(stmt, result, types, columns)
  result._has_row_ = false
  rc = stmt:step()
  if rc ~= sqlite3.ROW then
    cql_empty_cursor(result, types, columns)
  else
    for i = 1, stmt:columns()
    do
      local data = stmt:get_value(i-1)
      local code = string.byte(types, i, i)

      if code == CQL_ENCODED_TYPE_DOUBLE or code == CQL_ENCODED_TYPE_DOUBLE_NOTNULL then
        data = cql_to_float(data)
      elseif code == CQL_ENCODED_TYPE_BOOL or code == CQL_ENCODED_TYPE_BOOL_NOTNULL then
        data = cql_to_bool(data)
      end

      result[columns[i]] = data
    end

    result._has_row_ = true
  end

  return rc
end

function cql_autodrop(db, autodrops)
  -- best effort, return codes are ignored
  for i = 1, #autodrops
  do
    tab = autodrops[i]
    cql_exec_internal(db, "drop table if exists "..tab)
  end
end

function cql_fetch_all_rows(stmt, types, columns)
  local rc
  local result_set = {}

  repeat
    local result = {}
    rc = cql_multifetch(stmt, result, types, columns)
    if rc ~= sqlite3.ROW then break end;
    table.insert(result_set, result)
  until false

  if rc ~= sqlite3.DONE then
     result_set = nil
  else
     rc = sqlite3.OK
  end

  return rc, result_set
end

function cql_to_integer(num)
  if num == true then return 1 end
  if num == false then return 0 end
  if num == nil then return nil end
  -- CQL/SQLite truncate toward zero; floor alone rounds negative fractions away.
  return num < 0 and math.ceil(num) or math.floor(num);
end;

function cql_to_float(num)
  if num == true then return 1.0 end
  if num == false then return 0.0 end
  if num == nil then return nil end
  return 0.0 + num;
end;

function cql_to_bool(num)
  if num == false then return false end
  if num == nil then return nil end
  return num ~= 0
end;

function cql_contract_argument_notnull(arg, index)
  if arg == nil then
    print("arg is null -- index", index)
    exit_on_error();
  end
end

function cql_contract(b)
  if cql_is_false(b) then
    print("contract violation");
    exit_on_error();
  end
end

-- CQLABI
function cql_partition_create()
  return {};
end;

-- Encode cursor field VALUES, in the order given by fields, as a Lua table key.
-- cql_partition_cursor uses this key to group child rows, and
-- cql_extract_partition uses it to find the group for a parent's key cursor.
-- These calls appear in compiler-generated parent/child result-set assembly
-- and can also be made explicitly by CQL code. cql_cursor_hash shares the
-- encoding as input to its hash; this is not a persisted serialization format.
--
-- Partition tables use the encoded string directly, without a subsequent
-- cursor-equality check. An encoding collision would therefore merge unrelated
-- groups and give a parent another parent's children. Hash collisions are
-- permissible for cql_cursor_hash, but encoding collisions are not permissible
-- for partition lookup.
--
-- The inputs are application/database values, not identifier spellings. TEXT
-- and BLOB values can contain colons, digits, marker-looking text, and zero
-- bytes, so no chosen separator alone can establish field boundaries. For
-- example, joining with ":" makes ("a:b", "c") and ("a", "b:c") identical.
-- Instead, each non-NULL field is byte_length:value. The length determines
-- exactly where its payload ends and the next field begins, regardless of
-- payload contents. Lua string lengths count bytes, including embedded zeroes.
-- There is no need to escape or otherwise change TEXT/BLOB payload bytes.
--
-- NULL is the standalone marker N, where a non-NULL field starts with decimal
-- length digits. Thus NULL, empty text (0:), and literal "nil" (3:nil) remain
-- distinct. Literal "N" is also unambiguous (1:N).
--
-- Callers compare keys of the same cursor shape: corresponding fields have
-- the same declared CQL types and order, though their names may differ.
-- Consequently this encoding needs no type tags or field names; it is not a
-- general cross-schema value encoding. Numeric spellings must still preserve
-- distinct values and agree for equal Lua integer/float representations.
function cql_make_str_key(key_table, fields)
  local key = ""
  for i = 1, #fields
  do
    local value = key_table[fields[i]]
    if value == nil then
      -- Non-NULL fields start with a byte length, so this marker is distinct.
      key = key .. "N"
    else
      if type(value) == "number" then
        -- A CQL REAL can arrive as either a Lua integer or float. Equal values
        -- such as 1 and 1.0 must select the same partition and hash identically.
        -- math.tointeger succeeds only for exactly representable integers in
        -- range; tostring then preserves every digit of a full-width LONG.
        -- Converting all numbers to floats would collapse adjacent LONGs above
        -- 2^53. For other doubles, 17 significant digits preserve distinct
        -- finite values that Lua's default tostring rounding could collapse.
        local integer = math.tointeger(value)
        if integer ~= nil then
          value = tostring(integer)
        else
          value = string.format("%.17g", value)
        end
      else
        value = tostring(value)
      end
      key = key .. #value .. ":" .. value
    end
  end
  return key
end

function cql_hash_string(str)
  local hash = 0;
  local len = #str
  for i=1, len
  do
    byte = string.byte(str, i);
    hash = ((hash << 5) | (hash >> 59)) ~ byte;
  end
  return hash
end

-- CQLABI
function cql_cursor_hash(key, key_types, key_fields)
  if key == nil or not key._has_row_ then
     return 0
  end

  return cql_hash_string(cql_make_str_key(key, key_fields))
end

-- CQLABI
function cql_cursors_equal(k1, k1_types, k1_fields, k2, k2_types, k2_fields)
  if k1_types ~= k2_types then return false end
  if k1 == nil and k2 == nil then return true end
  if k1 == nil or k2 == nil then return false end
  if (not k1._has_row_) and not k2._has_row_ then return true end
  if (not k1._has_row_) or not k2._has_row_ then return false end
  if #k1 ~= #k2 then return false end

  for k,v in pairs(k1)
  do
     if v ~= k2[k] then return false end
  end

  return true
end

-- CQLABI
function cql_cursor_diff_index(k1, k1_types, k1_fields, k2, k2_types, k2_fields)
  -- one has a row and the other doesn't
  if k1._has_row_ ~= k2._has_row_ then
    return -2
  end;

  -- both empty is a match
  if not k1._has_row_ then
    return -1
  end

  if #k1 ~= #k2 then
    print("cursor column count doesn't match first:"..#k1.." second:"..#k2)
    exit_on_error();
  end

  for i = 1, #k1_fields
  do
    k = k1_fields[i]
    if k2_fields[i] ~= k then
      print("cursor field names don't match first:"..k.." second:"..k2_fields[i])
      exit_on_error();
    end

    if k1[k] ~= k2[k] then
      return i-1
    end
  end

  return -1
end

-- CQLABI
function cql_cursor_diff_col(k1, k1_types, k1_fields, k2, k2_types, k2_fields)
  if (not k1._has_row_) and not k2._has_row_ then
    return nil
  end
  if k1._has_row_ ~= k2._has_row_ then
    return "_has_row_"
  end
  if #k1 ~= #k2 then
    return "$error_field_counts_do_not_match"
  end

  for i = 1, #k1_fields
  do
    k = k1_fields[i]
    if k2_fields[i] ~= k then
      return "$error_field_names_differ"
    end

    if k1[k] ~= k2[k] then
      return k
    end
  end

  return nil
end

-- CQLABI
function cql_cursor_diff_val(k1, k1_types, k1_fields, k2, k2_types, k2_fields)
  local i = cql_cursor_diff_index(k1, k1_types, k1_fields, k2, k2_types, k2_fields)

  if i == -1 then
     return nil
  end

  if i == -2 then
    return "column:_has_row_ c1:"..tostring(k1._has_row_).." c2:"..tostring(k2._has_row_)
  end

  -- field offsets are all 1 based in lua, fix that
  i = i + 1

  local code = string.byte(k1_types, i, i)
  local value1 = k1[k]
  local value2 = k2[k]

  return "column:"..k..
      " c1:"..cql_format_one_field(code, value1)..
      " c2:"..cql_format_one_field(code, value2)
end

-- CQLABI
function cql_partition_cursor(partition, key, key_types, key_fields, cursor, cursor_types, cursor_fields)
  if not cursor._has_row_ then return false end
  key = cql_make_str_key(key, key_fields)
  cursor = cql_clone_row(cursor)
  if partition[key] ~= nil then
     table.insert(partition[key], cursor)
  else
     partition[key] = {cursor}
  end
  return true
end;

-- CQLABI
function cql_extract_partition(partition, key, key_types, key_fields)
  key = cql_make_str_key(key, key_fields)
  if partition[key] ~= nil then
     return partition[key]
  else
     if partition.__empty__ == nil then
       partition.__empty__ = {}
     end
     return partition.__empty__
  end
end

-- Schema upgrader only. The global starts nil and is cleared after
-- upgrade, so CQL parameters stay nullable. Operations require initialization;
-- contracts distinguish misuse from an absent facet in an initialized table.
-- CQLABI
function cql_facets_create()
  return {}
end

-- CQLABI
function cql_facet_find(facets, facet)
   cql_contract(facets ~= nil)
   local result = facets[facet]
   if result ~= nil then
     return result
   else
     return -1
   end
end

-- CQLABI
function cql_facet_upsert(facets, facet, value)
   cql_contract(facets ~= nil)
   local added = facets[facet] == nil
   facets[facet] = value
   return added
end

-- CQLABI
function cql_facet_add(facets, facet, value)
   cql_contract(facets ~= nil)
   if facets[facet] ~= nil then return false end
   facets[facet] = value
   return true
end

-- CQLABI
function cql_string_dictionary_create()
  return {}
end

-- CQLABI
function cql_string_dictionary_add(dict, key, val)
  if dict[key] ~= nil then
    dict[key] = val
    return false
  end
  dict[key] = val
  return true
end

-- CQLABI
function cql_string_dictionary_find(dict, key)
  return dict[key]
end

-- in Lua, the string dictionary is the same, we can steal the implementation
-- CQLABI
cql_object_dictionary_create = cql_string_dictionary_create
-- CQLABI
cql_object_dictionary_add = cql_string_dictionary_add
-- CQLABI
cql_object_dictionary_find = cql_string_dictionary_find

-- in Lua, the string dictionary is the same, we can steal the implementation
-- CQLABI
cql_long_dictionary_create = cql_string_dictionary_create
-- CQLABI
cql_long_dictionary_add = cql_string_dictionary_add
-- CQLABI
cql_long_dictionary_find = cql_string_dictionary_find

-- in Lua, the string dictionary is the same, we can steal the implementation
-- CQLABI
cql_real_dictionary_create = cql_string_dictionary_create
-- CQLABI
cql_real_dictionary_add = cql_string_dictionary_add
-- CQLABI
cql_real_dictionary_find = cql_string_dictionary_find

-- in Lua, the string dictionary is the same, we can steal the implementation
-- CQLABI
cql_blob_dictionary_create = cql_string_dictionary_create
-- CQLABI
cql_blob_dictionary_add = cql_string_dictionary_add
-- CQLABI
cql_blob_dictionary_find = cql_string_dictionary_find

-- CQLABI
function cql_string_list_create()
  return {}
end

-- CQLABI
function cql_string_list_count(list)
  return #list
end

-- CQLABI
function cql_string_list_add(list, str)
  table.insert(list, str)
  return list
end

-- CQLABI
function cql_string_list_get_at(list, i)
  -- one based index
  return list[i+1]
end

-- CQLABI
function cql_string_list_set_at(list, i, val)
  -- one based index
  list[i+1] = val
  return list
end

-- the long/real/blob versions are the same in Lua
-- CQLABI
cql_long_list_create = cql_string_list_create;
-- CQLABI
cql_long_list_count = cql_string_list_count;
-- CQLABI
cql_long_list_add = cql_string_list_add;
-- CQLABI
cql_long_list_get_at = cql_string_list_get_at;
-- CQLABI
cql_long_list_set_at = cql_string_list_set_at;

-- CQLABI
cql_real_list_create = cql_string_list_create;
-- CQLABI
cql_real_list_count = cql_string_list_count;
-- CQLABI
cql_real_list_add = cql_string_list_add;
-- CQLABI
cql_real_list_get_at = cql_string_list_get_at;
-- CQLABI
cql_real_list_set_at = cql_string_list_set_at;

-- CQLABI
cql_blob_list_create = cql_string_list_create;
-- CQLABI
cql_blob_list_count = cql_string_list_count;
-- CQLABI
cql_blob_list_add = cql_string_list_add;
-- CQLABI
cql_blob_list_get_at = cql_string_list_get_at;
-- CQLABI
cql_blob_list_set_at = cql_string_list_set_at;

-- CQLABI
cql_object_list_create = cql_string_list_create;
-- CQLABI
cql_object_list_count = cql_string_list_count;
-- CQLABI
cql_object_list_add = cql_string_list_add;
-- CQLABI
cql_object_list_get_at = cql_string_list_get_at;
-- CQLABI
cql_object_list_set_at = cql_string_list_set_at;

-- Schema upgrader only; declared by cg_schema.c rather than predeclared.
-- CQLABI
function cql_exec_internal(db, str)
  return db:exec(str)
end

-- Schema upgrader only; declared by cg_schema.c rather than predeclared.
-- CQLABI
function _cql_contains_column_def(haystack, needle)
  if haystack == nil or needle == nil then return false end
  local i
  local j
  i, j = string.find(haystack, needle)
  if i == nil or i < 2 then return false end
  local ch = string.sub(haystack, i-1, i-1)
  return ch == "(" or ch == " "
end

function cql_best_error(err)
  if err == sqlite3.OK then
    return sqlite3.ERROR
  else
    return err
  end
end

function cql_changes(db)
  return db:changes()
end

function cql_last_insert_rowid(db)
  return db:last_insert_rowid()
end

-- CQLABI
function cql_cursor_column_count(C, types, fields)
  return #fields
end

-- CQLABI
function cql_cursor_column_type(C, types, fields, i)
  local type = -1
  if i >= 0 and i < #fields then
    i = i + 1
    local code = string.byte(types, i, i)
    type = cql_data_type_decode[code]
  end
  return type
end

-- CQLABI
function cql_cursor_column_name(C, types, fields, i)
  if i < 0 or i >= #fields then
    return nil
  end
  return fields[i+1]
end

function cql_cursor_get_any(C, types, fields, i, reqd)
  if i >= 0 and i < #fields then
    i = i + 1
    local code = string.byte(types, i, i)
    local type = cql_data_type_decode[code] & CQL_DATA_TYPE_CORE
    if type == reqd then
      return C[fields[i]]
    end
  end

  return null
end;

-- CQLABI
function cql_cursor_get_bool(C, types, fields, i)
  return cql_cursor_get_any(C, types, fields, i, CQL_DATA_TYPE_BOOL)
end

-- CQLABI
function cql_cursor_get_int(C, types, fields, i)
  return cql_cursor_get_any(C, types, fields, i, CQL_DATA_TYPE_INT32)
end

-- CQLABI
function cql_cursor_get_long(C, types, fields, i)
  return cql_cursor_get_any(C, types, fields, i, CQL_DATA_TYPE_INT64)
end

-- CQLABI
function cql_cursor_get_real(C, types, fields, i)
  return cql_cursor_get_any(C, types, fields, i, CQL_DATA_TYPE_DOUBLE)
end

-- CQLABI
function cql_cursor_get_text(C, types, fields, i)
  return cql_cursor_get_any(C, types, fields, i, CQL_DATA_TYPE_STRING)
end

-- CQLABI
function cql_cursor_get_blob(C, types, fields, i)
  return cql_cursor_get_any(C, types, fields, i, CQL_DATA_TYPE_BLOB)
end

-- CQLABI
function cql_cursor_get_object(C, types, fields, i)
  return cql_cursor_get_any(C, types, fields, i, CQL_DATA_TYPE_OBJECT)
end

function cql_format_one_field(code, value)
  if value == nil then
    return "null"
  end

  if code == CQL_ENCODED_TYPE_BLOB_NOTNULL or code == CQL_ENCODED_TYPE_BLOB then
    return "length "..tostring(#value).." blob"
  end

  if code == CQL_ENCODED_TYPE_OBJECT_NOTNULL or code == CQL_ENCODED_TYPE_OBJECT then
    return "generic object"
  end

  return tostring(value)
end

-- CQLABI
function cql_cursor_format(C, types, fields)
  local result = ""
  for i = 1, #fields
  do
    if i ~= 1 then result = result.."|" end
    result = result..fields[i]..":"
    local code = string.byte(types, i, i)
    local value = C[fields[i]]
    result = result .. cql_format_one_field(code, value)
  end
  return result
end

-- CQLABI
function cql_cursor_format_column(C, types, fields, i)
  cql_contract(i >= 0);
  cql_contract(i < #fields);
  i = i + 1

  local code = string.byte(types, i, i)
  local value = C[fields[i]]
  return cql_format_one_field(code, value)
end

function _cql_create_upgrader_input_statement_list(str, parse_word)
  local list = {}

  if #str == 0 then return list end
  local space = string.byte(" ")
  local quote = string.byte("'")
  local lineStartIt = 1
  while string.byte(str, lineStartIt) == space
  do
    lineStartIt = lineStartIt + 1
  end

  local in_quote = false
  for i = 1, #str do
    local p = string.byte(str, i)
    if in_quote then
      if p == quote then
        if p == quote then
          i = i + 1;
        else
          in_quote = false
        end
      end
    elseif p == quote then
      in_quote = true
    elseif not in_quote and i == string.find(str, parse_word, i) then
      if lineStartIt ~= i then
        currLine = string.sub(str, lineStartIt, i-1)
        table.insert(list, currLine)
        lineStartIt = i
      end
    end
  end
  currLine = string.sub(str, lineStartIt, #str)
  table.insert(list, currLine)
  return list
end

function _cql_create_table_name_from_table_creation_statement(create)
  local virtual_table_prefix = "CREATE VIRTUAL TABLE "
  local i = 0
  local space = string.byte(" ")
  local close_bracket = string.byte("]")
  local open_bracket = string.byte("[")
  local start = 1
  while string.byte(create, start) == space do
    start = start + 1;
  end

  if start == string.find(create, virtual_table_prefix, start) then
    print("invariant violated, virtual tables cannot go into recreate groups")
    exit_on_error();
  else
    i = string.find(create, "[(]")  -- it's a pattern
  end

  while string.byte(create, i-1) == space do
    i = i - 1
  end

  local lineStartIt = i


  if string.byte(create, lineStartIt - 1) == close_bracket then
    -- handle [foo bar] names
    while string.byte(create, lineStartIt - 1) ~= open_bracket do
      lineStartIt = lineStartIt - 1;
    end
    lineStartIt = lineStartIt - 1;
  else
    -- handle normal names (go back to the space)
    while string.byte(create, lineStartIt - 1) ~= space do
      lineStartIt = lineStartIt - 1;
    end
  end

  return string.sub(create, lineStartIt, i-1)
end


function _cql_create_table_name_from_index_creation_statement(index_create)
  local needle = "ON "
  local lineStartIt = string.find(index_create, needle) + #needle
  local i = string.find(index_create, "[(]")
  local space = string.byte(" ")
  while string.byte(index_create, i-1) == space do
    i = i - 1
  end
  return string.sub(index_create, lineStartIt, i-1);
end


-- Schema upgrader only; declared by cg_schema.c rather than predeclared.
-- CQLABI
function cql_rebuild_recreate_group(db, tables, indices, deletes)
  local tableList = _cql_create_upgrader_input_statement_list(tables, "CREATE ");
  local indexList = _cql_create_upgrader_input_statement_list(indices, "CREATE ");
  local deleteList = _cql_create_upgrader_input_statement_list(deletes, "DROP ");

  local rc = sqlite3.OK
  -- these are deleted or unsubscribed tables
  -- note that tables in the list are in create order, so we reverse to get drop order
  for i = #deleteList, 1, -1 do
    rc = cql_exec(db, deleteList[i])
    if rc ~= sqlite3.OK then return rc end
  end
  -- drop all the tables we are going to recreate, we have to drop in the reverse order
  -- tables are in create order in this list
  for i = #tableList, 1, -1 do
    local table_name = _cql_create_table_name_from_table_creation_statement(tableList[i])
    local drop = "DROP TABLE IF EXISTS "
    drop = drop .. table_name
    rc = cql_exec(db, drop)
    if rc ~= sqlite3.OK then return rc end
  end
  -- now create all the tables we need (list is in create order)
  for i = 1, #tableList do
    rc = cql_exec(db, tableList[i])
    if rc ~= sqlite3.OK then return rc end
    local table_name = _cql_create_table_name_from_table_creation_statement(tableList[i])
    for j = 1, #indexList do
      local index_table_name = _cql_create_table_name_from_index_creation_statement(indexList[j])
      if table_name == index_table_name then
        rc = cql_exec(db, indexList[j])
        if rc ~= sqlite3.OK then return rc end
      end
    end
  end
  -- returning result = false (because we went with recreate plan)
  return rc, false
end

function cql_udf_stub(context)
end

-- Query plan generator only; declared by cg_query_plan.c rather than predeclared.
-- CQLABI
function cql_create_udf_stub(db, name)
  -- make a stub udf function that does nothing
  db:create_function(name, -1, cql_udf_stub)
  rc = db:errcode()
  if rc ~= sqlite3.OK then
    cql_error_trace(rc, db)
  end
  return rc
end

-- this global will hold all the emitted constants
_cql = {}

-- this could be replaced in a custom cqlrt to store the constants anywhere you like
function cql_emit_constants(type, name, values)
  -- make _cql.enum or _cql.const etc. if needed
  if _cql[type] == nil then
    _cql[type] = {}
  end
  _cql[type][name] = values
end

-- This will "throw" in the CQL sense if rc != 0
-- CQLABI
function cql_throw(db, rc)
   return rc;
end;

-- CQLABI
function cql_box_int(x)
  return {[CQL_DATA_TYPE_INT32] = x}
end

-- CQLABI
function cql_box_long(x)
  return {[CQL_DATA_TYPE_INT64] = x}
end

-- CQLABI
function cql_box_real(x)
  return {[CQL_DATA_TYPE_DOUBLE] = x}
end

-- CQLABI
function cql_box_bool(x)
  return {[CQL_DATA_TYPE_BOOL] = x}
end

-- CQLABI
function cql_box_text(x)
  return {[CQL_DATA_TYPE_STRING] = x}
end

-- CQLABI
function cql_box_blob(x)
  return {[CQL_DATA_TYPE_BLOB] = x}
end

-- CQLABI
function cql_box_object(x)
  return {[CQL_DATA_TYPE_OBJECT] = x}
end

-- CQLABI
function cql_box_get_type(x)
  if x == nil then
    return CQL_DATA_TYPE_NULL
  end
  for k,v in pairs(x) do
    return k
  end

  return CQL_DATA_TYPE_NULL
end

-- CQLABI
function cql_unbox_int(x)
  if x == nil then
    return nil
  end
  return x[CQL_DATA_TYPE_INT32]
end

-- CQLABI
function cql_unbox_long(x)
  if x == nil then
    return nil
  end
  return x[CQL_DATA_TYPE_INT64]
end

-- CQLABI
function cql_unbox_real(x)
  if x == nil then
    return nil
  end
  return x[CQL_DATA_TYPE_DOUBLE]
end

-- CQLABI
function cql_unbox_bool(x)
  if x == nil then
    return nil
  end
  return x[CQL_DATA_TYPE_BOOL]
end

-- CQLABI
function cql_unbox_text(x)
  if x == nil then
    return nil
  end
  return x[CQL_DATA_TYPE_STRING]
end

-- CQLABI
function cql_unbox_blob(x)
  if x == nil then
    return nil
  end
  return x[CQL_DATA_TYPE_BLOB]
end

-- CQLABI
function cql_unbox_object(x)
  if x == nil then
    return nil
  end
  return x[CQL_DATA_TYPE_OBJECT]
end

function cql_setbit(x, i)
  local offset = 1 + i // 8
  local bit = i % 8
  x[offset] = x[offset] | (1<<bit)
end

function cql_getbit(x, i)
  local offset = 1 + i // 8
  local bit = i % 8
  if offset > #x then
    return nil
  end
  return cql_is_true(x[offset] & (1<<bit))
end

function cql_zigzag_encode_32(x)
  return cql_zigzag_encode_64(x) & 0xFFFFFFFF
end

function cql_zigzag_encode_64(x)
  if x < 0 then
    return (x << 1) ~ -1
  end
  return x << 1
end

function cql_zigzag_decode(x)
  return (x >> 1) ~ -(x & 1)
end

function cql_varint_encode(x)
  local result = {}
  while x > 0 or #result == 0 do
    local b = x & 0x7F
    x = x >> 7
    if x > 0 then
      b = b | 0x80
    end
    table.insert(result, b)
  end
  result = string.char(table.unpack(result))
  return result;
end

function cql_int_encode_32(x)
  return cql_varint_encode(cql_zigzag_encode_32(x))
end

function cql_int_encode_64(x)
  return cql_varint_encode(cql_zigzag_encode_64(x))
end

-- CQLABI
function cql_cursor_to_blob(db, C, C_types, C_fields)
  assert(#C_types <= 0xffff)
  local bool_count = 0
  local var_encoding_count = 0
  local nullable_count = 0
  local header = {}
  local pieces = {}
  local bits = {}

  -- output starts with null terminated types
  table.insert(header, C_types)
  table.insert(header, "\0")

  -- We need to count bools and nullable types to figure out how many bytes we
  -- need for the bit vector. We want to pre-allocate the bytes we will need.
  -- Bools get stored in the bit vector. The is null state is stored in the bit
  -- vector for nullable types.  We do not have an actual payload if the value
  -- is a bool or null.  Note that a nullable bool uses both bits.
  for i = 1, #C_types do
    local code = string.byte(C_types, i)
    if code == CQL_ENCODED_TYPE_BOOL_NOTNULL or code == CQL_ENCODED_TYPE_BOOL then
      bool_count = bool_count + 1;
    end
    if code >= string.byte("a") then
      nullable_count = nullable_count + 1;
    end
  end

  -- this is our bit vector, it will be emitted as bytes
  bytes = (nullable_count + bool_count + 7) // 8
  for i = 1, bytes do
    table.insert(bits, 0)
  end

  local nullable_index = 0
  local bool_index = 0

  -- now we emit the actual data
  for i = 1, #C_types do
    local code = string.byte(C_types, i)
    local field = C_fields[i]
    local value = C[field]

    if code == CQL_ENCODED_TYPE_BOOL_NOTNULL then
      if value == nil then
         return -1, ""
      end
      if cql_is_true(value) then
        cql_setbit(bits, nullable_count + bool_index)
      end
      bool_index = bool_index + 1
    elseif code == CQL_ENCODED_TYPE_BOOL then
      if value ~= nil then
        cql_setbit(bits, nullable_index)
        if cql_is_true(value) then
          cql_setbit(bits, nullable_count + bool_index)
        end
      end
      nullable_index = nullable_index + 1
      bool_index = bool_index + 1
    elseif code == CQL_ENCODED_TYPE_INT_NOTNULL then
      if value == nil then
         return -1, ""
      end
      table.insert(pieces, cql_int_encode_32(value))
    elseif code == CQL_ENCODED_TYPE_INT then
      if value ~= nil then
        cql_setbit(bits, nullable_index)
        table.insert(pieces, cql_int_encode_32(value))
      end
      nullable_index = nullable_index + 1
    elseif code == CQL_ENCODED_TYPE_LONG_NOTNULL then
      if value == nil then
         return -1, ""
      end
      table.insert(pieces, cql_int_encode_64(value))
    elseif code == CQL_ENCODED_TYPE_LONG then
      if value ~= nil then
        cql_setbit(bits, nullable_index)
        table.insert(pieces, cql_int_encode_64(value))
      end
      nullable_index = nullable_index + 1
    elseif code == CQL_ENCODED_TYPE_STRING_NOTNULL then
      if value == nil then
         return -1, ""
      end
      table.insert(pieces, string.pack("z", value))
    elseif code == CQL_ENCODED_TYPE_STRING then
      if value ~= nil then
        cql_setbit(bits, nullable_index)
        table.insert(pieces, string.pack("z", value))
      end
      nullable_index = nullable_index + 1
    elseif code == CQL_ENCODED_TYPE_BLOB_NOTNULL then
      if value == nil then
         return -1, ""
      end
      table.insert(pieces, cql_int_encode_32(#value))
      table.insert(pieces, value)
    elseif code == CQL_ENCODED_TYPE_BLOB then
      if value ~= nil then
        cql_setbit(bits, nullable_index)
        table.insert(pieces, cql_int_encode_32(#value))
        table.insert(pieces, value)
      end
      nullable_index = nullable_index + 1
    elseif code == CQL_ENCODED_TYPE_DOUBLE_NOTNULL then
      if value == nil then
         return - 1, ""
      end
      table.insert(pieces, string.pack("d", value))
    elseif code == CQL_ENCODED_TYPE_DOUBLE then
      if value ~= nil then
        cql_setbit(bits, nullable_index)
        table.insert(pieces, string.pack("d", value))
      end
      nullable_index = nullable_index + 1
    end
  end

  table.insert(header, string.char(table.unpack(bits)))

  result = table.concat(header)..table.concat(pieces)
  return 0, result
end

function format_as_hex(str)
  local hex_output = {}
  local printable_output = {}

  for i = 1, #str do
      local byte = string.byte(str, i)
      -- Convert byte to hex
      table.insert(hex_output, string.format("%02X", byte))

      -- Check if the byte is printable (ASCII range 32-126)
      if byte >= 32 and byte <= 126 then
          -- If printable, store the character
          table.insert(hex_output, string.char(byte)..",")
      else
          -- If not printable, store a placeholder (like -)
          table.insert(hex_output, "-,")
      end
  end

  -- Print hex and printable characters, 32 per line
  local hex_index = 1
  local line_length = 32

  while hex_index <= #hex_output do
    -- Collect hex characters for the current line
    local line = {}
    for i = 1, line_length do
      if hex_index <= #hex_output then
        table.insert(line, hex_output[hex_index])
        hex_index = hex_index + 1
      end
    end

    -- Print the current line with hex values and printable characters
    print(table.concat(line, " "))
  end
end

function cql_varint_decode(x, pos, lim)
  local result = 0
  local shift = 0
  local b = 0
  local count = 0
  repeat
    b = string.byte(x, pos)
    if b == nil or count >= lim then
      return nil, nil
    end
    pos = pos + 1
    result = result | ((b & 0x7F) << shift)
    shift = shift + 7
    count = count + 1
  until b < 0x80
  result = cql_zigzag_decode(result)
  return result, pos
end

function cql_varint_decode_32(x, pos)
  -- at most 5 bytes
  x, pos = cql_varint_decode(x, pos, 5)
  return x, pos
end

function cql_varint_decode_64(x, pos)
  -- at most 10 bytes
  x, pos = cql_varint_decode(x, pos, 10)
  return x, pos
end

function cql_unpack_z(str, pos)
  local success, result, next_pos = pcall(string.unpack, "z", str, pos)
  if success then
    return result, next_pos
  else
    return nil, nil
  end
end

function cql_unpack_d(str, pos)
  local success, result, next_pos = pcall(string.unpack, "d", str, pos)
  if success then
    return result, next_pos
  else
    return nil, nil
  end
end

function cql_unpack_c(str, pos, size)
  local success, result, next_pos = pcall(string.unpack, "c" .. size, str, pos)
  if success then
    return result, next_pos
  else
    return nil, nil
  end
end

-- CQLABI
function cql_cursor_from_blob(db, C, C_types, C_fields, buffer)
  if C == nil then
    return CQL_ERROR
  end

  C._has_row_ = false

  if buffer == nil then
    return CQL_ERROR
  end

  if C_types == nil then
    return CQL_ERROR
  end

  if C_fields == nil then
    return CQL_ERROR
  end

  -- this will help us with missing fields, we have to assume that the buffer
  -- might be from the past or future and have different fields, we can
  -- handle a lot of these cases.
  cql_empty_cursor(C, C_types, C_fields)

  local pos = 1
  local types, pos = cql_unpack_z(buffer, pos)
  if types == nil or #types > 0xffff then
    return CQL_ERROR
  end

  local nullable_count = 0
  local bool_count = 0
  local actual_count = #types
  local needed_count = #C_fields
  local code
  local type
  local chunk_size
  local i = 0
  local bit = false

  for i = 1, actual_count do
    code = string.byte(types, i)

    if code >= string.byte("a") then
      nullable_count = nullable_count + 1;
    end

    if code == CQL_ENCODED_TYPE_BOOL_NOTNULL or code == CQL_ENCODED_TYPE_BOOL then
      bool_count = bool_count + 1;
    end

    -- Extra fields do not have to match, the assumption is that this is a
    -- future version of the type talking to a past version.  The past version
    -- sees only what it expects to see.  However, we did have to compute the
    -- nullable_count and bool_count to get the bit vector size correct.
    if i <= needed_count then
      type = string.byte(C_types, i)

      if type ~= code then
        -- if the type doesn't match exactly we're still ok if the actual type
        -- is not nullable and the required type is nullable.
        if code + 32 ~= type then
          rc = sqlite3.MISMATCH
          goto cql_error
        end
      end
    end
  end

  -- if we have too few fields we can use null fillers, this is the versioning
  -- policy, we will check that any missing fields are nullable.
  for i = actual_count +1, needed_count do
    local type = string.byte(C_types, i)
    if type < string.byte("a") then
      rc = sqlite3.MISMATCH
      goto cql_error
    end
    i = i + 1
  end

  bytes = (nullable_count + bool_count + 7) // 8
  if bytes > #buffer - pos + 1 then
    return CQL_ERROR
  end

  bits = {}
  for i = 1, bytes do
    bits[i] = string.byte(buffer, pos)
    pos = pos + 1
  end

  -- all the fields are already zeroed out, we only need to set the ones that
  -- are not null and not zero.
  nullable_index = 0
  bool_index = 0

  for i = 1, math.min(needed_count, actual_count) do
    field = C_fields[i]
    code = string.byte(types, i)
    if code == CQL_ENCODED_TYPE_BOOL_NOTNULL then
      bit = cql_getbit(bits, nullable_count + bool_index)
      if bit == nil then
        return CQL_ERROR
      end
      C[field] = bit
      bool_index = bool_index + 1
    elseif code == CQL_ENCODED_TYPE_BOOL then
      bit = cql_getbit(bits, nullable_index)
      if bit == nil then
        return CQL_ERROR
      end
      if bit then
        bit = cql_getbit(bits, nullable_count + bool_index)
        if bit == nil then
          return CQL_ERROR
        end
        C[field] = bit
      end
      bool_index = bool_index + 1
      nullable_index = nullable_index + 1
    elseif code == CQL_ENCODED_TYPE_INT_NOTNULL then
      C[field], pos = cql_varint_decode_32(buffer, pos)
      if pos == nil then
        return CQL_ERROR
      end
    elseif code == CQL_ENCODED_TYPE_INT then
      bit = cql_getbit(bits, nullable_index)
      if bit == nil then
        return CQL_ERROR
      end
      if bit then
        C[field], pos = cql_varint_decode_32(buffer, pos)
        if pos == nil then
          return CQL_ERROR
        end
      end
      nullable_index = nullable_index + 1
    elseif code == CQL_ENCODED_TYPE_LONG_NOTNULL then
      C[field], pos = cql_varint_decode_64(buffer, pos)
      if pos == nil then
        return CQL_ERROR
      end
    elseif code == CQL_ENCODED_TYPE_LONG then
      bit = cql_getbit(bits, nullable_index)
      if bit == nil then
        return CQL_ERROR
      end
      if bit then
        C[field], pos = cql_varint_decode_64(buffer, pos)
        if pos == nil then
          return CQL_ERROR
        end
      end
      nullable_index = nullable_index + 1
    elseif code == CQL_ENCODED_TYPE_DOUBLE_NOTNULL then
      C[field], pos = cql_unpack_d(buffer, pos)
      if pos == nil then
        return CQL_ERROR
      end
    elseif code == CQL_ENCODED_TYPE_DOUBLE then
      bit = cql_getbit(bits, nullable_index)
      if bit == nil then
        return CQL_ERROR
      end
      if bit then
        C[field], pos = cql_unpack_d(buffer, pos)
        if pos == nil then
          return CQL_ERROR
        end
      end
      nullable_index = nullable_index + 1
    elseif code == CQL_ENCODED_TYPE_STRING_NOTNULL then
      C[field], pos = cql_unpack_z(buffer, pos)
      if pos == nil then
        return CQL_ERROR
      end
    elseif code == CQL_ENCODED_TYPE_STRING then
      bit = cql_getbit(bits, nullable_index)
      if bit == nil then
        return CQL_ERROR
      end
      if bit then
        C[field], pos = cql_unpack_z(buffer, pos)
        if pos == nil then
          return CQL_ERROR
        end
      end
      nullable_index = nullable_index + 1
    elseif code == CQL_ENCODED_TYPE_BLOB_NOTNULL then
      chunk_size, pos = cql_varint_decode_32(buffer, pos)
      if pos == nil then
        return CQL_ERROR
      end
      C[field], pos = cql_unpack_c(buffer, pos, chunk_size)
      if pos == nil then
        return CQL_ERROR
      end
    elseif code == CQL_ENCODED_TYPE_BLOB then
      bit = cql_getbit(bits, nullable_index)
      if bit == nil then
        return CQL_ERROR
      end
      if bit then
        chunk_size, pos = cql_varint_decode_32(buffer, pos)
        if pos == nil then
          return CQL_ERROR
        end
        C[field], pos = cql_unpack_c(buffer, pos, chunk_size)
        if pos == nil then
          return CQL_ERROR
        end
      end
      nullable_index = nullable_index + 1
    end
  end

  C._has_row_ = true
  rc = sqlite3.OK

::cql_error::
  return rc
end

-- create a single blob for the whole stream of appended blobs
-- with offsets for easy array style access.
-- CQLABI
function cql_make_blob_stream(blob_list)
  local count = #blob_list

  local b = {}
  table.insert(b, string.pack("<i4", count))

  offset_next = (1 + count)*4

  local i = 0
  while i < count
  do
    local blob = blob_list[i+1]
    local size = cql_get_blob_size(blob)
    offset_next = offset_next + size
    table.insert(b, string.pack("<i4", offset_next))
    i = i + 1
  end

  local i = 0
  while i < count
  do
    local blob = blob_list[i+1]
    table.insert(b, blob)
    i = i + 1
  end

  return table.concat(b)
end

-- the count of blobs is encoded at the head of the blob stream.
-- CQLABI
function cql_blob_stream_count(b)
  if #b < 4 then
    return 0
  end
  return string.unpack("<i4", b)
end

-- fetch the cursor from the indicated blob stream
-- CQLABI
function cql_cursor_from_blob_stream(db, C, C_types, C_fields, b, index)
  cql_empty_cursor(C, C_types, C_fields)

  local len = #b
  if len < 4 then
    return sqlite3.ERROR
  end

  -- the first 4 bytes are the count of blobs
  local count = string.unpack("<I4", b)

  -- Validate the complete table before unpacking any offset.
  if count > len // 4 - 1 then
    return sqlite3.ERROR
  end

  if index < 0 or index >= count then
    return sqlite3.ERROR
  end

  -- note that we're assuming little endian here, this could be generalized
  local _end = string.unpack("<I4", b, 1 + (index + 1) * 4)

  if _end > len then
    return sqlite3.ERROR
  end

  -- the first blob starts after the offsets and count
  local table_end = (count + 1) * 4
  local _start = table_end

  if index > 0 then
    -- the first blob starts at after the offsets, that offset is  not recorded
    _start = string.unpack("<I4", b, 1 + index * 4)
  end

  -- bogus offset order
  if _start < table_end or _start > _end then
    return sqlite3.ERROR
  end

  -- this can still fail during decode but that's par of the course
  -- we have to assume the blobs are hostile
  local blob = string.sub(b, _start + 1, _end)
  local rc = cql_cursor_from_blob(db, C, C_types, C_fields, blob)
  if rc ~= CQL_OK then
    cql_empty_cursor(C, C_types, C_fields)
    return CQL_ERROR
  end
  return CQL_OK
end

-- Backing-store blobs use the existing cqlrt_common.c format, not the cursor
-- serialization format. Keys identify columns by position; values use stable
-- 64-bit field IDs so adding/removing value columns does not renumber old data.
--
-- The typical workload is many tiny logical tables, each holding only a few
-- values such as settings. Separate SQLite tables can cost more in metadata
-- than the data they hold; sharing a backing table reduces that overhead.
-- These stores are often in memory, too. Optimizations aimed at large,
-- persistent datasets are therefore often not useful for this workload.
-- The backing helpers are replaceable via backing-table attributes: workloads
-- that need different tradeoffs can select their own encoding, including
-- simpler, specialized formats for faster access. The format below is the
-- default, not a requirement for custom helpers.
--
-- All offsets below are zero-based byte offsets from the start of the blob.
-- The common 16-byte header is:
--   0..7   record type (signed 64-bit bit pattern)
--   8..11  magic 0x524d3030 ("RM00")
--   12..15 number of stored fields N (unsigned 32-bit)
--
-- The remaining sections are parallel arrays, NOT interleaved field records:
--                 key                         value
--   field IDs     absent                      16 .. 16+8*N-1
--   storage       16 .. 16+8*N-1              16+8*N .. 16+16*N-1
--   type bytes    16+8*N .. 16+9*N-1          16+16*N .. 16+17*N-1
--   payload       16+9*N onward               16+17*N onward
--
-- Each storage slot is eight bytes; its interpretation comes from its type:
--   0 BOOL     signed int64, normalized to 0/1 when created or replaced
--   1 INT32    signed int64, NOT a four-byte slot
--   2 INT64    signed int64
--   3 FLOAT    native-order IEEE double, matching the existing C runtime
--   4 STRING   unsigned uint32 offset + uint32 byte length, then payload + NUL
--   5 BLOB     unsigned uint32 offset + uint32 byte length, then payload
-- Header words, IDs, integers, and descriptors are big endian. Doubles are the
-- deliberate native-endian exception: changing them would break stored C data.
-- Consequently C/Lua interchange of doubles assumes matching native byte order.
--
-- The original Lua encoding shares the header/magic but interleaves fields and
-- uses different string/double encodings. Do not guess the format from the
-- header: legacy data must select the original callbacks explicitly.

-- A malformed blob/argument must fail the SQL statement, not look like the
-- legitimate SQL NULL returned for an absent nullable value field.
local function cql_backed_blob_error(context)
  context:result_error("invalid CQL blob or arguments")
end

local function cql_backed_blob_compatible(value, code)
  if math.type(code) ~= "integer" or code < CQL_BLOB_TYPE_BOOL or code > CQL_BLOB_TYPE_BLOB then
    return false
  end
  if code <= CQL_BLOB_TYPE_INT64 then
    -- SQLite supplies booleans as integers too. Reject reals instead of silently
    -- truncating them, and reject nil here because keys cannot contain NULL.
    return math.type(value) == "integer"
  elseif code == CQL_BLOB_TYPE_FLOAT then
    return type(value) == "number"
  end
  -- Lua represents both SQL TEXT and BLOB as byte strings; code distinguishes
  -- them on disk and when returning a value to SQLite.
  return type(value) == "string"
end

-- Callers provide a dense, ordered array of validated {code, value} fields,
-- with an additional signed id for value blobs (has_ids=true). SQL NULL values
-- are omitted entirely; there is no NULL type code or NULL storage slot.
-- Decoded fixed-width fields also carry storage, their original eight bytes,
-- so updates can retain representations without a decode/re-encode round trip.
local function cql_encode_backed_blob(rtype, fields, has_ids)
  local ids, storage, types, payload = {}, {}, {}, {}
  -- All fixed-size arrays precede payload, so its first absolute offset is
  -- known before walking fields: 8 storage + 1 type byte, plus 8 for a value ID.
  local offset = 16 + #fields * (has_ids and 17 or 9)

  for _, field in ipairs(fields) do
    local code, value = field.code, field.value
    if has_ids then
      -- > means big endian; i8 preserves signed 64-bit IDs, including high-bit
      -- hash values. I4 below denotes an unsigned four-byte descriptor word.
      ids[#ids + 1] = string.pack(">i8", field.id)
    end
    types[#types + 1] = string.char(code)
    if code == CQL_BLOB_TYPE_STRING or code == CQL_BLOB_TYPE_BLOB then
      -- #value counts bytes, including embedded NULs, not Unicode characters.
      -- A string's required final NUL occupies payload space but is excluded
      -- from the descriptor length; blobs have no extra terminator.
      storage[#storage + 1] = string.pack(">I4I4", offset, #value)
      local bytes = value
      if code == CQL_BLOB_TYPE_STRING then
        bytes = bytes .. "\0"
      end
      payload[#payload + 1] = bytes
      offset = offset + #bytes
    elseif field.storage then
      -- C copies untouched slots verbatim. Repacking could change a noncanonical
      -- boolean or a floating-point bit pattern even though it was not updated.
      storage[#storage + 1] = field.storage
    elseif code == CQL_BLOB_TYPE_FLOAT then
      -- The established C format stores doubles in native byte order.
      storage[#storage + 1] = string.pack("d", value)
    else
      if code == CQL_BLOB_TYPE_BOOL then
        value = value ~= 0 and 1 or 0
      end
      storage[#storage + 1] = string.pack(">i8", value)
    end
  end

  -- Join whole sections, not one field at a time: descriptors already contain
  -- offsets into the final blob. Each variable field gets its own payload copy,
  -- even when the input decoder found overlapping/shared payload ranges.
  return string.pack(">i8I4I4", rtype, 0x524d3030, #fields) ..
    table.concat(ids) .. table.concat(storage) .. table.concat(types) .. table.concat(payload)
end

-- Return nil for corruption, otherwise rtype plus every decoded field. Even a
-- type-only getter validates the entire blob: an intact header must not hide a
-- truncated slot, invalid type, or bad variable-field descriptor elsewhere.
local function cql_decode_backed_blob(b, has_ids)
  if type(b) ~= "string" or #b < 16 then
    return nil
  end
  local rtype, magic, count = string.unpack(">i8I4I4", b)
  -- Establish that ALL metadata arrays fit before any per-field unpack. This
  -- also bounds iteration; malformed counts must not raise a Lua unpack error.
  if magic ~= 0x524d3030 or count > (#b - 16) // (has_ids and 17 or 9) then
    return nil
  end

  local storage_offset = 16 + (has_ids and count * 8 or 0)
  local type_offset = storage_offset + count * 8
  local variable_offset = type_offset + count
  local fields = {}
  for i = 0, count - 1 do
    -- Keep on-disk offsets zero-based; add one only at Lua string API boundaries.
    local code = string.byte(b, type_offset + i + 1)
    local pos = storage_offset + i * 8 + 1
    local field = {code = code}
    if has_ids then
      field.id = string.unpack(">i8", b, 17 + i * 8)
    end

    if code == CQL_BLOB_TYPE_STRING or code == CQL_BLOB_TYPE_BLOB then
      local offset, length = string.unpack(">I4I4", b, pos)
      local terminator = code == CQL_BLOB_TYPE_STRING and 1 or 0
      -- Payload cannot point into metadata. Count the string terminator when
      -- checking bounds, then verify it separately; embedded NULs are allowed.
      -- Do not require disjoint or increasing ranges: C accepts overlapping
      -- fields, and re-encoding copies each logical field independently.
      if offset < variable_offset or offset + length + terminator > #b then
        return nil
      end
      if terminator == 1 and string.byte(b, offset + length + 1) ~= 0 then
        return nil
      end
      field.value = string.sub(b, offset + 1, offset + length)
    elseif code <= CQL_BLOB_TYPE_FLOAT then
      field.storage = string.sub(b, pos, pos + 7)
      field.value = string.unpack(code == CQL_BLOB_TYPE_FLOAT and "d" or ">i8", b, pos)
    else
      return nil
    end
    fields[#fields + 1] = field
  end
  return rtype, fields
end

-- Explicit result_blob is essential: generic result(string) produces SQL TEXT,
-- even when those bytes originally came from a BLOB. Normalize booleans only
-- for the returned SQL value; retain their raw storage for unrelated updates.
local function cql_backed_blob_result(context, field)
  if not field then
    context:result_null()
  elseif field.code == CQL_BLOB_TYPE_BLOB then
    context:result_blob(field.value)
  elseif field.code == CQL_BLOB_TYPE_BOOL then
    context:result(field.value ~= 0 and 1 or 0)
  else
    context:result(field.value)
  end
end

-- These SQLite callbacks use the same backing-store layout as cqlrt_common.c.
-- The original callbacks in lua_demo/test_helpers.lua were test scaffolding,
-- not a supported runtime codec. They are deprecated; see their comments for
-- format incompatibility, value corruption, SQL type, and error-handling issues.
-- Prefer an in-place migration to a supported format (JSON is also a solid
-- choice). If the legacy layout is genuinely required, fork those helpers and
-- fix the documented issues before relying on them.
function cql_bcreatekey(context, rtype, ...)
  -- Pairs are (value, type). table.pack.n retains trailing/interior SQL NULLs
  -- so validation cannot mistake a truncated argument list for a valid one.
  local args = table.pack(...)
  if math.type(rtype) ~= "integer" or args.n == 0 or args.n % 2 ~= 0 then
    return cql_backed_blob_error(context)
  end
  local fields = {}
  for i = 1, args.n, 2 do
    if not cql_backed_blob_compatible(args[i], args[i + 1]) then
      return cql_backed_blob_error(context)
    end
    fields[#fields + 1] = {value = args[i], code = args[i + 1]}
  end
  context:result_blob(cql_encode_backed_blob(rtype, fields, false))
end

function cql_bgetkey(context, b, index)
  local rtype, fields = cql_decode_backed_blob(b, false)
  if not rtype or math.type(index) ~= "integer" or index < 0 or index >= #fields then
    return cql_backed_blob_error(context)
  end
  -- The public key index is zero-based; fields is a dense one-based Lua array.
  cql_backed_blob_result(context, fields[index + 1])
end

function cql_bgetkey_type(context, b)
  local rtype = cql_decode_backed_blob(b, false)
  if not rtype then
    return cql_backed_blob_error(context)
  end
  context:result(rtype)
end

function cql_bupdatekey(context, b, ...)
  local rtype, fields = cql_decode_backed_blob(b, false)
  local args = table.pack(...)
  if not rtype or args.n == 0 or args.n % 2 ~= 0 then
    return cql_backed_blob_error(context)
  end
  local updated = {}
  -- Updates are (index, value) pairs; the existing slot supplies the type.
  -- Reject repeated positions rather than silently choosing one replacement.
  for i = 1, args.n, 2 do
    local index, value = args[i], args[i + 1]
    if math.type(index) ~= "integer" or index < 0 or index >= #fields or updated[index] then
      return cql_backed_blob_error(context)
    end
    local code = fields[index + 1].code
    if not cql_backed_blob_compatible(value, code) then
      return cql_backed_blob_error(context)
    end
    updated[index] = true
    -- A fresh field deliberately drops raw storage so this slot is re-encoded.
    fields[index + 1] = {value = value, code = code}
  end
  -- SQLite compares these primary keys as bytes. Both slots AND variable
  -- payloads must retain column order, independent of update-argument order,
  -- so updating a key matches creating the same key from scratch.
  context:result_blob(cql_encode_backed_blob(rtype, fields, false))
end

function cql_bcreateval(context, rtype, ...)
  -- Triples are (field ID, value, type); unlike keys, zero fields is valid.
  local args = table.pack(...)
  if math.type(rtype) ~= "integer" or args.n % 3 ~= 0 then
    return cql_backed_blob_error(context)
  end
  local fields = {}
  for i = 1, args.n, 3 do
    local id, value, code = args[i], args[i + 1], args[i + 2]
    if math.type(id) ~= "integer" or math.type(code) ~= "integer" then
      return cql_backed_blob_error(context)
    end
    -- Omit NULL fields, including their IDs/types. Reading an absent ID returns
    -- NULL, allowing old stored rows to survive additions of nullable columns.
    if value ~= nil then
      if not cql_backed_blob_compatible(value, code) then
        return cql_backed_blob_error(context)
      end
      fields[#fields + 1] = {id = id, value = value, code = code}
    end
  end
  context:result_blob(cql_encode_backed_blob(rtype, fields, true))
end

function cql_bgetval(context, b, id)
  local rtype, fields = cql_decode_backed_blob(b, true)
  if not rtype or math.type(id) ~= "integer" then
    return cql_backed_blob_error(context)
  end
  for _, field in ipairs(fields) do
    if field.id == id then
      return cql_backed_blob_result(context, field)
    end
  end
  -- This is a valid sparse value without that ID, not a decoding failure.
  context:result_null()
end

function cql_bgetval_type(context, b)
  local rtype = cql_decode_backed_blob(b, true)
  if not rtype then
    return cql_backed_blob_error(context)
  end
  context:result(rtype)
end

function cql_bupdateval(context, b, ...)
  local rtype, fields = cql_decode_backed_blob(b, true)
  local args = table.pack(...)
  if not rtype or args.n == 0 or args.n % 3 ~= 0 then
    return cql_backed_blob_error(context)
  end
  local result, updated, changed, by_id = {}, {}, {}, {}
  -- Like C's linear search, target the first original occurrence of an ID.
  -- Track changed field objects, not just IDs, to preserve any later duplicate
  -- fields present in an existing blob.
  for _, field in ipairs(fields) do
    if not by_id[field.id] then
      by_id[field.id] = field
    end
  end
  for i = 1, args.n, 3 do
    local id, value, code = args[i], args[i + 1], args[i + 2]
    if math.type(id) ~= "integer" or math.type(code) ~= "integer" or updated[id] then
      return cql_backed_blob_error(context)
    end
    updated[id] = true
    local old = by_id[id]
    if old then
      -- Types of existing fields cannot change, even when deleting via NULL.
      if old.code ~= code then
        return cql_backed_blob_error(context)
      end
      changed[old] = true
    end
    -- NULL removes the old field without appending a replacement; a non-NULL
    -- triple either replaces a field or adds a previously absent ID.
    if value ~= nil then
      if not cql_backed_blob_compatible(value, code) then
        return cql_backed_blob_error(context)
      end
      result[#result + 1] = {id = id, value = value, code = code}
    end
  end
  -- C writes replacements/additions in argument order, then retained fields
  -- in their original order. Values are looked up by ID, not byte equality,
  -- so they need not have canonical order; preserve C's order for identical
  -- output bytes and rebuild descriptors for the newly positioned payloads.
  for _, field in ipairs(fields) do
    if not changed[field] then
      result[#result + 1] = field
    end
  end
  context:result_blob(cql_encode_backed_blob(rtype, result, true))
end

-- CQLABI
function cql_blob_from_int(prefix, seed)
  if prefix == nil then
    prefix = ''
  end
  return prefix..seed
end

-- CQLABI
function cql_format_bool(value)
  return cql_format_one_field(CQL_ENCODED_TYPE_BOOL, value)
end

-- CQLABI
function cql_format_int(value)
  return cql_format_one_field(CQL_ENCODED_TYPE_INT32, value)
end

-- CQLABI
function cql_format_long(value)
  return cql_format_one_field(CQL_ENCODED_TYPE_INT64, value)
end

-- CQLABI
function cql_format_double(value)
  return cql_format_one_field(CQL_ENCODED_TYPE_DOUBLE, value)
end

-- CQLABI
function cql_format_string(value)
  return cql_format_one_field(CQL_ENCODED_TYPE_STRING, value)
end

-- CQLABI
function cql_format_blob(value)
  return cql_format_one_field(CQL_ENCODED_TYPE_BLOB, value)
end

-- CQLABI
function cql_format_object(value)
  return cql_format_one_field(CQL_ENCODED_TYPE_OBJECT, value)
end

-- CQLABI
function cql_format_null()
  return "null"
end
