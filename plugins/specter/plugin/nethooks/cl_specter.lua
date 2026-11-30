--- Client-side receiver of Specter: the layers and looks the server gives the local player. What
-- arrives is checked before it goes to `Specter:set_layer`, `Specter:remove_layer` or
-- `Specter:set_look`: ids are non-empty strings of 64 characters at most
-- (`Specter:is_network_id`; 'look' is not a layer id here), values are a table of at most 64
-- entries with such ids as keys and finite numbers or colors with finite channels
-- (`Specter:is_network_values`) or the id of a registered look, the weight is clamped to 0 to 1,
-- the priority to -1000 to 1000 and the fade to an hour. A message that breaks any of these is
-- dropped; unknown parameter ids are ignored and numbers clamped by `Specter:set_layer` itself.
--
-- At most 64 layers created through this receiver exist at a time. A message that would create a
-- layer beyond that is dropped; layers that exist can still be changed and removed, and a layer
-- that has faded out after its removal frees its place.

if !Specter then
  PLUGIN:set_global('Specter')
end

const max_layers = 64
const max_fade = 3600
const max_priority = 1000

local received = Specter.received_layers or {}
local layer_options = {}

Specter.received_layers = received

--- Reads an optional number.
-- @param value [Any what arrived]
-- @param low [Number]
-- @param high [Number]
-- @return [Boolean false if it is neither nil nor a finite number, Number/Nil the number clamped]
local function read_number(value, low, high)
  if value == nil then
    return true, nil
  end

  if !math.is_finite(value) then
    return false
  end

  return true, math.Clamp(value, low, high)
end

--- Checks the values of a layer: the id of a registered look, or what
-- `Specter:is_network_values` accepts.
-- @param layer_values [Any what arrived]
-- @return [Boolean]
local function is_values(layer_values)
  if isstring(layer_values) then
    return Specter.looks[layer_values] != nil
  end

  return Specter:is_network_values(layer_values)
end

--- Checks whether a layer may be set through the receiver: it exists already, or fewer than
-- `max_layers` layers created through the receiver exist. Forgets the layers it created that
-- are gone.
-- @param id [String layer id]
-- @return [Boolean]
local function has_room(id)
  local layers = Specter.layers

  if layers[id] then
    return true
  end

  local count = 0

  for layer_id in pairs(received) do
    if layers[layer_id] then
      count += 1
    else
      received[layer_id] = nil
    end
  end

  return count < max_layers
end

--- Applies a layer that arrived, if every argument is valid and there is room for it.
-- @param id [String layer id]
-- @param layer_values [Any]
-- @param weight [Any]
-- @param priority [Any]
-- @param fade [Any]
local function receive_layer(id, layer_values, weight, priority, fade)
  if id == 'look' or !is_values(layer_values) then return end

  local weight_ok, weight_value = read_number(weight, 0, 1)
  local priority_ok, priority_value = read_number(priority, -max_priority, max_priority)
  local fade_ok, fade_value = read_number(fade, 0, max_fade)

  if !weight_ok or !priority_ok or !fade_ok or !has_room(id) then return end

  local created = Specter.layers[id] == nil

  layer_options.weight = weight_value
  layer_options.priority = priority_value
  layer_options.fade = fade_value

  if Specter:set_layer(id, layer_values, layer_options) and created then
    received[id] = true
  end
end

Cable.receive('fl_specter', function(action, id, argument, weight, priority, layer_fade)
  if !Specter:is_network_id(id) then return end

  if action == 'layer' then
    receive_layer(id, argument, weight, priority, layer_fade)

    return
  end

  local fade_ok, fade = read_number(argument, 0, max_fade)

  if !fade_ok then return end

  if action == 'remove' then
    if id != 'look' then
      Specter:remove_layer(id, fade)
    end
  elseif action == 'look' and Specter.looks[id] then
    Specter:set_look(id, fade)
  end
end)
