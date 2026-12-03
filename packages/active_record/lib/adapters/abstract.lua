--- Base class of the database adapters. An adapter connects ActiveRecord to one kind of
-- database: it opens the connection, runs raw SQL, escapes and quotes values, and tells
-- the query builder about the SQL dialect (its `types` table maps the abstract column
-- types such as 'string' to SQL types, `placeholder` gives the form of a bind parameter).
-- It can run queries asynchronously or, in sync mode, block until the result is there,
-- and it keeps a queue of deferred queries that is worked off one query a second. It counts
-- the asynchronous queries that it has started and that are pending, and it watches the queries
-- of a transaction for `ActiveRecord::Base#transaction` (see `watch_queries`).
--
-- The adapters of database servers keep a pool of connections, at most `pool` of them as the
-- database settings say (5 unless they say otherwise, 2 at the least). A transaction checks one
-- out for as long as it runs (see `checkout_connection`), so that it does not wait for the
-- statements outside of it. Those all run on one primary connection, which is not part of what
-- transactions check out: this is the one way in which the pool differs from a pool that hands
-- every caller a connection of its own. The asynchronous statements run there one after another
-- in the order they were started, which their callers rely on (an update follows the insert of
-- the same row without waiting for it, a delete follows the save it undoes), and spreading them
-- over several connections would buy nothing but that order lost, since the server has one Lua
-- thread that starts them all. The SQLite adapter has one connection and no pool.
--
-- The abstract adapter talks to no database; `ActiveRecord::Adapters::Sqlite`,
-- `ActiveRecord::Adapters::Mysqloo` and `ActiveRecord::Adapters::Pg` override what their
-- database needs and send the queries in `send_query`, which `raw_query` calls.
-- `ActiveRecord.establish_connection` creates the adapter named in the database settings and
-- stores it in `ActiveRecord.adapter`. An adapter for another database is a class
-- `ActiveRecord::Adapters::<Name>` that extends this one, placed in `lib/adapters/<name>.lua`.

ActiveRecord.Adapters = ActiveRecord.Adapters or {}

class 'ActiveRecord::Adapters::Abstract'

ActiveRecord.Adapters.Abstract._queue = {}
ActiveRecord.Adapters.Abstract._connected = false
ActiveRecord.Adapters.Abstract._sync = false
ActiveRecord.Adapters.Abstract._transaction_open = false
ActiveRecord.Adapters.Abstract._sql_syntax = 'abstract'
ActiveRecord.Adapters.Abstract._raise_errors = false
ActiveRecord.Adapters.Abstract._pending = 0
ActiveRecord.Adapters.Abstract.last_error = nil

--- Number of connections that an adapter with a pool opens at most when the database settings
-- give no `pool`.
-- @return [Number]
ActiveRecord.Adapters.Abstract.default_pool = 5

--- Seconds that a transaction waits for a connection of the pool that is being opened when the
-- database settings give no `checkout_timeout`.
-- @return [Number]
ActiveRecord.Adapters.Abstract.default_checkout_timeout = 2

--- Seconds that a transaction waits at most, each time, for a lock, for one of its statements
-- and for the statements of the primary connection before one of its own, when the database
-- settings give no `transaction_timeout`.
-- @return [Number]
ActiveRecord.Adapters.Abstract.default_transaction_timeout = 2

--- Seconds that transactions fail at once after the database could not be reached for the first
-- time; each further failure doubles them, up to #max_pool_backoff.
-- @return [Number]
ActiveRecord.Adapters.Abstract.min_pool_backoff = 2

--- Seconds that transactions fail at once at most after the database could not be reached.
-- @return [Number]
ActiveRecord.Adapters.Abstract.max_pool_backoff = 60

--- Resets the connection state, the sync flag, the query queue and the pool of an adapter that is
-- being created.
function ActiveRecord.Adapters.Abstract:init()
  self._connected = false
  self._sync = false
  self._raise_errors = false
  self._transaction_open = false
  self._pending = 0
  self._pending_statements = {}
  self._pending_ids = {}
  self._statement_sequence = 0
  self._queue = {}
  self._idle_connections = {}
  self._lost_connections = setmetatable({}, { __mode = 'k' })
  self._pooled_connections = 0
  self._pool_size = self.default_pool
  self._checkout_timeout = self.default_checkout_timeout
  self._transaction_timeout = self.default_transaction_timeout
  self._pool_backoff = 0
  self._unreachable_until = 0
  self._refusal = nil
end

--- Sets whether a failed query raises a Lua error, on top of being printed. The migrator
-- turns this on while a migration runs, so that the migration is canceled on the first
-- failed statement.
-- @param raise [Boolean]
-- @return [ActiveRecord::Adapters::Abstract(self)]
function ActiveRecord.Adapters.Abstract:raise_errors(raise)
  self._raise_errors = raise
  return self
end

--- Reports a failed query. The error is printed, remembered in the last_error field and,
-- if #raise_errors is on, raised as a Lua error.
-- @param query [String SQL that failed]
-- @param error_text [String error reported by the database]
-- @param raise=true [Boolean false to never raise, e.g. when called from a callback that
--   the database module runs asynchronously]
function ActiveRecord.Adapters.Abstract:query_failed(query, error_text, raise)
  error_text = tostring(error_text)
  self.last_error = error_text

  if raise != false and self._raise_errors then
    error('ActiveRecord - '..self:get_sql_std()..' query failed!\n'..error_text..'\nQuery: '..query, 0)
  end

  ErrorNoHalt('ActiveRecord - '..self:get_sql_std()..' query error!\n')
  long_error('Query: '..query..'\n')
  error_with_traceback(error_text)
end

--- Checks whether the database can roll back schema changes (CREATE TABLE, ALTER TABLE
-- and so on) made inside of a transaction. Migrations are wrapped in a transaction when
-- it can.
-- @return [Boolean false, unless overridden by the adapter]
function ActiveRecord.Adapters.Abstract:supports_ddl_transactions()
  return false
end

--- Checks whether an insert can return columns of the rows it has written (RETURNING).
-- @return [Boolean false, unless overridden by the adapter]
function ActiveRecord.Adapters.Abstract:supports_insert_returning()
  return false
end

--- Checks whether an insert can name the unique index whose conflicts it resolves (ON
-- CONFLICT with columns).
-- @return [Boolean false, unless overridden by the adapter]
function ActiveRecord.Adapters.Abstract:supports_insert_conflict_target()
  return false
end

--- Starts a transaction on the database.
-- @param callback=nil [Function called once the database has started it]
-- @param error_callback=nil [Function called with the error text if it could not be started]
function ActiveRecord.Adapters.Abstract:begin_db_transaction(callback, error_callback)
  self:raw_query('BEGIN;', callback, 'transaction', nil, error_callback)
  self._transaction_open = true
end

--- Commits the open transaction of the database.
-- @param callback=nil [Function called once the database has answered the COMMIT without an
--   error; PostgreSQL answers so when it has rolled back a transaction in which a statement failed]
-- @param error_callback=nil [Function called with the error text if the COMMIT failed]
function ActiveRecord.Adapters.Abstract:commit_db_transaction(callback, error_callback)
  self:raw_query('COMMIT;', callback, 'transaction', nil, error_callback)
  self._transaction_open = false
end

--- Rolls the open transaction of the database back.
-- @param callback=nil [Function called once the database has rolled it back]
-- @param error_callback=nil [Function called with the error text if the ROLLBACK failed]
function ActiveRecord.Adapters.Abstract:rollback_db_transaction(callback, error_callback)
  self:raw_query('ROLLBACK;', callback, 'transaction', nil, error_callback)
  self._transaction_open = false
end

--- Checks whether a transaction started with #begin_db_transaction is open.
-- @return [Boolean]
function ActiveRecord.Adapters.Abstract:transaction_open()
  return self._transaction_open == true
end

--- Checks whether the database enforces foreign keys on this connection right now.
-- @return [Boolean true, unless overridden by the adapter]
function ActiveRecord.Adapters.Abstract:foreign_keys_enabled()
  return true
end

--- Stops enforcing foreign keys until #enable_foreign_keys is called. The migrator does so
-- while a migration runs on a database whose schema changes rebuild tables, as those of
-- SQLite do, since dropping a table that is referenced would otherwise delete the rows that
-- refer to it. It has to be called outside of a transaction. The abstract adapter leaves
-- the enforcement on.
-- @return [Boolean whether the enforcement was on and has been turned off]
function ActiveRecord.Adapters.Abstract:disable_foreign_keys()
  return false
end

--- Enforces foreign keys again after #disable_foreign_keys. Does nothing in the abstract
-- adapter.
function ActiveRecord.Adapters.Abstract:enable_foreign_keys()
end

--- Counts the rows that refer to rows that do not exist through a foreign key, which can
-- only be written while #disable_foreign_keys is in effect.
-- @param _table_name=nil [String only count the rows of this table]
-- @return [Map numbers of such rows, keyed by the foreign key; empty in the abstract adapter]
function ActiveRecord.Adapters.Abstract:foreign_key_violations(_table_name)
  return {}
end

--- Raises an error if more rows refer to rows that do not exist through a foreign key than
-- before, see #foreign_key_violations. Does nothing in the abstract adapter.
-- @param _table_name=nil [String only check the rows of this table]
-- @param _before=nil [Map what #foreign_key_violations returned before; these rows are not
--   reported]
function ActiveRecord.Adapters.Abstract:check_foreign_keys(_table_name, _before)
end

--- Switches the adapter between synchronous (blocking) and asynchronous query mode.
-- In sync mode #raw_query waits for the result and returns what the query callback returns.
-- @param sync [Boolean true to make queries blocking]
-- @return [ActiveRecord::Adapters::Abstract(self)]
function ActiveRecord.Adapters.Abstract:sync(sync)
  self._sync = sync
  return self
end

--- Converts a unix timestamp to the date-time string that the adapter writes into
-- date-time columns.
-- @param unix_time [Number]
-- @return [String ISO 8601 in UTC, e.g. '2019-03-09T12:00:00Z', unless overridden]
function ActiveRecord.Adapters.Abstract:format_datetime(unix_time)
  return DateTime:iso(unix_time)
end

--- Waits until a condition is met, running what the asynchronous queries have to do once
-- they are done in the meantime. Adapters that connect at once and whose synchronous queries
-- wait for the asynchronous ones started before them, as that of SQLite does, do not need to
-- wait, and the abstract adapter only checks the condition.
-- @param condition [Function returns true once there is nothing more to wait for]
-- @param _timeout=10 [Number seconds after which to give up]
-- @return [Boolean whether the condition is met]
function ActiveRecord.Adapters.Abstract:wait_until(condition, _timeout)
  return condition() == true
end

--- Checks whether the adapter is in synchronous (blocking) query mode.
-- @return [Boolean]
function ActiveRecord.Adapters.Abstract:is_sync()
  return self._sync == true
end

--- Returns the SQL dialect the adapter speaks.
-- @return [String 'abstract', 'mysql', 'postgresql' or 'sqlite']
function ActiveRecord.Adapters.Abstract:get_sql_std()
  return self._sql_syntax
end

--- Checks whether the adapter talks to a PostgreSQL database.
-- @return [Boolean false, unless overridden by the adapter]
function ActiveRecord.Adapters.Abstract:is_postgres()
  return false
end

--- Checks whether the adapter talks to a MySQL database.
-- @return [Boolean false, unless overridden by the adapter]
function ActiveRecord.Adapters.Abstract:is_mysql()
  return false
end

--- Checks whether the adapter talks to an SQLite database.
-- @return [Boolean false, unless overridden by the adapter]
function ActiveRecord.Adapters.Abstract:is_sqlite()
  return false
end

--- Connects to the database. The abstract implementation only marks the adapter as
-- connected and never calls the callbacks; real adapters override it and report a failed
-- connection with #connection_failed.
-- @param _config [Map database settings: host, user, password, port, database]
-- @param _on_connected=nil [Function called with the adapter once the connection is ready]
-- @param _on_failed=nil [Function called with the adapter and the error text when the
--   connection fails, in place of #on_connection_failed]
function ActiveRecord.Adapters.Abstract:connect(_config, _on_connected, _on_failed)
  self._connected = true
end

--- Reports a connection that has failed: to the callback that #connect was given for it, or
-- else to #on_connection_failed.
-- @param error_text [String error reported by the database module]
-- @param on_failed=nil [Function the on_failed callback of #connect]
function ActiveRecord.Adapters.Abstract:connection_failed(error_text, on_failed)
  if isfunction(on_failed) then
    on_failed(self, tostring(error_text))
  else
    self:on_connection_failed(error_text)
  end
end

--- Closes the database connection. The abstract implementation only clears the
-- connected flag.
-- @param _config=nil [Map unused]
function ActiveRecord.Adapters.Abstract:disconnect(_config)
  self._connected = false
end

--- Reads the pool settings from the database settings: `pool`, the most connections that the
-- adapter opens, the primary one included (#default_pool unless given, 2 at the least);
-- `checkout_timeout`, the seconds that a transaction waits for a connection of the pool that is
-- being opened in the background, as MySQLOO opens them (#default_checkout_timeout unless
-- given); and `transaction_timeout`, the seconds that a transaction waits at most for a lock, for
-- one of its statements and for the statements before one of its own
-- (#default_transaction_timeout unless given, 0.1 at the least). Called by the adapters with a
-- pool when they connect.
-- @param config [Map database settings]
function ActiveRecord.Adapters.Abstract:configure_pool(config)
  local size = tonumber(config.pool)
  local timeout = tonumber(config.checkout_timeout)
  local transaction_timeout = tonumber(config.transaction_timeout)

  self._pool_size = math.max(math.floor(size or self.default_pool), 2)
  self._checkout_timeout = (timeout and timeout >= 0) ? timeout : self.default_checkout_timeout
  self._transaction_timeout = math.max(transaction_timeout or self.default_transaction_timeout, 0.1)
end

--- Returns the seconds that a transaction waits at most, each time, for a lock, for one of its
-- statements and for the statements of the primary connection before one of its own, see
-- #configure_pool.
-- @return [Number]
function ActiveRecord.Adapters.Abstract:transaction_timeout()
  return self._transaction_timeout
end

--- Sets the limits of a transaction that has just begun on a connection of the pool, as the
-- adapters need them per transaction, and returns what #settle_transaction needs to end its
-- session and learn the outcome of its COMMIT. Returns an empty token in the abstract adapter.
-- @param _connection [Any the connection of the pool that the transaction runs on]
-- @return [Map the token; nil and the error text when the limits could not be set]
function ActiveRecord.Adapters.Abstract:configure_transaction(_connection)
  return {}
end

--- Ends the session of a transaction on the database, on the connection of the current context,
-- and waits until it is gone, after which the transaction cannot commit anymore. Says no in the
-- abstract adapter.
-- @param _token [Map what #configure_transaction returned]
-- @return [Boolean whether the session is gone]
function ActiveRecord.Adapters.Abstract:end_session(_token)
  return false
end

--- Asks the database, on the connection of the current context, whether the transaction of a
-- session that has ended was committed. Knows nothing in the abstract adapter.
-- @param _token [Map what #configure_transaction returned]
-- @return [String 'committed' or 'rolled_back'; nil when the database cannot tell]
function ActiveRecord.Adapters.Abstract:commit_outcome(_token)
end

--- Forgets what the database keeps for a transaction once its outcome is known. Does nothing in
-- the abstract adapter.
-- @param _token [Map what #configure_transaction returned]
function ActiveRecord.Adapters.Abstract:forget_session(_token)
end

--- Makes the outcome of a transaction final and learns it, on another connection of the pool,
-- which never waits behind the statements of the primary connection: ends the session of the
-- transaction (see #end_session), so that a COMMIT that may still be pending cannot land anymore,
-- and then, for a transaction whose COMMIT was sent, asks the database whether it was committed
-- (see #commit_outcome). Gives up when no connection that can run queries can be checked out (see
-- #checkout_verified_connection), and after the transaction timeout on each statement. It runs
-- right after the transaction has ended, when a back-off of the pool (see #mark_unreachable) may
-- come from that very transaction, and therefore tries while the pool backs off; an attempt that
-- fails puts the back-off back unless the failure has made the pool back off longer (see
-- #restore_backoff), and a transaction that it settles ends it. It is tried once: what it cannot
-- end is ended by the database once it has stayed idle for too long.
-- ```
-- local outcome = adapter:settle_transaction(transaction.token, true)
-- ```
-- @param token [Map what #configure_transaction returned]
-- @param committing [Boolean whether the COMMIT of the transaction was sent]
-- @return [String 'committed' or 'rolled_back'; nil when the outcome could not be made final]
function ActiveRecord.Adapters.Abstract:settle_transaction(token, committing)
  if !istable(token) then return end

  local backoff, unreachable_until = self._pool_backoff, self._unreachable_until

  self._unreachable_until = 0

  local helper = self:checkout_verified_connection()

  if helper == nil then
    self:restore_backoff(backoff, unreachable_until)

    return
  end

  local context = self:get_context()

  self:set_context({ connection = helper, sync = true, transaction_open = false, raise_errors = false })

  local success, outcome = pcall(function()
    if !self:end_session(token) then return end

    if committing then
      return self:commit_outcome(token)
    end

    return 'rolled_back'
  end)

  self:set_context(context)

  if !success then
    error_with_traceback(tostring(outcome))

    outcome = nil
  end

  if outcome == nil then
    self:restore_backoff(backoff, unreachable_until)
  else
    self:mark_reachable()
  end

  self:checkin_connection(helper, outcome == nil)

  if outcome != nil then
    self:forget_session(token)
  end

  return outcome
end

--- @warning [Internal]
-- Puts back the back-off of the pool that #settle_transaction has lifted to try, unless
-- the pool backs off longer by then, as after a failed attempt (see #mark_unreachable): the
-- step and the end of the back-off are each the larger of the two, so that a back-off that had
-- ended stays ended and one that the attempt has set is kept.
-- @param backoff [Number the step of the back-off before the attempt, in seconds]
-- @param unreachable_until [Number the SysTime at which the back-off before the attempt ends]
function ActiveRecord.Adapters.Abstract:restore_backoff(backoff, unreachable_until)
  self._pool_backoff = math.max(self._pool_backoff, backoff)
  self._unreachable_until = math.max(self._unreachable_until, unreachable_until)
end

--- Checks whether the adapter keeps a pool of connections for transactions.
-- @return [Boolean false, unless overridden by the adapter]
function ActiveRecord.Adapters.Abstract:supports_pool()
  return false
end

--- Opens a connection for the pool, connected to the database of the primary one. Opens none in
-- the abstract adapter; the adapters with a pool override it.
-- @return [Any the connection; nil and the error text when it cannot be opened]
function ActiveRecord.Adapters.Abstract:open_connection()
  return nil, 'ActiveRecord - The '..tostring(self.class_name)..' adapter has no pool of connections'
end

--- Closes a connection of the pool. Does nothing in the abstract adapter.
-- @param _connection [Any]
function ActiveRecord.Adapters.Abstract:close_connection(_connection)
end

--- Waits until a connection of the pool that is being opened can run queries.
-- @param _connection [Any]
-- @param _deadline [Number SysTime after which to give up]
-- @return [Boolean whether it can, String the error text when it cannot; true in the abstract
--   adapter]
function ActiveRecord.Adapters.Abstract:connection_ready(_connection, _deadline)
  return true
end

--- Checks whether a connection of the pool can still run queries after a statement on it has
-- failed, which the adapters find out with a query of their own; the abstract adapter assumes
-- that it can.
-- @param _connection [Any]
-- @return [Boolean whether it can, Boolean whether the database answered the query, as it does
--   on a connection that it has closed]
function ActiveRecord.Adapters.Abstract:connection_usable(_connection)
  return true, true
end

--- Checks a connection out of the pool for a transaction, which runs its queries on it until
-- #checkin_connection: an idle one, or one that is opened for it while the pool has room. A
-- connection that is still being opened is waited for until the checkout timeout. When every
-- connection is checked out, which only transactions that are open further up the stack can
-- have done, none can come back while it waits, so it gives up at once. While the pool backs off
-- after the database could not be reached (see #mark_unreachable), it gives up at once as well,
-- so that an outage does not hold the server on every transaction.
-- @return [Any the connection; nil and the error text when there is none]
function ActiveRecord.Adapters.Abstract:checkout_connection()
  if self._refusal then
    return nil, self._refusal
  end

  if SysTime() < self._unreachable_until then
    return nil, 'ActiveRecord - The database could not be reached; transactions fail at once for another '
      ..math.ceil(self._unreachable_until - SysTime())..' second(s)'
  end

  local connection = table.remove(self._idle_connections)

  if connection == nil then
    if self._pooled_connections + 1 >= self._pool_size then
      return nil, 'ActiveRecord - Every connection of the pool ('..self._pool_size..') is checked out by an open '
        ..'transaction'
    end

    local error_text = nil

    connection, error_text = self:open_connection()

    if connection == nil then
      self:mark_unreachable()

      return nil, error_text
    end

    self._pooled_connections += 1
  end

  local ready, error_text = self:connection_ready(connection, SysTime() + self._checkout_timeout)

  if !ready then
    self:discard_connection(connection)
    self:mark_unreachable()

    return nil, error_text
  end

  return connection
end

--- Checks whether a connection of the pool can run queries after something on it has failed (see
-- #connection_usable), and makes the pool back off when it cannot because the database did not
-- answer. Says no at once, as for a database that did not answer, while the pool backs off, for a
-- connection that has been given up on (see #mark_lost) and once the database has restarted (see
-- #database_restarted).
-- @param connection [Any]
-- @return [Boolean whether it can, Boolean whether the database answered]
function ActiveRecord.Adapters.Abstract:verify_connection(connection)
  if self._refusal or SysTime() < self._unreachable_until or self._lost_connections[connection] then
    return false, false
  end

  local usable, answered = self:connection_usable(connection)

  if usable then
    return true, true
  end

  if !answered then
    self:mark_unreachable()
  end

  return false, answered == true
end

--- Checks a connection of the pool out that can run queries, for a transaction or for the
-- settlement of one: the connection given, on which a statement has failed, when it still can
-- (see #verify_connection), and otherwise an idle one that can or one that is opened for it (see
-- #checkout_connection). A connection that cannot run queries while the database answers, as one
-- that the database has closed, is closed and the next one is tried, so that the connections
-- that a restart or a failover of the database has closed do not fail the transaction. Gives
-- nothing when the database did not answer.
-- @param connection=nil [Any a connection checked out already on which a statement has failed]
-- @return [Any the connection; nil when there is none]
function ActiveRecord.Adapters.Abstract:checkout_verified_connection(connection)
  local usable, answered = false, true

  if connection != nil then
    usable, answered = self:verify_connection(connection)
  end

  while !usable do
    if connection != nil then
      self:discard_connection(connection)
    end

    if !answered then return end
    if #self._idle_connections == 0 then return self:checkout_connection() end

    connection = self:checkout_connection()

    if connection == nil then return end

    usable, answered = self:verify_connection(connection)
  end

  return connection
end

--- Makes the pool back off after the database could not be reached: transactions fail at once
-- for #min_pool_backoff seconds, twice as long after each further failure, up to
-- #max_pool_backoff seconds, since opening a connection to a database that does not answer holds
-- the server until the attempt times out.
function ActiveRecord.Adapters.Abstract:mark_unreachable()
  self._pool_backoff = math.Clamp(self._pool_backoff * 2, self.min_pool_backoff, self.max_pool_backoff)
  self._unreachable_until = SysTime() + self._pool_backoff
end

--- Gives up on a connection of the pool whose statement got no answer within a second more than
-- the transaction timeout, as when the network to the database is down: nothing more is sent on
-- it, its next statements fail at once, it is closed once its transaction has ended, and the
-- pool backs off (see #mark_unreachable).
-- @param connection [Any]
function ActiveRecord.Adapters.Abstract:mark_lost(connection)
  self._lost_connections[connection] = true

  self:mark_unreachable()
end

--- Checks whether a connection of the pool has been given up on, see #mark_lost.
-- @param connection [Any]
-- @return [Boolean]
function ActiveRecord.Adapters.Abstract:connection_lost(connection)
  return self._lost_connections[connection] == true
end

--- Ends the back-off of the pool once a transaction has begun and once the adapter has connected,
-- see #mark_unreachable.
function ActiveRecord.Adapters.Abstract:mark_reachable()
  self._pool_backoff = 0
  self._unreachable_until = 0
end

--- Puts a connection that a transaction has checked out back into the pool. After a failed
-- transaction, a connection that cannot run queries anymore (see #verify_connection) is closed
-- instead, and the pool opens another one when a transaction needs it.
-- @param connection [Any what #checkout_connection returned]
-- @param failed [Boolean whether the transaction has failed]
function ActiveRecord.Adapters.Abstract:checkin_connection(connection, failed)
  if failed and !self:verify_connection(connection) then
    self:discard_connection(connection)

    return
  end

  self._idle_connections[#self._idle_connections + 1] = connection
end

--- Closes a connection of the pool and makes room in the pool for another one.
-- @param connection [Any]
function ActiveRecord.Adapters.Abstract:discard_connection(connection)
  self:close_connection(connection)

  self._pooled_connections -= 1
end

--- Opens a connection of the pool ahead of the first transaction, unless the pool has one.
function ActiveRecord.Adapters.Abstract:fill_pool()
  if !self:supports_pool() or self._pooled_connections > 0 then return end

  local connection = self:open_connection()

  if connection != nil then
    self._pooled_connections += 1
    self._idle_connections[#self._idle_connections + 1] = connection
  end
end

--- Closes the idle connections of the pool, as the adapters do when they disconnect.
function ActiveRecord.Adapters.Abstract:close_pool()
  for _, connection in ipairs(self._idle_connections) do
    self:close_connection(connection)
  end

  self._pooled_connections -= #self._idle_connections
  self._idle_connections = {}
end

--- Returns the connection that the queries run on: the one that the open transaction has checked
-- out of the pool, or else the primary one.
-- @return [Any]
function ActiveRecord.Adapters.Abstract:current_connection()
  return self._checked_out or self.connection
end

--- Returns the state that decides how the queries of the adapter run, which
-- ActiveRecord::Base#transaction switches between that of a transaction and the one outside of
-- it: the connection checked out of the pool, the sync mode, the watch, whether a transaction is
-- open and whether failed queries raise an error.
-- @return [Map connection, sync, watch, transaction_open and raise_errors]
function ActiveRecord.Adapters.Abstract:get_context()
  return {
    connection = self._checked_out,
    sync = self._sync,
    watch = self._watch,
    transaction_open = self._transaction_open,
    raise_errors = self._raise_errors
  }
end

--- Puts back a state that #get_context has returned.
-- @param context [Map]
function ActiveRecord.Adapters.Abstract:set_context(context)
  self._checked_out = context.connection
  self._sync = context.sync
  self._watch = context.watch
  self._transaction_open = context.transaction_open
  self._raise_errors = context.raise_errors
end

--- Escapes a string for safe use inside an SQL string literal.
-- The abstract implementation returns the string unchanged.
-- @param str [String]
-- @return [String]
function ActiveRecord.Adapters.Abstract:escape(str)
  return str
end

--- Reverts #escape on a string that was read back from the database.
-- The abstract implementation returns the string unchanged.
-- @param str [String]
-- @return [String]
function ActiveRecord.Adapters.Abstract:unescape(str)
  return str
end

--- Escapes a string and wraps it in single quotes, producing an SQL string literal.
-- @param str [String]
-- @return [String]
function ActiveRecord.Adapters.Abstract:quote(str)
  return "'"..self:escape(str).."'"
end

--- Quotes an identifier such as a table or column name.
-- The abstract implementation returns the name unchanged.
-- @param str [String]
-- @return [String]
function ActiveRecord.Adapters.Abstract:quote_name(str)
  return str
end

--- Returns the placeholder that stands for a bind parameter in the SQL of the adapter.
-- @param _index [Number position of the parameter in the list of bindings, starting at 1]
-- @return [String '?', unless overridden by the adapter]
function ActiveRecord.Adapters.Abstract:placeholder(_index)
  return '?'
end

--- Calls the error callback of a query, if it has one. An error that it raises is handled as
-- one that the callback of a query raises (see ActiveRecord::Adapters::Abstract#callback_failed).
-- @param adapter [ActiveRecord::Adapters::Abstract]
-- @param error_callback=nil [Function]
-- @param error_text [String]
local function call_error_callback(adapter, error_callback, error_text)
  if !isfunction(error_callback) then return end

  local status, exception = pcall(error_callback, tostring(error_text))

  if !status then
    adapter:callback_failed(exception)
  end
end

--- The checks of the failures that statements expect, keyed by their error callbacks.
local expected_failures = setmetatable({}, { __mode = 'k' })

--- Wraps the error callback of a query so that its error is recorded in a watch, unless the
-- query expects it.
-- @param watch [Map see ActiveRecord::Adapters::Abstract#watch_queries]
-- @param error_callback=nil [Function]
-- @return [Function]
local function watched(watch, error_callback)
  local expected = error_callback and expected_failures[error_callback]

  local function wrapper(error_text)
    if !expected or !expected(tostring(error_text)) then
      watch.error_text = watch.error_text or error_text
    end

    if isfunction(error_callback) then
      error_callback(error_text)
    end
  end

  expected_failures[wrapper] = expected

  return wrapper
end

--- Makes the failures of a statement that pass a check expected ones: such a failure is handed
-- to the error callback of the statement without being printed and, while the queries are
-- watched, without failing the transaction. The statement is told apart by its error callback,
-- which no other statement may share.
-- @param error_callback [Function the error callback of the statement]
-- @param check [Function called with the error text, returns true for an expected failure]
function ActiveRecord.Adapters.Abstract:expect_failure(error_callback, check)
  expected_failures[error_callback] = check
end

--- Starts watching the queries that #raw_query is given, for a transaction: the first error
-- that one of them reports is recorded in the error_text field of the watch, and the queries
-- after it are not sent: their error callbacks are called at once and nothing is printed. Only
-- one watch is active at a time; #stop_watching_queries ends it.
-- @return [Map the watch]
function ActiveRecord.Adapters.Abstract:watch_queries()
  local watch = {}

  self._watch = watch

  return watch
end

--- Records an error in the current watch as a failed query would, so that the queries after it
-- are not sent and the transaction is rolled back. Does nothing without a watch, and keeps the
-- first error of the watch.
-- @param error_text [String]
function ActiveRecord.Adapters.Abstract:fail_watch(error_text)
  local watch = self._watch

  if watch then
    watch.error_text = watch.error_text or tostring(error_text)
  end
end

--- Checks whether a query of the current watch has failed, see #watch_queries.
-- @return [Boolean false without a watch]
function ActiveRecord.Adapters.Abstract:watch_failed()
  local watch = self._watch

  return watch != nil and watch.error_text != nil
end

--- Stops watching the queries that #raw_query is given, see #watch_queries.
function ActiveRecord.Adapters.Abstract:stop_watching_queries()
  self._watch = nil
end

--- Counts the pending queries: the asynchronous queries that the adapter has started and that
-- have not reported their result or error yet. Only the primary connection runs asynchronous
-- queries; the connections that transactions check out run theirs synchronously.
-- @return [Number]
function ActiveRecord.Adapters.Abstract:pending_queries()
  return self._pending
end

--- Counts an asynchronous query that the primary connection has started among the pending ones,
-- until #finish_pending is called with the number this returns, along with the table and the
-- row that it touches (see #pending_before). Called by the adapters.
-- @param table_name=nil [String the table that the query reads or writes; nil or false if it is
--   not known]
-- @param record_id=nil [Any the id of the only row that the query touches, nil if it can touch
--   any row of the table]
-- @return [Number the sequence number of the query, higher for every query started later]
function ActiveRecord.Adapters.Abstract:start_pending(table_name, record_id)
  local sequence = self._statement_sequence + 1

  self._statement_sequence = sequence
  self._pending_statements[sequence] = table_name or true
  self._pending_ids[sequence] = record_id
  self._pending += 1

  return sequence
end

--- Stops counting a query among the pending ones once it has reported its result or error.
-- Called by the adapters; a query that is finished twice is counted off once.
-- @param sequence [Number what #start_pending returned for the query]
function ActiveRecord.Adapters.Abstract:finish_pending(sequence)
  if self._pending_statements[sequence] == nil then return end

  self._pending_statements[sequence] = nil
  self._pending_ids[sequence] = nil
  self._pending -= 1
end

--- Forgets the pending queries, whose connection has been replaced and will never report them.
function ActiveRecord.Adapters.Abstract:forget_pending()
  self._pending_statements = {}
  self._pending_ids = {}
  self._pending = 0
end

--- Returns the sequence number that the next asynchronous query will get, see #start_pending.
-- @return [Number]
function ActiveRecord.Adapters.Abstract:next_sequence()
  return self._statement_sequence + 1
end

--- Checks whether a query started before a sequence number is still pending that can touch what
-- a statement touches: any query when the statement names no table; otherwise one whose table is
-- not known, or one on the same table, unless both name a row and the rows differ.
-- @param sequence [Number see #next_sequence]
-- @param table_name=nil [String the table of the statement]
-- @param record_id=nil [Any the id of the only row that the statement touches]
-- @return [Boolean]
function ActiveRecord.Adapters.Abstract:pending_before(sequence, table_name, record_id)
  local pending_ids = self._pending_ids

  for pending_sequence, pending_table in pairs(self._pending_statements) do
    if pending_sequence < sequence and (table_name == nil or pending_table == true or pending_table == table_name
      and (record_id == nil or pending_ids[pending_sequence] == nil or pending_ids[pending_sequence] == record_id)) then
      return true
    end
  end

  return false
end

--- Sends a raw SQL string to the database through #send_query, unless the queries are
-- watched and one of them has failed (see #watch_queries), or the database has restarted (see
-- #database_restarted), which fails the watch and the query at once (see #refuse_query).
-- Values are best kept out of the SQL itself and passed as bindings instead, which take
-- the place of the #placeholder of the adapter in the query and need no escaping.
-- @param query [String SQL to run]
-- @param callback=nil [Function called with the result rows, the query string, the
--   time the query took in seconds, the bindings and, for an 'update' or 'delete' query, the
--   number of rows it has changed or deleted]
-- @param query_type=nil [String lowercase query type, e.g. 'select' or 'insert']
-- @param bindings=nil [List values of the bind parameters of the query, in the order of
--   their placeholders; strings, numbers and booleans are supported. A query that is
--   given bindings has to be a single statement]
-- @param error_callback=nil [Function called with the error text if the query fails]
-- @param table_name=nil [String/Boolean the table that the query reads or writes, or false for
--   one without a table, given by ActiveRecord::Query#execute, which waits for what the query
--   has to wait for inside a transaction itself. Inside a transaction, a query that is given
--   neither waits for every asynchronous query started before it (see
--   ActiveRecord::Transaction.wait_for_pending), unless its type is 'transaction' (BEGIN,
--   COMMIT, ROLLBACK, savepoints and the limits of the transaction)]
-- @param record_id=nil [Any the id of the only row that the query touches, see #start_pending]
-- @return [Any whatever #send_query returns; nothing for a query that is not sent]
function ActiveRecord.Adapters.Abstract:raw_query(query, callback, query_type, bindings, error_callback, table_name,
                                                  record_id)
  if self._refusal then
    self:fail_watch(self._refusal)

    return self:refuse_query(error_callback)
  end

  if table_name == nil and query_type != 'transaction' then
    ActiveRecord.Transaction.wait_for_pending()
  end

  local watch = self._watch

  if watch then
    if watch.error_text then
      return call_error_callback(self, error_callback, 'Not sent, an earlier statement of the transaction failed: '
        ..tostring(watch.error_text))
    end

    error_callback = watched(watch, error_callback)
  end

  return self:send_query(query, callback, query_type, bindings, error_callback, table_name, record_id)
end

--- Sends a raw SQL string to the database. Does nothing in the abstract adapter; the
-- adapters run the query here, see #raw_query for the parameters.
-- @param _query [String SQL to run]
-- @param _callback=nil [Function]
-- @param _query_type=nil [String]
-- @param _bindings=nil [List]
-- @param _error_callback=nil [Function]
-- @param _table_name=nil [String/Boolean the table of the query, for #start_pending]
-- @param _record_id=nil [Any the id of the only row that the query touches, for #start_pending]
function ActiveRecord.Adapters.Abstract:send_query(_query, _callback, _query_type, _bindings, _error_callback,
                                                   _table_name, _record_id)
end

--- Calls the error callback of a failed query, if it has one, and reports the failure
-- through #query_failed, unless the query expects it (see #expect_failure).
-- @param query [String SQL that failed]
-- @param error_text [String error reported by the database]
-- @param error_callback=nil [Function called with the error text]
-- @param raise=true [Boolean passed on to #query_failed]
-- @return [Any whatever #query_failed returns]
function ActiveRecord.Adapters.Abstract:report_failure(query, error_text, error_callback, raise)
  call_error_callback(self, error_callback, error_text)

  local expected = error_callback and expected_failures[error_callback]

  if expected and expected(tostring(error_text)) then
    self.last_error = tostring(error_text)

    return
  end

  return self:query_failed(query, error_text, raise)
end

--- Fails a query that is not sent, or whose answer is not used, because the database has restarted
-- (see #database_restarted): calls its error callback with the reason and keeps it in the
-- last_error field, without printing it, as every query of the adapter fails the same way from then
-- on. Raises the reason while #raise_errors is on.
-- @param error_callback=nil [Function called with the reason]
-- @param raise=true [Boolean false to never raise, as from a callback that the database module
--   runs asynchronously]
function ActiveRecord.Adapters.Abstract:refuse_query(error_callback, raise)
  local reason = self._refusal

  self.last_error = reason

  if raise != false and self._raise_errors then
    error(reason, 0)
  end

  call_error_callback(self, error_callback, reason)
end

--- Stops all traffic to a database that has started again since the adapter connected to it, as
-- the adapters with asynchronous commits find out (see ActiveRecord::Adapters::Pg#connect): it
-- may have lost the last commits, so that what the server holds in memory may not match it anymore.
-- From then on every query fails at once without being sent (see #raw_query and #refuse_query),
-- reads included, the transactions fail at their checkout and roll back in memory, and the
-- connections of the pool are not used anymore. Prints in the console what has happened, once,
-- and runs the `DatabaseRestarted` hook, whose handler in the gamemode reloads the map.
-- @param description [String what the adapter has found out]
function ActiveRecord.Adapters.Abstract:database_restarted(description)
  if self._refusal then return end

  self._refusal = 'ActiveRecord - Not sent: the database has restarted since the server connected to it ('
    ..tostring(description)..'), and nothing is sent to it until the map is loaded again'

  ErrorNoHalt('ActiveRecord - THE DATABASE HAS RESTARTED: '..tostring(description)..'.\n'
    ..'It may have lost the last commits before it went down, so that what this server holds in memory may not '
    ..'match it anymore. Nothing more is sent to it from this map: every query fails at once, reads included, and '
    ..'every transaction rolls back in memory. Loading the map again reads the database afresh.\n')

  --- Called on the server, once, when the database turns out to have started again since the
  -- server connected to it, which the PostgreSQL adapter finds out while it commits without
  -- waiting for the disk: the database may have lost the last commits before it went down. By
  -- then the adapter sends nothing more to it, every query fails at once and every transaction
  -- rolls back in memory, until the map is loaded again. The gamemode's handler tells the
  -- players and reloads the map after a few seconds; a handler that returns a value keeps it
  -- from doing so.
  -- @param reason [String the error that the queries fail with from then on]
  -- @realm [server]
  hook.Run('DatabaseRestarted', self._refusal)
end

--- Calls the callback of a query that has succeeded. An error raised by the callback does not
-- reach the caller of the query: it is printed, and inside of a transaction it fails the
-- transaction (see #callback_failed).
-- @param callback [Function receives the result, the query string, the time the query took
--   in seconds, the bindings and the number of affected rows]
-- @param result [Any result of the query]
-- @param query [String SQL that was run]
-- @param query_start [Number SysTime when the query was started]
-- @param bindings=nil [List values bound to the placeholders of the query]
-- @param affected=nil [Number rows that an 'update' or 'delete' query has changed or deleted]
-- @return [Any whatever the callback returns; nothing if it raised an error]
function ActiveRecord.Adapters.Abstract:run_callback(callback, result, query, query_start, bindings, affected)
  local time = math.Round(SysTime() - query_start, 3)
  local status, a, b, c, d = pcall(callback, result, query, time, bindings, affected)

  if !status then
    ErrorNoHalt('ActiveRecord - '..self:get_sql_std()..' callback error!\n')
    self:callback_failed(a)

    return
  end

  return a, b, c, d
end

--- Handles an error that a callback of a query has raised: prints it with its traceback and,
-- while the queries are watched for a transaction, fails the transaction with it as a failed
-- statement does (see #fail_watch), so that the statements after it are not sent and the
-- transaction rolls back. ActiveRecord::Base#save calls it for the callbacks that it runs.
-- @param exception [Any what the callback raised]
function ActiveRecord.Adapters.Abstract:callback_failed(exception)
  error_with_traceback(tostring(exception))

  self:fail_watch(exception)
end

--- Converts a value that ActiveRecord::Query#bind binds to the form in which the adapter
-- hands it to the database. The abstract implementation passes it on unchanged, which
-- suits database modules that take numbers as they are.
-- @param value [String/Number]
-- @return [String/Number]
function ActiveRecord.Adapters.Abstract:bind_value(value)
  return value
end

--- Puts a raw SQL string into the queue. Queued queries are run one at a time by #think.
-- @param query [String SQL to run; anything that is not a string is ignored]
-- @param callback=nil [Function passed on to #raw_query]
-- @param query_type=nil [String passed on to #raw_query]
-- @param bindings=nil [List passed on to #raw_query]
-- @param error_callback=nil [Function passed on to #raw_query]
function ActiveRecord.Adapters.Abstract:queue(query, callback, query_type, bindings, error_callback)
  if isstring(query) then
    table.insert(self._queue, { query, callback, query_type, bindings, error_callback })
  end
end

--- Hook called by ActiveRecord::Query#execute before the SQL string is built, so that
-- the adapter can adjust the query object. Does nothing in the abstract adapter.
-- @param _query [ActiveRecord::Query]
-- @param _query_type [String lowercase query type, e.g. 'create']
-- @param _queue=nil [Boolean whether the query will be queued instead of run right away]
function ActiveRecord.Adapters.Abstract:append_query(_query, _query_type, _queue)
end

--- Hook called by ActiveRecord::Query#execute once the SQL string is built. Adapters may
-- return a string to replace it. Does nothing in the abstract adapter.
-- @param _query [ActiveRecord::Query]
-- @param _query_string [String generated SQL, nil if the query could not be built]
-- @param _query_type [String lowercase query type, e.g. 'insert']
function ActiveRecord.Adapters.Abstract:append_query_string(_query, _query_string, _query_type)
end

--- Hook called after a column is added to a 'create' or 'change' query through one of
-- the column type methods (t:string, t:integer, ...). Does nothing in the abstract adapter.
-- @param _query [ActiveRecord::Query query the column was added to]
-- @param _column [String column name]
-- @param _args [Map column options, such as null and default]
-- @param _obj [ActiveRecord::Query object the column type method was generated for]
-- @param _type [String abstract column type, e.g. 'primary_key']
-- @param _def [String adapter-specific SQL type definition]
function ActiveRecord.Adapters.Abstract:create_column(_query, _column, _args, _obj, _type, _def)
end

--- Runs the oldest queued query, if there is one. Called once a second by a timer.
function ActiveRecord.Adapters.Abstract:think()
  if #self._queue > 0 then
    if istable(self._queue[1]) then
      local queue_obj = self._queue[1]
      local query_string = queue_obj[1]

      if isstring(query_string) then
        self:raw_query(query_string, queue_obj[2], queue_obj[3], queue_obj[4], queue_obj[5])
      end

      table.remove(self._queue, 1)
    end
  end
end

--- Checks whether a query result contains at least one row.
-- @param result [Any query result]
-- @return [Boolean]
function ActiveRecord.Adapters.Abstract:is_result(result)
  return istable(result) and #result > 0
end

--- Called when the database connects successfully. Ends the back-off of the pool (see
-- #mark_unreachable), runs ActiveRecord's startup in sync mode, fires the 'DatabaseConnected'
-- hook once it has succeeded and opens the first connection of the pool (see #fill_pool).
function ActiveRecord.Adapters.Abstract:on_connected()
  self._connected = true
  self:mark_reachable()
  self:sync(true)

  if ActiveRecord.on_connected() then
    --- Called on the server once the adapter is connected to the database and ActiveRecord
    -- has finished starting up, right after the `ActiveRecordReady` hook. The adapter is
    -- still in sync mode during the call, so queries made by a handler finish before it
    -- returns. The gamemode loads the data of the server in its handler (see
    -- `Flux.load_data`), so a handler that returns a value keeps the data from loading.
    -- @realm [server]
    hook.Run('DatabaseConnected')
  end

  self:fill_pool()
  self:sync(false)
end

--- Called when the database connection fails and #connect was given no on_failed callback.
-- Prints the error, fires the 'DatabaseConnectionFailed' hook and, while ActiveRecord is
-- starting up, schedules another attempt (see ActiveRecord.reconnect). In fpkg's tasks it
-- raises the error instead, without the hook and without another attempt.
-- @param error_text [String error reported by the database module]
function ActiveRecord.Adapters.Abstract:on_connection_failed(error_text)
  error_text = tostring(error_text)

  if IS_TASK then
    error('ActiveRecord - Unable to connect to the database: '..error_text, 0)
  end

  ErrorNoHalt('ActiveRecord - Unable to connect to the database!\n'..error_text..'\n')

  if error_text:find('does not exist') and !self:is_sqlite() then
    ErrorNoHalt('HINT:\ntry running "flux db:create" to create the databases.\n\n')
  end

  --- Called on the server when the adapter fails to connect to the database, after the
  -- error has been printed to the console. Only the MySQL and PostgreSQL adapters report
  -- a failed connection, and they do not when their binary module is missing.
  -- @param error_text [String error reported by the database module]
  -- @realm [server]
  hook.Run('DatabaseConnectionFailed', error_text)

  if self == ActiveRecord.adapter then
    ActiveRecord.reconnect()
  end
end

--- Checks whether or not the adapter is connected to a database.
-- @return [Boolean]
function ActiveRecord.Adapters.Abstract:connected()
  return self._connected
end
