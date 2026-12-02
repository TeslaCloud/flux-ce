--- The constraints between static entities, such as welds and ropes. A constraint has no
-- identity of its own, so it is known by its fingerprint: a hash of its type and of its table
-- from `constraint.GetTable`, in which every entity is the id of its row and every reference to
-- an entity and every field that is false is left out, since the duplicator creates a constraint
-- with false for each argument that its table lacks. Equal constraints between the same
-- entities, such as two ropes, have the same fingerprint and a row each. The constraints of the
-- map are loaded once, with their members, into `StaticEnts.constraints` (row id to
-- `StaticConstraint`, whose `members` field lists the row ids of the entities it holds), and
-- created again whenever all of their entities are spawned.
--
-- A flush inserts a row for every live constraint between static entities beyond the rows of
-- its fingerprint and deletes the rows beyond the live constraints of theirs, as long as all of
-- their entities are in the world and none of them is removed: the rows of a constraint that
-- holds a removed entity wait for it to be restored.

if !StaticEnts then
  PLUGIN:set_global('StaticEnts')
end

local pairs = pairs
local ipairs = ipairs
local IsValid = IsValid

local constraints = StaticEnts.constraints or {}
local constraints_inserting = StaticEnts.constraints_inserting or {}
StaticEnts.constraints = constraints
StaticEnts.constraints_inserting = constraints_inserting

--- Adds loaded rows of static constraints to the constraints of the map, with the row ids of
-- their members in their `members` field.
-- @param rows [List<StaticConstraint> rows loaded with their `static_constraint_entities`]
function StaticEnts:add_constraint_records(rows)
  for _, record in ipairs(rows) do
    local members = {}

    for _, member in ipairs(record.static_constraint_entities or {}) do
      members[#members + 1] = member.static_entity_id
    end

    record.static_constraint_entities = nil
    record.members = members

    constraints[record.id] = record
  end
end

--- Returns the static constraints that hold any of the given static entities.
-- @param ids [Map<Number, Boolean> row ids of static entities]
-- @return [List<Number> row ids of the constraints]
function StaticEnts:find_constraints(ids)
  local found = {}

  for id, record in pairs(constraints) do
    for _, member in ipairs(record.members) do
      if ids[member] then
        found[#found + 1] = id

        break
      end
    end
  end

  return found
end

--- Forgets static constraints whose rows have been deleted.
-- @param ids [List<Number> row ids of the constraints]
function StaticEnts:forget_constraints(ids)
  for _, id in ipairs(ids) do
    constraints[id] = nil
  end
end

--- Creates the static constraints whose entities are all in the world as static entities, among
-- them at least one of the given ones.
-- @param created [Map<Number, Entity> entities that have just been spawned, by row id]
function StaticEnts:create_constraints(created)
  local by_id = {}

  for id, entity in pairs(self.entities) do
    if self:is_present(entity) and entity.static_id == id then
      by_id[id] = entity
    end
  end

  for _, record in pairs(constraints) do
    local members = record.members
    local involved, complete = false, #members > 0

    for _, member in ipairs(members) do
      involved = involved or created[member] != nil

      if !by_id[member] then
        complete = false

        break
      end
    end

    if involved and complete then
      ProtectedCall(function()
        duplicator.CreateConstraintFromTable(table.Copy(record.data), by_id)
      end)
    end
  end
end

--- Copies a constraint the way its row stores it, with the row ids of its entities in place of
-- their indexes and without the references to entities.
-- @param con [Map table of the constraint from `constraint.GetTable`]
-- @return [Map the storable copy, List<Number> the row ids of its entities; nothing if one of
--   them is not a static entity]
local function copy_constraint(con)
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
      local id = IsValid(member) and member:GetPersistent() and StaticEnts:get_static_id(member)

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

  return StaticEnts:storable(data), members
end

--- Returns the live constraints whose entities are all static, by fingerprint, with the amount
-- of equal ones.
-- @return [Map<String, Map> constraint_type, data, members and count of each constraint]
local function collect_live()
  local live = {}
  local seen = {}

  for id, entity in pairs(StaticEnts.entities) do
    if StaticEnts:is_present(entity) and entity.static_id == id then
      for _, con in ipairs(constraint.GetTable(entity)) do
        local handle = con.Constraint

        if !seen[handle] and isstring(con.Type) and istable(con.Entity) then
          seen[handle] = true

          local data, members = copy_constraint(con)

          if data then
            local fingerprint = StaticEnts:fingerprint({ con.Type, data })
            local entry = live[fingerprint]

            if entry then
              entry.count += 1
            else
              live[fingerprint] = { constraint_type = con.Type, data = data, members = members, count = 1 }
            end
          end
        end
      end
    end
  end

  return live
end

--- Checks whether the row of a constraint that no live constraint matches may be deleted: all of
-- its entities are in the world, were spawned or made static during this session and none of
-- them is removed.
-- @param record [StaticConstraint]
-- @return [Boolean]
local function is_gone(record)
  local records, entities = StaticEnts.records, StaticEnts.entities

  for _, member in ipairs(record.members) do
    local member_record = records[member]

    if !member_record or member_record.deleted_at != nil or !StaticEnts:is_present(entities[member]) then
      return false
    end
  end

  return true
end

--- Deletes the row of a constraint that is gone. A delete that fails is done again by the next
-- flush.
-- @param record [StaticConstraint]
local function destroy(record)
  local id = record.id

  constraints[id] = nil

  record:destroy(function(success, error_text)
    if success then return end

    constraints[id] = record

    ErrorNoHalt('Static Entities - The row of static constraint #'..id..' could not be deleted: '
      ..tostring(error_text)..'\n')
  end)
end

--- Inserts the row of a live constraint and then the rows of its members, counting it in
-- `StaticEnts.constraints_inserting` until it is done. A constraint whose members cannot be
-- written is deleted again; the next flush inserts it once more.
-- @param fingerprint [String]
-- @param entry [Map constraint_type, data and members of the constraint]
local function insert(fingerprint, entry)
  local record = StaticConstraint.new()

  record.map = game.GetMap()
  record.constraint_type = entry.constraint_type
  record.data = entry.data
  record.fingerprint = fingerprint

  constraints_inserting[fingerprint] = (constraints_inserting[fingerprint] or 0) + 1

  local function done()
    local count = constraints_inserting[fingerprint] - 1

    constraints_inserting[fingerprint] = count > 0 ? count : nil
  end

  local function fail(error_text)
    done()

    ErrorNoHalt('Static Entities - A static constraint could not be inserted: '..tostring(error_text)..'\n')
  end

  record:save(function(success, error_text)
    if !success then
      fail(error_text)

      return
    end

    local rows = {}

    for i, member in ipairs(entry.members) do
      rows[i] = { static_constraint_id = record.id, static_entity_id = member }
    end

    StaticConstraintEntity:insert_all(rows, {
      unique_by = { 'static_constraint_id', 'static_entity_id' },
      returning = false
    }, function()
      done()

      record.static_constraint_entities = nil
      record.members = entry.members

      constraints[record.id] = record
    end, function(members_error)
      record:destroy()

      fail(members_error)
    end)
  end)
end

--- Writes the constraints between static entities: inserts the live constraints that have no
-- row and deletes the rows that no live constraint matches, see the file's description.
function StaticEnts:flush_constraints()
  local live = collect_live()
  local stored = {}

  for _, record in pairs(constraints) do
    local fingerprint = record.fingerprint
    local count = stored[fingerprint] or 0

    if count < (live[fingerprint]?.count or 0) or !is_gone(record) then
      stored[fingerprint] = count + 1
    else
      destroy(record)
    end
  end

  for fingerprint, entry in pairs(live) do
    local missing = entry.count - (stored[fingerprint] or 0) - (constraints_inserting[fingerprint] or 0)

    for _ = 1, missing do
      insert(fingerprint, entry)
    end
  end
end
