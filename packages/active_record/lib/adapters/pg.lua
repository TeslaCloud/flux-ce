--- Adapter for PostgreSQL servers, built on the `pg` binary module (`gmsv_pg`). It is used
-- when the database settings name the 'pg', 'postgres' or 'postgresql' adapter. Queries run
-- asynchronously unless the adapter is in sync mode, bind parameters are numbered ($1,
-- $2 and so on), and insert queries get the id of the new row through RETURNING id.
-- Schema changes can be rolled back, so migrations run in a transaction. It is the only
-- adapter that `flux db:create` can create the database for. The primary connection commits
-- without waiting for the disk unless the database settings turn `async_commit` off: plain
-- saves, the batch of the items storage and migrations. Only the connections of the pool, which
-- run the transactions of ActiveRecord.transaction, always wait for it (see
-- #primary_connection_parameters).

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
-- which ends the statement that waits for it. A statement that the server has received, whose
-- answer does not arrive, is ended the same way, since the connection probes the server after a
-- second of silence. The server probes its side of the connection in the same way and ends the
-- session about a second longer than the transaction timeout after the machine of the game server
-- has stopped answering, so that a session that the game server could not end, as when the
-- network went down after a COMMIT had landed, does not stay open. The pg module opens a lost
-- connection again when its next query needs it, with the same limits.
-- @return [Any the connection of the pg module; nil and the error text when it cannot be opened]
function ActiveRecord.Adapters.Pg:open_connection()
  local settings = self._settings

  if !pg or !settings then
    return nil, 'ActiveRecord - There is no PostgreSQL connection to open another one like'
  end

  local connection = pg.new_connection()
  local success, error_text = connection:connect(settings.host, settings.user, settings.password, settings.database,
    settings.port, 'connect_timeout='..self:connect_timeout()..' tcp_user_timeout='
    ..math.ceil((self:transaction_timeout() + 1) * 1000)..' keepalives=1 keepalives_idle=1 keepalives_interval=1 '
    ..'options=\'-c tcp_keepalives_idle=1 -c tcp_keepalives_interval=1 -c tcp_keepalives_count='
    ..math.ceil(self:transaction_timeout())..'\'')

  if success then
    success, error_text = connection:set_encoding(settings.encoding)
  end

  if !success then
    return nil, 'ActiveRecord - A connection of the pool could not be opened: '..tostring(error_text)
  end

  return connection
end

--- Limits the transaction that has just begun, for that transaction only: it waits for a lock
-- and for each of its statements for at most the transaction timeout (see
-- ActiveRecord::Adapters::Abstract#configure_pool), and the server ends its session when it has
-- stayed idle inside of it for three times as long, as when the server has given up on it. Reads
-- the id of the transaction, and the process of its session and when it started, which
-- #end_session and #commit_outcome use.
-- @param _connection [Any the connection of the pg module that the transaction runs on]
-- @return [Map xid, pid and started; nil and the error text when the limits could not be set]
function ActiveRecord.Adapters.Pg:configure_transaction(_connection)
  local milliseconds = math.ceil(self:transaction_timeout() * 1000)
  local token, error_text = nil, nil

  self:raw_query('SELECT txid_current() AS xid, pid, backend_start::text AS started, '
    ..'set_config(\'lock_timeout\', $1, true), set_config(\'statement_timeout\', $1, true), '
    ..'set_config(\'idle_in_transaction_session_timeout\', $2, true) FROM pg_stat_activity '
    ..'WHERE pid = pg_backend_pid();',
  function(result)
    local row = istable(result) and result[1]

    if istable(row) and tonumber(row.xid) and tonumber(row.pid) and isstring(row.started) then
      token = { xid = tostring(row.xid), pid = tonumber(row.pid), started = row.started }
    end
  end, 'transaction', { tostring(milliseconds), tostring(milliseconds * 3) }, function(query_error)
    error_text = query_error
  end, false)

  if token == nil then
    return nil, error_text or 'ActiveRecord - The limits of the transaction could not be set'
  end

  return token
end

--- Ends the session of a transaction on the server with `pg_terminate_backend`, unless it has
-- ended, whether it is still inside of the transaction or not, and waits for it to end for at
-- most the transaction timeout. A process that has the same id but started later belongs to
-- another session and is left alone.
-- @param token [Map see #configure_transaction]
-- @return [Boolean whether the session has ended]
function ActiveRecord.Adapters.Pg:end_session(token)
  local rows = self:raw_query('SELECT pg_terminate_backend(pid, $3) AS ended FROM pg_stat_activity WHERE pid = $1 '
    ..'AND backend_start::text = $2;', result -> result, 'transaction',
    { token.pid, token.started, math.ceil(self:transaction_timeout() * 1000) }, function() end, false)

  if !istable(rows) then return false end

  local row = rows[1]

  return row == nil or row.ended == true or row.ended == 't'
end

--- Asks the server with `txid_status` whether the transaction of a session that has ended was
-- committed.
-- @param token [Map see #configure_transaction]
-- @return [String 'committed' or 'rolled_back'; nil when the server cannot tell]
function ActiveRecord.Adapters.Pg:commit_outcome(token)
  local rows = self:raw_query('SELECT txid_status($1::bigint) AS status;', result -> result, 'transaction',
    { token.xid }, function() end, false)
  local status = istable(rows) and istable(rows[1]) and rows[1].status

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
-- query that fails within the transaction timeout has been answered, by a server that has closed
-- the connection or by its machine, since one that the network does not deliver fails only after
-- the transaction timeout and a second more (see #open_connection). A connection found closed is
-- opened again by the query, and an opening that fails at its connect timeout counts as no answer
-- too, whichever of the two limits is shorter.
-- @param connection [Any a connection of the pg module]
-- @return [Boolean whether it runs queries, Boolean whether the query was answered]
function ActiveRecord.Adapters.Pg:connection_usable(connection)
  local query_obj = connection:query('SELECT 1;')
  local started = SysTime()

  query_obj:set_sync(true)

  if query_obj:run() == true then
    return true, true
  end

  return false, SysTime() - started < math.min(self:transaction_timeout(), self:connect_timeout())
end

--- Returns the seconds that the opening of a connection waits for the server before it fails: the
-- checkout timeout rounded up, and 2 at the least.
-- @return [Number]
function ActiveRecord.Adapters.Pg:connect_timeout()
  return math.max(math.ceil(self._checkout_timeout), 2)
end

--- Returns the connection parameters that the primary connection adds to its address and login,
-- which the pg module keeps when it opens a lost connection again:
-- `options='-c synchronous_commit=off'` when the database settings leave out `async_commit` or
-- set it to true, and nil when they set it to false. Any other value counts as false, and
-- #connect names it in a line of the console.
--
-- A commit on the primary connection then returns before PostgreSQL has written it to disk,
-- which PostgreSQL does within three times its `wal_writer_delay`, 0.6 seconds by default. This
-- covers every statement of the primary connection: plain saves, the batch of the items storage,
-- which also writes the item side of a purchase or a trade, and migrations. Only what a
-- transaction of ActiveRecord.transaction writes runs on a connection of the pool
-- (#open_connection), which does not get these parameters and keeps the setting of the server, so
-- that its COMMIT waits for the disk.
--
-- A crash of PostgreSQL or of its machine loses the commits of the primary connection from that
-- last stretch, and the database itself comes back consistent, as if they had been rolled back. A
-- crash or a restart of the game server loses nothing that has been committed. While the game
-- server keeps running after such a crash, a lost update stays lost until its column changes
-- again; a lost insert is gone for good, as the later saves of the record update a row that is
-- not there and report success; a lost delete comes back; and PostgreSQL can hand out the ids of
-- lost inserts again, so that the records still in memory write over the rows that get them.
-- Restarting the game server after a crash of PostgreSQL or of its machine makes its memory match
-- the database again, so that nothing is written into rows that are not there or over rows under
-- ids handed out again. The commits of the lost stretch stay lost: the server reads the value
-- from before a lost update, a record whose delete was lost is loaded again, and a record whose
-- insert was lost is gone.
-- @param config [Map database settings]
-- @return [String the connection parameters, or nil when async_commit is not nil or true]
function ActiveRecord.Adapters.Pg:primary_connection_parameters(config)
  local async_commit = config.async_commit

  if async_commit == nil or async_commit == true then
    return "options='-c synchronous_commit=off'"
  end
end

--- Connects to a PostgreSQL server through the 'pg' module and sets the connection
-- encoding, with the parameters of #primary_connection_parameters. An `async_commit` setting
-- that is neither true nor false is named in a line of the console, with the settings file and
-- its section, the first time the adapter tries to connect. Reports a failed connection
-- with #connection_failed. The settings, without those parameters, are kept for the connections
-- of the pool (see ActiveRecord::Adapters::Abstract#configure_pool).
-- @param config [Map database settings: host, user, password, database, port (5432 if
--   omitted), encoding ('UTF8' if omitted), pool, checkout_timeout, transaction_timeout and
--   async_commit (true if omitted)]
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

  local async_commit = config.async_commit

  if async_commit != nil and !isbool(async_commit) and !self._async_commit_reported then
    local shown = isstring(async_commit) ? '"'..async_commit..'"' : tostring(async_commit)

    self._async_commit_reported = true

    ErrorNoHalt('ActiveRecord - async_commit is '..shown..' ('..type(async_commit)..') in the \''
      ..ActiveRecord.db_section..'\' section of '..Flux.find_config('database.yml')
      ..', but it takes true or false (also yes/no or on/off, without quotes): the primary connection '
      ..'waits for the disk.\n')
  end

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

    local success, err = self.connection:connect(host, user, password, database, port,
      self:primary_connection_parameters(config))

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
