--- Adapter for PostgreSQL servers, built on the `pg` binary module (`gmsv_pg`). It is used
-- when the database settings name the 'pg', 'postgres' or 'postgresql' adapter. Queries run
-- asynchronously unless the adapter is in sync mode, bind parameters are numbered ($1,
-- $2 and so on), and insert queries get the id of the new row through RETURNING id.
-- Schema changes can be rolled back, so migrations run in a transaction. It is the only
-- adapter that `flux db:create` can create the database for. The primary connection commits
-- without waiting for the disk unless the database settings turn `async_commit` off: plain
-- saves, the batch of the items storage and migrations. Only the connections of the pool, which
-- run the transactions of ActiveRecord.transaction, always wait for it (see
-- #primary_connection_parameters). The primary connection commits so only with a pg module that
-- checks every connection it opens again (see #check_server): when PostgreSQL has started again
-- since the adapter connected to it, nothing more is sent to it and the gamemode reloads the map.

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
-- connection again when its next query needs it, with the same limits. While the primary connection
-- commits without waiting for the disk, the connection runs the check of #check_server before
-- anything else whenever it is opened, and none is opened until #connect has read that check.
-- @return [Any the connection of the pg module; nil and the error text when it cannot be opened]
function ActiveRecord.Adapters.Pg:open_connection()
  local settings = self._settings

  if !pg or !settings then
    return nil, 'ActiveRecord - There is no PostgreSQL connection to open another one like'
  end

  if self._check_wanted and !self._server_check then
    return nil, 'ActiveRecord - No connection of the pool is opened before the primary connection has connected and '
      ..'read the check that each of them runs while the primary one commits without waiting for the disk'
  end

  local connection = pg.new_connection()

  if self._server_check then
    connection:set_check(self._server_check)
  end

  local success, error_text, details = connection:connect(settings.host, settings.user, settings.password,
    settings.database, settings.port, 'connect_timeout='..self:connect_timeout()..' tcp_user_timeout='
    ..math.ceil((self:transaction_timeout() + 1) * 1000)..' keepalives=1 keepalives_idle=1 keepalives_interval=1 '
    ..'options=\'-c tcp_keepalives_idle=1 -c tcp_keepalives_interval=1 -c tcp_keepalives_count='
    ..math.ceil(self:transaction_timeout())..'\'')

  if !success and self:restart_detected(details) then
    return nil, self._refusal
  end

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
-- too, whichever of the two limits is shorter. A connection opened again to a server that does not
-- pass the check of #check_server counts as not answered.
-- @param connection [Any a connection of the pg module]
-- @return [Boolean whether it runs queries, Boolean whether the query was answered]
function ActiveRecord.Adapters.Pg:connection_usable(connection)
  local query_obj = connection:query('SELECT 1;')
  local started = SysTime()

  query_obj:set_sync(true)

  local success, _error_text, details = query_obj:run()

  if success == true then
    return true, true
  end

  if self:restart_detected(details) then
    return false, false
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
-- #connect names it in a line of the console. #connect leaves the parameters out as well in fpkg's
-- tasks and when the pg module cannot run the check of #check_server (see
-- #async_commit_supported).
--
-- A commit on the primary connection then returns before PostgreSQL has written it to disk,
-- which PostgreSQL does within three times its `wal_writer_delay`, 0.6 seconds by default. This
-- covers every statement of the primary connection: plain saves, the batch of the items storage,
-- which also writes the item side of a purchase or a trade, and the migrations that the game
-- server runs. Only what a transaction of ActiveRecord.transaction writes runs on a connection of
-- the pool (#open_connection), which does not get these parameters and keeps the setting of the
-- server, so that its COMMIT waits for the disk.
--
-- A crash of PostgreSQL or of its machine loses the commits of the primary connection from that
-- last stretch, and the database itself comes back consistent, as if they had been rolled back. A
-- crash or a restart of the game server loses nothing that has been committed. Once PostgreSQL has
-- started again or recovered, the first statement or connection of the game server that reaches it
-- finds out (see #check_server) before anything is sent: from then on nothing is sent to it (see
-- ActiveRecord::Adapters::Abstract#database_restarted) and the gamemode reloads the map, so that
-- the memory of the game server matches the database again. That keeps a lost update from staying
-- lost only in the database, the later saves of a record whose insert was lost from updating a row
-- that is not there, a record whose delete was lost from living on in memory, and the records still
-- in memory from writing over the rows of the ids that PostgreSQL hands out again. The commits of
-- the lost stretch stay lost: the map reads the value from before a lost update, a record whose
-- delete was lost is loaded again, and a record whose insert was lost is gone.
-- @param config [Map database settings]
-- @return [String the connection parameters, or nil when async_commit is not nil or true]
function ActiveRecord.Adapters.Pg:primary_connection_parameters(config)
  local async_commit = config.async_commit

  if async_commit == nil or async_commit == true then
    return "options='-c synchronous_commit=off'"
  end
end

--- Connects to a PostgreSQL server through the 'pg' module and sets the connection encoding, with
-- the parameters of #primary_connection_parameters, and, when those turn asynchronous commit on,
-- sets the check of #check_server, without which no connection of the pool is opened. A primary
-- connection whose check cannot be read is closed and replaced by one that was never connected, as
-- after an attempt that failed, and the connection fails; until an attempt succeeds, the queries on
-- the primary connection fail at once (see #send_query). An `async_commit` setting that is neither
-- true nor false is named in a line of the console, with the settings file and its section, the
-- first time the adapter tries to connect. So is a pg module that cannot run the check, after which
-- the primary connection waits for the disk. Reports a failed connection with #connection_failed.
-- The settings, without those parameters, are kept for the connections of the pool (see
-- ActiveRecord::Adapters::Abstract#configure_pool).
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

    local parameters = self:primary_connection_parameters(config)

    if parameters and !self:async_commit_supported() then
      parameters = nil
    end

    self._check_wanted = parameters != nil

    local success, err = self.connection:connect(host, user, password, database, port, parameters)

    if success and parameters then
      success, err = self:check_server()

      if !success then
        self.connection:disconnect()
        self.connection = pg.new_connection()
      end
    end

    self._linked = success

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

--- Checks whether the primary connection may commit without waiting for the disk with the pg
-- module that is loaded: on the game server only when the module can run the check of
-- #check_server, which gmsv_pg can from its release after 2.1.0 on, the one with
-- `DatabaseConnection:set_check`. Never in fpkg's tasks, so that the migrations that they run are
-- on disk before they go on. Says in a line of the console, the first time, that a module which
-- cannot run the check is too old.
-- @return [Boolean]
function ActiveRecord.Adapters.Pg:async_commit_supported()
  if IS_TASK then return false end
  if isfunction(self.connection.set_check) then return true end

  if !self._check_reported then
    self._check_reported = true

    print('ActiveRecord - This pg module cannot check, on the connections it opens again, that PostgreSQL has not '
      ..'started again or recovered from a crash since the server connected, which asynchronous commit needs, as a '
      ..'game server that keeps running after a crash of PostgreSQL would write over what it lost: the primary '
      ..'connection waits for the disk. Update the gmsv_pg package to a release after 2.1.0 to commit without waiting.')
  end

  return false
end

--- Reads when the PostgreSQL server that the primary connection has just connected to started and
-- when it last reset its shared statistics, which it does when it recovers from a crash, also from
-- the crash of a single one of its processes, after which it goes on without starting again. Then
-- has the pg module check before anything else, on every connection that it opens from then on,
-- that both are still the same: on the primary connection when the module opens it again after it
-- was lost, and on every connection of the pool (#open_connection). A server that has started again
-- since or recovered from a crash, as after a crash, a clean restart, a restore from a backup or a
-- switch to another server, does not pass: the module sends nothing to it, not even what was queued
-- for it, and fails the statement or the connection that needed it, through which the adapter
-- learns of the restart (see #restart_detected). PostgreSQL offers no way to tell a crash from a
-- clean restart, so both count, and so does a reset of the statistics of the WAL archiver that an
-- administrator asks for, alone or, from PostgreSQL 17 on, with all the shared statistics. So does
-- a check that fails with an error at the server, as under a `statement_timeout` too short for it
-- or when the server runs out of memory. A connection lost to the network or ended by the server
-- goes to the same server when it is opened again and passes. Both times are compared as seconds
-- since the epoch, which the settings of the session, such as DateStyle and TimeZone, do not
-- change.
-- @return [Boolean whether the check is set, String the error text when it is not]
function ActiveRecord.Adapters.Pg:check_server()
  local query_obj = self.connection:query('SELECT extract(epoch FROM pg_postmaster_start_time())::text AS started, '
    ..'extract(epoch FROM (SELECT stats_reset FROM pg_stat_archiver))::text AS stats_reset, '
    .."to_char(pg_postmaster_start_time() AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI:SS.US') AS started_at;")

  query_obj:set_sync(true)

  local success, rows = query_obj:run()
  local row = success and istable(rows) and rows[1]
  local started = istable(row) and row.started

  if !isstring(started) then
    return false, success ? 'ActiveRecord - The start time of the PostgreSQL server could not be read' : rows
  end

  local stats_reset = 'NULL'

  if isstring(row.stats_reset) then
    stats_reset = self.connection:quote(row.stats_reset)..'::numeric'
  end

  self._server_started = tostring(row.started_at)..' UTC'
  self._server_check = 'SELECT extract(epoch FROM pg_postmaster_start_time()) = '..self.connection:quote(started)
    ..'::numeric AND extract(epoch FROM (SELECT stats_reset FROM pg_stat_archiver)) IS NOT DISTINCT FROM '
    ..stats_reset..';'

  self.connection:set_check(self._server_check)

  return true
end

--- Checks whether a statement or a connection of the pg module has failed because the server did
-- not pass the check of #check_server, and stops all traffic to the database if so (see
-- ActiveRecord::Adapters::Abstract#database_restarted).
-- @param details=nil [Map the error details of the pg module]
-- @return [Boolean]
function ActiveRecord.Adapters.Pg:restart_detected(details)
  if !istable(details) or details.check_failed != true then return false end

  self:database_restarted('the PostgreSQL server that started at '..tostring(self._server_started)
    ..' has started again or recovered from a crash since, or another one has taken its place')

  return true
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

--- Quotes an identifier such as a table or column name using the PostgreSQL connection, or by
-- doubling its double quotes while the primary connection has not connected, which the pg module
-- cannot quote with, so that a query can be built and fail through its error callback.
-- @param str [String]
-- @return [String]
function ActiveRecord.Adapters.Pg:quote_name(str)
  if !self._linked then
    return '"'..str:gsub('"', '""')..'"'
  end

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
-- instead, and on a primary connection that has not connected it fails at once.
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

  if !self._linked and connection == self.connection then
    return self:report_failure(query, 'ActiveRecord - Not sent: the server has not connected to the database',
      error_callback)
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

  query_obj:on('error', function(error_text, details)
    self:finish_pending(sequence)

    if self:restart_detected(details) then
      return self:refuse_query(error_callback, false)
    end

    self:report_failure(query, error_text, error_callback, false)
  end)

  if self._sync then
    local pooled = connection != self.connection

    if pooled and self:connection_lost(connection) then
      return self:report_failure(query, 'ActiveRecord - The connection of the transaction has been lost',
        error_callback)
    end

    query_obj:set_sync(true)

    local success, res, details, affected = query_obj:run(unpack(bindings))

    if success then
      return success_func(res, affected)
    end

    if self:restart_detected(details) then
      return self:refuse_query(error_callback)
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
