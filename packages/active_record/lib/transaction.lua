--- Transactions over the statements of several models, and the wait for the asynchronous
-- statements of the adapter. `ActiveRecord::Base#transaction` commits every statement that a
-- function issues, or none of them, and runs the callbacks that the function attached to the
-- transaction for either outcome; it learns of a failed statement from the adapter, which
-- watches the queries it is given while the function runs (see
-- `ActiveRecord::Adapters::Abstract#watch_queries`). `ActiveRecord.drain` waits until none of
-- the asynchronous statements that the adapter has started is pending.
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
-- `after_commit` and `after_rollback`. Once the asynchronous statements started before have
-- finished, so that none of their callbacks issues a statement while the transaction is open,
-- BEGIN, the statements of the function and COMMIT are sent in sync mode, one after another
-- while the server waits, so that a statement can use the result of the one before (the id of
-- an insert, the object `find_or_create_by` finds). The statements after a failed one are not
-- sent and their error callbacks are called, and the transaction is rolled back. An error
-- raised by the function rolls the transaction back as well; it is printed and not raised again.
-- When the statements started before are still pending after the wait of `ActiveRecord.drain`,
-- the transaction fails at once: BEGIN is not sent, the function still runs, its statements are
-- not sent and their error callbacks are called, and the rollback callbacks run. Every object
-- that the function has saved or destroyed gets back the id, the loaded state and the values of
-- its row that it had before, if the transaction rolls back. On a database server the time that
-- it held the server is printed in development.
--
-- The wait is what the server feels. Measured on PostgreSQL and on MariaDB on the same machine
-- as the server, a transfer of money between two players held the server for 2 to 2.5 ms when
-- nothing was pending, the first one after a boot for 9 to 10 ms, and for 260 to 290 ms when it
-- came right after `Flux.save_data` had started 301 statements, 300 of them updates of doors,
-- about 0.9 ms per pending statement. When the wait times out, the server is held for the whole
-- timeout of 10 seconds on PostgreSQL; on MariaDB the wait for a running statement has no time
-- limit, so a statement that took 12 seconds held the server for 12 seconds, after which the
-- transaction was committed. A transaction that a statement callback starts while the
-- statements before another one are drained runs at once on PostgreSQL and fails at once on
-- MariaDB unless nothing is pending, see `ActiveRecord::Adapters::Mysqloo#wait_until`.
--
-- A transaction opened inside the function, or inside a callback of one of its statements,
-- joins the open one: its function runs at once, its callbacks run on the outcome of the open
-- transaction, and an error that it raises or a statement of it that fails rolls the open
-- transaction back. It returns what its function returns and never an outcome, since its
-- outcome is that of the open transaction, which is only known once that one has ended; code
-- that may run inside another transaction acts on the outcome in `after_commit` and
-- `after_rollback` only. Callable on
-- `ActiveRecord::Base` and on every model, which makes no difference.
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
  local drained = ActiveRecord.drain()
  local waited = SysTime() - started
  local transaction = ActiveRecord.Transaction.new()
  local was_sync = adapter:is_sync()
  local raise_errors = adapter._raise_errors
  local begun = false

  adapter:sync(true)
  adapter:raise_errors(false)

  local watch = adapter:watch_queries()

  if !drained then
    adapter:fail_watch('ActiveRecord - The statements started before the transaction are still pending, so it was '
      ..'not started')
  end

  current_transaction = transaction

  local success, exception = pcall(function()
    if drained then
      begun = true

      adapter:begin_db_transaction()
    end

    body(transaction)
  end)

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

  adapter:raise_errors(raise_errors)
  adapter:sync(was_sync)

  transaction.ended = true

  if !adapter:is_sqlite() then
    Flux.dev_print('ActiveRecord - The transaction held the server for '..math.Round((SysTime() - started) * 1000, 1)
      ..' ms, '..math.Round(waited * 1000, 1)..' ms of it waiting for the statements started before it')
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
-- asynchronous writes drains first.
-- @param timeout=10 [Number seconds after which to give up]
-- @return [Boolean whether no statement is pending]
function ActiveRecord.drain(timeout)
  local adapter = ActiveRecord.adapter

  if !adapter then return true end

  return adapter:wait_until(|| -> adapter:pending_queries() <= 0, timeout or 10)
end
