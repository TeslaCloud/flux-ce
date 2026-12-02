--- Server-side hooks of the Containers plugin: they play the sounds of containers, make
-- container props static, give the containers what their rows hold and the items that are
-- loaded for them, keep their fields out of the copies of the static entities, deal with the
-- inventory and the items of a container that is removed or deleted for good, keep the items
-- of the containers through a map cleanup and write the balances that have changed.

local copied_fields = {
  'container_id', 'container_name', 'container_message', 'container_password_hash', 'container_password_salt',
  'currencies', 'inventory'
}

--- Closes the inventory of an entity for everyone who views it and deletes the inventory from
-- the server cache.
-- @param inventory=nil [Inventory]
local function close_inventory(inventory)
  if !inventory then return end

  for _, receiver in ipairs(inventory.receivers) do
    if IsValid(receiver) then
      Cable.send(receiver, 'fl_inventory_close')
    end
  end

  Inventories.stored[inventory.id] = nil
end

--- Closes the inventory of a removed entity for everyone who views it and deletes the
-- inventory from the server cache. If the entity is a container, its items are destroyed
-- or dropped on the ground as well, unless the container keeps them: while the map is
-- unloading or being cleaned up, and when the container has a row, whose static entity is
-- marked as removed; such items wait for the container to come back or to be deleted for good.
-- @param entity [Entity]
-- @see [Containers#handle_removal]
function Containers:EntityRemoved(entity)
  local inventory = entity.inventory

  close_inventory(inventory)

  if !self:is_container(entity) then return end

  local container_id = entity.container_id
  local item_ids = inventory and inventory:get_items_ids() or {}

  for _, item_obj in ipairs(self:get_pending_items(container_id)) do
    item_ids[#item_ids + 1] = item_obj.instance_id
  end

  if container_id and (Flux.shutting_down or self.cleaning_up or self.records[container_id]) then
    local kept = {}

    for _, instance_id in ipairs(item_ids) do
      local item_obj = Item.find_instance_by_id(instance_id)

      if item_obj and item_obj.container_id == container_id then
        item_obj.inventory_id = nil
        kept[#kept + 1] = item_obj
      end
    end

    self.pending[container_id] = kept

    return
  end

  self:handle_removal(container_id, entity:WorldSpaceCenter(), inventory, item_ids, entity.currencies)
end

--- Gives the containers of the map the items that have been loaded for them. Containers
-- that are not there yet get them once they are.
-- @param items [List<Item>]
function Containers:MapItemsLoaded(items)
  local by_container = {}

  for _, item_obj in ipairs(items) do
    local container_id = item_obj.container_id

    if container_id and !item_obj.inventory_id then
      local list = by_container[container_id] or {}

      list[#list + 1] = item_obj
      by_container[container_id] = list
    end
  end

  for container_id, list in pairs(by_container) do
    self:add_pending_items(container_id, list)
  end

  self:claim_pending_items()
  self:release_unclaimed_items_later()
end

--- Creates the inventory of every container that has loaded items waiting for it, which
-- puts the items into it.
function Containers:claim_pending_items()
  if table.IsEmpty(self.pending) then return end

  for _, entity in ents.Iterator() do
    if entity.container_id and self.pending[entity.container_id] and self:is_container(entity) then
      self:get_inventory(entity)
    end
  end
end

--- Marks that the map is being cleaned up, so that the items of the containers that the
-- cleanup removes are left alone: the static props are spawned again right after the cleanup,
-- and their items, which stay saved as being in them, come back with them.
function Containers:PreCleanupMap()
  self.cleaning_up = true
end

--- Ends the map cleanup, after which removed containers lose their items again.
function Containers:PostCleanupMap()
  self.cleaning_up = nil

  self:release_unclaimed_items_later()
end

--- Loads the containers of the map the first time the static entities are spawned, gives the
-- spawned container props what their rows hold and the items that have been loaded for them.
-- A failed load aborts the data load.
-- @param entities [Map<Number, Entity> the spawned static entities by row id]
function Containers:StaticEntitiesLoaded(entities)
  if !self:load_records() then return end

  for static_id, entity in pairs(entities) do
    local record = self:find_record(static_id)

    if record and self:is_container(entity) then
      self:apply_record(entity, record)
    end
  end

  self:claim_pending_items()
end

--- Inserts the row of a container prop that has a number once its static entity has its row.
-- @param entity [Entity the static entity]
-- @param _id [Number the row id of the static entity]
function Containers:StaticEntityAdded(entity, _id)
  if entity.container_id and self:is_container(entity) then
    self:save_container(entity)
  end
end

--- Deals with a container whose static entity has been deleted for good, as with a container
-- that is removed: its items are spilled or destroyed and the ContainerRemoved hook runs, with
-- its money. Its row and its balances have been deleted with the static entity. A container
-- prop that is still in the world as an ordinary prop spills its items where it stands and
-- becomes an empty container without a number, name, message, password or money.
-- @param id [Number the row id of the static entity]
-- @param static_record [StaticEntity the deleted row of the static entity]
-- @param entity=nil [Entity the prop that was made unstatic, if it is still in the world]
function Containers:StaticEntityDeleted(id, static_record, entity)
  local record = self:find_record(id)

  if !record then return end

  local container_id = record.id
  local origin = Vector(static_record.pos_x, static_record.pos_y, static_record.pos_z)
  local inventory, balances = nil, record.balances
  local item_ids = {}

  self:forget_record(record)

  if IsValid(entity) and entity.container_id == container_id and self:is_container(entity) then
    inventory = entity.inventory
    balances = entity.currencies
    origin = entity:WorldSpaceCenter()
    item_ids = inventory and inventory:get_items_ids() or {}

    close_inventory(inventory)

    for _, field in ipairs(copied_fields) do
      entity[field] = nil
    end

    entity:set_nv('fl_currencies', nil)
    self:update_netvars(entity)
  end

  for _, item_obj in ipairs(self:get_pending_items(container_id)) do
    item_ids[#item_ids + 1] = item_obj.instance_id
  end

  self.pending[container_id] = nil

  self:handle_removal(container_id, origin, inventory, item_ids, balances)
end

--- Keeps what the rows of a container hold, its inventory and its money out of the copy of its
-- static entity.
-- @param entity [Entity the static entity]
-- @param data [Map the copy, changed in place]
function Containers:AdjustStaticEntityCopy(entity, data)
  if !self:is_container(entity) then return end

  for _, field in ipairs(copied_fields) do
    data[field] = nil
  end
end

--- Makes the spawned prop a static container if its model is a container: it gets its number
-- and is made static, see `Containers:save_container`.
-- @param _actor [Player]
-- @param model [String]
-- @param entity [Entity]
function Containers:PlayerSpawnedProp(_actor, model, entity)
  if self:find(model) then
    self:get_container_id(entity)
  end
end

--- Plays the closing sound of the container when its inventory gets closed.
-- @param _actor [Player]
-- @param inventory [Inventory]
function Containers:InventoryClosed(_actor, inventory)
  local entity = inventory.owner

  if IsValid(entity) then
    local container_data = self:find(entity:GetModel())

    if container_data and container_data.close_sound then
      entity:EmitSound(container_data.close_sound, 55)
    end
  end
end

--- Writes the rows and the balances of the containers that have not been written.
function Containers:SaveData()
  self:flush()
end

--- Allows the containers, physics props with a container model, to contain money.
-- @param object [Entity]
-- @return [Boolean true if the entity is a container, nil otherwise]
function Containers:CanEntityContainMoney(object)
  if self:is_container(object) then
    return true
  end
end

--- Writes the balance of a container in a currency now, inside the transaction that writes
-- money moved between the container and another holder, see `Containers:save_balance`. A
-- container without a number writes nothing here: it gets one when its money changes, and its
-- balances are written with its row.
-- @param entity [Entity the holder that is not a player]
-- @param currency [String currency ID in lower case]
function Containers:SaveEntityMoney(entity, currency)
  local container_id = entity.container_id

  if container_id and self:is_container(entity) then
    self:save_balance(container_id, currency)
  end
end

--- Remembers the changed balance of a container and writes it a second later, see
-- `Containers:queue_balance`. A container without a number gets one, and with it a row.
-- @param entity [Entity the entity whose balance has changed]
-- @param currency [String currency ID]
-- @param value [Number the amount it has changed to]
function Containers:EntityMoneyChanged(entity, currency, value)
  if self:is_container(entity) then
    self:queue_balance(self:get_container_id(entity), currency, value)
  end
end
