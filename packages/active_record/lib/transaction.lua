--- Transactions over the statements of several models, and the wait for the asynchronous
-- statements of the adapter. `ActiveRecord.transaction` commits every statement that a
-- function issues, or none of them, and tells which of the two happened; it learns of a failed
-- statement from the adapter, which watches the queries it is given while the function runs
-- (see `ActiveRecord::Adapters::Abstract#watch_queries`). `ActiveRecord.drain` waits until the
-- asynchronous statements that the adapter has started have reported back.
-- @module [ActiveRecord]

--- Calls the callback that matches the outcome of a transaction.
-- @param committed [Boolean]
-- @param error_text=nil [Any the reason of a rollback]
-- @param on_commit=nil [Function]
-- @param on_rollback=nil [Function]
local function report(committed, error_text, on_commit, on_rollback)
  if committed then
    if isfunction(on_commit) then
      on_commit()
    end
  elseif isfunction(on_rollback) then
    on_rollback(tostring(error_text))
  end
end

--- Runs a transaction whose statements wait for their result, as those of SQLite always do and
-- those of the other adapters do in sync mode: once the asynchronous statements started before
-- have reported back, so that none of their callbacks issues a statement while the transaction
-- is open, BEGIN, the statements of the body and COMMIT are sent in sync mode. The statements
-- after a failed one are not sent, and the transaction is rolled back. On a database server
-- the time that it held the server is printed in development.
-- @param adapter [ActiveRecord::Adapters::Abstract]
-- @param body [Function]
-- @param on_commit=nil [Function]
-- @param on_rollback=nil [Function]
local function run_synchronously(adapter, body, on_commit, on_rollback)
  if !ActiveRecord.drain() then
    report(false, 'ActiveRecord - The statements started before the transaction have not finished, '
      ..'so it was not started', on_commit, on_rollback)

    return
  end

  local started = SysTime()
  local was_sync = adapter:is_sync()
  local raise_errors = adapter._raise_errors

  adapter:sync(true)
  adapter:raise_errors(false)

  local watch = adapter:watch_queries(true)
  local success, exception = pcall(function()
    adapter:begin_transaction()
    body()
  end)

  adapter:stop_watching_queries()

  local error_text = watch.error_text

  if !success then
    error_with_traceback(tostring(exception))

    error_text = exception
  end

  if error_text == nil then
    adapter:commit_transaction(nil, function(commit_error)
      error_text = commit_error
    end)
  end

  if error_text != nil then
    adapter:rollback_transaction()
  end

  adapter:raise_errors(raise_errors)
  adapter:sync(was_sync)

  if !adapter:is_sqlite() then
    Flux.dev_print('ActiveRecord - The transaction held the server for '
      ..math.Round((SysTime() - started) * 1000, 1)..' ms')
  end

  report(error_text == nil, error_text, on_commit, on_rollback)
end

--- Runs a transaction on an adapter that queues its statements (see
-- ActiveRecord::Adapters::Abstract#queues_transactions): BEGIN, the statements of the body and
-- COMMIT are sent at once, and the outcome is known once the COMMIT has returned. It is a
-- rollback when any statement of the body has reported an error by then.
-- @param adapter [ActiveRecord::Adapters::Abstract]
-- @param body [Function]
-- @param on_commit=nil [Function]
-- @param on_rollback=nil [Function]
local function run_queued(adapter, body, on_commit, on_rollback)
  local watch = adapter:watch_queries(false)
  local success, exception = pcall(function()
    adapter:begin_transaction()
    body()
  end)

  adapter:stop_watching_queries()

  if !success then
    error_with_traceback(tostring(exception))

    local function rolled_back()
      report(false, exception, on_commit, on_rollback)
    end

    adapter:rollback_transaction(rolled_back, rolled_back)

    return
  end

  adapter:commit_transaction(function()
    report(watch.error_text == nil, watch.error_text, on_commit, on_rollback)
  end, function(commit_error)
    report(false, watch.error_text or commit_error, on_commit, on_rollback)
  end)
end

--- Runs a function whose statements are committed together, or rolled back together. The
-- function issues its statements at once (model saves and destroys, `upsert`, `upsert_all`,
-- `update_all`, `delete_all`)
-- and does not wait for their results. No statement of other code is sent inside the
-- transaction, and none of the function's is sent outside of it. An error raised by the
-- function rolls the transaction back; a transaction started inside the function raises an
-- error.
--
-- SQLite, the other adapters in sync mode and MySQL always run the statements one after
-- another while the server waits, after the asynchronous statements started before have
-- finished; the statements after a failed one are not sent and their error callbacks are
-- called. PostgreSQL sends them without waiting, so the callbacks of the statements run
-- before the outcome is known, and the outcome is known once the COMMIT has returned. Code
-- acts on the outcome in `on_commit` and `on_rollback` only.
--
-- A statement that needs the result of another one (the id of an insert) does not belong in
-- the same transaction, and neither does saving a record with loaded children or a model with
-- a 'uniqueness' validation, which query before they write. `find_or_create_by` and
-- `create_or_find_by` query before they write as well: they work in the transactions that run
-- while the server waits and raise an error in one that PostgreSQL runs without waiting. A row
-- found by a unique key is written with `upsert`, which needs no id.
-- ```
-- ActiveRecord.transaction(function()
--   buyer_record:save()
--   door_record:save()
-- end, function()
--   actor:notify('notification.door_bought')
-- end, function(error_text)
--   revert_purchase(actor, door)
-- end)
-- ```
-- @param body [Function issues the statements of the transaction]
-- @param on_commit=nil [Function called once the transaction has been committed]
-- @param on_rollback=nil [Function called with the error text once it has been rolled back]
function ActiveRecord.transaction(body, on_commit, on_rollback)
  local adapter = ActiveRecord.adapter

  if !adapter then
    error('ActiveRecord - There is no database adapter to run a transaction on', 2)
  end

  if adapter:in_transaction() then
    error('ActiveRecord - A transaction cannot be started inside of another one', 2)
  end

  if adapter:queues_transactions() then
    run_queued(adapter, body, on_commit, on_rollback)
  else
    run_synchronously(adapter, body, on_commit, on_rollback)
  end
end

--- Waits until every asynchronous statement that the adapter has started has reported its
-- result or error, delivering the callbacks of the statements in the meantime. A synchronous
-- PostgreSQL statement does not wait for the asynchronous ones queued before it, so code that
-- writes synchronously after asynchronous writes drains first.
-- @param timeout=10 [Number seconds after which to give up]
-- @return [Boolean whether no statement is left running]
function ActiveRecord.drain(timeout)
  local adapter = ActiveRecord.adapter

  if !adapter then return true end

  return adapter:wait_until(|| -> adapter:queries_in_flight() <= 0, timeout or 10)
end
