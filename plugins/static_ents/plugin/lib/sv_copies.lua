--- The copies of the static entities and of their constraints, as they are written to the
-- database, and the fingerprints that tell whether a copy has changed since it was written.
-- A copy is the duplicator copy of the entity (`duplicator.CopyEntTable`), which holds the whole
-- Lua table of the entity, without its class, model, position and angles, which have columns of
-- their own, and without what cannot be stored as JSON: functions, entities, other userdata and
-- tables that contain themselves. A fingerprint is a hash of an encoding with sorted keys,
-- numbers rounded to a thousandth without the sign of a zero and angles brought into the range
-- from -180 to 180, so that two equal copies always have the same one. The sleep state of the
-- physics objects is kept in the copy, so that a prop that was at rest is spawned at rest, but
-- left out of the fingerprint, since it changes on its own.

if !StaticEnts then
  PLUGIN:set_global('StaticEnts')
end

local pairs = pairs
local type = type
local format = string.format
local concat = table.concat
local sort = table.sort
local huge = math.huge
local round = math.Round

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

--- Returns a number rounded to a thousandth, with no sign on a zero.
-- @param value [Number]
-- @return [Number]
local function canonical_number(value)
  value = round(value, 3)

  return value == 0 ? 0 : value
end

--- Returns an angle component rounded to a thousandth and brought into the range above -180
-- up to 180, so that -180 and 180 are the same.
-- @param value [Number degrees]
-- @return [Number]
local function canonical_degrees(value)
  value = canonical_number(value) % 360

  return value > 180 ? canonical_number(value - 360) : value
end

--- Appends the encoding of a storable value to a buffer.
-- @param value [Any a value returned by `storable`]
-- @param buffer [List<String>]
local function encode(value, buffer)
  local kind = type(value)

  if kind == 'number' then
    buffer[#buffer + 1] = format('%.3f', canonical_number(value))
  elseif kind == 'string' then
    buffer[#buffer + 1] = format('%q', value)
  elseif kind == 'boolean' then
    buffer[#buffer + 1] = value ? 'true' : 'false'
  elseif kind == 'Vector' then
    buffer[#buffer + 1] = format('V(%.3f,%.3f,%.3f)', canonical_number(value.x), canonical_number(value.y),
      canonical_number(value.z))
  elseif kind == 'Angle' then
    buffer[#buffer + 1] = format('A(%.3f,%.3f,%.3f)', canonical_degrees(value.p), canonical_degrees(value.y),
      canonical_degrees(value.r))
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

--- Returns the fingerprint of a storable value: the SHA-256 hash of its canonical encoding, see
-- the file's description. Equal values have equal fingerprints whatever order `pairs` gives
-- their keys in.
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
-- left out of the fingerprint.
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
  -- row id of the entity are not in the copy.
  -- @param entity [Entity The static entity]
  -- @param data [Map The duplicator copy of the entity]
  hook.Run('AdjustStaticEntityCopy', entity, copy)

  local data = self:storable(copy)
  local sleeping = {}

  for key, physics in pairs(istable(data.PhysicsObjects) and data.PhysicsObjects or {}) do
    if istable(physics) and physics.Sleep != nil then
      sleeping[key] = physics.Sleep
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
  local fingerprint = self:fingerprint({ columns.entity_class, columns.model or false, pos, ang, data })

  for key, asleep in pairs(sleeping) do
    data.PhysicsObjects[key].Sleep = asleep
  end

  return columns, fingerprint
end

--- Copies a constraint the way its row stores it, with the row ids of its entities in place of
-- their indexes and without the references to entities.
-- @param con [Map table of the constraint from `constraint.GetTable`]
-- @return [Map the storable copy, List<Number> the row ids of its entities; nothing if one of
--   them is not a static entity]
function StaticEnts:copy_constraint(con)
  local data = {}
  local entries = {}
  local members, seen = {}, {}

  for key, value in pairs(con) do
    if key != 'Constraint' and key != 'Entity' and value != false then
      data[key] = value
    end
  end

  for i, entry in pairs(con.Entity) do
    local copied = {
      Bone = entry.Bone,
      LPos = entry.LPos,
      WPos = entry.WPos,
      Length = entry.Length,
      World = entry.World or nil
    }

    if !entry.World then
      local member = entry.Entity
      local id = IsValid(member) and member:GetPersistent() and self:get_static_id(member)

      if !id then return end

      copied.Index = id

      if !seen[id] then
        seen[id] = true
        members[#members + 1] = id
      end
    end

    entries[i] = copied
  end

  data.Entity = entries

  return self:storable(data), members
end

local support_depth = 4
local max_support_depth = 8

--- Checks whether an entity stands still on what is there whenever it is spawned from its row:
-- the world, a frozen static entity, or a static entity that stands still itself, followed down
-- through at most eight entities; what lies under its center, within four units of its bounds,
-- counts. An entity that stands on anything else, which may be gone or move, does not, nor does
-- one whose center hangs over nothing. Entities that are being removed, such as those that a
-- map cleanup removes in the tick it spawns the static entities again, are looked through.
-- @param entity [Entity]
-- @param depth=0 [Number how many entities have been followed down]
-- @return [Boolean]
local function rests_on_static(entity, depth)
  depth = depth or 0

  local mins = entity:WorldSpaceAABB()
  local start = entity:WorldSpaceCenter()
  local trace_data = {
    start = start,
    endpos = Vector(start.x, start.y, mins.z - support_depth),
    filter = { entity },
    mask = MASK_SOLID
  }
  local trace = nil

  for _ = 1, max_support_depth do
    trace = util.TraceLine(trace_data)

    local hit = trace.Entity

    if !IsValid(hit) or !hit:IsMarkedForDeletion() then break end

    trace_data.filter[#trace_data.filter + 1] = hit
  end

  if !trace.Hit then return false end
  if trace.HitWorld then return true end

  local support = trace.Entity

  if !IsValid(support) or support.static_id == nil then return false end

  local physics = support:GetPhysicsObject()

  if IsValid(physics) and !physics:IsMotionEnabled() then return true end

  return depth < max_support_depth and rests_on_static(support, depth + 1)
end

--- Puts the physics objects of a spawned static entity to sleep that were at rest when it was
-- copied, so that a prop which lay still is not woken by being spawned and does not settle
-- again. An entity that does not stand still on the world or on static entities stays awake,
-- since what it lay on may be gone or move, and falls or settles.
-- @param entity [Entity]
-- @param data [Map the data of its row]
function StaticEnts:restore_sleep(entity, data)
  if !istable(data.PhysicsObjects) or !rests_on_static(entity) then return end

  for key, physics in pairs(data.PhysicsObjects) do
    local object = istable(physics) and physics.Sleep and entity:GetPhysicsObjectNum(tonumber(key) or -1)

    if IsValid(object) then
      object:Sleep()
    end
  end
end
