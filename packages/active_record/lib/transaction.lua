--- Transactions over the statements of several models, and the wait for the asynchronous
-- statements of the adapter. `ActiveRecord::Base#transaction` commits every statement that a
-- function issues, or none of them, on a connection that it checks out of the pool of the
-- adapter, and runs the callbacks that the function attached to the transaction for either
-- outcome; it learns of a failed statement from the adapter, which watches the queries it is
-- given while the function runs (see `ActiveRecord::Adapters::Abstract#watch_queries`).
-- `ActiveRecord.drain` waits until none of the asynchronous statements that the adapter has
-- started is pending.
-- @module [ActiveRecord]

--- A transaction that `ActiveRecord::Base#transaction` has opened, handed to the function that
-- issues its statements, which attaches the callbacks for its outcome to it.
class 'ActiveRecord::Transaction'

--- Starts without callbacks and without records.
function ActiveRecord.Transaction:init()
  self.commit_callbacks = {}
  self.rollback_callbacks = {}
  self.records = {}
  self.record_states = {}
  self.waited = 0
end

--- Raises an error at the caller of the method that calls it, such as #after_commit, once the
-- transaction has ended.
function ActiveRecord.Transaction:check_open()
  if self.ended then
    error('ActiveRecord - Cannot attach a callback to a transaction that has ended', 3)
  end
end

--- Attaches a callback that runs once the transaction has been committed. Callbacks run in the
-- order they were attached, each once. Raises an error once the transaction has ended.
-- @param callback [Function]
-- @return [ActiveRecord::Transaction(self)]
function ActiveRecord.Transaction:after_commit(callback)
  self:check_open()

  self.commit_callbacks[#self.commit_callbacks + 1] = callback

  return self
end

--- Attaches a callback that runs once the transaction has been rolled back, with the error text.
-- Callbacks run in the order they were attached, each once. Raises an error once the
-- transaction has ended.
-- @param callback [Function]
-- @return [ActiveRecord::Transaction(self)]
function ActiveRecord.Transaction:after_rollback(callback)
  self:check_open()

  self.rollback_callbacks[#self.rollback_callbacks + 1] = callback

  return self
end

--- The transaction that `ActiveRecord::Base#transaction` has open.
local current_transaction = nil

--- The transaction that waits outside of itself for the statements started before one of its own,
-- see ActiveRecord::Transaction#wait_outside.
local waiting_transaction = nil

--- @warning [Internal]
-- Remembers the state of an object that the open transaction is about to write or delete, the
-- first time it does: its id, whether it has been loaded or saved, the values of its row and
-- whether it has been destroyed. If the transaction rolls back, the object gets that state back
-- before the rollback callbacks run, so that it can be saved again. Does nothing outside of a
-- transaction. Called by ActiveRecord::Base#save and #destroy.
-- @param record [ActiveRecord::Base]
function ActiveRecord.Transaction.remember(record)
  local transaction = current_transaction

  if !transaction or transaction.record_states[record] then return end

  transaction.record_states[record] = {
    id = record.id,
    fetched = record.fetched,
    saved_attributes = record._saved_attributes,
    destroyed = record._destroyed
  }

  transaction.records[#transaction.records + 1] = record
end

--- Gives the objects that a transaction has written or deleted the state they had before it.
-- @param transaction [ActiveRecord::Transaction]
local function restore_records(transaction)
  for _, record in ipairs(transaction.records) do
    local state = transaction.record_states[record]

    record.id = state.id
    record.fetched = state.fetched
    record._saved_attributes = state.saved_attributes
    record._destroyed = state.destroyed
    record.saving = false
  end
end

--- Lists the objects that a transaction has inserted, with the ids that their rows got.
-- @param transaction [ActiveRecord::Transaction]
-- @return [Map<ActiveRecord::Base, Any> the ids, keyed by the object]
local function inserted_records(transaction)
  local inserted = {}

  for _, record in ipairs(transaction.records) do
    if transaction.record_states[record].id == nil and record.id != nil then
      inserted[record] = record.id
    end
  end

  return inserted
end

--- Sets the rows that a transaction has written back to what they held before it, after a
-- COMMIT whose outcome is unknown, with asynchronous statements on the primary connection: the
-- rows of the objects that it inserted are deleted, and those of the other objects that it saved
-- or destroyed get, by their id, the values that the objects had last read or written for their
-- row before it (the columns that hold tables excepted, which are left as they are). Whether the transaction
-- was committed or not, the database then holds what it holds after a rollback. Called once the
-- objects have got their state back and before the rollback callbacks run.
-- @param transaction [ActiveRecord::Transaction]
-- @param inserted [Map<ActiveRecord::Base, Any> see inserted_records]
local function write_back(transaction, inserted)
  for record, id in pairs(inserted) do
    local query = ActiveRecord.Database:delete(record.table_name)
      query:where('id', id)
    query:execute()
  end

  for _, record in ipairs(transaction.records) do
    local saved = record._saved_attributes

    if inserted[record] == nil and record.id != nil and istable(saved) then
      local row = {}

      for column in pairs(record:get_schema()) do
        if saved[column] != nil then
          row[column] = saved[column]
        elseif !istable(record[column]) then
          row[column] = ActiveRecord.null
        end
      end

      row.id = record.id

      record.class:upsert(row, { returning = false, record_timestamps = false })
    end
  end
end

--- @warning [Internal]
-- Waits, while the transaction is open, until a condition is met outside of it, delivering the
-- callbacks of the asynchronous statements in the meantime: the statements that those callbacks
-- issue run on the primary connection as they would without a transaction, and a transaction
-- that one of them opens fails at once (see ActiveRecord::Base#transaction). The time it takes
-- counts as waited in the transaction.
-- @param condition [Function returns true once there is nothing more to wait for]
-- @param timeout=nil [Number seconds after which to give up; the transaction timeout of the
--   adapter (see ActiveRecord::Adapters::Abstract#transaction_timeout) when omitted]
-- @return [Boolean whether the condition is met]
function ActiveRecord.Transaction:wait_outside(condition, timeout)
  local adapter = ActiveRecord.adapter
  local inside = adapter:get_context()
  local waiting = waiting_transaction
  local started = SysTime()

  current_transaction = nil
  waiting_transaction = self
  adapter:set_context(self.outside)

  local success, met = pcall(adapter.wait_until, adapter, condition, timeout or adapter:transaction_timeout())

  adapter:set_context(inside)
  waiting_transaction = waiting
  current_transaction = self
  self.waited += SysTime() - started

  if !success then
    error(met, 0)
  end

  return met
end

--- @warning [Internal]
-- Waits, inside of a transaction, before one of its statements, until no asynchronous statement
-- that was started before it on the primary connection is pending and could touch what it
-- touches: one on its table that names no row or the same row, or one whose table is not known,
-- or any of them when the statement names no table (see
-- ActiveRecord::Adapters::Abstract#pending_before). Otherwise the statement would read rows
-- before such a statement has written them, or write them before it, which would then
-- overwrite them. The transaction fails when they are still pending after the transaction
-- timeout. Does nothing outside of a transaction or once it has failed. Called by
-- ActiveRecord::Query#execute for every statement, by ActiveRecord::Base#wait_for_pending, and
-- by ActiveRecord::Adapters::Abstract#raw_query for a statement that names no table.
-- @param table_name=nil [String]
-- @param record_id=nil [Any the id of the only row that the statement touches]
function ActiveRecord.Transaction.wait_for_pending(table_name, record_id)
  local transaction = current_transaction
  local adapter = ActiveRecord.adapter

  if !transaction or adapter:watch_failed() then return end

  local sequence = adapter:next_sequence()

  if !adapter:pending_before(sequence, table_name, record_id) then return end

  if !transaction:wait_outside(|| -> !adapter:pending_before(sequence, table_name, record_id)) then
    adapter:fail_watch('ActiveRecord - The statements '..(table_name and 'on '..table_name..' ' or '')
      ..'started before a statement of the transaction were still pending after '..adapter:transaction_timeout()
      ..' second(s)')
  end
end

--- Begins a transaction on the connection checked out of the pool: sends BEGIN, and once more
-- when it fails and the connection can run queries again afterwards, as one lost while it was
-- idle can, which the adapter opens again (see
-- ActiveRecord::Adapters::Abstract#verify_connection), then sets the limits of the transaction
-- (see ActiveRecord::Adapters::Abstract#configure_transaction). The error of the first BEGIN on
-- a connection of the pool is not printed; the transaction fails with it when the connection
-- cannot run queries anymore.
-- @param adapter [ActiveRecord::Adapters::Abstract]
-- @param transaction [ActiveRecord::Transaction]
-- @param connection=nil [Any the connection checked out of the pool]
-- @return [String the error text when the transaction could not be begun, nil otherwise]
local function begin_transaction(adapter, transaction, connection)
  local error_text = nil
  local on_error = function(begin_error) error_text = begin_error end
  local on_first_error = function(begin_error) error_text = begin_error end

  if connection != nil then
    adapter:expect_failure(on_first_error, || -> true)
  end

  adapter:begin_db_transaction(nil, on_first_error)

  if error_text != nil and connection != nil and adapter:verify_connection(connection) then
    error_text = nil

    adapter:begin_db_transaction(nil, on_error)
  end

  if error_text != nil or connection == nil then
    return error_text
  end

  adapter:mark_reachable()

  transaction.token, error_text = adapter:configure_transaction()

  if error_text != nil then
    adapter:rollback_db_transaction()
  end

  return error_text
end

--- Calls callbacks in order. An error raised by one is printed and the others still run.
-- @param callbacks [List<Function>]
-- @param error_text=nil [String passed on to each callback]
local function run_callbacks(callbacks, error_text)
  for _, callback in ipairs(callbacks) do
    local success, exception = pcall(callback, error_text)

    if !success then
      error_with_traceback(tostring(exception))
    end
  end
end

--- @ignore
-- Hands on what the function of a joined transaction returned, or fails the outer transaction
-- with the error that the function raised and raises it again.
local function joined(adapter, success, ...)
  if !success then
    adapter:fail_watch((...))

    error((...), 0)
  end

  return ...
end

--- Runs the function of a transaction opened inside another one, in the outer transaction. An
-- error that it raises fails the outer transaction, even when a callback that catches errors
-- has called it, and is raised again.
-- @param adapter [ActiveRecord::Adapters::Abstract]
-- @param body [Function]
-- @return [Any what the function returns]
local function join(adapter, body)
  return joined(adapter, pcall(body, current_transaction))
end

--- Runs the statements of a transaction between BEGIN and COMMIT or ROLLBACK, in the context of
-- the transaction, and tells how it ended. A failed COMMIT on a connection of the pool is asked
-- about (see ActiveRecord::Adapters::Abstract#commit_status); on SQLite it is followed by
-- ROLLBACK.
-- @param adapter [ActiveRecord::Adapters::Abstract]
-- @param transaction [ActiveRecord::Transaction]
-- @param body [Function]
-- @param connection=nil [Any the connection checked out of the pool]
-- @param failure=nil [String why the transaction cannot begin]
-- @return [String the error text, nil once committed; String 'committed', 'rolled_back' or
--   'unknown']
local function run_transaction(adapter, transaction, body, connection, failure)
  local begun = false

  if failure == nil then
    failure = begin_transaction(adapter, transaction, connection)
    begun = failure == nil
  end

  local watch = adapter:watch_queries()

  if failure != nil then
    adapter:fail_watch(failure)
  end

  local success, exception = pcall(body, transaction)

  current_transaction = nil

  adapter:stop_watching_queries()

  local error_text = watch.error_text

  if !success then
    error_with_traceback(tostring(exception))

    error_text = error_text or tostring(exception)
  end

  if error_text != nil then
    if begun then
      adapter:rollback_db_transaction()
    end

    return error_text, 'rolled_back'
  end

  local commit_error = nil

  adapter:commit_db_transaction(nil, function(text)
    commit_error = text
  end)

  if commit_error == nil then
    return nil, 'committed'
  end

  if connection == nil then
    adapter:rollback_db_transaction()

    return commit_error, 'rolled_back'
  end

  return commit_error, adapter:commit_status(connection, transaction.token) or 'unknown'
end

--- Runs a function whose statements are committed together, or rolled back together. The
-- function is given the transaction, to which it attaches what runs on either outcome with
-- `after_commit` and `after_rollback`. The transaction checks a connection out of the pool of
-- the adapter (see `ActiveRecord::Adapters::Abstract#checkout_connection`) and sends BEGIN, the
-- statements of the function and COMMIT on it in sync mode, one after another while the server
-- waits, so that a statement can use the result of the one before (the id of an insert, the
-- object `find_or_create_by` finds); the connection goes back into the pool once the
-- transaction has ended. The statements after a failed one are not sent and their error
-- callbacks are called, and the transaction is rolled back. An error raised by the function
-- rolls the transaction back as well; it is printed and not raised again. When no connection
-- can be checked out or BEGIN fails, the transaction fails at once: the function still runs,
-- its statements are not sent and their error callbacks are called, and the rollback callbacks
-- run. Every object that the function has saved or destroyed gets back the id, the loaded state
-- and the values of its row that it had before, if the transaction rolls back. On a database
-- server the time that it held the server is printed in development.
--
-- The asynchronous statements outside of transactions run on the primary connection, one after
-- another in the order they were started. Every statement of a transaction first waits until
-- none of them that was started before it and could touch what it touches is pending (see
-- `ActiveRecord::Transaction.wait_for_pending`): the save or destroy of an object waits for
-- those on its row and for those on its table that name no row, a statement of the query
-- builder for those on its table, and raw SQL that names no table for all of them. So no
-- statement started on the primary connection before a statement of a transaction lands after
-- it. The callbacks delivered while it waits run outside of the transaction, and a transaction
-- that one of them opens fails at once, through its rollback callbacks, with an error that says
-- so, which keeps two transactions of the server from waiting for each other.
--
-- The transaction timeout of the adapter (2 seconds unless the database settings give another
-- `transaction_timeout`) limits each wait of a transaction: the wait for the statements before
-- one of its own, the wait for a lock, and on PostgreSQL and MariaDB each statement. A
-- statement that gets no answer at all is given up a second later (see
-- `ActiveRecord::Adapters::Abstract#mark_lost`): on MySQL whatever the cause, on PostgreSQL
-- when the network does not deliver it; a PostgreSQL server whose process hangs while its
-- machine still answers is waited for. When a limit runs out, the statement fails and the
-- transaction rolls back through its rollback callbacks, which set memory back and tell the
-- players, as for any other failure. While the database cannot be reached, transactions fail
-- at once (see `ActiveRecord::Adapters::Abstract#mark_unreachable`).
--
-- A COMMIT that fails on a connection of the pool does not mean that nothing was committed: the
-- connection may have been lost after the database had committed. PostgreSQL is asked about
-- the transaction then, and its answer decides between the commit and the rollback callbacks.
-- When the outcome cannot be learned, as on MySQL, the transaction is made a rollback: the
-- objects get their state back, the database is set back to it with statements on the primary
-- connection (the rows of the objects that the transaction inserted are deleted, and those of
-- the other objects that it saved or destroyed get the values that the objects had last read or
-- written for their row before it), and then the rollback callbacks run, with an error that starts with
-- 'ActiveRecord - The outcome of the commit is unknown'. Memory and the database end up as after
-- any other rollback. Rows that other statements of the transaction wrote, such as those of
-- `update_all` or `upsert`, and columns that hold tables are not set back.
--
-- What the server feels, measured on PostgreSQL and on MariaDB on the same machine as the
-- server: a transfer of money between two players held the server for about 1 ms on PostgreSQL
-- and 1.5 to 2.7 ms on MariaDB when nothing was pending, and for 3.5 to 7.2 ms on either right
-- after `Flux.save_data` had started 301 statements, 300 of them updates of doors, without
-- waiting for any of them. With 300 updates of the balances of other characters pending, it held
-- the server for 2 to 3 ms on PostgreSQL and 10 ms on MariaDB, where waiting for every statement
-- on the table took 290 to 375 ms and 11 to 15 ms. A wait that runs out held the server for 2.0
-- seconds, a statement that got no answer for 3.0 seconds on MariaDB and 3.4 seconds on
-- PostgreSQL, and the opening of a connection to a database that did not answer for 2.0 seconds,
-- or for as long as the resolver takes when the name of the host cannot be resolved.
--
-- A transaction opened inside the function, or inside a callback of one of its statements,
-- joins the open one: its function runs at once, its callbacks run on the outcome of the open
-- transaction, and an error that it raises or a statement of it that fails rolls the open
-- transaction back. It returns what its function returns and never an outcome, since its
-- outcome is that of the open transaction, which is only known once that one has ended; code
-- that may run inside another transaction acts on the outcome in `after_commit` and
-- `after_rollback` only. Callable on `ActiveRecord::Base` and on every model, which makes no
-- difference.
-- ```
-- ActiveRecord.Base:transaction(function(transaction)
--   buyer_record:save()
--   door_record:save()
--
--   transaction:after_commit(function()
--     actor:notify('notification.door_bought')
--   end)
--
--   transaction:after_rollback(function(error_text)
--     revert_purchase(actor, door)
--   end)
-- end)
-- ```
-- @param body [Function called with the ActiveRecord::Transaction; issues its statements]
-- @return [Boolean whether the transaction was committed, String the error text of a rollback;
--   what the function returns for a transaction that joins an open one]
function ActiveRecord.Base:transaction(body)
  local adapter = ActiveRecord.adapter

  if !adapter then
    error('ActiveRecord - There is no database adapter to run a transaction on', 2)
  end

  if current_transaction then
    return join(adapter, body)
  end

  if adapter:transaction_open() then
    error('ActiveRecord - A transaction cannot be opened inside of one that a migration or a schema statement has '
      ..'open', 2)
  end

  local started = SysTime()
  local transaction = ActiveRecord.Transaction.new()
  local connection, failure = nil, nil

  if waiting_transaction then
    failure = 'ActiveRecord - A transaction cannot be opened while another one waits for the statements started '
      ..'before it'
  elseif adapter:supports_pool() then
    connection, failure = adapter:checkout_connection()
  end

  transaction.outside = adapter:get_context()

  adapter:set_context({ connection = connection, sync = true, transaction_open = false, raise_errors = false })

  current_transaction = transaction

  local success, error_text, outcome = pcall(run_transaction, adapter, transaction, body, connection, failure)

  current_transaction = nil

  adapter:stop_watching_queries()

  if !success then
    error_with_traceback(tostring(error_text))

    error_text = tostring(error_text)

    if connection != nil then
      adapter:discard_connection(connection)

      connection, outcome = nil, 'unknown'
    else
      if failure == nil and !adapter:supports_pool() then
        adapter:rollback_db_transaction()
      end

      outcome = 'rolled_back'
    end
  end

  adapter:set_context(transaction.outside)

  if connection != nil then
    adapter:checkin_connection(connection, outcome != 'committed')
  end

  transaction.ended = true

  if !adapter:is_sqlite() then
    Flux.dev_print('ActiveRecord - The transaction held the server for '..math.Round((SysTime() - started) * 1000, 1)
      ..' ms, '..math.Round(transaction.waited * 1000, 1)..' ms of it waiting for the statements started before it')
  end

  if outcome == 'committed' then
    run_callbacks(transaction.commit_callbacks)

    return true
  end

  error_text = tostring(error_text)

  if outcome == 'unknown' then
    local inserted = inserted_records(transaction)

    error_text = 'ActiveRecord - The outcome of the commit is unknown: '..error_text

    ErrorNoHalt(error_text..'\n')
    restore_records(transaction)
    write_back(transaction, inserted)
  else
    restore_records(transaction)
  end

  run_callbacks(transaction.rollback_callbacks, error_text)

  return false, error_text
end

--- Runs a function whose statements are committed together, or rolled back together, as
-- ActiveRecord::Base#transaction does, of which it is the form that names no model. The function
-- is given the transaction, a call inside an open transaction joins it, and the return values
-- are the same.
-- ```
-- ActiveRecord.transaction(function(transaction)
--   Currencies:save_balance(actor, 'tokens')
--   door_record:save()
--
--   transaction:after_commit(function()
--     actor:notify('notification.door_bought')
--   end)
--
--   transaction:after_rollback(function(error_text)
--     revert_purchase(actor, door)
--   end)
-- end)
-- ```
-- @param body [Function called with the ActiveRecord::Transaction; issues its statements]
-- @return [Boolean whether the transaction was committed, String the error text of a rollback;
--   what the function returns for a transaction that joins an open one]
function ActiveRecord.transaction(body)
  return ActiveRecord.Base:transaction(body)
end

--- Waits until no asynchronous statement that the adapter has started is pending, delivering
-- the callbacks of the statements in the meantime. A synchronous PostgreSQL statement does not
-- wait for the asynchronous ones queued before it, so code that writes synchronously after
-- asynchronous writes drains first. Inside of a transaction it waits outside of it, as the
-- transaction waits for the statements before one of its own, and gives up after the
-- transaction timeout unless a timeout is given.
-- @param timeout=10 [Number seconds after which to give up]
-- @return [Boolean whether no statement is pending]
function ActiveRecord.drain(timeout)
  local adapter = ActiveRecord.adapter

  if !adapter then return true end

  local condition = || -> adapter:pending_queries() <= 0

  if current_transaction then
    return current_transaction:wait_outside(condition, timeout)
  end

  return adapter:wait_until(condition, timeout or 10)
end
