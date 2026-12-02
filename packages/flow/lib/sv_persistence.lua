--- Loading and saving the persistent data of the server, and the gate between the two. The data
-- is loaded once per map by `Flux.load_data`, which runs the `LoadData` hook as soon as the map's
-- entities have been created (`GM:InitPostEntity`) and the database has started up
-- (`DatabaseConnected`), whichever happens second, and only if the migrations have run
-- (`ActiveRecord.up_to_date`). Until the data has loaded (`Flux.data_loaded`) the gate is
-- closed: players who connect are refused, `Flux.save_data` saves nothing, and
-- `sv_hibernate_think` is held at 1, so that an empty server keeps connecting to a database that
-- was down when it started. A load that fails keeps the gate closed until the server is
-- restarted (`Flux.abort_data_load`), so that no plugin takes a failed load for empty tables and
-- saves over the stored data.
--
-- Before any of that, while the database starts up, flow loads the configs changed in game
-- (`Config.load`) and the entries of `Data` (`Data.load_entries`) in its `ActiveRecordReady`
-- handler, which runs before those of bolt and of the plugins.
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

--- Puts `sv_hibernate_think` back to the value it had when the server started.
local function release_hibernate_think()
  local value = Flux.hibernate_think_value

  if value and value != '1' then
    RunConsoleCommand('sv_hibernate_think', value)
  end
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

  if !Flux.data_load_aborted and !ActiveRecord.up_to_date then
    Flux.abort_data_load('the migrations of the database have not run')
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
function Flux.save_data()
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

  Config.flush()
  Data.flush()

  --- Called on the server for plugins to save their persistent data, from `Flux.save_data`.
  -- The counterpart of `LoadData`.
  hook.Run('SaveData')
  --- Called on the server after a data save, when every `SaveData` handler has run. This is
  -- the place for work that depends on the saved state, such as a backup or a log entry.
  -- Database queries that the handlers have started may still be running.
  hook.Run('PostSaveData')
end

local hooks = {}

--- Holds `sv_hibernate_think` at 1 until the data has loaded, so that an empty server keeps
-- running its timers, among them the reconnect timer of the database, and the callbacks of the
-- database modules. The value it had is put back once the data has loaded. It runs once the
-- map's entities have been created, by when `server.cfg` has been executed.
function hooks:InitPostEntity()
  if Flux.data_loaded or Flux.hibernate_think_value then return end

  local value = GetConVar('sv_hibernate_think'):GetString()

  Flux.hibernate_think_value = value

  if value != '1' then
    RunConsoleCommand('sv_hibernate_think', '1')
  end
end

--- Loads the data entries and the configs changed in game, if the migrations of the database have
-- run. A load that fails aborts the data load. Registered before the handlers of bolt and of
-- the plugins, so that theirs see the loaded configs.
function hooks:ActiveRecordReady()
  if !ActiveRecord.up_to_date then return end

  Data.load_entries(error_text -> Flux.abort_data_load('the data entries could not be read: '..error_text))
  Config.load(error_text -> Flux.abort_data_load('the configs changed in game could not be read: '..error_text))
end

--- Refuses a player who connects before the data of the server has loaded, with a message in
-- English, and leaves everyone else to the other checks, the server password among them.
-- @param _steam_id64 [String]
-- @param _ip [String]
-- @param _sv_pass [String]
-- @param _cl_pass [String]
-- @param _name [String]
-- @return [Boolean false to refuse the player (nothing otherwise), String the message]
function hooks:CheckPassword(_steam_id64, _ip, _sv_pass, _cl_pass, _name)
  if !Flux.data_loaded then
    return false, t('error.data_not_loaded', nil, 'en')
  end
end

--- Aborts the data load when a LoadData handler from the hook cache raises an error, which
-- `hook.Call` catches outside of the production environment.
-- @param name [String name of the hook whose handler has failed]
-- @param entry [Map hook cache entry of the handler]
function hooks:HookErrored(name, entry)
  if name != 'LoadData' or !Flux.loading_data then return end

  Flux.abort_data_load('the LoadData handler of '..tostring(entry.id or entry[2]:get_name())..' has raised an error')
end

Plugin.add_hooks('Persistence', hooks)
