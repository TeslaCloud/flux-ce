--- Storage of the doors in the database, serverside.
-- Every door that the map has created has a `Door` row in the `doors` table, found by the map
-- and the map creation ID of the door, and the main door of an owned group has a `DoorAccess`
-- row for every character that its owner has given access. Doors that are spawned while the
-- server runs have a map creation ID of -1 and are not stored. The records of the map are kept
-- in `Doors.records` by map creation ID, as the working copy of the rows, along with the access
-- list (`accesses`) and the name of the owner (`owner_name`) of every main door that has one.
--
-- `Doors:load` loads the doors of the map with their accesses and the names of their owners
-- once, when the data loads, and `Doors:apply_records` applies them to the doors, again after a
-- map cleanup. A row whose owner the database has cleared because the character was deleted is
-- released: what was paid, the text and the access rows go. A map that has no stored door yet
-- runs the `InitialDoorsLoad` hook, and every door then gets its row.
--
-- `Doors:save_door` writes the row of a door now, `Doors:save_access` one access row of a main
-- door and `Doors:save_accesses` all of them. A door whose lock has changed is marked dirty with
-- `Doors:mark_dirty`, and `Doors:flush` writes it with the writes that have failed. After a
-- failed write, a door whose insert the database has applied takes the row over, a door whose
-- owner has been deleted by another server of the database is released, and a character that
-- has been deleted that way is taken off the access list.

if !Doors then
  PLUGIN:set_global('Doors')
end

local IsValid = IsValid
local ipairs = ipairs
local pairs = pairs
local tonumber = tonumber

local records = Doors.records or {}
Doors.records = records

--- Prints that a write of the Doors plugin has failed.
-- @param what [String what could not be written]
-- @param error_text [String]
local function report_failure(what, error_text)
  ErrorNoHalt('Doors - '..what..' could not be written: '..tostring(error_text)..'\n')
end

--- Looks for the reasons a write of a door can keep failing and removes them: a row that the
-- database has inserted although the answer to the insert was lost is taken over by the
-- record, and an owner or a character on the access list whose character has been deleted is
-- released or taken off the list, which is written. Runs after a failed write.
-- @param record [Door]
local function recover(record)
  if !record.fetched then
    Door:where({ map = record.map, map_creation_id = record.map_creation_id }):get(function(rows)
      local row = rows[1]

      if row and !record.fetched then
        record.id = row.id
        record.fetched = true
        record.dirty = true
      end
    end):fetch()
  end

  local character_ids = {}

  if record.character_id then
    character_ids[1] = record.character_id
  end

  for character_id in pairs(record.accesses or {}) do
    character_ids[#character_ids + 1] = character_id
  end

  if #character_ids == 0 then return end

  Character:where({ id = character_ids }):get(function(rows)
    local missing = {}

    for _, character_id in ipairs(character_ids) do
      missing[character_id] = true
    end

    for _, row in ipairs(rows) do
      missing[tonumber(row.id)] = nil
    end

    local door = ents.GetMapCreatedEntity(record.map_creation_id)
    local state = IsValid(door) and door.door_state

    if !state or !state.owner then return end

    if missing[state.owner.id] then
      Doors:clear_owner(door)
      Doors:save_door(door)
      Doors:save_accesses(door)

      return
    end

    local changed = false

    for character_id in pairs(state.access or {}) do
      if missing[character_id] then
        Doors:set_access(door, character_id, DOOR_ACCESS_NONE)

        changed = true
      end
    end

    if changed then
      Doors:save_accesses(door)
    end
  end):fetch()
end

--- Returns the record of a door that the map has created. A door that has no record yet gets
-- one that has not been written.
-- @param entity [Entity the door]
-- @return [Door the record, nil for a door that the map has not created]
function Doors:find_record(entity)
  local map_creation_id = entity:MapCreationID()

  if map_creation_id < 0 then return end

  local record = records[map_creation_id]

  if !record then
    record = Door.new()
      record.map = game.GetMap()
      record.map_creation_id = map_creation_id
      record.door_accesses = nil
    records[map_creation_id] = record
  end

  return record
end

--- Copies the state of a door into its record: the values of the properties, the conditions,
-- the main door it is linked to and, for a main door, its ownership and access list.
-- @param record [Door]
-- @param entity [Entity the door]
local function copy_state(record, entity)
  local values = {}

  for property_id, property in pairs(Doors.properties) do
    if property.get_save_data then
      local value = property.get_save_data(entity)

      if property.column then
        record[property.column] = value
      else
        values[property_id] = value
      end
    end
  end

  local parent = entity.door_parent
  local parent_id = IsValid(parent) and parent:MapCreationID() or -1
  local state = !IsValid(parent) and entity.door_state or nil
  local owner = state?.owner

  record.properties = next(values) != nil and values or nil
  record.conditions = entity.conditions
  record.parent_map_creation_id = parent_id >= 0 and parent_id or nil
  record.character_id = owner?.id
  record.owner_name = owner?.name
  record.paid = owner?.paid ?? 0
  record.currency_id = owner?.currency
  record.text = owner and state.text or nil
  record.accesses = owner and state.access or nil
end

--- Writes the row of a door now, inserting it if the door has none, and returns its record.
-- A failed write is printed and the door is written again by the next flush.
-- @param entity [Entity the door]
-- @return [Door the record, nil if the entity is not a door that the map has created]
function Doors:save_door(entity)
  if !IsValid(entity) or !entity:is_door() then return end

  local record = self:find_record(entity)

  if !record then return end

  copy_state(record, entity)

  record.dirty = nil

  record:save(function(success, error_text)
    if !success then
      record.dirty = true

      report_failure('Door '..record.map_creation_id, error_text)
      recover(record)
    end
  end)

  return record
end

--- Marks a door to be written by the next flush, for changes that happen all the time, such as
-- its lock.
-- @param entity [Entity the door]
function Doors:mark_dirty(entity)
  local record = self:find_record(entity)

  if record then
    record.dirty = true
  end
end

--- Returns the record of the main door of a group with its access list in memory, and the
-- list.
-- @param entity [Entity a door of the group]
-- @return [Door the record of the main door, nil if the map has not created it, Map the access
--   list, nil if the group has no owner]
local function access_record(entity)
  local root = Doors:get_root(entity)
  local record = Doors:find_record(root)
  local state = root.door_state
  local access = state?.owner and state.access or nil

  if record then
    record.accesses = access
  end

  return record, access
end

--- Writes the access of one character to an owned door now, as the access list of its group
-- has it: its row is written, or deleted if the character has no access. A failed write is
-- printed, and the next flush writes every access row of the door.
-- @param entity [Entity a door of the group]
-- @param character_id [Number ID of the character]
function Doors:save_access(entity, character_id)
  local record, access = access_record(entity)

  if !record then return end

  if !record.id then
    record.accesses_dirty = true

    return
  end

  local function failed(error_text)
    record.accesses_dirty = true

    report_failure('The access of character '..character_id..' to door '..record.map_creation_id, error_text)
    recover(record)
  end

  local entry = access?.[character_id]

  if entry then
    DoorAccess:upsert({ door_id = record.id, character_id = character_id, level = entry.level },
      { unique_by = { 'door_id', 'character_id' } }, nil, failed)
  else
    DoorAccess:where({ door_id = record.id, character_id = character_id }):delete_all(nil, failed)
  end
end

--- Replaces the access rows of the main door of a group with the access list of the group, in
-- one transaction when there are rows to write, and deletes them all if the list is empty or
-- the group has no owner. A failed write is printed and done again by the next flush. Joins
-- the transaction that is open, if any.
-- @param entity [Entity a door of the group]
function Doors:save_accesses(entity)
  local record, access = access_record(entity)

  if !record then return end

  record.accesses_dirty = true

  if !record.id then return end

  local rows = {}

  for character_id, entry in pairs(access or {}) do
    rows[#rows + 1] = { door_id = record.id, character_id = character_id, level = entry.level }
  end

  --- Prints the failure; the accesses stay marked for the next flush.
  -- @param error_text [String]
  local function failed(error_text)
    report_failure('The accesses of door '..record.map_creation_id, error_text)
    recover(record)
  end

  if #rows == 0 then
    DoorAccess:where('door_id', record.id):delete_all(function()
      record.accesses_dirty = nil
    end, failed)

    return
  end

  local ran = false
  local _committed, error_text = DoorAccess:transaction(function(transaction)
    ran = true

    DoorAccess:where('door_id', record.id):delete_all()
    DoorAccess:upsert_all(rows, { unique_by = { 'door_id', 'character_id' } })

    transaction:after_commit(function()
      record.accesses_dirty = nil
    end)

    transaction:after_rollback(failed)
  end)

  if !ran then
    failed(error_text)
  end
end

--- Writes the doors that are marked dirty and the writes of doors and access rows that have
-- failed.
function Doors:flush()
  for map_creation_id, record in pairs(records) do
    if record.dirty or record.accesses_dirty then
      local door = ents.GetMapCreatedEntity(map_creation_id)

      if IsValid(door) then
        if record.dirty then
          self:save_door(door)
        end

        if record.accesses_dirty then
          self:save_accesses(door)
        end
      end
    end
  end
end

--- Applies a record to a door: the values of the properties, the conditions and the ownership of
-- a main door, or the main door that the door is linked to, which `Doors:restore_links` links.
-- @param door [Entity]
-- @param record [Door]
local function apply_record(door, record)
  local values = record.properties or {}

  for property_id, property in pairs(Doors.properties) do
    if property.on_load then
      property.on_load(door, property.column ? record[property.column] : values[property_id])
    end
  end

  door.conditions = record.conditions

  if record.parent_map_creation_id then
    door.door_parent_id = record.parent_map_creation_id

    return
  end

  if !record.character_id then return end

  local state = Doors:get_state(door)

  state.owner = {
    id = record.character_id,
    name = record.owner_name or '',
    paid = record.paid or 0,
    currency = record.currency_id
  }
  state.access = record.accesses or {}
  state.text = record.text != '' and record.text or nil
end

--- Applies the records in memory to the doors of the map and links the doors into their groups
-- again. Runs when the doors have been loaded and once a map cleanup has created the doors of
-- the map again. Nothing is written, since the doors are as their rows say.
function Doors:apply_records()
  local doors = {}

  for map_creation_id, record in pairs(records) do
    local door = ents.GetMapCreatedEntity(map_creation_id)

    if IsValid(door) and door:is_door() then
      apply_record(door, record)

      doors[#doors + 1] = door
    end
  end

  self:restore_links(doors)
end

--- Takes the accesses of a loaded record and the name of its owner off the record, and clears
-- the ownership of a record whose owner the database has cleared.
-- @param record [Door]
-- @return [Boolean true if the record has been released and has to be written]
local function take_loaded(record)
  local accesses = {}

  for _, access in ipairs(record.door_accesses or {}) do
    accesses[tonumber(access.character_id)] = { level = access.level }
  end

  record.owner_name = record.character?.name
  record.character = nil
  record.door_accesses = nil
  record.accesses = accesses

  if record.character_id or record.paid == 0 and !record.currency_id and !record.text and next(accesses) == nil then
    return false
  end

  record.paid = 0
  record.currency_id = nil
  record.text = nil
  record.accesses = nil

  return true
end

--- Runs the InitialDoorsLoad hook on a map that has no stored door yet and inserts a row for
-- every door of the map.
local function set_up_doors()
  --- Called on the server once per map: when the doors are loaded and the map has no stored
  -- door yet. Lets a schema set the doors of the map up for the first time; the Doors plugin
  -- then inserts the row of every door of the map. Not called when the data load has failed.
  hook.Run('InitialDoorsLoad')

  for _, entity in ents.Iterator() do
    if entity:is_door() then
      local record = Doors:find_record(entity)

      if record and !record.fetched then
        Doors:save_door(entity)
      end
    end
  end
end

--- Loads the doors of the map with their accesses and the names of their owners, applies
-- them and writes the records that have been released. A map that has no stored door yet is set
-- up instead (see the InitialDoorsLoad hook). A failed query aborts the data load and nothing
-- is set up or written, and so does a data load that has been aborted already.
function Doors:load()
  if Flux.data_load_aborted then return end

  Door:where('map', game.GetMap()):preload('character', 'door_accesses'):get(function(loaded)
    if #loaded == 0 then
      set_up_doors()

      return
    end

    local released = {}

    for _, record in ipairs(loaded) do
      if take_loaded(record) then
        released[#released + 1] = record.map_creation_id
      end

      records[record.map_creation_id] = record
    end

    self:apply_records()

    for _, map_creation_id in ipairs(released) do
      local door = ents.GetMapCreatedEntity(map_creation_id)

      if IsValid(door) then
        self:save_door(door)
        self:save_accesses(door)
      end
    end
  end):on_error(function(error_text)
    Flux.abort_data_load('the doors could not be loaded: '..tostring(error_text))
  end):fetch()
end

--- Links the loaded doors to their main doors again and networks the ownership state of
-- every loaded door. Nothing is written, since the doors are as their rows say.
-- @param doors [List<Entity> the doors that were loaded]
function Doors:restore_links(doors)
  for _, door in ipairs(doors) do
    local parent_id = door.door_parent_id

    if parent_id then
      door.door_parent_id = nil

      local parent = ents.GetMapCreatedEntity(parent_id)

      if IsValid(parent) and parent:is_door() and parent != door and self:get_root(door) != self:get_root(parent) then
        self:attach(door, self:get_root(parent))
      end
    end
  end

  for _, door in ipairs(doors) do
    if !IsValid(door.door_parent) then
      self:sync(door)
    end
  end
end
