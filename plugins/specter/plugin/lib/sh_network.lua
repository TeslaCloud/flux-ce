--- The rules both sides of Specter's network message apply to the ids and the layer values it
-- carries: the server refuses to send what breaks them (see `lib/sv_specter.lua`) and the client
-- drops a message with it (see `nethooks/cl_specter.lua`).

if !Specter then
  PLUGIN:set_global('Specter')
end

const max_id_length = 64
const max_values = 64
const is_finite = math.is_finite

--- Checks whether an id can travel in Specter's network message: a layer, look or parameter id
-- that is a non-empty string of 64 characters at most.
-- @param id [Any]
-- @return [Boolean]
function Specter:is_network_id(id)
  return isstring(id) and id != '' and #id <= max_id_length
end

--- Checks whether a Map of layer values can travel in Specter's network message: a table of at
-- most 64 entries whose keys are ids that `Specter:is_network_id` accepts and whose values are
-- finite numbers or tables with finite r, g and b (colors).
-- @param layer_values [Any]
-- @return [Boolean]
function Specter:is_network_values(layer_values)
  if !istable(layer_values) then
    return false
  end

  local count = 0

  for key, value in pairs(layer_values) do
    count += 1

    if count > max_values or !self:is_network_id(key) then
      return false
    end

    if !is_finite(value) and !(istable(value) and is_finite(value.r) and is_finite(value.g) and is_finite(value.b)) then
      return false
    end
  end

  return true
end
