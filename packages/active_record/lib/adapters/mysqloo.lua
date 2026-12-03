--- Adapter for MySQL and MariaDB servers, built on the MySQLOO binary module
-- (`gmsv_mysqloo`). It is used when the database settings name the 'mysqloo', 'mysql' or
-- 'mariadb' adapter. Queries run asynchronously unless the adapter is in sync mode, and
-- queries with bind parameters are sent as prepared statements. Tables are created with the
-- InnoDB engine and the encoding of the database settings (utf8mb4 for 'utf8' or none), and
-- the connection gets a query every 30 seconds to keep it alive. Unlike the other adapters, it
-- does not run migrations in a transaction.

class 'ActiveRecord::Adapters::Mysqloo' extends 'ActiveRecord::Adapters::Abstract'

ActiveRecord.Adapters.Mysqloo.types = {
  primary_key = 'bigint(20) NOT NULL AUTO_INCREMENT',
  string = 'varchar(255)',
  text = 'text',
  integer = 'bigint(20)',
  float = 'double',
  decimal = 'decimal',
  datetime = 'datetime',
  timestamp = 'datetime',
  time = 'time',
  date = 'date',
  binary = 'blob',
  boolean = 'tinyint(1)',
  json = 'json',
  bigint = 'bigint(20)'
}

ActiveRecord.Adapters.Mysqloo._sql_syntax = 'mysql'

--- Port that the adapter connects to when the database settings give none.
-- @return [Number]
ActiveRecord.Adapters.Mysqloo.default_port = 3306

--- Returns the character set of the connection and of the tables it creates: the encoding of the
-- database settings, where 'utf8' (or none at all) stands for utf8mb4, the full UTF-8 of
-- MySQL, rather than for its three-byte utf8 that cannot hold emoji.
-- @return [String]
local function character_set()
  local encoding = ActiveRecord.db_settings.encoding

  if !isstring(encoding) or encoding:lower() == 'utf8' or encoding:lower() == 'utf-8' then
    return 'utf8mb4'
  end

  return encoding
end

--- Name of the binary module the adapter is built on.
-- @return [String]
ActiveRecord.Adapters.Mysqloo.binary_module = 'mysqloo'

--- Loads the 'mysqloo' binary module. When it cannot be opened, #connect says how to install
-- it.
function ActiveRecord.Adapters.Mysqloo:init()
  super()

  require_module(self.binary_module)
end

--- Converts a unix timestamp to the date-time form that MySQL takes in date-time columns.
-- @param unix_time [Number]
-- @return [String e.g. '2019-03-09 12:00:00', in UTC]
function ActiveRecord.Adapters.Mysqloo:format_datetime(unix_time)
  return os.date('!%Y-%m-%d %H:%M:%S', unix_time)
end

--- Checks whether the adapter talks to a MySQL database.
-- @return [Boolean always true]
function ActiveRecord.Adapters.Mysqloo:is_mysql()
  return true
end

--- Works out from the version of the server whether an insert can return columns of the rows
-- it has written, which MariaDB can from version 10.5 on and MySQL cannot.
-- @param info [String version of the server, as MySQLOO reports it]
-- @return [Boolean]
local function returns_inserts(info)
  if !info:find('MariaDB', 1, true) then return false end

  local major, minor = info:match('^(%d+)%.(%d+)')

  major, minor = tonumber(major) or 0, tonumber(minor) or 0

  return major > 10 or (major == 10 and minor >= 5)
end

--- Checks whether an insert can return columns of the rows it has written, as the version of
-- the server read when the connection was made tells.
-- @return [Boolean false while there is no connection]
function ActiveRecord.Adapters.Mysqloo:supports_insert_returning()
  return self._insert_returning == true
end

--- The adapter keeps a pool of connections for transactions.
-- @return [Boolean always true]
function ActiveRecord.Adapters.Mysqloo:supports_pool()
  return true
end

--- Starts opening a connection to the server and the database of the primary one for the pool,
-- in the thread of MySQLOO; #connection_ready waits for it. It does not connect again by itself
-- when it is lost, which would run the rest of a transaction outside of it, nor is it opened
-- again later: a connection that has been lost is closed, and another one takes its place (see
-- ActiveRecord::Adapters::Abstract#checkout_verified_connection).
-- @return [Any the database object of MySQLOO; nil and the error text without settings]
function ActiveRecord.Adapters.Mysqloo:open_connection()
  local settings = self._settings

  if !mysqloo or !settings then
    return nil, 'ActiveRecord - There is no MySQL connection to open another one like'
  end

  local connection = nil

  if !isstring(settings.socket) then
    connection = mysqloo.connect(settings.host, settings.user, settings.password, settings.database, settings.port)
  else
    connection = mysqloo.connect(settings.host, settings.user, settings.password, settings.database, settings.port,
      settings.socket, settings.flags or 0)
  end

  connection:setAutoReconnect(false)
  connection:connect()

  return connection
end

--- Waits for a query that has been started on a connection of the pool, for as long as the
-- deadline allows: calls the wait function of the connection again and again, which returns at
-- once on a connection that has been made, after delivering the callbacks of the queries on it
-- that are done, until the query stops running, which it does once its callbacks have been
-- delivered. The wait function of the query would wait as long as the system takes to
-- give up on the connection, since MySQLOO has no timeout for reading.
-- @param connection [Any the connected database object of MySQLOO that runs the query]
-- @param query_obj [Any a started query object of MySQLOO]
-- @param deadline [Number SysTime after which to give up]
-- @return [Boolean whether the query has finished]
local function finish_within(connection, query_obj, deadline)
  while query_obj:isRunning() do
    if SysTime() > deadline then
      return false
    end

    connection:wait()
  end

  return true
end

--- Runs a statement on a connection of the pool and waits for it until a deadline, see
-- finish_within.
-- @param connection [Any a connected database object of MySQLOO]
-- @param sql [String]
-- @param deadline [Number SysTime after which to give up]
-- @return [Boolean whether it has run, List the rows it returned, Boolean whether it has
--   finished, with or without an error]
local function run_within(connection, sql, deadline)
  local query_obj = connection:query(sql)
  local failed = false

  query_obj.onError = function() failed = true end
  query_obj:start()

  local finished = finish_within(connection, query_obj, deadline)

  if !finished or failed then
    return false, nil, finished
  end

  return true, query_obj:getData() or {}, true
end

--- Seconds that a connection of the pool may stay idle on the server, inside of a transaction or
-- not, before the server closes it, so that a session that the server has given up on keeps no
-- locks for longer. The connections that wait in the pool are kept alive with the primary one
-- (see #connect), by a timer, which does not run while an empty server hibernates; the next
-- transaction replaces one that the database has closed meanwhile (see
-- ActiveRecord::Adapters::Abstract#checkout_verified_connection).
-- @return [Number]
ActiveRecord.Adapters.Mysqloo.pool_wait_timeout = 60

--- Name of the internal table in which every transaction on a connection of the pool writes the
-- number of the transaction in the row of the connection, which tells after a COMMIT whose
-- answer was lost whether it was committed (see #commit_outcome). The row is deleted once the
-- outcome is known (see #forget_session); the row of a connection that is closed without that,
-- as when the outcome could not be learned, stays until the purge of the rows that have not been
-- written for a week (see #create_marker_table).
-- @return [String]
ActiveRecord.Adapters.Mysqloo.marker_table = 'ar_commit_markers'

--- Creates the table of the commit markers on a connection of the pool if it does not exist yet,
-- as the table of the migrations that have been run is created, and deletes the rows that have
-- not been written for a week, those of connections that are gone. Runs once per start of the
-- server, on its first connection of the pool.
-- @param connection [Any a connected database object of MySQLOO]
-- @return [Boolean whether the table exists]
function ActiveRecord.Adapters.Mysqloo:create_marker_table(connection)
  local context = self:get_context()
  local failed = false

  self:set_context({ connection = connection, sync = true, transaction_open = false, raise_errors = false })

  local success, exception = pcall(function()
    ActiveRecord.SchemaStatements.create_table(self.marker_table, { id = false, if_not_exists = true }, function(t)
      t:create('marker', 'varchar(32) NOT NULL PRIMARY KEY')
      t:create('sequence', 'bigint NOT NULL')
      t:create('updated_at', 'timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP')
    end)

    self:raw_query('DELETE FROM '..self.marker_table..' WHERE updated_at < NOW() - INTERVAL 7 DAY;', nil,
      'transaction', nil, function() failed = true end, false)
  end)

  self:set_context(context)

  if !success then
    error_with_traceback(tostring(exception))
  end

  return success and !failed
end

--- Sets up the session of a connection of the pool: its character set, and the limits of the
-- transactions on it, which last as long as the session: a transaction waits for a row lock
-- and for a table lock for at most the transaction timeout (see
-- ActiveRecord::Adapters::Abstract#configure_pool), rounded up to whole seconds, on MariaDB
-- each of its statements runs for at most that long, and the session is closed after
-- #pool_wait_timeout idle seconds. Reads the id of the session, which #end_session ends, and
-- creates the table of the commit markers the first time. The first session of a connection
-- gives it the key of its row of commit markers, made of the id of the session and the time of
-- the database, which no other session of the database has had, even one of another server that
-- shares it, since the database gives every session that it runs at once another id and starts
-- counting them again only when it restarts; a row that is left with that key is deleted.
-- @param connection [Any a connected database object of MySQLOO]
-- @return [Boolean whether the session could be set up]
function ActiveRecord.Adapters.Mysqloo:prepare_connection(connection)
  connection:setCharacterSet(character_set())

  local deadline = SysTime() + self:transaction_timeout() + 1
  local seconds = math.max(math.ceil(self:transaction_timeout()), 1)
  local limits = 'SET SESSION innodb_lock_wait_timeout = '..seconds..', lock_wait_timeout = '..seconds
    ..', wait_timeout = '..self.pool_wait_timeout

  if tostring(connection:serverInfo()):find('MariaDB', 1, true) then
    limits ..= ', max_statement_time = '..seconds
  end

  if !run_within(connection, limits, deadline) then return false end

  local success, rows = run_within(connection, 'SELECT CONNECTION_ID() AS id, UNIX_TIMESTAMP() AS now', deadline)
  local row = success and rows[1]
  local session = istable(row) and tonumber(row.id)

  if !session then return false end

  if !self._marker_table_ready then
    self._marker_table_ready = self:create_marker_table(connection)

    if !self._marker_table_ready then return false end
  end

  if !self._markers[connection] then
    local key = string.format('%x-%x', session, tonumber(row.now) or 0)

    if !run_within(connection, 'DELETE FROM '..self.marker_table..' WHERE marker = '..self:quote(key), deadline) then
      return false
    end

    self._markers[connection] = { key = key, sequence = 0 }
  end

  self._sessions[connection] = session

  return true
end

--- Waits until a connection of the pool has been made, and sets up its session the first time
-- (see #prepare_connection).
-- @param connection [Any a database object of MySQLOO]
-- @param deadline [Number SysTime after which to give up]
-- @return [Boolean whether it can run queries, String the error text when it cannot]
function ActiveRecord.Adapters.Mysqloo:connection_ready(connection, deadline)
  while connection:status() == mysqloo.DATABASE_CONNECTING do
    if SysTime() > deadline then
      return false, 'ActiveRecord - A connection of the pool was not made within the checkout timeout'
    end
  end

  if connection:status() != mysqloo.DATABASE_CONNECTED then
    return false, 'ActiveRecord - A connection of the pool could not be made'
  end

  if !self._prepared_connections[connection] then
    if !self:prepare_connection(connection) then
      return false, 'ActiveRecord - The session of a connection of the pool could not be set up'
    end

    self._prepared_connections[connection] = true
  end

  return true
end

--- Closes a connection of the pool.
-- @param connection [Any a database object of MySQLOO]
function ActiveRecord.Adapters.Mysqloo:close_connection(connection)
  self._prepared_connections[connection] = nil

  connection:disconnect()
end

--- Checks whether a connection of the pool still runs queries, with a `SELECT 1` that it waits
-- for until the transaction timeout and a second more. A connection that the server has closed
-- is not opened again: the ping of MySQLOO would open it, but it would also make the connection
-- open itself again on its own from then on, with a session that has neither the limits of the
-- pool (see #prepare_connection) nor the id that ends it, and the next transaction takes another
-- connection in its place instead (see
-- ActiveRecord::Adapters::Abstract#checkout_verified_connection).
-- @param connection [Any a database object of MySQLOO]
-- @return [Boolean whether it runs queries, Boolean whether the server answered the query]
function ActiveRecord.Adapters.Mysqloo:connection_usable(connection)
  local success, _rows, finished = run_within(connection, 'SELECT 1', SysTime() + self:transaction_timeout() + 1)

  return success, finished == true
end

--- Writes the number of the transaction that has just begun on a connection of the pool into the
-- row of the connection in the table of the commit markers (see #marker_table), inside of the
-- transaction, so that the row holds it once the transaction has been committed and not
-- otherwise.
-- @param connection [Any the database object of MySQLOO that the transaction runs on]
-- @return [Map session, marker and sequence; nil and the error text when the row could not be
--   written]
function ActiveRecord.Adapters.Mysqloo:configure_transaction(connection)
  local marker = self._markers[connection]
  local session = self._sessions[connection]

  if !marker or !session then
    return nil, 'ActiveRecord - The connection of the transaction has no session set up'
  end

  local error_text = nil

  marker.sequence += 1

  self:raw_query('INSERT INTO '..self.marker_table..' (marker, sequence) VALUES ('..self:quote(marker.key)..', '
    ..marker.sequence..') ON DUPLICATE KEY UPDATE sequence = VALUES(sequence);', nil, 'transaction', nil,
  function(query_error)
    error_text = query_error
  end, false)

  if error_text != nil then
    return nil, error_text
  end

  return { session = session, marker = marker.key, sequence = marker.sequence }
end

--- Ends the session of a transaction on the server with `KILL`, unless it has ended, which is
-- not reported as an error, and waits for at most the transaction timeout until the server has
-- removed it from its list of sessions. Needs no privilege, since every connection of the pool
-- has the same user.
-- @param token [Map see #configure_transaction]
-- @return [Boolean whether the session is gone]
function ActiveRecord.Adapters.Mysqloo:end_session(token)
  local session = string.format('%d', token.session)
  local deadline = SysTime() + self:transaction_timeout()
  local ignore = function() end

  self:expect_failure(ignore, error_text -> error_text:find('Unknown thread id', 1, true) != nil)
  self:raw_query('KILL '..session..';', nil, 'transaction', nil, ignore, false)

  while SysTime() <= deadline do
    local rows = self:raw_query('SELECT COUNT(*) AS n FROM information_schema.PROCESSLIST WHERE ID = '..session..';',
      result -> result, 'transaction', nil, function() end, false)

    if !istable(rows) then return false end
    if tonumber(rows[1]?.n) == 0 then return true end
  end

  return false
end

--- Reads the row of the connection of a transaction whose session has ended in the table of the
-- commit markers: the transaction was committed when the row holds its number.
-- @param token [Map see #configure_transaction]
-- @return [String 'committed' or 'rolled_back'; nil when the row could not be read]
function ActiveRecord.Adapters.Mysqloo:commit_outcome(token)
  local rows = self:raw_query('SELECT sequence FROM '..self.marker_table..' WHERE marker = '..self:quote(token.marker)
    ..';', result -> result, 'transaction', nil, function() end, false)

  if !istable(rows) then return end

  local sequence = tonumber(rows[1]?.sequence) or 0

  return sequence >= token.sequence ? 'committed' : 'rolled_back'
end

--- Deletes the row of commit markers of a connection whose transaction has been settled, with a
-- statement in the current context, the primary connection outside of transactions.
-- @param token [Map see #configure_transaction]
function ActiveRecord.Adapters.Mysqloo:forget_session(token)
  self:raw_query('DELETE FROM '..self.marker_table..' WHERE marker = '..self:quote(token.marker)..';', nil, 'delete',
    nil, nil, self.marker_table)
end

--- Connects to a MySQL server through MySQLOO and sends it an asynchronous query every 30
-- seconds to keep the connection alive, and one on every connection that waits in the pool,
-- which the server would otherwise close after #pool_wait_timeout seconds, as it does while an
-- empty server hibernates and the timer stops (see #pool_wait_timeout); the ping of MySQLOO
-- would hold the server for as long as the database does not answer. Reports a failed
-- connection with #connection_failed. The pending queries are counted from zero again, since
-- those started on a connection that has failed never run. The settings are kept for the
-- connections of the pool (see ActiveRecord::Adapters::Abstract#configure_pool).
-- @param config [Map database settings: host, user, password, database, port (3306 if
--   omitted), socket, flags, pool, checkout_timeout and transaction_timeout]
-- @param on_connected=nil [Function called with the adapter once the connection is ready]
-- @param on_failed=nil [Function called with the adapter and the error text when the
--   connection fails, in place of #on_connection_failed]
function ActiveRecord.Adapters.Mysqloo:connect(config, on_connected, on_failed)
  local host, user, password, port, database, socket, flags =
    config.host, config.user, config.password, config.port, config.database, config.socket, config.flags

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
    socket = socket,
    flags = flags
  }
  self._prepared_connections = self._prepared_connections or setmetatable({}, { __mode = 'k' })
  self._sessions = self._sessions or setmetatable({}, { __mode = 'k' })
  self._markers = self._markers or setmetatable({}, { __mode = 'k' })

  if mysqloo then
    local client_flag = flags or 0

    self._insert_returning = nil

    self:forget_pending()

    if !isstring(socket) then
      self.connection = mysqloo.connect(host, user, password, database, port)
    else
      self.connection = mysqloo.connect(host, user, password, database, port, socket, client_flag)
    end

    self.connection.onConnected = function(connection)
      local success, error_message = connection:setCharacterSet(character_set())

      self._insert_returning = returns_inserts(tostring(connection:serverInfo()))

      if !success then
        ErrorNoHalt('ActiveRecord - Failed to set the MySQL character set to '..character_set()..'!\n')
        error_with_traceback(error_message)
      end

      if isfunction(on_connected) then on_connected(self) end
    end

    self.connection.onConnectionFailed = function(_database, error_text)
      self._insert_returning = nil

      self:connection_failed(error_text, on_failed)
    end

    self.connection:connect()

    timer.Create('Mysqloo#keep_alive', 30, 0, function()
      if self.connection then
        self.connection:query('SELECT 1;'):start()
      end

      for _, connection in ipairs(self._idle_connections) do
        connection:query('SELECT 1;'):start()
      end
    end)
  else
    ErrorNoHalt(
      'ActiveRecord - MySQLOO is not found!\nIt is not an fpkg package yet: copy gmsv_mysqloo to your '..
      'lua/bin folder by hand!\n'
    )
  end
end

--- Waits until a condition is met, delivering the callbacks of MySQLOO in the meantime, for as
-- long as the timeout allows. MySQLOO connects and runs the queries in a thread of its own and
-- calls their callbacks only from its Think hook, which does not run while the server waits, and
-- from the wait functions of its objects. The condition is checked again and again, and once the
-- primary connection has been made, each check is preceded by its wait function, which then
-- returns at once after delivering the callbacks of the queries that are done; the wait
-- function of a query, which waits however long the query takes, is never called. Gives up at
-- once when there is no primary connection or it could not be made. Callbacks delivered by a
-- wait may wait themselves: MySQLOO delivers from a nested wait the queries that have finished
-- since.
-- @param condition [Function returns true once there is nothing more to wait for]
-- @param timeout=10 [Number seconds after which to stop waiting]
-- @return [Boolean whether the condition is met]
function ActiveRecord.Adapters.Mysqloo:wait_until(condition, timeout)
  local deadline = SysTime() + (timeout or 10)
  local connecting = mysqloo.DATABASE_CONNECTING
  local connected = mysqloo.DATABASE_CONNECTED

  while condition() != true do
    local connection = self.connection

    if !connection or SysTime() > deadline then
      return false
    end

    local status = connection:status()

    if status == connected then
      connection:wait()
    elseif status != connecting then
      return false
    end
  end

  return true
end

--- Closes the MySQL connection, if there is one, and the idle connections of the pool, and stops
-- keeping it alive.
function ActiveRecord.Adapters.Mysqloo:disconnect()
  if self.connection then
    self.connection:disconnect(true)
  end

  self:close_pool()

  timer.Remove('Mysqloo#keep_alive')

  self.connection = nil
  self._insert_returning = nil
end

--- Escapes a string using the MySQL connection. Requires an established connection.
-- @param str [String]
-- @return [String]
function ActiveRecord.Adapters.Mysqloo:escape(str)
  return self.connection:escape(str)
end

--- Quotes an identifier such as a table or column name with backticks, doubling the
-- backticks in it.
-- @param str [String]
-- @return [String]
function ActiveRecord.Adapters.Mysqloo:quote_name(str)
  return '`'..string.gsub(str, '`', '``')..'`'
end

--- Runs a raw SQL query on the MySQL server, for #raw_query, on the connection that the open
-- transaction has checked out or else on the primary one. In sync mode this blocks until
-- the query is done; otherwise the query is counted among the pending queries until its
-- callback is delivered. Without a connection the query is put into the queue instead.
-- A query that is given bindings is run as a prepared statement.
-- @param query [String SQL to run]
-- @param callback=nil [Function called with the result rows (a List of row Maps), the
--   query string, the time the query took in seconds, the bindings and, for 'update' and
--   'delete' queries, the number of rows they have changed or deleted. For 'insert' queries
--   the result is a single row with the id of the inserted row instead]
-- @param query_type=nil [String lowercase query type, e.g. 'insert']
-- @param bindings=nil [List values of the ? placeholders in the query. A query that is
--   given bindings has to be a single statement]
-- @param error_callback=nil [Function called with the error text if the query fails]
-- @param table_name=nil [String the table of the query, see #start_pending]
-- @param record_id=nil [Any the id of the only row that the query touches, see #start_pending]
-- @return [Any whatever the callback returns in sync mode, nothing otherwise]
function ActiveRecord.Adapters.Mysqloo:send_query(query, callback, query_type, bindings, error_callback, table_name,
                                                  record_id)
  local connection = self:current_connection()

  if !connection then
    return self:queue(query, callback, query_type, bindings, error_callback)
  end

  local query_obj = nil

  if bindings and #bindings > 0 then
    query_obj = connection:prepare((query:gsub(';%s*$', '')))

    for index, value in ipairs(bindings) do
      if isnumber(value) then
        query_obj:setNumber(index, value)
      elseif isbool(value) then
        query_obj:setBoolean(index, value)
      else
        query_obj:setString(index, tostring(value))
      end
    end
  else
    query_obj = connection:query(query)
  end

  local query_start = SysTime()
  local success_func = function(completed_query, result)
    if callback then
      local affected = nil

      if query_type == 'insert' then
        result = { { id = completed_query:lastInsert() } }
      elseif query_type == 'update' or query_type == 'delete' then
        affected = completed_query:affectedRows()
      end

      return self:run_callback(callback, result, query, query_start, bindings, affected)
    end
  end

  if self._sync then
    local pooled = connection != self.connection
    local error_text = nil

    if pooled and self:connection_lost(connection) then
      return self:report_failure(query, 'ActiveRecord - The connection of the transaction has been lost',
        error_callback)
    end

    query_obj.onError = function(_query_obj, text)
      error_text = text
    end

    query_obj:start()

    if !pooled then
      query_obj:wait(false)
    elseif !finish_within(connection, query_obj, query_start + self:transaction_timeout() + 1) then
      self:mark_lost(connection)

      return self:report_failure(query, 'ActiveRecord - The database did not answer within '
        ..(self:transaction_timeout() + 1)..' second(s)', error_callback)
    end

    if error_text then
      return self:report_failure(query, error_text, error_callback)
    end

    local data = query_obj:getData()

    if data then
      return success_func(query_obj, data)
    end
  else
    local sequence = self:start_pending(table_name, record_id)

    query_obj.onSuccess = function(completed_query, result)
      self:finish_pending(sequence)

      success_func(completed_query, result)
    end

    query_obj.onError = function(_query_obj, error_text)
      self:finish_pending(sequence)

      self:report_failure(query, error_text, error_callback, false)
    end

    query_obj.onAborted = function()
      self:finish_pending(sequence)
    end

    query_obj:start()
  end
end

--- Sets the table options (InnoDB engine and default character set) on a query before its
-- SQL is built.
-- @param query [ActiveRecord::Query]
-- @param _query_type [String unused]
-- @param _queue=nil [Boolean unused]
function ActiveRecord.Adapters.Mysqloo:append_query(query, _query_type, _queue)
  query.options = 'ENGINE=InnoDB DEFAULT CHARSET='..character_set()
end

--- Makes the column the primary key of the table when a 'primary_key' column is created.
-- @param query [ActiveRecord::Query query the column was added to]
-- @param column [String column name]
-- @param _args [Map unused]
-- @param _obj [ActiveRecord::Query unused]
-- @param type [String abstract column type]
-- @param _def [String unused]
function ActiveRecord.Adapters.Mysqloo:create_column(query, column, _args, _obj, type, _def)
  if type == 'primary_key' then
    query:set_primary_key(column)
  end
end
