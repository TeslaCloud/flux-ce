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

--- Raises an error for a callback attached to a transaction that has ended.
-- @param transaction [ActiveRecord::Transaction]
local function check_open(transaction)
  if transaction.ended then
    error('ActiveRecord - Cannot attach a callback to a transaction that has ended', 3)
  end
end

--- Attaches a callback that runs once the transaction has been committed. Callbacks run in the
-- order they were attached, each once. Raises an error once the transaction has ended.
-- @param callback [Function]
-- @return [ActiveRecord::Transaction(self)]
function ActiveRecord.Transaction:after_commit(callback)
  check_open(self)

  self.commit_callbacks[#self.commit_callbacks + 1] = callback

  return self
end

--- Attaches a callback that runs once the transaction has been rolled back, with the error text.
-- Callbacks run in the order they were attached, each once. Raises an error once the
-- transaction has ended.
-- @param callback [Function]
-- @return [ActiveRecord::Transaction(self)]
function ActiveRecord.Transaction:after_rollback(callback)
  check_open(self)

  self.rollback_callbacks[#self.rollback_callbacks + 1] = callback

  return self
end

--- The transaction that `ActiveRecord::Base#transaction` has open.
local current_transaction = nil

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

--- Waits until a condition is met outside of the open transaction, delivering the callbacks of
-- the asynchronous statements in the meantime: the statements that those callbacks issue run on
-- the primary connection as they would without a transaction, and a transaction that one of
-- them opens is one of its own, on another connection of the pool, instead of joining the open
-- one. The time it takes counts as waited in the transaction.
-- @param adapter [ActiveRecord::Adapters::Abstract]
-- @param transaction [ActiveRecord::Transaction the open transaction]
-- @param condition [Function returns true once there is nothing more to wait for]
-- @param timeout=10 [Number seconds after which to give up]
-- @return [Boolean whether the condition is met]
local function wait_outside(adapter, transaction, condition, timeout)
  local inside = adapter:get_context()
  local started = SysTime()

  current_transaction = nil
  adapter:set_context(transaction.outside)

  local success, met = pcall(adapter.wait_until, adapter, condition, timeout or 10)

  adapter:set_context(inside)
  current_transaction = transaction
  transaction.waited += SysTime() - started

  if !success then
    error(met, 0)
  end

  return met
end

--- @warning [Internal]
-- Waits, inside of a transaction, until no asynchronous statement that was started before the
-- transaction is pending on a table, or on any table when none is named, since a statement of
-- the transaction would otherwise read the rows before such a statement has written them, or
-- write them before it, which would then overwrite them. The statements whose table is not
-- known are waited for in either case. The transaction fails when they are still pending after
-- 10 seconds. Does nothing outside of a transaction or once it has failed. Called by
-- ActiveRecord::Query#execute for every statement, and by
-- ActiveRecord::Adapters::Abstract#raw_query for a statement that names no table.
-- @param table_name=nil [String]
function ActiveRecord.Transaction.wait_for_pending(table_name)
  local transaction = current_transaction
  local adapter = ActiveRecord.adapter

  if !transaction or adapter:watch_failed() then return end

  local sequence = transaction.sequence

  if !adapter:pending_before(sequence, table_name) then return end

  if !wait_outside(adapter, transaction, || -> !adapter:pending_before(sequence, table_name)) then
    adapter:fail_watch('ActiveRecord - The statements '..(table_name and 'on '..table_name..' ' or '')
      ..'started before the transaction are still pending')
  end
end

--- @warning [Internal]
-- Waits, inside of a transaction, until an asynchronous save of an object that is pending has
-- finished, before the transaction writes or deletes the object, so that the pending save
-- cannot land after the transaction and overwrite what it has written. The transaction fails
-- when the save is still pending after 10 seconds. Does nothing outside of a transaction, once
-- it has failed or for an object that is not being saved. Called by ActiveRecord::Base#save and
-- #destroy, whose statements do not wait for the other statements on their table.
-- @param record [ActiveRecord::Base]
function ActiveRecord.Transaction.wait_for_record(record)
  local transaction = current_transaction
  local adapter = ActiveRecord.adapter

  if !transaction or !record.saving or adapter:watch_failed() then return end

  if !wait_outside(adapter, transaction, || -> !record.saving) then
    adapter:fail_watch('ActiveRecord - The save of a '..tostring(record.class_name)..' started before the '
      ..'transaction is still pending')
  end
end

--- Sends BEGIN on the connection of a transaction, and once more when it fails and the
-- connection can run queries again afterwards, as one lost while it was idle can, which the
-- adapter opens again (see ActiveRecord::Adapters::Abstract#connection_usable). The error of
-- the first BEGIN on a connection of the pool is not printed; the transaction fails with it
-- when the connection cannot run queries anymore.
-- @param adapter [ActiveRecord::Adapters::Abstract]
-- @param connection=nil [Any the connection checked out of the pool]
-- @return [String the error text when the transaction could not be started, nil otherwise]
local function begin_transaction(adapter, connection)
  local error_text = nil
  local on_error = function(begin_error) error_text = begin_error end
  local on_first_error = function(begin_error) error_text = begin_error end

  if connection != nil then
    adapter:expect_failure(on_first_error, || -> true)
  end

  adapter:begin_db_transaction(nil, on_first_error)

  if error_text != nil and connection != nil and adapter:connection_usable(connection) then
    error_text = nil

    adapter:begin_db_transaction(nil, on_error)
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
-- another in the order they were started, and a transaction does not wait for them, except
-- where one of its statements would see or overtake one of them: a statement on a table waits
-- for the statements on that table that were started before the transaction, a statement that
-- names no table for all of them, and the save of an object for a save of that object that is
-- pending (see `ActiveRecord::Transaction.wait_for_pending` and `.wait_for_record`). The
-- callbacks delivered while it waits run outside of the transaction.
--
-- What the server feels, measured on PostgreSQL and on MariaDB on the same machine as the
-- server: a transfer of money between two players held the server for 2.2 to 2.9 ms on
-- PostgreSQL and 1.2 to 1.5 ms on MariaDB when nothing was pending, the first one after a boot
-- for 9.6 and 2 ms, and for 1.9 to 13 ms on either when it came right after `Flux.save_data`
-- had started 301 statements, 300 of them updates of doors, which it did not wait for. A
-- statement that waits holds the server until the statements it waits for have finished, for
-- at most 10 seconds on PostgreSQL; on MariaDB the wait for a statement that is running has no
-- time limit, and a transaction opened by a callback delivered during the wait fails at once
-- if it has to wait as well (see `ActiveRecord::Adapters::Mysqloo#wait_until`).
--
-- A transaction opened inside the function, or inside a callback of one of its statements,
-- joins the open one: its function runs at once, its callbacks run on the outcome of the open
-- transaction, and an error that it raises or a statement of it that fails rolls the open
-- transaction back. It returns what its function returns and never an outcome, since its
-- outcome is that of the open transaction, which is only known once that one has ended; code
-- that may run inside another transaction acts on the outcome in `after_commit` and
-- `after_rollback` only. A transaction opened by a callback that is delivered while the open
-- one waits is one of its own (see above). Callable on `ActiveRecord::Base` and on every model,
-- which makes no difference.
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

  if adapter:supports_pool() then
    connection, failure = adapter:checkout_connection()
  end

  transaction.sequence = adapter:next_sequence()
  transaction.outside = adapter:get_context()

  adapter:set_context({ connection = connection, sync = true, transaction_open = false, raise_errors = false })

  current_transaction = transaction

  local begun = false

  if failure == nil then
    failure = begin_transaction(adapter, connection)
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

  if error_text == nil then
    adapter:commit_db_transaction(nil, function(commit_error)
      error_text = commit_error
    end)
  end

  if error_text != nil and begun then
    adapter:rollback_db_transaction()
  end

  adapter:set_context(transaction.outside)

  if connection != nil then
    adapter:checkin_connection(connection, error_text != nil)
  end

  transaction.ended = true

  if !adapter:is_sqlite() then
    Flux.dev_print('ActiveRecord - The transaction held the server for '..math.Round((SysTime() - started) * 1000, 1)
      ..' ms, '..math.Round(transaction.waited * 1000, 1)..' ms of it waiting for the statements started before it')
  end

  if error_text == nil then
    run_callbacks(transaction.commit_callbacks)

    return true
  end

  error_text = tostring(error_text)

  restore_records(transaction)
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
-- transaction waits for the statements before it.
-- @param timeout=10 [Number seconds after which to give up]
-- @return [Boolean whether no statement is pending]
function ActiveRecord.drain(timeout)
  local adapter = ActiveRecord.adapter

  if !adapter then return true end

  local condition = || -> adapter:pending_queries() <= 0

  if current_transaction then
    return wait_outside(adapter, current_transaction, condition, timeout)
  end

  return adapter:wait_until(condition, timeout or 10)
end
