--- Adapter for PostgreSQL servers, built on the `pg` binary module (`gmsv_pg`). It is used
-- when the database settings name the 'pg', 'postgres' or 'postgresql' adapter. Queries run
-- asynchronously unless the adapter is in sync mode, bind parameters are numbered ($1,
-- $2 and so on), and insert queries get the id of the new row through RETURNING id.
-- Schema changes can be rolled back, so migrations run in a transaction. It is the only
-- adapter that `flux db:create` can create the database for.

class 'ActiveRecord::Adapters::Pg' extends 'ActiveRecord::Adapters::Abstract'

ActiveRecord.Adapters.Pg.types = {
  primary_key = 'bigserial primary key',
  string = 'character varying',
  text = 'text',
  integer = 'integer',
  float = 'float',
  decimal = 'decimal',
  datetime = 'timestamp',
  timestamp = 'timestamp',
  time = 'time',
  date = 'date',
  binary = 'bytea',
  boolean = 'boolean',
  json = 'json',
  bigint = 'bigint'
}

ActiveRecord.Adapters.Pg._sql_syntax = 'postgresql'

--- Port that the adapter connects to when the database settings give none.
-- @return [Number]
ActiveRecord.Adapters.Pg.default_port = 5432

--- Name of the binary module the adapter is built on.
-- @return [String]
ActiveRecord.Adapters.Pg.binary_module = 'pg'

--- Loads the 'pg' binary module. When it cannot be opened, #connect says how to install it.
function ActiveRecord.Adapters.Pg:init()
  super()

  require_module(self.binary_module)
end

--- Checks whether the adapter talks to a PostgreSQL database.
-- @return [Boolean always true]
function ActiveRecord.Adapters.Pg:is_postgres()
  return true
end

--- PostgreSQL can roll back schema changes.
-- @return [Boolean always true]
function ActiveRecord.Adapters.Pg:supports_ddl_transactions()
  return true
end

--- PostgreSQL inserts can return columns of the rows they have written.
-- @return [Boolean always true]
function ActiveRecord.Adapters.Pg:supports_insert_returning()
  return true
end

--- PostgreSQL inserts can name the unique index whose conflicts they resolve.
-- @return [Boolean always true]
function ActiveRecord.Adapters.Pg:supports_insert_conflict_target()
  return true
end

--- The adapter keeps a pool of connections for transactions.
-- @return [Boolean always true]
function ActiveRecord.Adapters.Pg:supports_pool()
  return true
end

--- Opens a connection to the server and the database of the primary one, with its encoding,
-- for the pool, giving up after the checkout timeout (see
-- ActiveRecord::Adapters::Abstract#configure_pool), or 2 seconds when it is shorter, the least
-- that libpq waits. The connection is closed when the server has not acknowledged what was sent
-- on it for a second longer than the transaction timeout, as when the network to it is down,
-- which ends the statement that waits for it. The pg module opens a lost connection again when
-- its next query needs it, with the same limits.
-- @return [Any the connection of the pg module; nil and the error text when it cannot be opened]
function ActiveRecord.Adapters.Pg:open_connection()
  local settings = self._settings

  if !pg or !settings then
    return nil, 'ActiveRecord - There is no PostgreSQL connection to open another one like'
  end

  local connection = pg.new_connection()
  local success, error_text = connection:connect(settings.host, settings.user, settings.password, settings.database,
    settings.port, 'connect_timeout='..math.max(math.ceil(self._checkout_timeout), 2)..' tcp_user_timeout='
    ..math.ceil((self:transaction_timeout() + 1) * 1000))

  if success then
    success, error_text = connection:set_encoding(settings.encoding)
  end

  if !success then
    return nil, 'ActiveRecord - A connection of the pool could not be opened: '..tostring(error_text)
  end

  return connection
end

--- Limits how long the transaction that has just begun waits for a lock and for each of its
-- statements to the transaction timeout (see ActiveRecord::Adapters::Abstract#configure_pool),
-- for that transaction only, and reads its id, which #commit_status asks the server about.
-- @return [String the id of the transaction; nil and the error text when the limits could not
--   be set]
function ActiveRecord.Adapters.Pg:configure_transaction()
  local milliseconds = math.ceil(self:transaction_timeout() * 1000)
  local token, error_text = nil, nil

  self:raw_query('SELECT txid_current() AS xid, set_config(\'lock_timeout\', \''..milliseconds..'\', true), '
    ..'set_config(\'statement_timeout\', \''..milliseconds..'\', true);', function(result)
    token = istable(result) and istable(result[1]) and tostring(result[1].xid) or nil
  end, 'transaction', nil, function(query_error)
    error_text = query_error
  end, false)

  if token == nil or !token:match('^%d+$') then
    return nil, error_text or 'ActiveRecord - The limits of the transaction could not be set'
  end

  return token
end

--- Asks the server whether a transaction whose COMMIT has failed was committed, on the
-- connection of the pool that it ran on, which the pg module opens again once it has been
-- lost.
-- @param connection [Any a connection of the pg module]
-- @param token [String the id of the transaction, see #configure_transaction]
-- @return [String 'committed' or 'rolled_back'; nil when the server cannot be asked or has not
--   decided yet]
function ActiveRecord.Adapters.Pg:commit_status(connection, token)
  if !isstring(token) or !self:verify_connection(connection) then return end

  local query_obj = connection:query('SELECT txid_status($1::bigint) AS status;')

  query_obj:set_sync(true)

  local success, rows = query_obj:run(token)
  local status = success and istable(rows) and istable(rows[1]) and rows[1].status

  if status == 'committed' then
    return 'committed'
  elseif status == 'aborted' then
    return 'rolled_back'
  end
end

--- Closes a connection of the pool.
-- @param connection [Any a connection of the pg module]
function ActiveRecord.Adapters.Pg:close_connection(connection)
  connection:disconnect()
end

--- Checks whether a connection of the pool still runs queries, with a synchronous `SELECT 1`. A
-- connection that the server has lost runs it on another connection, which the pg module opens.
-- @param connection [Any a connection of the pg module]
-- @return [Boolean]
function ActiveRecord.Adapters.Pg:connection_usable(connection)
  local query_obj = connection:query('SELECT 1;')

  query_obj:set_sync(true)

  return query_obj:run() == true
end

--- Connects to a PostgreSQL server through the 'pg' module and sets the connection
-- encoding. Reports a failed connection with #connection_failed. The settings are kept for the
-- connections of the pool (see ActiveRecord::Adapters::Abstract#configure_pool).
-- @param config [Map database settings: host, user, password, database, port (5432 if
--   omitted), encoding ('UTF8' if omitted), pool, checkout_timeout and transaction_timeout]
-- @param on_connected=nil [Function called with the adapter once the connection is ready]
-- @param on_failed=nil [Function called with the adapter and the error text when the
--   connection fails, in place of #on_connection_failed]
function ActiveRecord.Adapters.Pg:connect(config, on_connected, on_failed)
  local host, user, password, port, database = config.host, config.user, config.password, config.port, config.database

  if !port then
    port = self.default_port
  end

  if host == 'localhost' then
    host = '127.0.0.1'
  end

  self:configure_pool(config)

  self._settings = {
    host = host,
    user = user,
    password = password,
    database = database,
    port = port,
    encoding = config.encoding or 'UTF8'
  }

  if pg then
    self.connection = pg.new_connection()

    local success, err = self.connection:connect(host, user, password, database, port)

    if success then
      success, err = self.connection:set_encoding(config.encoding or 'UTF8')

      if !success then
        ErrorNoHalt('ActiveRecord - Failed to set connection encoding:\n')
        error_with_traceback(err)
      end

      if isfunction(on_connected) then on_connected(self) end
    else
      self:connection_failed(err, on_failed)
    end
  else
    ErrorNoHalt(
      'ActiveRecord - PostgreSQL (pg) is not found!\nUncomment s.depends \'gmsv_pg\' in the packagespec.lua of '..
      'your gamemode and run "fpkg install" to put gmsv_pg in your lua/bin folder!\n'
    )
  end
end

--- Closes the PostgreSQL connection, if there is one, and the idle connections of the pool.
function ActiveRecord.Adapters.Pg:disconnect()
  if self.connection then
    self.connection:disconnect()
  end

  self:close_pool()

  self.connection = nil
end

--- Escapes a string using the PostgreSQL connection. Requires an established connection.
-- @param str [String]
-- @return [String]
function ActiveRecord.Adapters.Pg:escape(str)
  return self.connection:escape(str)
end

--- Turns a string into an escaped SQL string literal using the PostgreSQL connection.
-- @param str [String]
-- @return [String]
function ActiveRecord.Adapters.Pg:quote(str)
  return self.connection:quote(str)
end

--- Quotes an identifier such as a table or column name using the PostgreSQL connection.
-- @param str [String]
-- @return [String]
function ActiveRecord.Adapters.Pg:quote_name(str)
  return self.connection:quote_name(str)
end

--- Returns the placeholder of a bind parameter, which is numbered in PostgreSQL.
-- @param index [Number position of the parameter in the list of bindings, starting at 1]
-- @return [String '$1', '$2' and so on]
function ActiveRecord.Adapters.Pg:placeholder(index)
  return '$'..index
end

--- Runs a raw SQL query on the PostgreSQL server, for #raw_query, on the connection that the
-- open transaction has checked out or else on the primary one. In sync mode this blocks
-- until the query is done; otherwise the query is counted among the pending queries until
-- its result or error is delivered. Without a connection the query is put into the queue
-- instead.
-- @param query [String SQL to run]
-- @param callback=nil [Function called with the result rows (a List of row Maps), the
--   query string, the time the query took in seconds, the bindings and the number of rows
--   that the query has inserted, changed or deleted]
-- @param query_type=nil [String unused]
-- @param bindings=nil [List values of $1, $2 and so on in the query. A query that is
--   given bindings has to be a single statement]
-- @param error_callback=nil [Function called with the error text if the query fails]
-- @param table_name=nil [String the table of the query, see #start_pending]
-- @param record_id=nil [Any the id of the only row that the query touches, see #start_pending]
-- @return [Any whatever the callback returns in sync mode, nothing otherwise]
function ActiveRecord.Adapters.Pg:send_query(query, callback, query_type, bindings, error_callback, table_name,
                                             record_id)
  local connection = self:current_connection()

  if !connection then
    return self:queue(query, callback, query_type, bindings, error_callback)
  end

  bindings = bindings or {}

  local query_obj = connection:query(query)
  local query_start = SysTime()
  local sequence = nil
  local success_func = function(result, affected)
    if callback then
      return self:run_callback(callback, result, query, query_start, bindings, affected)
    end
  end

  query_obj:on('success', function(result, _size, affected)
    self:finish_pending(sequence)

    success_func(result, affected)
  end)

  query_obj:on('error', function(error_text)
    self:finish_pending(sequence)

    self:report_failure(query, error_text, error_callback, false)
  end)

  if self._sync then
    local pooled = connection != self.connection

    if pooled and self:connection_lost(connection) then
      return self:report_failure(query, 'ActiveRecord - The connection of the transaction has been lost',
        error_callback)
    end

    query_obj:set_sync(true)

    local success, res, _size, affected = query_obj:run(unpack(bindings))

    if success then
      return success_func(res, affected)
    end

    if pooled and !connection:is_open() and SysTime() - query_start >= self:transaction_timeout() then
      self:mark_lost(connection)
    end

    return self:report_failure(query, res, error_callback)
  else
    query_obj:set_sync(false)
    query_obj:run(unpack(bindings))

    sequence = self:start_pending(table_name, record_id)
  end
end

--- Waits until a condition is met, delivering the results of the asynchronous queries in
-- the meantime. A synchronous query of the pg module does not wait for the asynchronous
-- queries that are queued before it, and the module delivers their results on the Think
-- hook, which does not run while the server waits. Gives up after the timeout.
-- @param condition [Function returns true once there is nothing more to wait for]
-- @param timeout=10 [Number seconds after which to give up]
-- @return [Boolean whether the condition is met]
function ActiveRecord.Adapters.Pg:wait_until(condition, timeout)
  local deadline = SysTime() + (timeout or 10)
  local deliver = {}

  for name, callback in pairs(hook.GetTable().Think or {}) do
    if isstring(name) and name:find('^LuaEventEmitterManager_') then
      deliver[#deliver + 1] = callback
    end
  end

  while condition() != true do
    if SysTime() > deadline then
      return false
    end

    for _, callback in ipairs(deliver) do
      callback()
    end
  end

  return true
end

--- Makes the column the primary key of the table when a 'primary_key' column is created.
-- @param query [ActiveRecord::Query query the column was added to]
-- @param column [String column name]
-- @param _args [Map unused]
-- @param _obj [ActiveRecord::Query unused]
-- @param type [String abstract column type]
-- @param _def [String unused]
function ActiveRecord.Adapters.Pg:create_column(query, column, _args, _obj, type, _def)
  if type == 'primary_key' then
    query:set_primary_key(column)
  end
end

--- Appends 'RETURNING id' to insert queries, so that the id of the new row is passed
-- to the query callback. Queries into tables without an id column set `without_id` on
-- the query to go without it.
-- @param query [ActiveRecord::Query]
-- @param query_string [String generated SQL]
-- @param query_type [String lowercase query type]
-- @return [String the extended SQL for 'insert' queries, nil for other query types]
function ActiveRecord.Adapters.Pg:append_query_string(query, query_string, query_type)
  if query_type == 'insert' and !query.without_id then
    return query_string..' RETURNING id'
  end
end
