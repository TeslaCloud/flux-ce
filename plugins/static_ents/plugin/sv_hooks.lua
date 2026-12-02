--- Server side of the Static Entities plugin: turns Sandbox's own persistence off, loads the
-- static entities when the framework loads its data, writes them when it saves its data and
-- before a map cleanup, spawns them again after it, marks the row of a static entity that is
-- removed and handles the requests to make an entity static.

hook.Remove('ShutDown', 'SavePersistenceOnShutdown')
hook.Remove('PersistenceSave', 'PersistenceSave')
hook.Remove('PersistenceLoad', 'PersistenceLoad')
hook.Remove('InitPostEntity', 'PersistenceInit')

--- Loads the rows of the static entities of the map and runs the PersistenceLoad hook, which
-- spawns them. A failed load aborts the data load and spawns nothing.
function StaticEnts:LoadData()
  if !self:load_records() then return end

  --- Sandbox's `PersistenceLoad` hook, run by the plugin in place of Sandbox when the
  -- framework loads its data (`LoadData`) and again after a map cleanup.
  -- Handlers spawn what they have saved; the plugin's own handler spawns the static entities.
  hook.Run('PersistenceLoad')
end

--- Writes the static entities right before the map is cleaned up and waits for the database to
-- finish, so that every static entity has its row when the map is spawned again from memory.
-- The entities that the cleanup removes keep their rows as they are.
function StaticEnts:PreCleanupMap()
  hook.Run('PersistenceSave')

  if Flux.data_loaded then
    ActiveRecord.drain()
  end

  self.cleaning_up = true
end

--- Spawns the static entities again once the map has been cleaned up, which removes them.
function StaticEnts:PostCleanupMap()
  self.cleaning_up = nil

  hook.Run('PersistenceLoad')
end

--- Writes what has changed of the static entities, see `StaticEnts:flush`. Runs the
-- PreSavePersistence hook first and the PostSavePersistence hook once the writes have been
-- started. Does nothing until the data of the server has loaded.
function StaticEnts:PersistenceSave()
  if !Flux.data_loaded then return end

  --- Called on the server right before the static entities are written, so that plugins can
  -- prepare their entities for it.
  hook.Run('PreSavePersistence')

  self:flush()

  --- Called on the server right after the writes of the static entities have been started, so
  -- that plugins can undo what they did to their entities in `PreSavePersistence`.
  hook.Run('PostSavePersistence')
end

--- Spawns the static entities of the map from the rows in memory.
function StaticEnts:PersistenceLoad()
  if !self.records_loaded then return end

  self:spawn_records(table.GetKeys(self.records))
end

--- Marks the row of a static entity that is removed from the world as removed, unless the
-- server is shutting down, the map is being cleaned up or the data of the server has not
-- loaded. Who removed it is not known here.
-- @param entity [Entity]
function StaticEnts:EntityRemoved(entity)
  if Flux.shutting_down or self.cleaning_up or !Flux.data_loaded then return end

  if entity.static_id or self.inserting[entity] then
    self:remove(entity)
  end
end

--- Makes the entity the player is looking at static, or removes its static status, and
-- notifies the player about the outcome. The entity's class has to be whitelisted and the
-- player needs the 'static' permission of the command or the 'static_tool' permission of the tool.
-- @param actor [Player]
-- @param is_static [Boolean true to make the entity static, false to make it unstatic]
function StaticEnts:PlayerSetEntityStatic(actor, is_static)
  if !actor:can('static') and !actor:can('static_tool') then
    actor:notify('error.no_permission')
    return
  end

  local trace = actor:GetEyeTraceNoCursor()
  local entity = trace.Entity

  if !IsValid(entity) then
    actor:notify('error.not_valid_entity')
    return
  end

  if !self:is_whitelisted(entity:GetClass()) then
    actor:notify('error.cannot_static_this')
    return
  end

  local ent_static = entity:GetPersistent()

  if is_static and ent_static then
    actor:notify('error.already_static')
    return
  elseif !is_static and !ent_static then
    actor:notify('error.not_static')
    return
  end

  if is_static then
    self:save(entity)
  else
    self:remove(entity, actor)
  end

  actor:notify(is_static ? 'notification.static.added' : 'notification.static.removed')
end

--- Runs the PersistenceSave hook whenever the framework saves its data, which it also does
-- when the server shuts down or changes the map.
function StaticEnts:SaveData()
  --- Sandbox's `PersistenceSave` hook, run by the plugin in place of Sandbox whenever the
  -- framework saves its data, the shutdown included, and right before a map cleanup.
  -- Handlers save their persistent entities; the plugin's own handler writes the static
  -- entities.
  hook.Run('PersistenceSave')
end
