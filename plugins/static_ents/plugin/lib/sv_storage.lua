--- The rows of the static entities of the map and what is done to them. The rows are loaded once
-- per map, the removed ones included, into `StaticEnts.records` (row id to `StaticEntity`), and
-- the map is spawned from there after every cleanup. An entity spawned from a row or made static
-- during this session keeps the row id in its `static_id` field, and `StaticEnts.entities` maps
-- the row id to it; only those rows are ever written by the plugin on its own, so the rows of a
-- class whose plugin is not loaded stay as they are.
--
-- A row is inserted when an entity is made static and updated when the copy of its entity
-- differs from the one last written, which the fingerprint of the copy tells
-- (`StaticEnts.fingerprints`). Removing a static entity marks its row as removed (`deleted_at`,
-- `deleted_by`) instead of deleting it: the entity left in the world remembers the row in its
-- `removed_static_id` field, `StaticEnts:restore` takes the mark off again, and only
-- `StaticEnts:delete` and `StaticEnts:purge` delete rows. A write that fails is printed and done
-- again by the next save (`StaticEnts.dirty`). Nothing is written until the data of the server
-- has loaded (`Flux.data_loaded`).
--
-- An entity owns the row in its `static_id` or `removed_static_id` field only while
-- `StaticEnts.entities` maps the row id to it, see `StaticEnts:get_static_id`: the duplicator
-- copies the Lua table of an entity onto the copies of some classes, row ids included.
--
-- The periodic data save checks the static entities a few at a time over the following ticks
-- (`StaticEnts:save_gradually`), since a copy and its fingerprint take tens of microseconds per
-- entity; the save before a map cleanup, the one while the server shuts down and the one when
-- the last player leaves check them all at once (`StaticEnts:save`).

if !StaticEnts then
  PLUGIN:set_global('StaticEnts')
end

local pairs = pairs
local ipairs = ipairs
local IsValid = IsValid

local records = StaticEnts.records or {}
local entities = StaticEnts.entities or {}
local fingerprints = StaticEnts.fingerprints or {}
local inserting = StaticEnts.inserting or {}
local unstatic = StaticEnts.unstatic or {}
local dirty = StaticEnts.dirty or {}
StaticEnts.records = records
StaticEnts.entities = entities
StaticEnts.fingerprints = fingerprints
StaticEnts.inserting = inserting
StaticEnts.unstatic = unstatic
StaticEnts.dirty = dirty

const chunk_size = 500
const save_budget = 0.002

--- Checks whether an entity is in the world: valid and not about to be removed, as the entities
-- that a map cleanup removes are until the end of the tick.
-- @param entity=nil [Entity]
-- @return [Boolean]
function StaticEnts:is_present(entity)
  return IsValid(entity) and !entity:IsMarkedForDeletion()
end

--- Returns the row id of a static entity. A row id in the `static_id` or `removed_static_id`
-- field that the entity does not own, as a duplicator copy has from its original, is cleared,
-- so that the entity is treated as one without a row.
-- @param entity [Entity]
-- @return [Number the row id, nil if the entity is not static]
function StaticEnts:get_static_id(entity)
  local id, removed_id = entity.static_id, entity.removed_static_id

  if id != nil and entities[id] != entity then
    entity.static_id = nil
    id = nil
  end

  if removed_id != nil and entities[removed_id] != entity then
    entity.removed_static_id = nil
  end

  return id
end

--- Writes a row now. A row whose write fails is printed and written again by the next save.
-- @param record [StaticEntity]
function StaticEnts:save_record(record)
  dirty[record.id] = nil

  record:save(function(success, error_text)
    if success then return end

    dirty[record.id] = true

    ErrorNoHalt('Static Entities - The row of static entity #'..tostring(record.id)..' could not be written: '
      ..tostring(error_text)..'\n')
  end)
end

--- Copies the columns of a copy, see `StaticEnts:copy`, to a row.
-- @param record [StaticEntity]
-- @param columns [Map column values]
local function assign(record, columns)
  for column, value in pairs(columns) do
    record[column] = value
  end
end

--- Marks a row as removed and writes it now, unless it is marked already. Does not check who is
-- asking.
-- @param id [Number row id]
-- @param steam_id=nil [String SteamID of the player who removed the entity]
function StaticEnts:soft_delete(id, steam_id)
  local record = records[id]

  if !record or record.deleted_at != nil then return end

  record.deleted_at = to_datetime(os.time())
  record.deleted_by = steam_id

  self:save_record(record)
  self:sync_removed()
end

--- Writes the row of a static entity now if its copy differs from the one last written.
-- @param entity [Entity]
-- @param id [Number row id]
function StaticEnts:update_entity(entity, id)
  local record = records[id]

  if !record or record.deleted_at != nil then return end

  local columns, fingerprint = self:copy(entity)

  if fingerprint == fingerprints[id] and !dirty[id] then return end

  assign(record, columns)
  fingerprints[id] = fingerprint

  self:save_record(record)
end

--- Inserts the row of an entity that has been made static. Once the row is written, the entity
-- gets its `static_id` and the StaticEntityAdded hook runs. An entity that has been made
-- unstatic or removed in the meantime (`StaticEnts.unstatic`) has the row marked as removed
-- instead, and the row of one that a map cleanup has removed in the meantime is spawned, unless
-- the server shuts down. An entity whose insert fails stays persistent without a row and is
-- inserted again by the next save.
-- @param entity [Entity]
function StaticEnts:insert_entity(entity)
  local columns, fingerprint = self:copy(entity)
  local record = StaticEntity.new()

  record.map = game.GetMap()
  assign(record, columns)

  inserting[entity] = record

  record:save(function(success, error_text)
    local removed_by = unstatic[entity]

    inserting[entity] = nil
    unstatic[entity] = nil

    if !success then
      ErrorNoHalt('Static Entities - A static entity could not be inserted: '..tostring(error_text)..'\n')

      return
    end

    local id = record.id

    records[id] = record
    entities[id] = entity
    fingerprints[id] = fingerprint

    if removed_by == nil and IsValid(entity) and entity:GetPersistent() then
      entity.static_id = id
      entity.removed_static_id = nil

      --- Called on the server once the row of an entity that has been made static has been
      -- inserted and the entity has its `static_id`. Not called for an entity that gets an
      -- existing row back with `StaticEnts:restore`, nor for the entities spawned from their
      -- rows, see `StaticEntitiesLoaded`.
      -- @param entity [Entity The static entity]
      -- @param id [Number The id of its row in the static_entities table]
      hook.Run('StaticEntityAdded', entity, id)
    elseif removed_by != nil or IsValid(entity) then
      if IsValid(entity) then
        entity.removed_static_id = id
      end

      self:soft_delete(id, removed_by or nil)
    elseif !Flux.shutting_down then
      self:spawn_records({ id })
    end
  end)
end

--- Loads the static entities and the static constraints of the map, once per map, with the
-- removed entities and the constraints that hold them. Called by the server's `LoadData`
-- handler, while the adapter is in sync mode. A query that fails aborts the data load.
-- @return [Boolean whether the rows are loaded]
function StaticEnts:load_records()
  if self.records_loaded then return true end

  local map = game.GetMap()
  local failed = false

  local function fail(error_text)
    failed = true

    Flux.abort_data_load('the static entities could not be loaded: '..tostring(error_text))
  end

  StaticEntity:where('map', map):get(function(rows)
    for _, record in ipairs(rows) do
      records[record.id] = record
    end
  end):on_error(fail):fetch()

  if !failed then
    StaticConstraint:where('map', map):preload('static_constraint_entities'):get(function(rows)
      self:add_constraint_records(rows)
    end):on_error(fail):fetch()
  end

  if failed then
    table.Empty(records)
    table.Empty(self.constraints)

    return false
  end

  self.records_loaded = true

  return true
end

--- Spawns static entities from their rows, with the constraints of the map whose entities are
-- all spawned, among them at least one of these, and runs the StaticEntitiesLoaded hook.
-- Rows that are marked as removed, whose class is not whitelisted or whose entity is in the
-- world already are skipped. Each entity gets the fields of its row merged into its table, is
-- made persistent and gets its `static_id`, and once the constraints are created the physics
-- objects that were at rest when it was written are put to sleep, see
-- `StaticEnts:restore_sleep`; the fingerprint of a copy taken once the hook has run tells the
-- next save whether it has changed.
-- @param ids [List<Number> row ids]
-- @return [Map<Number, Entity> the spawned entities by row id]
function StaticEnts:spawn_records(ids)
  local list = {}

  for _, id in ipairs(ids) do
    local record = records[id]
    local spawnable = record and record.deleted_at == nil and self:is_whitelisted(record.entity_class)

    if spawnable and !self:is_present(entities[id]) then
      local tab = table.Copy(record.data)

      tab.Class = record.entity_class
      tab.Model = record.model
      tab.Pos = Vector(record.pos_x, record.pos_y, record.pos_z)
      tab.Angle = Angle(record.pitch, record.yaw, record.roll)

      list[id] = tab
    end
  end

  local created = {}

  for id, entity in pairs(duplicator.Paste(nil, list, {})) do
    if IsValid(entity) then
      table.safe_merge(entity:GetTable(), table.Copy(records[id].data))

      entity:SetPersistent(true)
      entity.static_id = id
      entity.removed_static_id = nil

      entities[id] = entity
      created[id] = entity
    end
  end

  self:create_constraints(created)

  for id, entity in pairs(created) do
    self:restore_sleep(entity, records[id].data)
  end

  --- Called on the server once static entities have been spawned from their rows: those of the
  -- map when the data loads and after every map cleanup, and the one that `StaticEnts:restore`
  -- brings back. The entities have their saved fields, are persistent and have their
  -- `static_id`, and the constraints between them have been created.
  -- @param entities [Map<Number, Entity> The spawned entities by the id of their row]
  hook.Run('StaticEntitiesLoaded', created)

  for id, entity in pairs(created) do
    if IsValid(entity) then
      local _columns, fingerprint = self:copy(entity)

      fingerprints[id] = fingerprint
    end
  end

  return created
end

--- Makes an entity static and writes its row now: inserts the row of an entity that has none,
-- gives an entity that was made unstatic its row back with `StaticEnts:restore`, and updates the
-- row of a static entity if it has changed since it was last written. An entity whose insert
-- is running stays static once it is done, even if it has been made unstatic in the meantime.
-- Does not check who is asking.
-- @param entity [Entity]
-- @return [Boolean false if the entity is not valid, its class cannot be static or the data of
--   the server has not loaded]
function StaticEnts:save_entity(entity)
  if !Flux.data_loaded or !IsValid(entity) or !self:is_whitelisted(entity:GetClass()) then return false end

  local id = self:get_static_id(entity)
  local removed_id = entity.removed_static_id

  entity:SetPersistent(true)

  if id then
    self:update_entity(entity, id)
  elseif removed_id and records[removed_id]?.deleted_at != nil then
    self:restore(removed_id)
  elseif inserting[entity] then
    unstatic[entity] = nil
  else
    self:insert_entity(entity)
  end

  return true
end

--- Makes a static entity an ordinary one and marks its row as removed now, unless the entity is
-- being removed while the server shuts down or the map is cleaned up. The entity remembers the
-- row in its `removed_static_id` field; an entity whose insert is running has the row marked
-- once it is inserted. Does nothing until the data of the server has loaded. Does not check who
-- is asking.
-- @param entity [Entity]
-- @param actor=nil [Player the player who removes the entity, kept as `deleted_by`]
function StaticEnts:remove(entity, actor)
  if !Flux.data_loaded then return end

  local id = self:get_static_id(entity)
  local steam_id = IsValid(actor) and actor:SteamID() or nil

  entity:SetPersistent(false)

  if id then
    entity.static_id = nil
    entity.removed_static_id = id

    self:soft_delete(id, steam_id)
  elseif inserting[entity] then
    unstatic[entity] = steam_id or false
  end
end

--- Takes the removed mark off the row of a static entity now. The entity that was made unstatic
-- becomes static again if it is still in the world, and its row is updated with it; otherwise
-- the row is spawned, see `StaticEnts:spawn_records`. Does not check who is asking.
-- @param id [Number row id]
-- @return [Boolean false if there is no removed row with that id or the data of the server has
--   not loaded]
function StaticEnts:restore(id)
  local record = records[id]

  if !Flux.data_loaded or !record or record.deleted_at == nil then return false end

  local entity = entities[id]

  record.deleted_at = nil
  record.deleted_by = nil

  if self:is_present(entity) and entity.removed_static_id == id then
    entity.removed_static_id = nil
    entity.static_id = id
    entity:SetPersistent(true)

    local columns, fingerprint = self:copy(entity)

    assign(record, columns)
    self:save_record(record)

    fingerprints[id] = fingerprint
  else
    self:save_record(record)

    self:spawn_records({ id })
  end

  self:sync_removed()

  return true
end

--- Deletes rows of removed static entities for good, together with the static constraints that
-- hold any of them, in one transaction. The database deletes what refers to the rows, such as
-- containers. Runs the StaticEntityDeleted hook for every row once the transaction has been
-- committed. Does not check who is asking.
-- @param ids [List<Number> row ids of removed entities]
-- @param callback=nil [Function called with true and the amount of deleted rows once they are
--   deleted, or with false if they could not be]
function StaticEnts:delete_rows(ids, callback)
  local deleted = {}

  for _, id in ipairs(ids) do
    deleted[id] = true
  end

  local lost = self:find_constraints(deleted)
  local map = game.GetMap()

  StaticEntity:transaction(function(transaction)
    transaction:after_commit(function()
      self:forget_constraints(lost)

      for _, id in ipairs(ids) do
        local record = records[id]
        local entity = entities[id]

        if IsValid(entity) and entity.removed_static_id == id then
          entity.removed_static_id = nil
        else
          entity = nil
        end

        records[id] = nil
        entities[id] = nil
        fingerprints[id] = nil
        dirty[id] = nil

        --- Called on the server once the row of a removed static entity has been deleted for
        -- good with `StaticEnts:delete` or `StaticEnts:purge`, along with the rows that refer to
        -- it, which the database deletes. An entity that was made unstatic stays in the world as
        -- an ordinary entity.
        -- @param id [Number The id of the deleted row]
        -- @param record [StaticEntity The deleted row]
        -- @param entity [Entity The entity that was made unstatic, if it is still in the world;
        --   nil otherwise]
        hook.Run('StaticEntityDeleted', id, record, entity)
      end

      self:sync_removed()

      if callback then
        callback(true, #ids)
      end
    end)

    transaction:after_rollback(function(error_text)
      ErrorNoHalt('Static Entities - Removed static entities could not be deleted: '..tostring(error_text)..'\n')

      if callback then
        callback(false)
      end
    end)

    for i = 1, #ids, chunk_size do
      StaticEntity:where({ map = map, id = table.slice(ids, i, i + chunk_size - 1) }):delete_all()
    end

    for i = 1, #lost, chunk_size do
      StaticConstraint:where({ map = map, id = table.slice(lost, i, i + chunk_size - 1) }):delete_all()
    end
  end)
end

--- Deletes the row of a removed static entity for good, see `StaticEnts:purge`. Does not check
-- who is asking.
-- @param id [Number row id]
-- @param callback=nil [Function called with true once the row is deleted, or with false if it
--   could not be]
-- @return [Boolean false if there is no removed row with that id or the data of the server has
--   not loaded]
function StaticEnts:delete(id, callback)
  if !Flux.data_loaded or records[id]?.deleted_at == nil then return false end

  self:delete_rows({ id }, callback)

  return true
end

--- Deletes the rows of every removed static entity of the map for good, together with the
-- static constraints that hold any of them, in one transaction. The database deletes what
-- refers to the rows, such as containers. Runs the StaticEntityDeleted hook for every row once
-- they are deleted. Does not check who is asking.
-- @param callback=nil [Function called with true and the amount of deleted rows once they are
--   deleted, or with false if they could not be]
-- @return [Number the amount of rows that are being deleted]
function StaticEnts:purge(callback)
  if !Flux.data_loaded then return 0 end

  local ids = self:get_removed_ids()

  if #ids > 0 then
    self:delete_rows(ids, callback)
  end

  return #ids
end

--- Returns the ids of the rows that are marked as removed.
-- @return [List<Number>]
function StaticEnts:get_removed_ids()
  local ids = {}

  for id, record in pairs(records) do
    if record.deleted_at != nil then
      ids[#ids + 1] = id
    end
  end

  return ids
end

--- Writes the rows whose last write has failed and then the constraints, see
-- `StaticEnts:save_constraints`: the end of a save.
function StaticEnts:finish_save()
  for id in pairs(dirty) do
    local record = records[id]

    if record then
      self:save_record(record)
    else
      dirty[id] = nil
    end
  end

  self:save_constraints()
end

--- Writes what has changed, all at once: inserts the rows of persistent entities of a
-- whitelisted class that have none, such as the entities that code makes persistent, updates
-- the rows whose entity has changed, writes again the rows whose last write has failed and then
-- writes the constraints, see `StaticEnts:save_constraints`. Ends a save that is spread over
-- ticks. Does nothing until the data of the server has loaded.
function StaticEnts:save()
  if !Flux.data_loaded then return end

  self.save_queue = nil
  timer.Remove('fl_static_save')

  for _, entity in ents.Iterator() do
    if entity:GetPersistent() and self:is_whitelisted(entity:GetClass()) then
      self:save_entity(entity)
    end
  end

  self:finish_save()
end

do
  --- Checks the entities of a save that is spread over ticks until the time of this tick is used
  -- up, and ends the save once they are all checked.
  local function save_step()
    local queue = StaticEnts.save_queue

    if !queue then
      timer.Remove('fl_static_save')

      return
    end

    local position, count = StaticEnts.save_position, #queue
    local deadline = SysTime() + save_budget

    while position <= count do
      local entity = queue[position]

      position += 1

      if IsValid(entity) and entity:GetPersistent() then
        StaticEnts:save_entity(entity)
      end

      if SysTime() >= deadline then break end
    end

    StaticEnts.save_position = position

    if position > count then
      StaticEnts.save_queue = nil
      timer.Remove('fl_static_save')

      StaticEnts:finish_save()
    end
  end

  --- Writes what has changed as `StaticEnts:save` does, but checks the entities a few at a time
  -- over the following ticks, about two milliseconds per tick, and writes the failed rows and the
  -- constraints once all of them are checked. Does nothing while such a save is running or until
  -- the data of the server has loaded. A save that is done all at once ends this one.
  function StaticEnts:save_gradually()
    if !Flux.data_loaded or self.save_queue then return end

    local queue = {}

    for _, entity in ents.Iterator() do
      if entity:GetPersistent() and self:is_whitelisted(entity:GetClass()) then
        queue[#queue + 1] = entity
      end
    end

    self.save_queue = queue
    self.save_position = 1

    timer.Create('fl_static_save', 0, 0, save_step)
  end
end
