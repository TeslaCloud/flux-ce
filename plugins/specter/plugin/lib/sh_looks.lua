--- The registry of the looks of Specter, on both realms. A look is a named set of layer values,
-- normally a file of a `looks` folder (see `lib/sh_folders.lua`); `Specter.looks` maps the id of
-- every registered look to its values, and the server knows the same looks as the clients, so
-- that it refuses to send a look id that no file registers (`lib/sv_specter.lua`). What a client
-- does with the looks is in `lib/cl_looks.lua`.

if !Specter then
  PLUGIN:set_global('Specter')
end

local looks = Specter.looks or {}

--- The registered looks: look ids to Maps of parameter ids to numbers or colors.
Specter.looks = looks

--- Registers a look, or replaces a registered one. This is what the files of the `looks` folders
-- are registered with; code that has to register a look at runtime calls it on both realms, or
-- on the client alone for a look the server never names. The table is kept as it is: its fields
-- are the values of the look and nothing else. On the client the active look is applied again at
-- once, and values for parameters that are not registered are kept with the look and take effect
-- once the parameter is registered.
-- ```
-- Specter:register_look('overcast', {
--   saturation = 0.7,
--   contrast = 1.1,
--   add_color = Color(0, 1, 4)
-- })
-- ```
-- @param id [String look id]
-- @param look_values [Map parameter ids to numbers or colors, as for `Specter:set_layer`]
-- @return [Boolean whether it was registered]
function Specter:register_look(id, look_values)
  if !isstring(id) or id == '' or !istable(look_values) then
    return false
  end

  looks[id] = look_values

  if CLIENT and self.look_id == id then
    self:apply_look(0)
  end

  return true
end

--- Returns the ids of the registered looks: 'none' first if it is registered, then the others
-- in alphabetical order. The config editor offers them for the 'specter_look' config.
-- @return [List<String>]
function Specter:get_look_ids()
  local ids = {}

  for id in pairs(looks) do
    if id != 'none' then
      ids[#ids + 1] = id
    end
  end

  table.sort(ids)

  if looks.none then
    table.insert(ids, 1, 'none')
  end

  return ids
end
