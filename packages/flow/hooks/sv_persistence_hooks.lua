--- Hook handlers of the gate between loading and saving the persistent data of the server (see
-- `Flux.load_data`), registered as `Persistence`. Flow registers them before bolt and the
-- plugins register theirs, so that they run first. They live in the hooks folder rather than
-- next to the library because a code refresh clears the hook cache and only the hooks folder
-- is included again every time.

local persistence_hooks = {}

--- Holds `sv_hibernate_think` at 1 until the data has loaded, so that an empty server keeps
-- running its timers, among them the reconnect timer of the database, and the callbacks of the
-- database modules. The value it had is put back once the data has loaded. It runs once the
-- map's entities have been created, by when `server.cfg` has been executed.
function persistence_hooks:InitPostEntity()
  if Flux.data_loaded or Flux.hibernate_think_value then return end

  local value = GetConVar('sv_hibernate_think'):GetString()

  Flux.hibernate_think_value = value

  if value != '1' then
    RunConsoleCommand('sv_hibernate_think', '1')
  end
end

--- Loads the data entries and the configs changed in game, if the migrations of the database have
-- been installed and run (see `Flux.migrated`). A load that fails aborts the data load.
-- Registered before the handlers of bolt and of the plugins, so that theirs see the loaded
-- configs.
function persistence_hooks:ActiveRecordReady()
  if !Flux.migrated() then return end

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
function persistence_hooks:CheckPassword(_steam_id64, _ip, _sv_pass, _cl_pass, _name)
  if !Flux.data_loaded then
    return false, t('error.data_not_loaded', nil, 'en')
  end
end

--- Aborts the data load when a LoadData handler from the hook cache raises an error, which
-- `hook.Call` catches outside of the production environment.
-- @param name [String name of the hook whose handler has failed]
-- @param entry [Map hook cache entry of the handler]
function persistence_hooks:HookErrored(name, entry)
  if name != 'LoadData' or !Flux.loading_data then return end

  Flux.abort_data_load('the LoadData handler of '..tostring(entry.id or entry[2]:get_name())..' has raised an error')
end

Plugin.remove_hooks('Persistence')
Plugin.add_hooks('Persistence', persistence_hooks)
