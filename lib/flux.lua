--- Core of the Flux package, included as a dependency by its package specification.
-- Sets `Flux.development` from the environment constants of `lib/env.lua`, loads the
-- `Pipeline`, `Plugin` and `Config` libraries, provides the version of Flux, debug output and
-- the loaded project (its folder, name, information and the inclusion of its code) and reloads
-- the dependencies of the package on a code refresh. `boot.lua` includes the project's code
-- once every package is in.
-- On the server it also reads `settings.yml` and `database.yml`, each found with
-- `Flux.find_config`, into the `Settings` and `DatabaseSettings` globals and shares the project
-- information with clients.

AddCSLuaFile()

if !Flux then
  require_relative 'flux_struct'
end

Flux.development = !IS_PRODUCTION

local debug_color = Color(200, 200, 200)

--- Returns the version of Flux, as declared in the package specification of the Flux package.
-- @return [String]
function Flux.get_version()
  return Flux.__package__.version
end

--- Prints a debug message to the console, but only in development or when the
-- debug_output_in_production setting is enabled.
-- @param message [String]
function Flux.dev_print(message)
  if Flux.development or Settings.debug_output_in_production then
    Msg('Debug: ')
    MsgC(debug_color, message)
    Msg('\n')
  end
end

if !Pipeline or !Plugin or !Config then
  require_relative 'pipeline'
  require_relative 'plugin'
  require_relative 'config'
end

--- Gets the folder of the currently loaded project.
-- @return [String the project folder; the client falls back to the active gamemode if it is
--   not known yet]
function Flux.get_project_folder()
  if SERVER then
    return Flux.project
  else
    return Flux.shared.project_folder or engine.ActiveGamemode()
  end
end

--- Gets the name of the currently loaded project.
-- @return [String the project name, or 'Unknown' if it cannot be determined]
function Flux.get_project_name()
  return PROJECT and PROJECT:get_name() or Flux.project or 'Unknown'
end

--- Includes the code of the currently loaded project. On the client, shortly afterward
-- notifies the server and runs the ClientProjectLoaded hook.
function Flux.include_project()
  if SERVER then
    return Plugin.include_project()
  else
    Plugin.include_project()

    timer.Simple(0.2, function()
      Cable.send('fl_client_included_project', true)
      --- Called on the client shortly after the project's code has been included, right after
      -- the server has been told about it (which runs `PlayerProjectLoaded` there). The
      -- gamemode's handler creates the fonts.
      hook.Run('ClientProjectLoaded')
    end)
  end
end

--- Gets the table containing the information about the currently loaded project. The server
-- reads it from the project's gamemode .txt file once and caches it; the client uses the
-- copy shared by the server.
-- @return [Map project info with the name, author, description, version and folder fields]
function Flux.get_project_info()
  if SERVER then
    if Flux.project_info then return Flux.project_info end

    local project_folder = string.lower(Flux.get_project_folder())
    local project_data = util.KeyValuesToTable(
      File.read('gamemodes/'..project_folder..'/'..project_folder..'.txt')
    ) or {}

    if project_data['Gamemode'] then
      project_data = project_data['Gamemode']
    end

    Flux.project_info = {
      name        = project_data['title'] or 'Undefined',
      author      = project_data['author'] or 'Undefined',
      description = project_data['description'] or 'Undefined',
      version     = project_data['version'] or 'Undefined',
      folder      = project_folder
    }

    return Flux.project_info
  else
    return Flux.shared.project_info
  end
end

if PACKAGE then
  --- Called by the Package manager once the Flux package has been included.
  -- On a code refresh it reloads the dependencies of the package in the order they are listed
  -- (on a lite refresh only the flow and active_ui packages, whose shared files are needed
  -- either way). Only the server makes lite refreshes, see `LITE_REFRESH` in `boot.lua`. Does
  -- nothing on the first boot.
  function PACKAGE:__installed__()
    if !Flux.initialized then return end

    if !LITE_REFRESH then
      for _, dep_name in ipairs(self.metadata.deps) do
        Package:reload(dep_name)
      end
    else
      Package:reload 'flow'
      Package:reload 'active_ui'
    end
  end
end

if !SERVER then return end

--- Finds a configuration file. The server's own config lives in the `config` folder of the
-- project and replaces the file that ships with Flux, file by file: the first that exists of
-- `<name>.local.<ext>` and `<name>.<ext>` there is used, else the file of the same name in the
-- `config` folder of the Flux package.
-- ```
-- Flux.find_config('settings.yml') -- 'gamemodes/hl2rp/config/settings.local.yml'
-- ```
-- @realm [server]
-- @param file_name [String name of the file with its extension, such as 'database.yml']
-- @return [String path of the file relative to the game folder]
-- @see [find_config_file]
function Flux.find_config(file_name)
  return find_config_file(file_name, 'GAME')
end

--- Reads a YAML file that holds a map, such as `settings.yml`, a `plugin.yml` or the .yml file of
-- the project. A file that is empty or holds nothing but comments reads as an empty map.
-- ```
-- Flux.read_yaml(Flux.find_config('settings.yml'))
-- ```
-- @realm [server]
-- @param path [String path of the file]
-- @param path_id='GAME' [String search path the path is relative to, such as 'GAME' or 'LUA']
-- @return [Map the parsed file, or nil if the file does not exist; throws an error naming the
--   file if it is not valid YAML or does not hold a map]
function Flux.read_yaml(path, path_id)
  local contents = file.Read(path, path_id or 'GAME')

  if !contents then return end

  if contents:gsub('#[^\n]*', ''):match('^%s*$') then
    return {}
  end

  local success, result = pcall(YAML.eval, contents)

  if !success then
    error('Invalid YAML in '..path..': '..tostring(result), 0)
  elseif !istable(result) then
    error('Invalid YAML in '..path..': the file has to hold a map of keys to values', 0)
  end

  return result
end

Settings          = Settings or Flux.read_yaml(Flux.find_config('settings.yml'))
DatabaseSettings  = Flux.read_yaml(Flux.find_config('database.yml'))

AddCSLuaFile('_flux/environment.lua')

Flux.shared.project_info = Flux.get_project_info()
