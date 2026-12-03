--- Stores tables under string keys, for data that has no table of its own in the database. On the
-- server the tables are rows of the `data_entries` table of the database (the `DataEntry`
-- model), on the client JSON files in the `flux` folder inside the `data` folder of the game.
-- `Data.save`, `Data.load` and `Data.delete` take a key that is shared by every map; the `_map`
-- variants keep the data apart for every map, and the `_plugin` variants build on those for the
-- data of plugins, which is usually loaded in a `LoadData` handler and saved in a `SaveData`
-- handler:
-- ```
-- function PLUGIN:LoadData()
--   self.settings = Data.load_plugin('my_plugin', {})
-- end
--
-- function PLUGIN:SaveData()
--   Data.save_plugin('my_plugin', self.settings)
-- end
-- ```
-- The server loads the entries of every map and of the current map once, when the database has
-- started up (`Data.load_entries`), and keeps them in memory: `Data.load` reads that copy and
-- `Data.save` and `Data.delete` change it and write the one row that changed at once. Entries
-- without a map are shared by every server of the database and are read when a server starts,
-- so a value that another server saves afterward is seen at the next start.

mod 'Data'

local isstring = isstring
local istable = istable

if SERVER then
  --- Copies of the tables loaded from the database and saved since, by map and key, the entries of
  -- every map under ''.
  -- @return [Map map name to a Map of key to table]
  Data.entries = Data.entries or {}

  --- The keys of the entries whose last write to the database has failed, by map, which
  -- `Data.save_all` writes again.
  -- @return [Map map name to a Map of key to true]
  Data.failed_keys = Data.failed_keys or {}

  --- Returns the entries of a map held in memory. Serverside only.
  -- @param map [String map name, '' for the entries of every map]
  -- @return [Map key to table]
  function Data.get_entries(map)
    local entries = Data.entries[map]

    if !entries then
      entries = {}
      Data.entries[map] = entries
    end

    return entries
  end

  --- Writes the row of an entry as the memory holds it, with an upsert on its map and key, or
  -- deletes the row when the memory has no table for it. A write that fails is done again by
  -- `Data.save_all`. Serverside only.
  -- @param map [String map name, '' for the entries of every map]
  -- @param key [String]
  function Data.write_entry(map, key)
    local failed_keys = Data.failed_keys[map]

    if !failed_keys then
      failed_keys = {}
      Data.failed_keys[map] = failed_keys
    end

    local function written()
      failed_keys[key] = nil
    end

    local function failed()
      failed_keys[key] = true
    end

    local value = Data.get_entries(map)[key]

    if value == nil then
      DataEntry:where({ map = map, data_key = key }):delete_all(written, failed)

      return
    end

    DataEntry:upsert({ map = map, data_key = key, value = value },
      { unique_by = { 'map', 'data_key' }, returning = false }, written, failed)
  end

  --- Saves a table under a key of a map, in memory and in its row of the database, which is
  -- written at once. Does nothing unless the key is a string and the value a table. Serverside
  -- only.
  -- @param map [String map name, '' for the entries of every map]
  -- @param key [String]
  -- @param value [Map data to save, copied]
  function Data.save_entry(map, key, value)
    if !isstring(key) or !istable(value) then return end

    Data.get_entries(map)[key] = table.Copy(value)

    Data.write_entry(map, key)
  end

  --- Loads a table saved under a key of a map. Prints an error in development mode if nothing is
  -- saved under the key and no default is specified. Serverside only.
  -- @param map [String map name, '' for the entries of every map]
  -- @param key [String]
  -- @param default=nil [Any returned if nothing is saved under the key]
  -- @return [Map a copy of the saved data, or the default]
  function Data.load_entry(map, key, default)
    if !isstring(key) then return end

    local value = Data.get_entries(map)[key]

    if value != nil then
      return istable(value) ? table.Copy(value) : value
    elseif default != nil then
      return default
    elseif Flux.development then
      error_with_traceback("Attempt to load a data key that doesn't exist! ("..key..')')
    end
  end

  --- Deletes the table saved under a key of a map, in memory and in its row of the database.
  -- Serverside only.
  -- @param map [String map name, '' for the entries of every map]
  -- @param key [String]
  function Data.delete_entry(map, key)
    if !isstring(key) then return end

    Data.get_entries(map)[key] = nil

    Data.write_entry(map, key)
  end

  --- Loads the entries of every map and of the current map from the database. Flow calls it in
  -- its `ActiveRecordReady` handler, while the adapter is in sync mode. Serverside only.
  -- @param on_error=nil [Function called with the error text if the entries could not be read;
  --   they stay unloaded then]
  function Data.load_entries(on_error)
    local map = game.GetMap()

    DataEntry:where({ map = { '', map } }):get(function(records)
      local entries = { [''] = {}, [map] = {} }

      for _, record in ipairs(records) do
        entries[record.map][record.data_key] = record.value
      end

      Data.entries = entries
    end):on_error(on_error):load()
  end

  --- Writes again the entries whose last write has failed. Called by `Flux.save_data`.
  -- Serverside only.
  function Data.save_all()
    for map, failed_keys in pairs(Data.failed_keys) do
      for _, key in ipairs(table.GetKeys(failed_keys)) do
        Data.write_entry(map, key)
      end
    end
  end

  --- Saves a table under a key shared by every map, in memory and in its row of the database,
  -- which is written at once. Does nothing unless the value is a table.
  -- @param key [String]
  -- @param value [Map data to save, copied]
  function Data.save(key, value)
    Data.save_entry('', key, value)
  end

  --- Loads a table saved with Data.save. Prints an error in development mode if nothing is saved
  -- under the key and no default is specified.
  -- @param key [String]
  -- @param default=nil [Any returned if nothing is saved under the key]
  -- @return [Map a copy of the saved data, or the default]
  function Data.load(key, default)
    return Data.load_entry('', key, default)
  end

  --- Deletes the table saved under a key with Data.save, if there is one.
  -- @param key [String]
  function Data.delete(key)
    Data.delete_entry('', key)
  end

  --- Saves a table under a key of the current map.
  -- @param key [String]
  -- @param value [Map data to save, copied]
  -- @see [Data.save]
  function Data.save_map(key, value)
    Data.save_entry(game.GetMap(), key, value)
  end

  --- Loads a table saved under a key of the current map.
  -- @param key [String]
  -- @param default=nil [Any returned if nothing is saved under the key]
  -- @return [Map a copy of the saved data, or the default]
  -- @see [Data.load]
  function Data.load_map(key, default)
    return Data.load_entry(game.GetMap(), key, default)
  end

  --- Deletes the table saved under a key of the current map, if there is one.
  -- @param key [String]
  function Data.delete_map(key)
    Data.delete_entry(game.GetMap(), key)
  end
else
  local function with_extension(key)
    if !File.ext(key) then
      return key..'.dat'
    end

    return key
  end

  local function map_key(key)
    return 'projects/'..Flux.project..'/'..game.GetMap()..'/'..key
  end

  --- Saves a table to the 'flux' folder inside the client's 'data' folder as JSON. The '.dat'
  -- extension is added if the key does not have one. Does nothing unless the value is a table.
  -- @param key [String name of the file, can include folders]
  -- @param value [Map data to save]
  function Data.save(key, value)
    if !isstring(key) or !istable(value) then return end

    file.Write('flux/'..with_extension(key), util.TableToJSON(value))
  end

  --- Loads a table saved with Data.save from the 'flux' data folder. Prints an error
  -- in development mode if the file does not exist and no default is specified.
  -- @param key [String name of the file, '.dat' is added if it has no extension]
  -- @param default=nil [Any returned if the file does not exist or does not hold valid JSON]
  -- @return [Map the loaded data, or the default]
  function Data.load(key, default)
    if !isstring(key) then return end

    key = with_extension(key)

    local path = 'flux/'..key

    if file.Exists(path, 'DATA') then
      return util.JSONToTable(file.Read(path, 'DATA') or '') ?? default
    elseif default != nil then
      return default
    elseif Flux.development then
      error_with_traceback("Attempt to load a data key that doesn't exist! ("..key..')')
    end
  end

  --- Lists the files inside a folder of the 'flux' data folder. Clientside only.
  -- @param folder [String]
  -- @return [List<String> file names, nil if the folder is not a string]
  function Data.get_files(folder)
    if !isstring(folder) then return end

    return (file.Find('flux/'..folder..'/*', 'DATA'))
  end

  --- Deletes a file saved with Data.save from the 'flux' data folder, if it exists.
  -- @param key [String name of the file, '.dat' is added if it has no extension]
  function Data.delete(key)
    if !isstring(key) then return end

    local path = 'flux/'..with_extension(key)

    if file.Exists(path, 'DATA') then
      file.Delete(path)
    end
  end

  --- Saves a table to the data folder of the current project and map. Clientside variant.
  -- @param key [String]
  -- @param value [Map data to save]
  -- @see [Data.save]
  function Data.save_map(key, value)
    Data.save(map_key(key), value)
  end

  --- Loads a table from the data folder of the current project and map. Clientside variant.
  -- @param key [String]
  -- @param default=nil [Any returned if the file does not exist]
  -- @return [Map the loaded data, or the default]
  -- @see [Data.load]
  function Data.load_map(key, default)
    return Data.load(map_key(key), default)
  end

  --- Deletes a file from the data folder of the current project and map. Clientside variant.
  -- @param key [String]
  function Data.delete_map(key)
    Data.delete(map_key(key))
  end
end

--- Saves plugin data. It is stored separately for every map.
-- @param key [String]
-- @param value [Map data to save]
-- @see [Data.save_map]
function Data.save_plugin(key, value)
  Data.save_map('plugins/'..key, value)
end

--- Loads plugin data saved with Data.save_plugin for the current map.
-- ```
-- local loaded = Data.load_plugin('my_plugin', {})
-- ```
-- @param key [String]
-- @param default=nil [Any returned if nothing has been saved yet]
-- @return [Map the loaded data, or the default]
-- @see [Data.load_map]
function Data.load_plugin(key, default)
  return Data.load_map('plugins/'..key, default)
end

--- Deletes plugin data saved with Data.save_plugin for the current map.
-- @param key [String]
function Data.delete_plugin(key)
  Data.delete_map('plugins/'..key)
end
