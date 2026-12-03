--- The two kinds of files of Specter: effects, one file each in an `effects` folder, and looks,
-- one file each in a `looks` folder, in the `plugin` folder of any plugin loaded after Specter
-- and in the `project` folder of the project. Specter includes the folders of every such plugin and
-- of the project itself (see `Specter:PluginIncludeFolder`), so a file dropped into one is all it
-- takes; the name of the file without its realm prefix is the id. See the module overview for
-- what the files contain.
--
-- * `effects/cl_<id>.lua` runs on the client with the global `EFFECT`, an empty table, and is
--   registered with `Specter:register_effect`. The server only sends it to the clients.
-- * `looks/sh_<id>.lua` runs on both realms with the global `LOOK`, an empty table, and is
--   registered with `Specter:register_look`.
--
-- A file is registered only on the realms it runs on, which its prefix decides: the server
-- registers no look of a `cl_` file, so that it refuses to send it, and a client registers neither
-- an effect nor a look of an `sv_` file.
--
-- A file that calls `Pipeline.abort()` registers nothing. If including a file raises an error,
-- the error is reported and nothing of the file is registered; the game's `include` reports an
-- error inside the file itself and returns, so that what the file declared before the error is
-- registered and checked like any definition.

if !Specter then
  PLUGIN:set_global('Specter')
end

--- Includes a file of an `effects` or a `looks` folder and tells whether what it declared is to be
-- registered.
-- @param file_name [String path of the file]
-- @return [Boolean false if including it raised an error or the file aborted the pipeline]
local function run_file(file_name)
  local ran, message = pcall(require_relative, file_name)

  if !ran then
    ErrorNoHalt(tostring(message)..'\n')

    return false
  end

  return !Pipeline.is_aborted()
end

--- Tells whether a file runs on this realm, as its prefix decides.
-- @param file_name [String path of the file]
-- @return [Boolean]
local function runs_here(file_name)
  local prefix = file_name:match('[^/]*$'):sub(1, 3)

  return SERVER ? prefix != 'cl_' : prefix != 'sv_'
end

Pipeline.register('specter_effect', function(id, file_name, _pipe)
  if SERVER or !runs_here(file_name) then
    require_relative(file_name)

    return
  end

  EFFECT = {}

  if run_file(file_name) then
    Specter:register_effect(id, EFFECT)
  end

  EFFECT = nil
end)

Pipeline.register('specter_look', function(id, file_name, _pipe)
  if !runs_here(file_name) then
    require_relative(file_name)

    return
  end

  LOOK = {}

  if run_file(file_name) then
    Specter:register_look(id, LOOK)
  end

  LOOK = nil
end)

--- Includes every file of a folder as an effect of Specter.
-- @param directory [String folder relative to the LUA search path]
function Specter:include_effects(directory)
  Pipeline.include_folder('specter_effect', directory)
end

--- Includes every file of a folder as a look of Specter.
-- @param directory [String folder relative to the LUA search path]
function Specter:include_looks(directory)
  Pipeline.include_folder('specter_look', directory)
end
