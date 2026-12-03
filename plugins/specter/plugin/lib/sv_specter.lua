--- The server side of Specter: gives layers and looks to players. Every function sends one
-- message to the players it names, whose clients apply it through the same checked functions as
-- their own code, after checking what arrived (see `nethooks/cl_specter.lua`). Layers and looks
-- sent this way are not sent again to players who join later; the look of everyone is the
-- 'specter_look' config.
--
-- A client keeps at most 64 layers that the server has given it at a time: a layer with a new id
-- beyond that is dropped, while layers it has can still be changed and removed, and a layer that
-- has faded out after its removal frees its place. An id that a client would drop (not a
-- non-empty string of 64 characters at most, see `Specter:is_network_id`, or 'look' as a layer
-- id), layer values that a client would drop (more than 64 entries, a key that is not such an
-- id, a value that is not a finite number or a color, see `Specter:is_network_values`), a weight,
-- priority or fade that is neither nil nor a finite number, which a client would drop too, and
-- the id of a look that is not registered (the server registers the same look files as the
-- clients, see `lib/sh_looks.lua`) are mistakes of the caller: they are refused here with an error
-- that shows where the call was made, and nothing is sent. Finite numbers outside of their range
-- are sent as they are and clamped by the client.
--
-- A 'specter_look' config that names a look that is not registered is reported on the server
-- console once every plugin and the project have loaded, and again whenever it is set to such a
-- look; clients keep it and apply the look if and when one of that id is registered on their side.

if !Specter then
  PLUGIN:set_global('Specter')
end

const look_layer = 'look'
const option_keys = { 'weight', 'priority', 'fade' }
const is_finite = math.is_finite

local looks = Specter.looks or {}

Specter.looks = looks
Specter.looks_loaded = false

--- Refuses a call with an error and the stack that shows where it was made.
-- @param reason [String]
-- @return [Boolean false]
local function refuse(reason)
  ErrorNoHaltWithStack('Specter: '..reason..'\n')

  return false
end

--- Checks the id of a layer that is sent to clients.
-- @param id [Any]
-- @return [Boolean]
local function is_layer_id(id)
  return Specter:is_network_id(id) and id != look_layer
end

--- Checks a weight, a priority or a fade that is sent to clients: nil or a finite number.
-- @param value [Any]
-- @return [Boolean]
local function is_option(value)
  return value == nil or is_finite(value)
end

--- Gives players a layer, or changes the one they have, as `Specter:set_layer` does on a client.
-- ```
-- Specter:set_layer_for(target, 'flashbang', { brightness = 0.6, saturation = 0.2 }, { fade = 0.1 })
-- Specter:set_layer_for(nil, 'weather', 'storm', { fade = 300, priority = 10 })
-- ```
-- @param targets [Player/List<Player>/Nil the players; everyone if nil]
-- @param id [String layer id, 64 characters at most; not 'look']
-- @param layer_values [Map parameter ids to numbers or colors (64 at most), or String id of a
--   registered look]
-- @param options=nil [Map weight (Number 0 to 1), priority (Number -1000 to 1000) and fade (Number
--   seconds, an hour at most)]
-- @return [Boolean whether the message was sent]
function Specter:set_layer_for(targets, id, layer_values, options)
  if !is_layer_id(id) then
    return refuse("Not sending the layer '"..tostring(id).."': it is not a valid layer id!")
  end

  if isstring(layer_values) then
    if !self:is_network_id(layer_values) or !looks[layer_values] then
      return refuse("Not sending the layer '"..id.."': '"..layer_values.."' is not the id of a registered look!")
    end
  elseif !self:is_network_values(layer_values) then
    return refuse("Not sending the layer '"..id.."': its values are not a look id or a table of at most 64 "
      ..'parameter ids to numbers or colors!')
  end

  local weight, priority, fade

  if istable(options) then
    for _, key in ipairs(option_keys) do
      if !is_option(options[key]) then
        return refuse("Not sending the layer '"..id.."': its "..key..' is not a finite number!')
      end
    end

    weight, priority, fade = options.weight, options.priority, options.fade
  end

  Cable.send(targets, 'fl_specter', 'layer', id, layer_values, weight, priority, fade)

  return true
end

--- Fades a layer of players out, as `Specter:remove_layer` does on a client.
-- @param targets [Player/List<Player>/Nil the players; everyone if nil]
-- @param id [String layer id, 64 characters at most; not 'look']
-- @param fade=0 [Number seconds, an hour at most]
-- @return [Boolean whether the message was sent]
function Specter:remove_layer_for(targets, id, fade)
  if !is_layer_id(id) then
    return refuse("Not removing the layer '"..tostring(id).."': it is not a valid layer id!")
  end

  if !is_option(fade) then
    return refuse("Not removing the layer '"..id.."': its fade is not a finite number!")
  end

  Cable.send(targets, 'fl_specter', 'remove', id, fade)

  return true
end

--- Changes the look of players until the 'specter_look' config changes, as `Specter:set_look`
-- does on a client. A look their client has not registered is ignored.
-- ```
-- Specter:set_look_for(nil, 'muted', 10)
-- ```
-- @param targets [Player/List<Player>/Nil the players; everyone if nil]
-- @param id [String id of a registered look, 64 characters at most]
-- @param fade=0 [Number seconds, an hour at most]
-- @return [Boolean whether the message was sent]
function Specter:set_look_for(targets, id, fade)
  if !self:is_network_id(id) then
    return refuse("Not sending the look '"..tostring(id).."': it is not a valid look id!")
  end

  if !looks[id] then
    return refuse("Not sending the look '"..id.."': it is not registered!")
  end

  if !is_option(fade) then
    return refuse("Not sending the look '"..id.."': its fade is not a finite number!")
  end

  Cable.send(targets, 'fl_specter', 'look', id, fade)

  return true
end

--- Reports on the server console that the 'specter_look' config names a look that is not
-- registered, if it does. Called once every plugin and the project have loaded, and when the
-- config is set afterward.
function Specter:check_look_config()
  local id = Config.get('specter_look', 'none')

  if !isstring(id) or looks[id] then return end

  ErrorNoHalt("Specter: the 'specter_look' config names the look '"..id.."', which is not registered! Clients "
    ..'apply it if a look of that id is registered on their side.\n')
end
