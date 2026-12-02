--- The copies of the static entities and of their constraints, as they are written to the
-- database, and the fingerprints that tell whether a copy has changed since it was written.
-- A copy is the duplicator copy of the entity (`duplicator.CopyEntTable`), which holds the whole
-- Lua table of the entity, without its class, model, position and angles, which have columns of
-- their own, and without what cannot be stored as JSON: functions, entities, other userdata and
-- tables that contain themselves. A fingerprint is a hash of an encoding with sorted keys and
-- numbers rounded to a thousandth, so that two equal copies always have the same one.

if !StaticEnts then
  PLUGIN:set_global('StaticEnts')
end

local pairs = pairs
local type = type
local format = string.format
local concat = table.concat
local sort = table.sort
local huge = math.huge

local whitelisted_ents = StaticEnts.whitelisted_ents or {
  gmod_light                = true,
  gmod_lamp                 = true,
  prop_physics              = true,
  prop_physics_multiplayer  = true,
  prop_ragdoll              = true
}
StaticEnts.whitelisted_ents = whitelisted_ents

const skipped_fields = {
  Pos = true, Angle = true, Class = true, Model = true, Constraints = true,
  static_id = true, removed_static_id = true
}

--- Allows entities of a class to be made static and to be loaded from the database.
-- Serverside only.
-- @param ent_class [String entity class]
function StaticEnts:whitelist_ent(ent_class)
  whitelisted_ents[ent_class] = true
end

--- Checks whether entities of a class can be static.
-- @param ent_class [String entity class]
-- @return [Boolean]
function StaticEnts:is_whitelisted(ent_class)
  return whitelisted_ents[ent_class] == true
end

--- Returns a copy of a value that can be stored as JSON: numbers that are finite, strings,
-- booleans, vectors, angles, and tables of them with string and number keys. Anything else is
-- left out, and so is a table inside of itself.
-- @param value [Any]
-- @param visiting [Map the tables on the way to the value]
-- @return [Any the copy, nil if nothing of the value can be stored]
local function storable(value, visiting)
  local kind = type(value)

  if kind == 'number' then
    return (value == value and value != huge and value != -huge) ? value : nil
  elseif kind == 'string' or kind == 'boolean' then
    return value
  elseif kind == 'Vector' then
    return Vector(value)
  elseif kind == 'Angle' then
    return Angle(value)
  elseif kind != 'table' or visiting[value] then
    return
  end

  visiting[value] = true

  local result = {}

  for key, field in pairs(value) do
    local key_kind = type(key)

    if key_kind == 'string' or key_kind == 'number' then
      result[key] = storable(field, visiting)
    end
  end

  visiting[value] = nil

  return result
end

--- Returns a copy of a table that can be stored as JSON, see the file's description.
-- @param tab [Map]
-- @return [Map]
function StaticEnts:storable(tab)
  return storable(tab, {}) or {}
end

local function compare_keys(a, b)
  local kind_a, kind_b = type(a), type(b)

  if kind_a != kind_b then
    return kind_a < kind_b
  end

  return a < b
end

--- Appends the encoding of a storable value to a buffer.
-- @param value [Any a value returned by `storable`]
-- @param buffer [List<String>]
local function encode(value, buffer)
  local kind = type(value)

  if kind == 'number' then
    buffer[#buffer + 1] = format('%.3f', value)
  elseif kind == 'string' then
    buffer[#buffer + 1] = format('%q', value)
  elseif kind == 'boolean' then
    buffer[#buffer + 1] = value ? 'true' : 'false'
  elseif kind == 'Vector' then
    buffer[#buffer + 1] = format('V(%.3f,%.3f,%.3f)', value.x, value.y, value.z)
  elseif kind == 'Angle' then
    buffer[#buffer + 1] = format('A(%.3f,%.3f,%.3f)', value.p, value.y, value.r)
  elseif kind == 'table' then
    local keys = {}

    for key in pairs(value) do
      keys[#keys + 1] = key
    end

    sort(keys, compare_keys)

    buffer[#buffer + 1] = '{'

    for _, key in ipairs(keys) do
      encode(key, buffer)
      buffer[#buffer + 1] = '='
      encode(value[key], buffer)
      buffer[#buffer + 1] = ','
    end

    buffer[#buffer + 1] = '}'
  end
end

--- Returns the fingerprint of a storable value: the SHA-256 hash of its encoding with sorted keys
-- and numbers rounded to a thousandth. Equal values have equal fingerprints whatever order
-- `pairs` gives their keys in.
-- @param value [Any a value returned by `StaticEnts:storable`]
-- @return [String 64 hexadecimal digits]
function StaticEnts:fingerprint(value)
  local buffer = {}

  encode(value, buffer)

  return util.SHA256(concat(buffer))
end

--- Copies a static entity the way its row stores it: the class, the model, the position, the
-- angles and the storable rest of its duplicator copy, after the `AdjustStaticEntityCopy`
-- handlers have taken out what they store elsewhere. The sleep state of the physics objects is
-- left out, since it changes on its own.
-- @param entity [Entity]
-- @return [Map the column values of the row (entity_class, model, pos_x, pos_y, pos_z, pitch,
--   yaw, roll and data), String the fingerprint of the copy]
function StaticEnts:copy(entity)
  local copy = duplicator.CopyEntTable(entity)
  local pos, ang = entity:GetPos(), entity:GetAngles()
  local model = entity:GetModel()

  for key in pairs(skipped_fields) do
    copy[key] = nil
  end

  --- Called on the server whenever a static entity is copied to be compared with its row and
  -- written to it, before its fingerprint is taken. Handlers remove from the copy, in place, the
  -- fields that they store elsewhere; only fields of the copy itself may be changed, since its
  -- tables are those of the entity. The class, the model, the position, the angles and the
  -- `static_id` field are not in the copy.
  -- @param entity [Entity The static entity]
  -- @param data [Map The duplicator copy of the entity]
  hook.Run('AdjustStaticEntityCopy', entity, copy)

  local data = self:storable(copy)

  for _, physics in pairs(istable(data.PhysicsObjects) and data.PhysicsObjects or {}) do
    if istable(physics) then
      physics.Sleep = nil
    end
  end

  local columns = {
    entity_class = entity:GetClass(),
    model = isstring(model) and model != '' and model or nil,
    pos_x = pos.x,
    pos_y = pos.y,
    pos_z = pos.z,
    pitch = ang.p,
    yaw = ang.y,
    roll = ang.r,
    data = data
  }

  return columns, self:fingerprint(columns)
end
