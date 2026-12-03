--- Global helper functions of ActiveRecord. Most of them are the migrations DSL: every
-- schema statement (`create_table`, `add_column`, `add_index` and so on) as a global
-- function that hands its arguments to `ActiveRecord.ddl`. That function runs the
-- statement of the same name in `ActiveRecord.SchemaStatements`, or records it while a
-- migration's `change` is being reverted. The remaining helpers convert timestamps,
-- escape and quote SQL through the current adapter, and print queries to the console.

local floor = math.floor
local isstring = isstring

--- Formats a schema statement and its arguments for the migration output,
-- e.g. 'add_column("users", "role", "string")'.
-- @param command [String]
-- @param ... [Vararg arguments of the statement; functions are left out]
-- @return [String]
function ActiveRecord.format_command(command, ...)
  local parts = {}

  for i = 1, select('#', ...) do
    local arg = select(i, ...)

    if isstring(arg) then
      parts[#parts + 1] = '"'..arg..'"'
    elseif istable(arg) then
      local inner = {}

      for key, value in pairs(arg) do
        if !isfunction(value) then
          inner[#inner + 1] = (isnumber(key) ? '' : key..' = ')
            ..(isstring(value) and '"'..value..'"' or tostring(value))
        end
      end

      table.sort(inner)
      parts[#parts + 1] = '{ '..table.concat(inner, ', ')..' }'
    elseif arg != nil and !isfunction(arg) then
      parts[#parts + 1] = tostring(arg)
    end
  end

  return command..'('..table.concat(parts, ', ')..')'
end

--- Runs a schema statement. Normally the statement is handed to the function of the
-- same name in ActiveRecord.SchemaStatements, timed and printed if a migration is
-- running. While a migration is being reverted through its #change, the statement is
-- recorded instead, so that its inverse can be run later.
-- @param command [String name of the statement, e.g. 'create_table']
-- @param ... [Vararg arguments of the statement]
-- @return [Any whatever the statement returns]
function ActiveRecord.ddl(command, ...)
  local recorder = ActiveRecord.Migration.current_recorder()

  if recorder then
    return recorder:record(command, ...)
  end

  local statement = ActiveRecord.SchemaStatements[command]

  if !statement then
    error('ActiveRecord - unknown schema statement \''..tostring(command)..'\'!', 0)
  end

  local migration = ActiveRecord.Migration.current_migration()

  if migration and command != 'execute_block' then
    local args = { n = select('#', ...), ... }

    return migration:say_with_time(ActiveRecord.format_command(command, ...), || -> statement(unpack(args, 1, args.n)))
  end

  return statement(...)
end

--- Creates a database table. The 'id' primary key is added automatically.
-- ```
-- create_table('logs', function(t)
--   t:text 'body'
--   t:string { 'action', null = false }
--   t:timestamps()
-- end)
--
-- create_table('users', { force = true }, function(t) ... end)
-- ```
-- @param name [String table name]
-- @param options=nil [Map force (drop an existing table first), if_not_exists (leave an
--   existing table alone), id (false to not add a primary key), primary_key (name of the
--   primary key column, 'id' by default)]
-- @param callback=nil [Function receives the 'create' ActiveRecord::Query to define the
--   columns on]
function create_table(name, options, callback)
  ActiveRecord.ddl('create_table', name, options, callback)
end

--- Drops a database table. In a migration's #change this is only reversible when the
-- columns are given, as in `drop_table('logs', function(t) t:text 'body' end)`.
-- @param name [String table name]
-- @param options=nil [Map if_exists (ignore a missing table)]
-- @param callback=nil [Function the column definition, for reverting the statement]
function drop_table(name, options, callback)
  ActiveRecord.ddl('drop_table', name, options, callback)
end

--- Renames a database table.
-- @param name [String current table name]
-- @param new_name [String]
function rename_table(name, new_name)
  ActiveRecord.ddl('rename_table', name, new_name)
end

--- Alters an existing database table.
-- ```
-- change_table('users', function(t)
--   t:rename('name', 'nickname')
--   t:remove('banned')
--   t:integer 'playtime'
-- end)
-- ```
-- @param name [String table name]
-- @param callback [Function receives the 'change' ActiveRecord::Query to describe the
--   changes on]
function change_table(name, callback)
  ActiveRecord.ddl('change_table', name, callback)
end

--- Adds a column to an existing table.
-- ```
-- add_column('users', 'role', 'string', { default = '\'user\'' })
-- add_column('users', { 'banned', type = 'boolean', default = false })
-- ```
-- @param table_name [String table name]
-- @param name [String/Map column name, or a table holding the name at index 1, the
--   abstract column type under 'type' and the options as keys]
-- @param type=nil [String abstract column type, e.g. 'string', 'integer' or 'datetime']
-- @param options=nil [Map null (Boolean) and default (inserted into the SQL as is)]
function add_column(table_name, name, type, options)
  ActiveRecord.ddl('add_column', table_name, name, type, options)
end

--- Removes a column from an existing table. Give the type to make it reversible.
-- @param table_name [String table name]
-- @param name [String column name]
-- @param type=nil [String abstract column type]
-- @param options=nil [Map column options]
function remove_column(table_name, name, type, options)
  ActiveRecord.ddl('remove_column', table_name, name, type, options)
end

--- Renames a column of an existing table.
-- @param table_name [String table name]
-- @param name [String current column name]
-- @param new_name [String]
function rename_column(table_name, name, new_name)
  ActiveRecord.ddl('rename_column', table_name, name, new_name)
end

--- Adds the 'created_at' and 'updated_at' columns to an existing table.
-- @param table_name [String]
-- @param options=nil [Map column options, e.g. { null = true }]
function add_timestamps(table_name, options)
  ActiveRecord.ddl('add_timestamps', table_name, options)
end

--- Removes the 'created_at' and 'updated_at' columns from a table.
-- @param table_name [String]
-- @param options=nil [Map unused]
function remove_timestamps(table_name, options)
  ActiveRecord.ddl('remove_timestamps', table_name, options)
end

--- Adds a reference column ('<name>_id'), its index and optionally a foreign key to an
-- existing table.
-- ```
-- add_reference('characters', 'user', { foreign_key = { on_delete = 'cascade' } })
-- ```
-- @param table_name [String]
-- @param name [String name of the referenced model, singular]
-- @param options=nil [Map the options of t:references]
function add_reference(table_name, name, options)
  ActiveRecord.ddl('add_reference', table_name, name, options)
end

--- Removes a reference column along with its index and foreign key.
-- @param table_name [String]
-- @param name [String name of the referenced model, singular]
-- @param options=nil [Map column (defaults to '<name>_id')]
function remove_reference(table_name, name, options)
  ActiveRecord.ddl('remove_reference', table_name, name, options)
end

--- Creates an index. The index is named '<table>_<columns>_index' if no name is given.
-- ```
-- add_index('users', 'steam_id')
-- add_index('characters', { 'user_id', 'name' }, { unique = true })
-- add_index { 'users', 'steam_id', unique = true }
-- ```
-- @param table_name [String/Map table name, or a table holding the table name at index
--   1, the column(s) at index 2 and the options as keys]
-- @param columns=nil [String/List<String> column name or a list of column names]
-- @param options=nil [Map name, unique, length, using, where and if_not_exists]
function add_index(table_name, columns, options)
  ActiveRecord.ddl('add_index', table_name, columns, options)
end

--- Drops an index.
-- ```
-- remove_index('users', 'steam_id')
-- remove_index('users', { name = 'users_steam_id_index' })
-- ```
-- @param table_name [String]
-- @param options [String/List<String>/Map column name, list of column names, or a table
--   with name or column(s) and optionally if_exists]
function remove_index(table_name, options)
  ActiveRecord.ddl('remove_index', table_name, options)
end

--- Drops an index by name.
-- @param index_name [String]
-- @param table_name [String table the index belongs to]
function drop_index(index_name, table_name)
  ActiveRecord.ddl('remove_index', table_name, { name = index_name })
end

--- Adds a foreign key constraint.
-- ```
-- add_foreign_key('characters', 'users')
-- add_foreign_key('characters', 'users', { column = 'owner_id', on_delete = 'cascade' })
-- ```
-- @param from_table [String table that holds the key]
-- @param to_table [String table the key refers to]
-- @param options=nil [Map column (defaults to '<singular of to_table>_id'), primary_key
--   ('id' by default), on_delete ('cascade', 'nullify' or 'restrict') and name]
function add_foreign_key(from_table, to_table, options)
  ActiveRecord.ddl('add_foreign_key', from_table, to_table, options)
end

--- Drops a foreign key constraint.
-- @param from_table [String table that holds the key]
-- @param to_table [String/Map table the key refers to, or the options]
-- @param options=nil [Map column or name of the constraint]
function remove_foreign_key(from_table, to_table, options)
  ActiveRecord.ddl('remove_foreign_key', from_table, to_table, options)
end

--- Checks whether a foreign key is recorded in the metadata. Runs no statement, so it can
-- be used anywhere in a migration.
-- ```
-- if foreign_key_exists('recognizes', { column = 'target_id' }) then ... end
-- ```
-- @param from_table [String table that holds the key]
-- @param to_table=nil [String/Map table the key refers to, or the options]
-- @param options=nil [Map column or name of the constraint]
-- @return [Boolean]
function foreign_key_exists(from_table, to_table, options)
  return ActiveRecord.SchemaStatements.foreign_key_exists(from_table, to_table, options)
end

--- Adds a check constraint to an existing table: a condition in SQL that every row has to meet.
-- A write that breaks it fails, with an error text that names the constraint.
-- ```
-- add_check_constraint('bounties', 'reward > 0')
-- add_check_constraint('bounties', 'reward <= 100000', { name = 'bounties_reward_limit' })
-- ```
-- @param table_name [String]
-- @param expression [String SQL condition]
-- @param options=nil [Map name]
function add_check_constraint(table_name, expression, options)
  ActiveRecord.ddl('add_check_constraint', table_name, expression, options)
end

--- Removes a check constraint from a table. In a migration's #change this is only reversible
-- when the expression is given.
-- ```
-- remove_check_constraint('bounties', 'reward > 0')
-- remove_check_constraint('bounties', nil, { name = 'bounties_reward_limit' })
-- ```
-- @param table_name [String]
-- @param expression=nil [String/Map SQL condition of the constraint, or the options]
-- @param options=nil [Map name and if_exists]
function remove_check_constraint(table_name, expression, options)
  ActiveRecord.ddl('remove_check_constraint', table_name, expression, options)
end

--- Checks whether a check constraint of a table is recorded in the metadata. Runs no statement,
-- so it can be used anywhere in a migration.
-- ```
-- if !check_constraint_exists('bounties', { expression = 'reward > 0' }) then ... end
-- ```
-- @param table_name [String]
-- @param options=nil [Map name and expression]
-- @return [Boolean]
function check_constraint_exists(table_name, options)
  return ActiveRecord.SchemaStatements.check_constraint_exists(table_name, options)
end

--- Makes a column NOT NULL, or lets it hold NULL again. Reversible in a migration's #change.
-- ```
-- change_column_null('bounties', 'reason', false, 'No reason given')
-- ```
-- @param table_name [String]
-- @param column_name [String]
-- @param null [Boolean false for NOT NULL, true to allow NULL]
-- @param default=nil [Any value written into the rows that hold NULL before the column is made
--   NOT NULL]
function change_column_null(table_name, column_name, null, default)
  ActiveRecord.ddl('change_column_null', table_name, column_name, null, default)
end

--- Sets or removes the default of a column. In a migration's #change this is only reversible
-- when given as { from = ..., to = ... }.
-- ```
-- change_column_default('bounties', 'reward', { from = nil, to = 50 })
-- ```
-- @param table_name [String]
-- @param column_name [String]
-- @param default [Any the default, written into the SQL as it is, nil to remove it, or a Map
--   with from and to]
function change_column_default(table_name, column_name, default)
  ActiveRecord.ddl('change_column_default', table_name, column_name, default)
end

--- Checks whether a table is part of the schema that ActiveRecord keeps. Runs no statement,
-- so it can be used anywhere in a migration.
-- @param table_name [String]
-- @return [Boolean]
function table_exists(table_name)
  return ActiveRecord.SchemaStatements.table_exists(table_name)
end

--- Deletes the rows that refer to rows that do not exist through a foreign key, or sets
-- their column to NULL, as the ON DELETE action of the foreign key says. Meant to be run
-- right before the foreign key is added to a table that holds rows. Not reversible.
-- ```
-- clean_orphans('character_permissions', 'characters', { on_delete = 'cascade' })
-- ```
-- @param from_table [String table that holds the key]
-- @param to_table [String table the key refers to]
-- @param options=nil [Map column, primary_key and on_delete ('cascade' or 'nullify'; rows of
--   any other action are left as they are)]
-- @return [Number the rows concerned, String 'deleted', 'nullified' or 'kept']
function clean_orphans(from_table, to_table, options)
  return ActiveRecord.ddl('clean_orphans', from_table, to_table, options)
end

--- Creates the foreign keys that the metadata declares but the tables of an SQLite database
-- do not have, after dealing with the rows that break them. Does nothing on other databases.
-- Not reversible.
-- @return [Map numbers of the foreign keys created and left out and of the rows cleaned]
function add_missing_foreign_keys()
  return ActiveRecord.ddl('add_missing_foreign_keys')
end

--- Makes the primary key of an SQLite table AUTOINCREMENT, so that ids are never given out
-- twice. Does nothing on other databases. Not reversible.
-- @param table_name [String]
-- @return [Boolean whether the table was rebuilt]
function add_autoincrement(table_name)
  return ActiveRecord.ddl('add_autoincrement', table_name)
end

--- Adds a foreign key constraint along with an index on the key column.
-- @param args [Map table_name, key, foreign_table and foreign_key, optionally cascade
--   (Boolean, adds ON DELETE CASCADE) and name (name of the constraint)]
function create_reference(args)
  ActiveRecord.ddl('create_reference', args)
end

--- Adds a PRIMARY KEY constraint named '<table_name>_pkey' to a table.
-- @param table_name [String]
-- @param key [String column name]
function create_primary_key(table_name, key)
  ActiveRecord.ddl('create_primary_key', table_name, key)
end

--- Runs a raw SQL statement. Not reversible.
-- @param sql [String]
-- @return [Any whatever the adapter returns]
function execute(sql)
  return ActiveRecord.ddl('execute', sql)
end

local function running_migration(name)
  local migration = ActiveRecord.Migration.current_migration()

  if !migration then
    error(name..' can only be used inside of a running migration!', 0)
  end

  return migration
end

--- Lets a migration's #change run code that differs between migrating and reverting.
-- Shorthand for ActiveRecord::Migration#reversible on the running migration.
-- ```
-- reversible(function(dir)
--   dir:up(function() execute("UPDATE users SET role = 'user'") end)
--   dir:down(function() execute("UPDATE users SET role = NULL") end)
-- end)
-- ```
-- @param callback [Function receives the direction helper]
function reversible(callback)
  running_migration('reversible'):reversible(callback)
end

--- Runs the inverse of the statements made inside of the function. Shorthand for
-- ActiveRecord::Migration#revert on the running migration.
-- @param callback [Function/ActiveRecord::Migration]
function revert(callback)
  running_migration('revert'):revert(callback)
end

--- Writes a number as SQL text without losing any of it: a whole number with all of its
-- digits and never in exponent form, any other number in the shortest form that reads back
-- as the same number.
-- ```
-- ActiveRecord.number_to_sql(76561198000000000) -- '76561198000000000'
-- ActiveRecord.number_to_sql(0.1)               -- '0.1'
-- ```
-- @param value [Number]
-- @return [String]
function ActiveRecord.number_to_sql(value)
  if value % 1 == 0 then
    return string.format('%.0f', value)
  end

  for precision = 15, 16 do
    local text = string.format('%.'..precision..'g', value)

    if tonumber(text) == value then
      return text
    end
  end

  return string.format('%.17g', value)
end

--- Converts a unix timestamp to a date-time string in UTC, in the form that the current
-- database adapter writes into date-time columns: ISO 8601 ('2019-03-09T12:00:00Z') unless
-- the adapter needs another one, as MySQL does ('2019-03-09 12:00:00').
-- @param unix_time [Number]
-- @return [String]
function to_datetime(unix_time)
  local adapter = ActiveRecord.adapter

  if adapter then
    return adapter:format_datetime(unix_time)
  end

  return DateTime:iso(unix_time)
end

--- Converts a unix timestamp to a 'YYYYMMDDHHMMSS' string in the server's local time.
-- @param unix_time [Number]
-- @return [String]
function to_timestamp(unix_time)
  return os.date('%Y%m%d%H%M%S', unix_time)
end

do
  local indent_level = 1
  local prefix_color = Color('cyan')
  local query_color = Color(100, 220, 100)
  local bindings_color = Color(200, 200, 200)
  local max_binding_length = 255

  local function format_binding(value)
    if isnumber(value) then
      return ActiveRecord.number_to_sql(value)
    end

    value = tostring(value)

    if value:match('^%-?%d+%.?%d*$') then
      return value
    end

    local length = #value
    local suffix = '"'

    if length > max_binding_length then
      value = value:sub(1, max_binding_length)
      suffix = '..." ('..length..' characters)'
    end

    return '"'..value:gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('\n', '\\n')..suffix
  end

  --- Returns the indentation level used when printing queries to the console.
  -- @return [Number]
  function ar_get_indent()
    return indent_level
  end

  --- Sets the indentation level used when printing queries to the console.
  -- @param lvl=1 [Number]
  -- @return [Number new indentation level]
  function ar_set_indent(lvl)
    indent_level = lvl or 1
    return indent_level
  end

  --- Increases the indentation level used when printing queries by one.
  -- @return [Number new indentation level]
  function ar_add_indent()
    indent_level += 1
    return indent_level
  end

  --- Decreases the indentation level used when printing queries by one.
  -- @return [Number new indentation level]
  function ar_sub_indent()
    indent_level -= 1
    return indent_level
  end

  --- Prints a query to the console at the current indentation level. Does nothing in
  -- production, unless Settings.debug_output_in_production is set.
  -- The values of the bind parameters, if any, are printed after the query, in the order
  -- of their placeholders. Values longer than 255 characters are cut short.
  -- ```
  -- print_query('Character Load (0s)', 'SELECT * FROM characters WHERE user_id = ?;', { 42 })
  -- -- Character Load (0s) SELECT * FROM characters WHERE user_id = ?; [42]
  -- ```
  -- @param prefix [String label printed in front of the query, e.g. 'User Load (0.001s)']
  -- @param query [String text of the query]
  -- @param bindings=nil [List values of the bind parameters of the query]
  function print_query(prefix, query, bindings)
    if !IS_PRODUCTION or Settings.debug_output_in_production then
      MsgC(prefix_color, string.rep('  ', indent_level)..prefix..' ')
      MsgC(query_color, query)

      if istable(bindings) and #bindings > 0 then
        local values = {}

        for index, value in ipairs(bindings) do
          values[index] = format_binding(value)
        end

        MsgC(bindings_color, ' ['..table.concat(values, ', ')..']')
      end

      Msg('\n')
    end
  end
end

--- Converts a date-time string to a unix timestamp. It understands both the ISO 8601 form
-- ('YYYY-MM-DDTHH:MM:SSZ') and the 'YYYY-MM-DD HH:MM:SS' form, which to_datetime writes
-- depending on the database and in which databases return date-time columns, either with a
-- fraction of a second, which is kept, and a zone offset (+HH, +HH:MM or +HHMM, or Z), which is
-- applied; without an offset the time is read as UTC. The string holds the date-time and nothing
-- else. A number is taken for a unix timestamp and returned as is.
-- ```
-- time_from_timestamp('2019-03-09T12:00:00Z')       -- 1552132800
-- time_from_timestamp('2019-03-09 12:00:00')        -- 1552132800
-- time_from_timestamp('2019-03-09 13:00:00.5+01')   -- 1552132800.5
-- ```
-- @param timestamp [String/Number]
-- @return [Number unix timestamp, or nil if the value is not a date-time]
function time_from_timestamp(timestamp)
  if isnumber(timestamp) then
    return timestamp
  end

  local yy, mm, dd, hh, m, ss, zone = tostring(timestamp)
    :match('^(%d+)%-(%d+)%-(%d+)[T ](%d+):(%d+):(%d+%.?%d*)(.*)$')

  if !yy or ss:end_with('.') then return end

  local offset = 0

  if zone != '' and zone != 'Z' then
    local sign, zone_hours, zone_minutes = zone:match('^([+-])(%d%d):?(%d*)$')

    if !sign or (zone_minutes != '' and #zone_minutes != 2) then return end

    offset = (tonumber(zone_hours) * 3600 + (tonumber(zone_minutes) or 0) * 60) * (sign == '-' ? -1 : 1)
  end

  local year, month = tonumber(yy), tonumber(mm)
  local shift = floor((14 - month) / 12)
  local era_year = year + 4800 - shift
  local era_month = month + 12 * shift - 3
  local unix_epoch_day = 2_472_633
  local day_number = tonumber(dd) + floor((153 * era_month + 2) / 5) + 365 * era_year
    + floor(era_year * 0.25) - floor(era_year / 100) + floor(era_year / 400)

  return (day_number - unix_epoch_day) * 86_400 + tonumber(hh) * 3600 + tonumber(m) * 60 + tonumber(ss) - offset
end

--- Escapes a string for use inside an SQL string literal, using the current adapter.
-- @param str [String]
-- @return [String]
function sql_escape(str)
  return ActiveRecord.adapter:escape(str)
end

--- Reverts the escaping of a string read from the database, using the current adapter.
-- @param str [String]
-- @return [String]
function sql_unescape(str)
  return ActiveRecord.adapter:unescape(str)
end

--- Turns a string into an escaped, quoted SQL string literal, using the current adapter.
-- @param str [String]
-- @return [String]
function sql_quote(str)
  return ActiveRecord.adapter:quote(str)
end

--- Quotes an identifier such as a table or column name, using the current adapter.
-- @param str [String]
-- @return [String]
function sql_quote_name(str)
  return ActiveRecord.adapter:quote_name(str)
end
