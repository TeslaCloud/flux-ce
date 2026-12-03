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
  self.tables = {}
  self.deferred = {}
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

--- Gives the objects that the transaction has written or deleted the state they had before it
-- (see ActiveRecord::Transaction.remember).
function ActiveRecord.Transaction:restore_records()
  for _, record in ipairs(self.records) do
    local state = self.record_states[record]

    record.id = state.id
    record.fetched = state.fetched
    record._saved_attributes = state.saved_attributes
    record._destroyed = state.destroyed
    record.saving = false
  end
end

--- The transactions whose COMMIT got no answer while the database could not be reached, kept
-- until their outcome is learned, and those whose session could not be ended after their
-- ROLLBACK failed, see ActiveRecord.Transaction.settle_unsettled.
local unsettled = ActiveRecord.Transaction.unsettled or {}

ActiveRecord.Transaction.unsettled = unsettled

--- Seconds between two attempts to settle the transactions whose outcome is not known yet.
-- @return [Number]
ActiveRecord.Transaction.settle_interval = 2

--- Gives the objects of a transaction whose outcome cannot be learned yet the state they had
-- before it, as a rollback does, except that the objects that keep a row forget what it holds,
-- so that their next save writes every column. Keeps the transaction for
-- ActiveRecord.Transaction.settle_unsettled and names in the console what is in doubt: the
-- rows of the objects, and the tables that other statements of the transaction wrote.
-- @param transaction [ActiveRecord::Transaction]
-- @param error_text [String why the outcome is not known]
local function doubt(transaction, error_text)
  local entry = { token = transaction.token, inserted = {}, destroyed = {}, saved = {} }
  local rows, written = {}, {}

  for _, record in ipairs(transaction.records) do
    local state = transaction.record_states[record]
    local name = record.table_name

    written[name] = true

    if state.id == nil and record.id != nil then
      entry.inserted[#entry.inserted + 1] = { table_name = name, id = record.id }
      rows[#rows + 1] = name..' '..tostring(record.id)..' (inserted)'
    elseif record._destroyed and !state.destroyed then
      entry.destroyed[#entry.destroyed + 1] = { record = record, id = state.id }
      rows[#rows + 1] = name..' '..tostring(state.id)..' (deleted)'
    elseif state.id != nil then
      entry.saved[#entry.saved + 1] = { record = record, id = state.id }
      rows[#rows + 1] = name..' '..tostring(state.id)..' (saved)'
    end
  end

  transaction:restore_records()

  for _, record in ipairs(transaction.records) do
    if record.id != nil then
      record._saved_attributes = nil
    end
  end

  for name in pairs(transaction.tables) do
    if !written[name] then
      rows[#rows + 1] = (name == false) ? 'tables that raw SQL names' : name..' (statements of the query builder)'
    end
  end

  unsettled[#unsettled + 1] = entry

  ErrorNoHalt('ActiveRecord - The outcome of a transaction is unknown until the database can be reached again ('
    ..error_text..'). Memory has been rolled back; the database may hold what the transaction wrote to: '
    ..(#rows > 0 and table.concat(rows, ', ') or 'nothing')..'\n')

  timer.Create('ActiveRecord#settle', ActiveRecord.Transaction.settle_interval, 0, function()
    ActiveRecord.Transaction.settle_unsettled()
  end)
end

--- Makes the database follow memory, as far as that is sound, for a transaction whose outcome was
-- unknown when memory was rolled back and which has turned out to be committed: the rows of the
-- objects that it inserted are deleted, since memory has none of them and those objects insert
-- rows of their own when they are saved again, and the objects that it saved or deleted, while
-- they still have the row in memory, are saved again with every column, those it deleted with
-- the id of their row, which brings their row back without the rows that the deletion removed
-- along with it.
-- @param entry [Map an element of the unsettled transactions]
local function compensate(entry)
  for _, row in ipairs(entry.inserted) do
    local query = ActiveRecord.Database:delete(row.table_name)
      query:where('id', row.id)
    query:execute()
  end

  for _, written in ipairs(entry.destroyed) do
    local record = written.record

    if record.id == written.id and !record._destroyed then
      record.fetched = false
      record._saved_attributes = nil
      record:save()
    end
  end

  for _, written in ipairs(entry.saved) do
    local record = written.record

    if record.id == written.id and record.fetched and !record._destroyed then
      record._saved_attributes = nil
      record:save()
    end
  end
end

--- @warning [Internal]
-- Tries to settle every transaction whose outcome was unknown when it ended (see
-- ActiveRecord::Adapters::Abstract#settle_transaction), every settle_interval seconds while there
-- is one, and makes the database follow memory for those that turn out to be committed (see
-- compensate). Prints the outcome of each transaction that it settles. Ends as well the sessions
-- of the transactions that were rolled back without their ROLLBACK reaching the database.
function ActiveRecord.Transaction.settle_unsettled()
  local adapter = ActiveRecord.adapter

  for i = #unsettled, 1, -1 do
    local entry = unsettled[i]
    local outcome = adapter and adapter:settle_transaction(entry.token, !entry.abandoned)

    if outcome != nil then
      table.remove(unsettled, i)

      if outcome == 'committed' then
        compensate(entry)
      end
    end

    if outcome != nil and !entry.abandoned then
      ErrorNoHalt('ActiveRecord - A transaction whose outcome was unknown has been '..(outcome == 'committed'
        and 'committed; the rows it inserted have been deleted, and those it saved or deleted written again from '
        ..'memory, without the rows that its deletions removed along with theirs' or 'rolled back, as memory has been')
        ..'\n')
    end
  end

  if #unsettled == 0 then
    timer.Remove('ActiveRecord#settle')
  end
end

--- @warning [Internal]
-- Waits, while the transaction is open, until a condition is met outside of it, delivering the
-- callbacks of the asynchronous statements in the meantime: the statements that those callbacks
-- issue run on the primary connection as they would without a transaction, and a transaction
-- that one of them opens runs once this one has ended (see ActiveRecord::Base#transaction). The
-- time it takes counts as waited in the transaction.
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
-- that has been started on the primary connection is pending and could touch what it touches:
-- one on its table that names no row or the same row, or one whose table is not known, or any of
-- them when the statement names no table (see ActiveRecord::Adapters::Abstract#pending_before).
-- That includes the statements that the callbacks delivered while it waits start, so that none
-- of them lands after it. Otherwise the statement would read rows before such a statement has
-- written them, or write them before it, which would then overwrite them. The transaction fails
-- when they are still pending after the transaction timeout, as it does when one of them waits
-- for a row that the transaction holds. Does nothing outside of a transaction or once it has
-- failed. Remembers the table, which the console names when the outcome of the transaction is
-- unknown. Called by ActiveRecord::Query#execute for every statement, by
-- ActiveRecord::Base#wait_for_pending, and by ActiveRecord::Adapters::Abstract#raw_query for a
-- statement that names no table.
-- @param table_name=nil [String]
-- @param record_id=nil [Any the id of the only row that the statement touches]
function ActiveRecord.Transaction.wait_for_pending(table_name, record_id)
  local transaction = current_transaction
  local adapter = ActiveRecord.adapter

  if !transaction then return end

  transaction.tables[table_name or false] = true

  if adapter:watch_failed() or !adapter:pending_before(adapter:next_sequence(), table_name, record_id) then return end

  if !transaction:wait_outside(|| -> !adapter:pending_before(adapter:next_sequence(), table_name, record_id)) then
    adapter:fail_watch('ActiveRecord - The statements '..(table_name and 'on '..table_name..' ' or '')
      ..'started before a statement of the transaction were still pending after '..adapter:transaction_timeout()
      ..' second(s)')
  end
end

--- Begins a transaction on the connection checked out of the pool: sends BEGIN, and once more when
-- it fails, on the same connection when it can run queries again, or on another one that takes
-- the place of one that the database has closed, as it closes one left idle for too long (see
-- ActiveRecord::Adapters::Abstract#checkout_verified_connection); the connection that the
-- transaction runs on is kept in its `connection` field and in the context of the adapter, and
-- the field is emptied when the failed one has been closed without another one. Then sets the
-- limits of the transaction and keeps the token that settles it (see
-- ActiveRecord::Adapters::Abstract#configure_transaction). The error of the first BEGIN on a
-- connection of the pool is not printed; the transaction fails with it when no connection can run
-- queries.
-- @param adapter [ActiveRecord::Adapters::Abstract]
-- @param transaction [ActiveRecord::Transaction]
-- @return [String the error text when the transaction could not be begun, nil otherwise]
local function begin_transaction(adapter, transaction)
  local connection = transaction.connection
  local error_text = nil
  local on_error = function(begin_error) error_text = begin_error end
  local on_first_error = function(begin_error) error_text = begin_error end

  if connection != nil then
    adapter:expect_failure(on_first_error, || -> true)
  end

  adapter:begin_db_transaction(nil, on_first_error)

  if error_text != nil and connection != nil then
    connection = adapter:checkout_verified_connection(connection)
    transaction.connection = connection

    local context = adapter:get_context()

    context.connection = connection
    adapter:set_context(context)

    if connection != nil then
      error_text = nil

      adapter:begin_db_transaction(nil, on_error)
    end
  end

  if error_text != nil or connection == nil then
    return error_text
  end

  adapter:mark_reachable()

  transaction.token, error_text = adapter:configure_transaction(connection)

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
-- the transaction, and tells how it ended: 'committed', 'rolled_back', 'abandoned' when it was
-- rolled back without the ROLLBACK reaching the database, whose session may still hold its locks,
-- or 'unsettled' when its COMMIT failed on a connection of the pool, after which it may or may
-- not have been committed. A failed COMMIT on SQLite is followed by ROLLBACK.
-- @param adapter [ActiveRecord::Adapters::Abstract]
-- @param transaction [ActiveRecord::Transaction]
-- @param body [Function]
-- @param failure=nil [String why the transaction cannot begin]
-- @return [String the error text, nil once committed; String how it ended]
local function run_transaction(adapter, transaction, body, failure)
  local begun = false

  if failure == nil then
    failure = begin_transaction(adapter, transaction)
    begun = failure == nil
  end

  local connection = transaction.connection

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
    local rollback_failed = false

    if begun then
      adapter:rollback_db_transaction(nil, function() rollback_failed = true end)
    end

    return error_text, (rollback_failed and connection != nil) ? 'abandoned' : 'rolled_back'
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

  return commit_error, 'unsettled'
end

--- Ends a transaction whose session may still be open on the database, after the connection
-- that it ran on has been closed: makes its outcome final and learns it (see
-- ActiveRecord::Adapters::Abstract#settle_transaction). A transaction that was abandoned is
-- rolled back whatever happens, and its session, when it could not be ended at once, is ended by
-- ActiveRecord.Transaction.settle_unsettled once the database can be reached.
-- @param adapter [ActiveRecord::Adapters::Abstract]
-- @param transaction [ActiveRecord::Transaction]
-- @param outcome [String 'abandoned' or 'unsettled', see run_transaction]
-- @return [String 'committed' or 'rolled_back'; nil when the outcome of an unsettled transaction
--   could not be learned]
local function settle(adapter, transaction, outcome)
  local committing = outcome == 'unsettled'
  local settled = adapter:settle_transaction(transaction.token, committing, true)

  if committing then
    return settled
  end

  if settled == nil and transaction.token != nil then
    unsettled[#unsettled + 1] = { token = transaction.token, inserted = {}, destroyed = {}, abandoned = true }

    timer.Create('ActiveRecord#settle', ActiveRecord.Transaction.settle_interval, 0, function()
      ActiveRecord.Transaction.settle_unsettled()
    end)
  end

  return 'rolled_back'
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
-- none of them that could touch what it touches is pending (see
-- `ActiveRecord::Transaction.wait_for_pending`): the save or destroy of an object waits for
-- those on its row and for those on its table that name no row, a statement of the query
-- builder for those on its table, and raw SQL that names no table for all of them, including
-- the statements that the callbacks delivered during that wait start. So no statement started
-- on the primary connection before a statement of a transaction lands after it. The callbacks
-- delivered while it waits run outside of the transaction. A transaction that one of them opens
-- is not opened then, which could make the two wait for each other: its function runs as a
-- transaction of its own once the waiting one has ended and run its callbacks, and the call
-- returns nothing, as for a transaction that joins an open one.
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
-- at once (see `ActiveRecord::Adapters::Abstract#mark_unreachable`). The database ends a session
-- that a transaction has left idle for three times the timeout on PostgreSQL, and a connection
-- of the pool left idle for a minute on MySQL, so that a session that the server has given up
-- on holds no locks for long.
--
-- What a caller can rely on:
-- - After the commit callbacks, the database holds everything that the transaction wrote.
-- - After the rollback callbacks with any error but the one below, the database holds nothing
--   of it, and the objects that it saved or destroyed have their state from before it.
-- - A COMMIT that fails on a connection of the pool, such as one whose answer the network lost,
--   leaves an outcome that is learned before any callback runs: the session of the transaction
--   is ended from another connection, after which its COMMIT cannot land anymore, and the
--   database is asked whether it was committed (`txid_status` on PostgreSQL; on MySQL the row of
--   the connection in `ar_commit_markers`, which every transaction on the pool writes; see
--   `ActiveRecord::Adapters::Abstract#settle_transaction`). The commit or rollback callbacks then
--   run as above. With T the transaction timeout and C the checkout timeout, this holds the
--   server after the failed COMMIT for at most C plus 3(T + 1) seconds on PostgreSQL, plus the
--   time that the resolver takes, and C + 4T + 3 seconds on MySQL, 11 and 13 seconds by default:
--   the opening of another connection, its setup, the end of the session and the question each
--   wait until their own limit. An attempt that fails makes the pool back off for twice as
--   long as before, from 2 up to 60 seconds, and the next attempt waits until the back-off ends.
-- - When the database cannot be reached to learn it, nothing is written: the objects get their
--   state from before the transaction and the rollback callbacks run, with an error that starts
--   with 'ActiveRecord - The outcome of the commit is unknown', and the console names the rows
--   and tables in doubt. The objects that keep a row write every column at their next save. Once
--   the database can be reached, the transaction is settled; if it turns out to be committed,
--   the rows of the objects that it inserted are deleted, so that they are not there twice when
--   those objects are saved again, and the objects that it saved or deleted are saved again from
--   memory, those it deleted with the id of their row, but without the rows that the deletion
--   removed along with theirs. Rows that other statements of the transaction wrote, such as those
--   of `update_all` or `upsert`, stay as it wrote them until their owner writes them again.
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
-- or for as long as the resolver takes when the name of the host cannot be resolved, 3.7 to 4.0
-- seconds. A COMMIT whose answer the network lost was given up after 3.0 seconds on MariaDB and
-- 3.1 on PostgreSQL, and its outcome learned in about 12 ms when the database answered; while it
-- did not, each attempt to learn it took as long as an opening that fails, 2.0 seconds on
-- MariaDB and 3.7 to 4.0 on PostgreSQL, so that the transaction held the server for 5.0 seconds
-- on MariaDB. On PostgreSQL, one attempt fell in each of the next two 10-second windows, and
-- then in fewer and fewer of them as the pool backed off longer.
--
-- A transaction opened inside the function, or inside a callback of one of its statements,
-- joins the open one: its function runs at once, its callbacks run on the outcome of the open
-- transaction, and an error that it raises or a statement of it that fails rolls the open
-- transaction back. It returns what its function returns and never an outcome, since its
-- outcome is that of the open transaction, which is only known once that one has ended; code
-- that may run inside another transaction acts on the outcome in `after_commit` and
-- `after_rollback` only, as does code that may run in a callback delivered while a transaction
-- waits. The callbacks are best attached before the first statement, since an error that the
-- function raises before it reaches them rolls the transaction back with nothing attached.
-- Callable on `ActiveRecord::Base` and on every model, which makes no difference.
-- ```
-- ActiveRecord.Base:transaction(function(transaction)
--   transaction:after_commit(function()
--     actor:notify('notification.door_bought')
--   end)
--
--   transaction:after_rollback(function(error_text)
--     revert_purchase(actor, door)
--   end)
--
--   buyer_record:save()
--   door_record:save()
-- end)
-- ```
-- @param body [Function called with the ActiveRecord::Transaction; issues its statements]
-- @return [Boolean whether the transaction was committed, String the error text of a rollback;
--   what the function returns for a transaction that joins an open one; nothing for one that
--   runs once the waiting one has ended]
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

  if waiting_transaction then
    waiting_transaction.deferred[#waiting_transaction.deferred + 1] = body

    return
  end

  local started = SysTime()
  local transaction = ActiveRecord.Transaction.new()
  local connection, failure = nil, nil

  if adapter:supports_pool() then
    connection, failure = adapter:checkout_connection()
  end

  transaction.outside = adapter:get_context()

  adapter:set_context({ connection = connection, sync = true, transaction_open = false, raise_errors = false })

  current_transaction = transaction

  transaction.connection = connection

  local success, error_text, outcome = pcall(run_transaction, adapter, transaction, body, failure)

  connection = transaction.connection

  current_transaction = nil

  adapter:stop_watching_queries()

  if !success then
    error_with_traceback(tostring(error_text))

    error_text = tostring(error_text)

    if connection == nil then
      if failure == nil and !adapter:supports_pool() then
        adapter:rollback_db_transaction()
      end

      outcome = 'rolled_back'
    else
      outcome = (transaction.token != nil) ? 'unsettled' : 'abandoned'
    end
  end

  adapter:set_context(transaction.outside)

  if outcome == 'unsettled' or outcome == 'abandoned' then
    adapter:discard_connection(connection)

    outcome = settle(adapter, transaction, outcome)
  elseif connection != nil then
    adapter:checkin_connection(connection, outcome != 'committed')
  end

  transaction.ended = true

  if !adapter:is_sqlite() then
    Flux.dev_print('ActiveRecord - The transaction held the server for '..math.Round((SysTime() - started) * 1000, 1)
      ..' ms, '..math.Round(transaction.waited * 1000, 1)..' ms of it waiting for the statements started before it')
  end

  local committed = outcome == 'committed'

  if committed then
    run_callbacks(transaction.commit_callbacks)
  else
    error_text = tostring(error_text)

    if outcome == nil then
      error_text = 'ActiveRecord - The outcome of the commit is unknown until the database can be reached again: '
        ..error_text

      doubt(transaction, error_text)
    else
      transaction:restore_records()
    end

    run_callbacks(transaction.rollback_callbacks, error_text)
  end

  for _, deferred in ipairs(transaction.deferred) do
    ActiveRecord.Base:transaction(deferred)
  end

  if committed then
    return true
  end

  return false, error_text
end

--- Runs a function whose statements are committed together, or rolled back together, as
-- ActiveRecord::Base#transaction does, of which it is the form that names no model. The function
-- is given the transaction, a call inside an open transaction joins it, and the return values
-- are the same.
-- ```
-- ActiveRecord.transaction(function(transaction)
--   transaction:after_commit(function()
--     actor:notify('notification.door_bought')
--   end)
--
--   transaction:after_rollback(function(error_text)
--     revert_purchase(actor, door)
--   end)
--
--   Currencies:save_balance(actor, 'tokens')
--   door_record:save()
-- end)
-- ```
-- @param body [Function called with the ActiveRecord::Transaction; issues its statements]
-- @return [Boolean whether the transaction was committed, String the error text of a rollback;
--   what the function returns for a transaction that joins an open one; nothing for one that
--   runs once the waiting one has ended]
function ActiveRecord.transaction(body)
  return ActiveRecord.Base:transaction(body)
end

--- Waits until no asynchronous statement that the adapter has started is pending, delivering
-- the callbacks of the statements in the meantime. A synchronous PostgreSQL statement does not
-- wait for the asynchronous ones queued before it, so code that writes synchronously after
-- asynchronous writes drains first. Inside of a transaction it waits outside of it, as the
-- transaction waits for the statements before one of its own, and gives up after the
-- transaction timeout unless a timeout is given.
-- @param timeout=nil [Number seconds after which to give up; 10 outside of a transaction, the transaction
--   timeout inside of one]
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
