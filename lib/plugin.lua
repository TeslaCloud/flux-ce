--- Plugin loads plugins and the project's code and dispatches hooks to them.
-- A plugin is a folder with a `plugin.yml` and a `plugin` subfolder, or a single .lua file;
-- the project is loaded in much the same way and takes part in hooks like one more plugin.
-- While a plugin is being included the `PLUGIN` global holds its `PluginInstance`.
--
-- The root of a plugin's `plugin` folder holds only Lua files of two kinds: its main file
-- `sh_plugin.lua` (or `sh_<id>.lua`, named after the plugin's folder) with `cl_plugin.lua` and
-- `sv_plugin.lua`, and the hook handlers in `cl_hooks.lua`, `sh_hooks.lua` and
-- `sv_hooks.lua`. The loader includes the main file, which includes the others with
-- `require_relative`. Everything else lives in extra folders that are included
-- automatically before the main file, in this order: the libraries in `lib`, `lib/meta` and
-- `lib/classes`, then `models`, `classes`, `meta`, `config`, `languages`, `controllers`,
-- `views`, `views/lumen`, `tools`, `themes`, `entities`, `migrations`, the network message
-- handlers in `nethooks` and the folders added with `Plugin.add_extra`, such as `commands`,
-- `items`, `species` or `factions`. The files of a folder are included in alphabetical
-- order, each in the realm its `cl_`, `sh_` or `sv_` prefix names, so a library cannot rely
-- on anything the main file sets up while it loads, and a network message handler uses the
-- plugin's global only inside its callback. The project has the same layout in its `project`
-- folder, with `sh_project.lua`, `cl_project.lua` and `sv_project.lua` in place of the plugin
-- files; its main file is included before its extra folders.
--
-- Every function of a registered plugin is put into the hook cache under its name, and
-- `hook.Call` is overridden to run those functions before the regular hooks, so defining
-- `function PLUGIN:PlayerSpawn(target)` is all it takes to handle a hook. `Plugin.call` runs
-- a hook without the gamemode's own handlers, and `Plugin.add_hooks` registers a table of
-- handlers that does not belong to a plugin.
--
-- Framework plugins load only when the project or another plugin depends on them. The .yml
-- file of the project names a `profile` from `profiles.yml`, a named set of plugins such as
-- `roleplay` or `sandbox` (the profiles of Flux, with those of a `profiles.yml` in the project's
-- `config` folder over them by ID, see `Flux.find_config`), adds plugins with `depends` and
-- `depends_development` and leaves profile plugins out with `exclude` (see
-- `Plugin.resolve_project_depends`). `Plugin.walk_project` makes the same decisions in the same
-- order without including anything, which is how fpkg's tasks find the migrations of the
-- plugins.
--
-- A plugin whose plugin.yml names another `environment` is not loaded, and neither is a plugin
-- that depends on a plugin that is missing or was not loaded; the project goes without a plugin
-- that was left out for one of its own dependencies. Plugins are referred to by the name they
-- are required by in `depends`: the name of the folder, or the file name of a single-file
-- plugin without the realm prefix and the extension (see `Plugin.normalize_id`).

if Plugin then return end

require_relative 'plugin_instance'

local pairs = pairs
local ipairs = ipairs
local pcall = pcall
local istable = istable
local isstring = isstring
local isfunction = isfunction
local tostring = tostring

mod 'Plugin'

local stored = {}
local _unloaded = {}
local hooks_cache = {}
local load_cache = {}
local include_stack = {}
local walker
local default_extras = {
  'lib',
  'lib/meta',
  'lib/classes',
  'models',
  'classes',
  'meta',
  'config',
  'languages',
  'controllers',
  'views', 'views/lumen',
  'tools',
  'themes',
  'entities',
  'migrations',
  'nethooks'
}

local extras = table.Copy(default_extras)

const plugin_yml_keys = {
  name = true,
  description = true,
  author = true,
  version = true,
  depends = true,
  depends_development = true,
  environment = true
}

--- Tells whether a path belongs to the framework: the Flux package or the plugins and
-- packages downloaded into `_flux`. A lite refresh does not include such files again.
local function is_framework_path(path)
  return path:start_with(FLUX_PATH) or path:start_with('_flux/')
end

--- Returns all registered plugins, the project included.
-- @return [Map plugin path to plugin object]
function Plugin.all()
  return stored
end

--- Returns the hook cache.
-- @return [Map hook name to a List of entries shaped { callback, object, id = id }]
function Plugin.get_cache()
  return hooks_cache
end

--- Clears the hook and load caches and resets the extra folders, ready for a code refresh.
-- Does nothing before Flux has initialized. On a lite refresh only the entries of plugins
-- whose path is outside the framework (the Flux package and `_flux`) are dropped and the extra
-- folders stay, as the files of the packages and framework plugins that add them are not
-- included again.
function Plugin.clear_cache()
  if !Flux.initialized then return end

  if !LITE_REFRESH then
    Plugin.clear_extras()

    hooks_cache = {}
    load_cache = {}
  else
    for _, hook_table in pairs(hooks_cache) do
      for index = #hook_table, 1, -1 do
        local handler = hook_table[index]

        if istable(handler) and istable(handler[2]) and isstring(handler[2].path)
          and !is_framework_path(handler[2].path) then
          load_cache[handler[2].id] = nil
          table.remove(hook_table, index)
        end
      end
    end
  end
end

--- Forgets which plugins have been loaded, so that they can be included again.
function Plugin.clear_load_cache()
  load_cache = {}
end

--- Resets the list of extra plugin folders to the defaults.
function Plugin.clear_extras()
  extras = table.Copy(default_extras)
end

--- Adds every function of a table to the hook cache under the key it is stored at,
-- so that hook.Call calls it with the table as self.
-- @param obj [Map table with functions named after hooks, e.g. a plugin object]
-- @param id=nil [String ID to store with the entries, see Plugin.remove_hooks]
function Plugin.cache_functions(obj, id)
  for hook_name, callback in pairs(obj) do
    if isfunction(callback) then
      local handlers = hooks_cache[hook_name] or {}

      hooks_cache[hook_name] = handlers
      handlers[#handlers + 1] = { callback, obj, id = id }
    end
  end
end

--- Registers the functions of a table as hook handlers.
-- ```
-- local hooks = {}
--
-- function hooks:PlayerButtonDown(actor, key)
--   Cable.send(actor, 'fl_bind_pressed', key)
-- end
--
-- Plugin.add_hooks('Binds', hooks)
-- ```
-- @param id [String unique ID of this set of hooks]
-- @param obj [Map table with functions named after hooks]
function Plugin.add_hooks(id, obj)
  Plugin.cache_functions(obj, id)
end

--- Removes all hook handlers that have been registered under an ID. The remaining handlers
-- of each hook move up and keep their order, so none of them is skipped when the hook runs.
-- @param id [String ID that was passed to Plugin.add_hooks]
function Plugin.remove_hooks(id)
  for _, handlers in pairs(hooks_cache) do
    for i = #handlers, 1, -1 do
      if handlers[i].id and handlers[i].id == id then
        table.remove(handlers, i)
      end
    end
  end
end

--- Finds a registered plugin by its path, ID, folder or name.
-- @param id [String plugin path, ID, folder or name]
-- @return [Plugin the plugin, String the path it is stored under; nothing if not found]
function Plugin.find(id)
  if stored[id] then
    return stored[id], id
  else
    for path, plugin_table in pairs(stored) do
      if plugin_table.id == id or plugin_table:get_folder() == id or plugin_table:get_path() == id
        or plugin_table:get_name() == id then
        return plugin_table, path
      end
    end
  end
end

--- Unhooks a plugin by removing its functions from the hook cache.
-- Calls the plugin's on_unhook method first, if it has one.
-- @param id [String/Plugin plugin path, ID, folder or name, or the plugin object itself]
function Plugin.remove_from_cache(id)
  local plugin_table = Plugin.find(id) or (istable(id) and id)

  if plugin_table then
    if plugin_table.on_unhook then
      local success, exception = pcall(plugin_table.on_unhook, plugin_table)

      if !success then
        error_with_traceback(
          'Plugin#on_unhook method has failed to run for '..
          tostring(plugin_table)..
          '!\n'..
          tostring(exception)
        )
      end
    end

    for hook_name, member in pairs(plugin_table) do
      if !isfunction(member) or !hooks_cache[hook_name] then continue end

      for index, tab in ipairs(hooks_cache[hook_name]) do
        if tab[2] == plugin_table then
          table.remove(hooks_cache[hook_name], index)
          break
        end
      end
    end
  end
end

--- Caches the hooks of an existing plugin again.
-- Calls the plugin's on_recache method first, if it has one.
-- @param id [String plugin path, ID, folder or name]
function Plugin.recache(id)
  local plugin_table = Plugin.find(id)

  if plugin_table then
    if plugin_table.on_recache then
      local success, exception = pcall(plugin_table.on_recache, plugin_table)

      if !success then
        error_with_traceback(
          'Plugin#on_recache method has failed to run! '..
          tostring(plugin_table)..
          '\n'..
          tostring(exception)
        )
      end
    end

    Plugin.cache_functions(plugin_table)
  end
end

--- Removes a plugin entirely: unhooks it and deletes it from the registered plugins.
-- Calls the plugin's on_removed method first, if it has one.
-- @param id [String plugin path, ID, folder or name]
function Plugin.remove(id)
  local plugin_table, plugin_id = Plugin.find(id)

  if plugin_table then
    if plugin_table.on_removed then
      local success, exception = pcall(plugin_table.on_removed, plugin_table)

      if !success then
        error_with_traceback(
          'Plugin#on_removed method has failed to run! '..
          tostring(plugin_table)..
          '\n'..
          tostring(exception)
        )
      end
    end

    Plugin.remove_from_cache(id)

    stored[plugin_id] = nil
  end
end

--- Turns a plugin path, folder, file name or dependency name into the plugin's ID: the name
-- a plugin is required by in `depends`, which is the name of its folder, or the file name of
-- a single-file plugin without the realm prefix and the extension.
-- ```
-- Plugin.normalize_id(FLUX_PATH..'plugins/doors')            -- 'doors'
-- Plugin.normalize_id(FLUX_PATH..'plugins/doors/plugin')     -- 'doors'
-- Plugin.normalize_id(FLUX_PATH..'plugins/cl_crosshair.lua') -- 'crosshair'
-- Plugin.normalize_id('crosshair')                           -- 'crosshair'
-- ```
-- @param id [String plugin path, folder, file name or dependency name]
-- @return [String normalized ID, or nil if id is not a string or nothing is left of it]
function Plugin.normalize_id(id)
  if !isstring(id) then return end

  local name = string.gsub(id, '/plugin$', '')

  name = name:match('([^/\\]+)$') or name

  if name:sub(-4) == '.lua' then
    name = name:sub(1, -5)

    local prefix = name:sub(1, 3)

    if prefix == 'sv_' or prefix == 'sh_' or prefix == 'cl_' then
      name = name:sub(4)
    end
  end

  if name == '' then return end

  return name
end

--- Records that a plugin was not loaded and why, in the table shared with clients.
-- Does nothing on the client.
-- @param id [String plugin path, ID or dependency name]
-- @param reason [String 'dependency' or 'environment']
local function mark_unloaded(id, reason)
  if !SERVER then return end

  id = Plugin.normalize_id(id)

  if !id then return end

  Flux.shared.unloaded_plugins = Flux.shared.unloaded_plugins or {}
  Flux.shared.unloaded_plugins[id] = reason
end

--- Checks whether a plugin cannot be relied upon as a dependency in this session: it was not
-- loaded because a dependency of its own is missing or unavailable, or, when asked for,
-- because it is meant for another environment.
-- @param name [String plugin path, ID or dependency name]
-- @param count_environment=false [Boolean whether a plugin skipped for its environment counts]
-- @return [Boolean]
function Plugin.is_unavailable(name, count_environment)
  local id = Plugin.normalize_id(name)
  local reason = id and Flux.shared.unloaded_plugins and Flux.shared.unloaded_plugins[id]

  return isstring(reason) and (count_environment == true or reason != 'environment')
end

--- Checks whether a plugin has already been loaded.
-- @param obj [Plugin/String plugin object or plugin ID]
-- @return [Boolean true if loaded; nil if not; false if obj is neither a table nor a string]
function Plugin.loaded(obj)
  if istable(obj) then
    return load_cache[obj.id]
  elseif isstring(obj) then
    return load_cache[obj]
  end

  return false
end

--- Registers a plugin: caches its hooks, calls its OnPluginLoaded method, stores it under
-- its path and marks it as loaded.
-- On the server this also imports the project's .yml config when the project is registered,
-- and shares the info of single-file plugins with clients.
-- @param obj [Plugin plugin object to register]
function Plugin.register(obj)
  Plugin.cache_functions(obj)

  if SERVER then
    if PROJECT == obj then
      local folder_name = obj.folder:trim_end('/project')
      local file_path = 'gamemodes/'..folder_name..'/'..folder_name..'.yml'

      if file.Exists(file_path, 'GAME') then
        Flux.dev_print('Importing config: '..file_path)

        Config.import(file_path, CONFIG_PROJECT)
      end
    end

    if obj.single_file then
      Flux.shared.plugin_info[obj.folder] = {
        name = obj.name,
        description = obj.description,
        author = obj.author,
        version = obj.version,
        folder = obj.folder,
        single_file = obj.single_file,
        plugin_main = obj.folder,
        depends = obj.depends,
        depends_development = obj.depends_development
      }
    end

    local id = PROJECT != obj and Plugin.normalize_id(obj.id)

    if id and Flux.shared.unloaded_plugins then
      Flux.shared.unloaded_plugins[id] = nil
    end
  end

  if isfunction(obj.OnPluginLoaded) then
    obj:OnPluginLoaded()
  end

  stored[obj:get_path()] = obj
  load_cache[obj.id] = true
end

--- Loads a plugin whose info has been read: requires its dependencies, then includes its extra
-- folders and its main file and registers it. Part of `Plugin.include`, which keeps the plugin
-- on the stack of plugins being included while this runs. While `Plugin.walk_project` runs, the
-- plugin is passed to its callback and marked as loaded instead.
-- @param id [String plugin ID]
-- @param path [String plugin folder or .lua file]
-- @param data [Map plugin info]
-- @return [Map plugin info, or nil if a dependency is missing or unavailable]
local function load_plugin(id, path, data)
  for _, dependency in ipairs(data.depends) do
    if !Plugin.require(dependency) or Plugin.is_unavailable(dependency, true) then
      if !Plugin.is_unavailable(dependency, true) then
        ErrorNoHalt("Not loading the '"..tostring(path).."' plugin! Dependency missing: '"
          ..tostring(dependency).."'!\n")
      elseif SERVER then
        print("Not loading the '"..tostring(path).."' plugin: the '"..tostring(dependency)
          .."' plugin is not available.")
      end

      mark_unloaded(data.id, 'dependency')

      return
    end
  end

  if walker then
    walker(data.folder)
    load_cache[id] = true

    return data
  end

  PLUGIN = PluginInstance.new(id, data)

  if stored[path] then
    PLUGIN = stored[path]
  end

  Plugin.include_folders(data.folder)

  if !data.single_file then
    require_relative(data.folder..'/'..data.plugin_main)
  else
    if file.Exists(path, 'LUA') then
      require_relative(path)
    end
  end

  PLUGIN:register()
  PLUGIN = nil

  return data
end

--- Includes a plugin from a folder or from a single .lua file and registers it.
-- Reads plugin.yml on the server, checks the plugin's environment and dependencies, includes
-- its extra folders and its main file. The PLUGIN global is set while the plugin loads.
-- A plugin meant for another environment is skipped, and so is a plugin with a dependency that
-- is missing, meant for another environment or was not loaded because of its own dependencies.
-- A folder without a plugin.yml is skipped with an error, and so is a plugin whose ID another
-- path has loaded already. In development the keys of plugin.yml that the loader does not know
-- and a `depends` that is not a list are reported. An error raised while the plugin loads is
-- raised again once the plugin has left the stack of plugins being included, which
-- `Plugin.include_project` also empties when it starts.
-- @param path [String plugin folder or .lua file, relative to the LUA search path]
-- @return [Map plugin info, or nil if the plugin was not loaded (already loaded, wrong
--   environment or missing dependency)]
function Plugin.include(path)
  local id = File.name(path)
  local ext = File.ext(id)
  local data = {}
  data.id = id
  data.path = path
  data.folder = path
  data.single_file = ext == 'lua'

  if Plugin.loaded(id) then
    if SERVER and !stored[path] then
      local _loaded_plugin, loaded_path = Plugin.find(id)

      if loaded_path and loaded_path != path then
        ErrorNoHalt("Not loading the '"..path.."' plugin: a plugin with the ID '"..id.."' is loaded from '"
          ..loaded_path.."' already!\n")
      end
    end

    return
  end

  Flux.dev_print('Loading plugin: '..path)

  if !data.single_file and SERVER then
    if !file.Exists(path..'/plugin.yml', 'LUA') then
      ErrorNoHalt("'"..path.."' is not a plugin: "..path..'/plugin.yml is missing!\n')

      return
    end

    local data_table = Flux.read_yaml(path..'/plugin.yml', 'LUA')

    for key in pairs(data_table) do
      if !plugin_yml_keys[key] then
        Flux.dev_print("Unknown key '"..tostring(key).."' in "..path..'/plugin.yml')
      end
    end

    data_table.folder = path..'/plugin'
    data_table.plugin_main = 'sh_plugin.lua'

    if file.Exists(data_table.folder..'/sh_'..id..'.lua', 'LUA') then
      data_table.plugin_main = 'sh_'..id..'.lua'
    end

    table.safe_merge(data, data_table)

    Flux.shared.plugin_info[path] = data
  else
    table.safe_merge(data, Flux.shared.plugin_info[path] or {})

    if !data.single_file and !data.plugin_main then return end
  end

  if data.environment then
    if isstring(data.environment) and ENV['FLUX_ENV'] != data.environment then
      mark_unloaded(data.id, 'environment')

      return
    elseif istable(data.environment) and !table.HasValue(data.environment, ENV['FLUX_ENV']) then
      mark_unloaded(data.id, 'environment')

      return
    end
  end

  if data.depends != nil and !istable(data.depends) then
    Flux.dev_print("Ignoring the depends of the '"..path.."' plugin, which is not a list: "..tostring(data.depends))
  end

  local depends = table.Copy(istable(data.depends) and data.depends or {})

  if IS_DEVELOPMENT and istable(data.depends_development) then
    for _, dependency in ipairs(data.depends_development) do
      if !table.HasValue(depends, dependency) then
        depends[#depends + 1] = dependency
      end
    end
  end

  data.depends = depends
  include_stack[#include_stack + 1] = Plugin.normalize_id(id)

  local success, result = pcall(load_plugin, id, path, data)

  include_stack[#include_stack] = nil

  if !success then
    error(result, 0)
  end

  return result
end

--- Works out the plugins a project depends on from the keys of its .yml file: the plugins of
-- its `profile`, defined in `config/profiles.yml` and preceded by those of the profiles it
-- extends, then its `depends` and, in development, its `depends_development`, without the
-- plugins named in the `exclude` list. An `exclude`, `depends` or `depends_development` that is
-- not a list is ignored with a development notice, and so is an `exclude` entry that names a
-- plugin nothing lists. Each plugin is listed once, where it is first named. A project
-- without a profile depends on its `depends` alone. The plugins load in the order of the list,
-- each after the plugins of its own `depends`, so an excluded plugin still loads when a plugin
-- that loads depends on it.
-- ```
-- Plugin.resolve_project_depends({ profile = 'roleplay', depends = { 'radios' } }, profiles)
-- -- { '3d_texts', 'chatbox', ..., 'raise_gun', 'radios' }
-- ```
-- @param project_yml [Map the parsed .yml file of the project]
-- @param profiles=nil [Map the parsed profiles, by profile ID]
-- @param development=false [Boolean whether to add the depends_development plugins]
-- @return [List<String> the plugin names, nil when a profile is not defined or extends itself
--   through its chain of `extends`; String the ID of that profile]
function Plugin.resolve_project_depends(project_yml, profiles, development)
  local resolved, seen, excluded = {}, {}, {}

  profiles = profiles or {}

  for _, key in ipairs({ 'exclude', 'depends', 'depends_development' }) do
    local list = project_yml[key]

    if list != nil and !istable(list) then
      Flux.dev_print("Ignoring the project's "..key..', which is not a list: '..tostring(list))
    end
  end

  local exclude = istable(project_yml.exclude) and project_yml.exclude or {}

  for _, name in ipairs(exclude) do
    excluded[name] = true
  end

  local function add(list)
    for _, name in ipairs(istable(list) and list or {}) do
      if excluded[name] then
        excluded[name] = 'listed'
      elseif !seen[name] then
        seen[name] = true
        resolved[#resolved + 1] = name
      end
    end
  end

  local profile_id = project_yml.profile
  local chain, visited = {}, {}

  while profile_id do
    local profile = profiles[profile_id]

    if !istable(profile) or visited[profile_id] then
      return nil, profile_id
    end

    visited[profile_id] = true
    table.insert(chain, 1, profile)
    profile_id = profile.extends
  end

  for _, profile in ipairs(chain) do
    add(profile.plugins)
  end

  add(project_yml.depends)

  if development then
    add(project_yml.depends_development)
  end

  for _, name in ipairs(exclude) do
    if excluded[name] == true then
      Flux.dev_print("The project excludes the '"..tostring(name)
        .."' plugin, which neither its profile nor its depends list")
    end
  end

  return resolved
end

--- Reads the plugin profiles: those of the `profiles.yml` of Flux, with the profiles of a
-- `profiles.yml` or `profiles.local.yml` in the `config` folder of the project over them
-- by ID, a project profile replacing the whole profile of Flux with the same ID.
-- @return [Map profiles by ID, List<String> the files read, Map the file each profile comes from]
local function read_profiles()
  local flux_file = 'gamemodes/'..FLUX_PATH..'config/profiles.yml'
  local project_file = Flux.find_config('profiles.yml')
  local profiles, files, origins = {}, { flux_file }, {}

  if project_file != flux_file then
    files[2] = project_file
  end

  for _, profile_file in ipairs(files) do
    for id, profile in pairs(Flux.read_yaml(profile_file) or {}) do
      profiles[id] = profile
      origins[id] = profile_file
    end
  end

  return profiles, files, origins
end

--- Names the file that makes a project depend on a plugin, for the error when the plugin is
-- missing: the .yml file of the project or the profile that lists the plugin.
-- @param project_yml [Map the parsed .yml file of the project]
-- @param profiles [Map the parsed profiles, by profile ID]
-- @param origins [Map the file each profile comes from, by profile ID]
-- @param name [String plugin name]
-- @param file_path [String path of the .yml file of the project]
-- @return [String]
local function dependency_source(project_yml, profiles, origins, name, file_path)
  local profile_id = project_yml.profile
  local visited = {}

  while isstring(profile_id) and istable(profiles[profile_id]) and !visited[profile_id] do
    local plugins = profiles[profile_id].plugins

    if istable(plugins) and table.HasValue(plugins, name) then
      return "the '"..profile_id.."' profile in "..origins[profile_id]
    end

    visited[profile_id] = true
    profile_id = profiles[profile_id].extends
  end

  return file_path
end

--- Requires the plugins the project depends on, see `Plugin.resolve_project_depends`. On the
-- server they are read from the .yml file of the project and the profiles, and in development
-- the resolved list is printed; the client takes the list the server has shared. A dependency
-- left out for a missing dependency of its own is skipped. A profile that is not defined and a
-- dependency that cannot be found throw an error.
-- @param project_info [Map project info, see Flux.get_project_info]
function Plugin.require_project_depends(project_info)
  local project_path = project_info.folder
  local file_path = 'gamemodes/'..project_path..'/'..project_path..'.yml'
  local deps = {}
  local project_yml, profiles, origins

  if SERVER and file.Exists(file_path, 'GAME') then
    Flux.dev_print('Reading and loading project dependencies from '..file_path)

    local profile_files, missing_profile

    project_yml = Flux.read_yaml(file_path)
    profiles, profile_files, origins = read_profiles()
    deps, missing_profile = Plugin.resolve_project_depends(project_yml, profiles, IS_DEVELOPMENT)

    if !deps then
      local profile_ids = table.GetKeys(profiles)

      table.sort(profile_ids)

      error("Unable to load the project! The plugin profile '"..tostring(missing_profile).."' that "..file_path
        ..' asks for is not defined in '..table.concat(profile_files, ' or ')..', or extends itself!\n'
        ..'Defined profiles: '..table.concat(profile_ids, ', ')..'\n', 0)
    end

    Flux.dev_print('Project plugins: '..table.concat(deps, ', '))

    Flux.shared.project_info.depends = {}

    for _, dependency in ipairs(deps) do
      if !dependency:start_with('sv_') then
        table.insert(Flux.shared.project_info.depends, dependency)
      end
    end
  elseif CLIENT then
    deps = Flux.shared.project_info.depends
  end

  for _, dependency in ipairs(istable(deps) and deps or {}) do
    if !Plugin.require(dependency) and !Plugin.is_unavailable(dependency) then
      local source = project_yml and dependency_source(project_yml, profiles, origins, dependency, file_path)

      error("Unable to load the project! The '"..tostring(dependency).."' plugin"
        ..(source ? ', listed in '..source..',' : '')..' was found neither in '..FLUX_PATH
        ..'plugins/ nor in '..project_path..'/plugins/, nor is it a package!\n', 0)
    end
  end
end

--- Includes the code of the active project: loads its dependencies, sh_project.lua, extra
-- folders and plugins, then registers it. Sets the PROJECT global.
-- A dependency of the project that is left out for a missing dependency of its own does not
-- stop the project from loading. The dependencies come from `Plugin.resolve_project_depends`,
-- and in development the resolved list is printed.
-- A profile that is not defined and a dependency that cannot be found throw an error, which
-- stops the boot. Runs the PreLoadPlugins, PluginsLoaded and ProjectLoaded hooks.
function Plugin.include_project()
  local project_info = Flux.get_project_info()
  local project_path = project_info.folder
  local project_folder = project_path..'/project'

  include_stack = {}

  --- Called at the start of `Plugin.include_project`, before the dependencies of the project,
  -- the project's code and its plugins are included.
  -- Runs on both the server and the client, on boot and again on every code refresh.
  hook.Run('PreLoadPlugins')

  Plugin.require_project_depends(project_info)

  PROJECT = PluginInstance.new(project_info.name, project_info)
  PROJECT._is_project = true

  require_relative(project_folder..'/sh_project')

  Plugin.include_folders(project_folder)
  Plugin.include_plugins(project_path..'/plugins')

  --- Called once the project's `sh_project.lua`, its extra folders and all of its plugins have
  -- been included, right before the project itself is registered.
  -- Runs on both the server and the client. Plugins commonly use it to run registration hooks
  -- of their own, since every plugin is able to answer them by now. On the first load the
  -- project's functions are not in the hook cache yet at this point; the project can use
  -- ProjectLoaded instead.
  hook.Run('PluginsLoaded')

  if project_info.name and project_info.author then
    MsgC(Color(255, 255, 0), project_info.name)
    MsgC(Color(0, 255, 100), ' by '..project_info.author..' has been loaded!\n')
  end

  PROJECT:register()

  --- Called at the end of `Plugin.include_project`, once all plugins have been loaded and the
  -- project has been registered.
  -- Runs on both the server and the client.
  hook.Call('ProjectLoaded', GM)
end

--- Walks what `Plugin.include_project` would load, in the same order and with the same
-- decisions (profiles, the `depends` and `exclude` of the project, the `depends`,
-- `depends_development` and `environment` of every plugin.yml, single-file plugins and the
-- search paths), without running any plugin or project code and without hooks.
-- The callback gets the folder whose extra folders the server would include: that of every
-- plugin that loads (a single-file plugin passes its file), of every package a plugin depends
-- on and of the project, at the point where the server includes them. fpkg's tasks register
-- the migrations of the plugins with it. The plugins count as loaded afterward, so this is
-- meant for a Lua state that has included no plugin, such as that of a task.
-- ```
-- Plugin.walk_project(folder -> Package:add_migrations(folder))
-- ```
-- @realm [server]
-- @param callback [Function called with the folder, relative to the LUA search path and
--   without a trailing slash]
function Plugin.walk_project(callback)
  local project_info = Flux.get_project_info()

  include_stack = {}
  walker = callback

  local success, exception = pcall(function()
    Plugin.require_project_depends(project_info)
    callback(project_info.folder..'/project')
    Plugin.include_plugins(project_info.folder..'/plugins')
  end)

  walker = nil

  if !success then
    error(exception, 0)
  end
end

do
  local tolerance = {
    '',
    '/plugin.yml',
    '.lua',
    '/plugin/sh_plugin.lua'
  }

  --- Makes sure that a plugin (or a package) is loaded, including it if it has not been yet.
  -- Plugins are looked up in the `plugins` folder of the Flux package, the `_flux/plugins`
  -- folder and the `plugins` folder of the project, single-file plugins by their file name with
  -- or without the realm prefix and the extension. On a lite refresh the plugins of the
  -- framework are not included again. A plugin that is being included further up the chain of
  -- dependencies is reported as a cyclic dependency, and a package that fails to load as an
  -- error with its message.
  -- @param name [String plugin or package name]
  -- @return [Boolean true if the dependency is loaded or could be found; false if it could
  --   not, or if it was left out because one of its own dependencies is missing or
  --   unavailable]
  function Plugin.require(name)
    if !isstring(name) then return false end

    local cycle_start = table.KeyFromValue(include_stack, Plugin.normalize_id(name))

    if cycle_start then
      ErrorNoHalt('Cyclic plugin dependency: '..table.concat(include_stack, ' -> ', cycle_start)..' -> '..name..'!\n')

      return false
    end

    if CLIENT and Plugin.is_unavailable(name) then return false end

    if CLIENT and Flux.shared.deps_info[name] then
      if Flux.shared.deps_info[name].server_only then
        return true
      end
    end

    if !Plugin.loaded(name) then
      local search_paths = {
        FLUX_PATH..'plugins/',
        '_flux/plugins/'..Flux.get_version()..'/',
        Flux.get_project_folder()..'/plugins/'
      }

      for _, search_path in ipairs(search_paths) do
        local should_include = !LITE_REFRESH or !is_framework_path(search_path)

        for _, ending in ipairs(tolerance) do
          if file.Exists(search_path..name..ending, 'LUA') then
            if should_include then
              Plugin.include(search_path..name..(ending == '.lua' ? '.lua' : ''))
            end

            return !Plugin.is_unavailable(name)
          end
        end

        for _, prefix in pairs({ 'sv_', 'sh_', 'cl_' }) do
          if file.Exists(search_path..prefix..name..'.lua', 'LUA') then
            if should_include then
              Plugin.include(search_path..prefix..name..'.lua')
            end

            if prefix == 'sv_' then
              Flux.shared.deps_info[name] = {
                server_only = true
              }
            end

            return !Plugin.is_unavailable(name)
          end
        end
      end
    else
      return true
    end

    if Package:included(name) then
      return true
    elseif walker and Package:exists(name) then
      local _spec_path, _name, folder = Package:find(name)

      walker(folder:sub(1, -2))

      return true
    elseif Package:exists(name) then
      local success, err = pcall(Package.include, Package, name)

      if success then
        return true
      end

      ErrorNoHalt("Could not include the '"..name.."' package: "..tostring(err)..'\n')
    end

    return false
  end
end

--- Includes all plugins inside a folder: single-file plugins first, then plugin folders.
-- @param folder [String folder relative to the LUA search path, without a trailing slash]
function Plugin.include_plugins(folder)
  local files, folders = file.Find(folder..'/*', 'LUA')

  for _, file_name in ipairs(files) do
    if File.ext(file_name) == 'lua' then
      Plugin.include(folder..'/'..file_name)
    end
  end

  for _, folder_name in ipairs(folders) do
    Plugin.include(folder..'/'..folder_name)
  end
end

do
  local ent_data = {
    weapons = {
      table = 'SWEP',
      func = weapons.Register,
      default_data = {
        Primary = {},
        Secondary = {},
        Base = 'weapon_base'
      }
    },
    entities = {
      table = 'ENT',
      func = scripted_ents.Register,
      default_data = {
        Type = 'anim',
        Base = 'base_gmodentity',
        Spawnable = true
      }
    },
    effects = {
      table = 'EFFECT',
      func = effects and effects.Register,
      clientside = true
    }
  }

  --- Includes and registers the scripted weapons, entities and effects found in a folder.
  -- Looks for 'weapons', 'entities' and 'effects' subfolders, each containing single .lua
  -- files or folders with shared.lua, init.lua and cl_init.lua.
  -- @param folder [String path of a plugin's 'entities' folder, without a trailing slash]
  function Plugin.include_entities(folder)
    local _, dirs = file.Find(folder..'/*', 'LUA')

    for _, dir_name in ipairs(dirs) do
      if !ent_data[dir_name] then continue end

      local dir = folder..'/'..dir_name
      local data = ent_data[dir_name]
      local files, folders = file.Find(dir..'/*', 'LUA')

      for _, folder_name in ipairs(folders) do
        local path = dir..'/'..folder_name
        local id = (File.name(path) or ''):gsub('%.lua$', ''):to_id()
        local register = false
        local var = data.table

        _G[var] = table.Copy(data.default_data)
        _G[var].ClassName = id

        if file.Exists(path..'/shared.lua', 'LUA') then
          require_relative(path..'/shared')

          register = true
        end

        if file.Exists(path..'/init.lua', 'LUA') then
          require_relative(path..'/init')

          register = true
        end

        if file.Exists(path..'/cl_init.lua', 'LUA') then
          require_relative(path..'/cl_init')

          register = true
        end

        if register then
          if data.clientside and !CLIENT then _G[var] = nil continue end

          data.func(_G[var], id)
        end

        _G[var] = nil
      end

      for _, file_name in ipairs(files) do
        local path = dir..'/'..file_name
        local id = (File.name(path) or ''):gsub('%.lua$', ''):to_id()
        local var = data.table

        _G[var] = table.Copy(data.default_data)
        _G[var].ClassName = id

        require_relative(path)

        if data.clientside and !CLIENT then _G[var] = nil continue end

        data.func(_G[var], id)

        _G[var] = nil
      end
    end
  end
end

--- Adds a folder to the list of extra folders that are included for every plugin. A folder
-- that is in the list already is not added again, so it is never included twice.
-- @param extra [String folder name relative to the plugin's folder, e.g. 'items']
function Plugin.add_extra(extra)
  if !isstring(extra) or table.HasValue(extras, extra) then return end

  extras[#extras + 1] = extra
end

--- Includes all extra folders (lib, classes, config, entities, themes and so on) of a
-- plugin or project. A plugin can take over a folder by returning a non-nil value from the
-- PluginIncludeFolder hook.
-- @param folder [String plugin or project folder, without a trailing slash]
function Plugin.include_folders(folder)
  for _, extra in ipairs(extras) do
    --- Called for every extra folder of a plugin or of the project before Flux includes it: the
    -- default ones such as 'lib' or 'config' and those added with `Plugin.add_extra`.
    -- Lets a plugin load the folders it has added in its own way, as the items, characters
    -- and factions plugins do. Runs on both the server and the client, whether the folder exists or not.
    -- @param extra [String name of the extra folder, relative to the plugin's folder]
    -- @param folder [String folder of the plugin or project, without a trailing slash]
    -- @return [Boolean Return any value other than nil to take the folder over, so that Flux
    --   does not include it itself]
    if Plugin.call('PluginIncludeFolder', extra, folder) == nil then
      if extra == 'entities' then
        Plugin.include_entities(folder..'/'..extra)
      elseif extra == 'themes' then
        Pipeline.include_folder('theme', folder..'/themes/')
      elseif extra == 'tools' then
        Pipeline.include_folder('tool', folder..'/tools/')
      elseif extra == 'commands' then
        Pipeline.include_folder('commands', folder..'/commands/')
      elseif extra == 'config' then
        Config.include_folder(folder..'/config')
      elseif SERVER then
        if extra == 'languages' then
          Pipeline.include_folder('language', folder..'/languages/')
        elseif extra == 'migrations' then
          Package:add_migrations(folder)
        elseif extra == 'views/lumen' then
          Pipeline.include_folder('lumen', folder..'/'..extra)
        else
          require_relative_folder(folder..'/'..extra)
        end
      else
        require_relative_folder(folder..'/'..extra)
      end
    end
  end
end

do
  local old_hook_call = Plugin.old_hook_call or hook.Call
  Plugin.old_hook_call = old_hook_call

  if Flux.development then
    --- Overrides hook.Call so that plugin and project hooks from the hook cache are called
    -- before the regular hooks. Development variant: handlers are run with pcall, failures
    -- are printed and reported through the HookErrored hook.
    -- @param name [String hook name]
    -- @param gm [Map gamemode table, or nil to skip gamemode hooks]
    -- @param ... [Vararg arguments to pass to the handlers]
    -- @return [Any values returned by the first handler that returned non-nil (cached plugin
    --   hooks pass on six values at most)]
    function hook.Call(name, gm, ...)
      local handlers = hooks_cache[name]

      if handlers then
        for _, entry in ipairs(handlers) do
          local success, a, b, c, d, e, f = pcall(entry[1], entry[2], ...)

          if !success then
            ErrorNoHalt('[Flux - '..(entry.id or entry[2]:get_name())..'] The '..name..' hook has failed to run!\n')
            error_with_traceback(tostring(a))

            if name != 'HookErrored' then
              --- Called when a handler from the hook cache (a plugin's, the project's or one
              -- added with `Plugin.add_hooks`) throws an error.
              -- Only runs outside of the production environment, where these handlers are
              -- called through pcall. An error inside of an HookErrored handler does not run
              -- the hook again.
              -- @param name [String name of the hook whose handler has failed]
              -- @param entry [Map hook cache entry: the handler at index 1, the table it
              --   belongs to at index 2 and the ID given to `Plugin.add_hooks` in the `id`
              --   field]
              hook.Call('HookErrored', gm, name, entry)
            end
          elseif a != nil then
            return a, b, c, d, e, f
          end
        end
      end

      return old_hook_call(name, gm, ...)
    end
  else
    --- Overrides hook.Call so that plugin and project hooks from the hook cache are called
    -- before the regular hooks. Production variant: handlers are called without pcall.
    -- @param name [String hook name]
    -- @param gm [Map gamemode table, or nil to skip gamemode hooks]
    -- @param ... [Vararg arguments to pass to the handlers]
    -- @return [Any values returned by the first handler that returned non-nil (cached plugin
    --   hooks pass on six values at most)]
    function hook.Call(name, gm, ...)
      local handlers = hooks_cache[name]

      if handlers then
        for _, entry in ipairs(handlers) do
          local a, b, c, d, e, f = entry[1](entry[2], ...)

          if a != nil then
            return a, b, c, d, e, f
          end
        end
      end

      return old_hook_call(name, gm, ...)
    end
  end

  --- Calls a hook and returns what its handlers returned.
  -- This function DOES NOT call GM: (gamemode) hooks!
  -- It only calls plugin, project and hook.Add'ed hooks!
  -- @param name [String hook name]
  -- @param ... [Vararg arguments to pass to the handlers]
  -- @return [Any values returned by the first handler that returned non-nil]
  function Plugin.call(name, ...)
    return hook.Call(name, nil, ...)
  end
end
