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
-- when it is lost, which would run the rest of a transaction outside of it: #connection_usable
-- does after a failed transaction.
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

--- Sets up the session of a connection of the pool: its character set, and the limits of the
-- transactions on it, which last as long as the session: a transaction waits for a row lock
-- and for a table lock for at most the transaction timeout (see
-- ActiveRecord::Adapters::Abstract#configure_pool), rounded up to whole seconds, and on MariaDB
-- each of its statements runs for at most that long.
-- @param connection [Any a connected database object of MySQLOO]
-- @return [Boolean whether the session could be set up]
function ActiveRecord.Adapters.Mysqloo:prepare_connection(connection)
  connection:setCharacterSet(character_set())

  local seconds = math.max(math.ceil(self:transaction_timeout()), 1)
  local limits = 'SET SESSION innodb_lock_wait_timeout = '..seconds..', lock_wait_timeout = '..seconds

  if tostring(connection:serverInfo()):find('MariaDB', 1, true) then
    limits ..= ', max_statement_time = '..seconds
  end

  local query_obj = connection:query(limits)
  local failed = false

  query_obj.onError = function() failed = true end
  query_obj:start()

  return finish_within(connection, query_obj, SysTime() + self:transaction_timeout() + 1) and !failed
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

--- Checks whether a connection of the pool still runs queries, with a ping, which connects again
-- when the connection has been lost, with a session that has no transaction open, which it sets
-- up again (see #prepare_connection).
-- @param connection [Any a database object of MySQLOO]
-- @return [Boolean]
function ActiveRecord.Adapters.Mysqloo:connection_usable(connection)
  return connection:ping() == true and self:prepare_connection(connection)
end

--- Connects to a MySQL server through MySQLOO and sends it an asynchronous query every 30
-- seconds to keep the connection alive; the ping of MySQLOO would hold the server for as long as
-- the database does not answer. Reports a failed connection with #connection_failed. The
-- pending queries are counted from zero again, since those started on a connection that has
-- failed never run. The settings are kept for the connections of the pool (see
-- ActiveRecord::Adapters::Abstract#configure_pool).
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
-- since, as a probe on MariaDB 11.8 showed.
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
