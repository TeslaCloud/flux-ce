--- Loading and saving the persistent data of the server, and the gate between the two. The data
-- is loaded once per map by `Flux.load_data`, which runs the `LoadData` hook as soon as the map's
-- entities have been created (`GM:InitPostEntity`) and the database has started up
-- (`DatabaseConnected`), whichever happens second, and only if no migration is left to install
-- or run (`Flux.migrated`). Until the data has loaded (`Flux.data_loaded`) the gate is
-- closed: players who connect are refused, `Flux.save_data` saves nothing, and
-- `sv_hibernate_think` is held at 1, so that an empty server keeps connecting to a database that
-- was down when it started. A load that fails keeps the gate closed until the server is
-- restarted (`Flux.abort_data_load`), so that no plugin takes a failed load for empty tables and
-- saves over the stored data.
--
-- Before any of that, while the database starts up, flow loads the configs changed in game
-- (`Config.load`) and the entries of `Data` (`Data.load_entries`) in its `ActiveRecordReady`
-- handler, which runs before those of bolt and of the plugins. Flow's handlers of the gate live
-- in its `hooks/sv_persistence_hooks.lua`.
--
-- `Flux.save_data` saves the data every `flow_data_save_interval` seconds, when the last player
-- leaves and when the server shuts down or changes the map.
-- @module [Flux]

--- Whether the persistent data of the server has loaded, see `Flux.load_data`. Kept across a
-- code refresh.
-- @return [Boolean]
Flux.data_loaded = Flux.data_loaded == true

--- Prints that the gate stays closed, and why.
-- @param reason [String]
local function report_closed(reason)
  ErrorNoHalt('Flux - The data of the server has not loaded ('..reason..'). Players are refused and nothing is '
    ..'saved until the server is restarted.\n')
end

--- Keeps the data of the server from loading. A `LoadData` handler calls it when its load query
-- fails, and so does code that loads what the handlers rely on. The reason is printed,
-- `Flux.data_loaded` stays false once the hook has run, and the server refuses players and
-- saves nothing until it is restarted. Once the data has loaded the reason is only printed.
-- ```
-- Door:where('map', game.GetMap()):get(function(doors)
--   ...
-- end):on_error(function(error_text)
--   Flux.abort_data_load('the doors could not be loaded: '..error_text)
-- end):fetch()
-- ```
-- @param reason [String what could not be loaded and why]
function Flux.abort_data_load(reason)
  reason = tostring(reason)

  ErrorNoHalt('Flux - Unable to load the data of the server: '..reason..'\n')

  if !Flux.data_loaded then
    Flux.data_load_aborted = Flux.data_load_aborted or reason
  end
end

--- Checks whether the data of the server has loaded, and tells a player who asks for
-- something that needs it to try again later when it has not. Players carried over a map
-- change are in the game before the data of the map they arrive on has loaded, since the
-- engine does not ask `CheckPassword` about them again.
-- ```
-- if !Flux.check_data_loaded(actor) then return end
-- ```
-- @param actor=nil [Player the player who asks]
-- @return [Boolean whether the data has loaded]
function Flux.check_data_loaded(actor)
  if Flux.data_loaded then return true end

  if IsValid(actor) and actor:IsPlayer() then
    actor:notify('error.data_not_loaded')
  end

  return false
end

--- Puts `sv_hibernate_think` back to the value it had when the server started, unless it has
-- been changed from 1 since.
local function release_hibernate_think()
  local value = Flux.hibernate_think_value

  if value and value != '1' and GetConVar('sv_hibernate_think'):GetString() == '1' then
    RunConsoleCommand('sv_hibernate_think', value)
  end
end

--- Checks whether the migrations of the database have been installed and run, see
-- `ActiveRecord::MigrationContext#needs_migration`. Puts the adapter in sync mode while it reads
-- the versions that have been run.
-- @return [Boolean false without a database]
function Flux.migrated()
  local adapter = ActiveRecord.adapter
  local context = ActiveRecord.migration_context

  if !adapter or !context then return false end

  local was_sync = adapter:is_sync()

  adapter:sync(true)

  local success, needed = pcall(context.needs_migration, context)

  adapter:sync(was_sync)

  return success and needed == false
end

--- Loads the persistent data of the server by running the `LoadData` hook, with the database
-- adapter in sync mode so that every load query has returned when the hook does. Does nothing
-- until both the map's entities have been created and the database has started up, and nothing
-- once the data has loaded. When the migrations of the database have failed, a load handler
-- has called `Flux.abort_data_load` or a handler has raised an error, the gate stays closed;
-- otherwise `Flux.data_loaded` becomes true, players are let in and `sv_hibernate_think` is put
-- back. Called by the gamemode's `InitPostEntity` and `DatabaseConnected` handlers.
function Flux.load_data()
  if Flux.data_loaded or Flux.loading_data or !Flux.entities_created or !Flux.database_started then return end

  if !Flux.data_load_aborted and !Flux.migrated() then
    Flux.abort_data_load('the migrations of the database have not been installed and run')
  end

  if Flux.data_load_aborted then
    report_closed(Flux.data_load_aborted)

    return
  end

  local adapter = ActiveRecord.adapter
  local was_sync = adapter:is_sync()

  adapter:sync(true)
  Flux.loading_data = true

  local success, exception = pcall(function()
    --- Called once per map for plugins to load their persistent data. On the server it runs
    -- from `Flux.load_data` once the map's entities have been created and the database has
    -- started up, whichever happens second, and only if its migrations have run; the adapter
    -- is in sync mode, so a load query has returned when the handler that issued it does. A
    -- handler whose load query fails passes `on_error` and calls `Flux.abort_data_load`; that
    -- and an error raised by a handler keep the gate closed, and nothing is saved. On the
    -- client it runs from the gamemode's `InitPostEntity` handler. The counterpart of
    -- `SaveData`, which only runs on the server.
    hook.Run('LoadData')
  end)

  Flux.loading_data = nil
  adapter:sync(was_sync)

  if !success then
    Flux.abort_data_load('a LoadData handler has raised an error: '..tostring(exception))
  end

  if Flux.data_load_aborted then
    report_closed(Flux.data_load_aborted)

    return
  end

  Flux.data_loaded = true

  release_hibernate_think()

  print('Flux - The data of the server has loaded.')
end

--- Saves all persistent data: runs the PreSaveData hook, writes again the configs and the data
-- entries whose last write has failed, then runs the SaveData and PostSaveData hooks. Does
-- nothing until the data has loaded (`Flux.data_loaded`), the save while the server shuts down
-- included. A ShouldSaveData handler can skip a periodic save; the save while the server shuts
-- down or changes the map (`Flux.shutting_down`) always happens.
-- @param reason [String why the data is saved: 'periodic' for the save every
--   `flow_data_save_interval` seconds, 'empty' when the last player leaves, 'shutdown' while the
--   server shuts down or changes the map]
function Flux.save_data(reason)
  if !Flux.data_loaded then return end

  --- Asks whether the persistent data may be saved now. Called on the server every
  -- `flow_data_save_interval` seconds (360 unless configured), for the first time about ten
  -- seconds after the server has started, and when the last player leaves. Not asked for the
  -- save while the server shuts down or changes the map, which is never skipped, and not before
  -- the data has loaded, when nothing is saved.
  -- @return [Boolean Return false to skip this save]
  if !Flux.shutting_down and hook.Run('ShouldSaveData') == false then return end

  --- Called on the server at the start of a data save, before the `SaveData` handlers run,
  -- for work that the saved state depends on. The return value is ignored; a save is skipped
  -- with `ShouldSaveData`.
  hook.Run('PreSaveData')

  Config.save()
  Data.save_all()

  --- Called on the server for plugins to save their persistent data, from `Flux.save_data`.
  -- The counterpart of `LoadData`. A handler that spreads its writes over the following ticks
  -- does so for a periodic save only and writes everything at once for the others, after which
  -- the server stops thinking or the map unloads.
  -- @param reason [String why the data is saved: 'periodic' for the save every
  --   `flow_data_save_interval` seconds, 'empty' when the last player leaves, 'shutdown' while
  --   the server shuts down or changes the map]
  hook.Run('SaveData', reason)
  --- Called on the server after a data save, when every `SaveData` handler has run. This is
  -- the place for work that depends on the saved state, such as a backup or a log entry.
  -- Database queries that the handlers have started may still be running.
  hook.Run('PostSaveData')
end
