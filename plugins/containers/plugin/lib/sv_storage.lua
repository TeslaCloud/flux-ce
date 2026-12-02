--- The rows of the containers and of their balances. A container that has been given a number
-- (`Containers:get_container_id`) is a static entity, and its row in the `containers` table has
-- that number for its id and names the row of the static entity. The rows are loaded once per map,
-- with their balances, into `Containers.records` (container id to `Container`, whose `balances`
-- field maps currency ids to amounts), the removed static entities included, and applied to the
-- props whenever they are spawned. The name, the message and the password of a container are
-- written when they change; a balance is written a second after it has changed, or right away
-- with `Containers:save_balance`. A write that fails is printed and done again with the next data
-- save. Nothing is written until the data of the server has loaded (`Flux.data_loaded`).

if !Containers then
  PLUGIN:set_global('Containers')
end

local pairs = pairs
local ipairs = ipairs

local records = Containers.records or {}
local by_static_id = Containers.by_static_id or {}
local dirty = Containers.dirty or {}
local unsaved_balances = Containers.unsaved_balances or {}
Containers.records = records
Containers.by_static_id = by_static_id
Containers.dirty = dirty
Containers.unsaved_balances = unsaved_balances

const chunk_size = 500
const balance_delay = 1

--- Writes the row of a container now. A row whose write fails is written again with the next
-- data save.
-- @param record [Container]
function Containers:save_record(record)
  local id = record.id

  dirty[id] = nil

  record:save(function(success, error_text)
    if success then return end

    dirty[id] = true

    ErrorNoHalt('Containers - The row of container #'..id..' could not be written: '..tostring(error_text)..'\n')
  end)
end

--- Copies the name, the message and the password of a container prop to its row.
-- @param record [Container]
-- @param entity [Entity]
local function assign(record, entity)
  record.name = entity.container_name
  record.message = entity.container_message
  record.password_hash = entity.container_password_hash
  record.password_salt = entity.container_password_salt
end

--- Inserts the row of a container prop whose static entity has its row, and then its balances.
-- A container whose insert fails is inserted again with the next data save.
-- @param entity [Entity]
function Containers:insert_container(entity)
  local record = Container.new()
  local id = entity.container_id

  record.id = id
  record.static_entity_id = entity.static_id
  record.container_currencies = nil
  record.balances = {}

  for currency_id, amount in pairs(istable(entity.currencies) and entity.currencies or {}) do
    record.balances[currency_id] = amount
  end

  assign(record, entity)

  records[id] = record
  by_static_id[record.static_entity_id] = record

  record:save(function(success, error_text)
    if !success then
      records[id] = nil
      by_static_id[record.static_entity_id] = nil

      ErrorNoHalt('Containers - Container #'..id..' could not be inserted: '..tostring(error_text)..'\n')

      return
    end

    for currency_id in pairs(record.balances) do
      self:save_balance(id, currency_id)
    end
  end)
end

--- Loads the containers of the static entities of the map with their balances, once per map:
-- called when the static entities have been spawned for the first time, while the adapter is in
-- sync mode. A query that fails aborts the data load.
-- @return [Boolean whether the containers are loaded]
function Containers:load_records()
  if self.records_loaded then return true end

  local ids = table.GetKeys(StaticEnts.records)
  local failed = false

  local function add(rows)
    for _, record in ipairs(rows) do
      local balances = {}

      for _, balance in ipairs(record.container_currencies or {}) do
        balances[balance.currency_id] = balance.amount
      end

      record.container_currencies = nil
      record.balances = balances

      records[record.id] = record
      by_static_id[record.static_entity_id] = record
    end
  end

  local function fail(error_text)
    failed = true

    Flux.abort_data_load('the containers could not be loaded: '..tostring(error_text))
  end

  for i = 1, #ids, chunk_size do
    local chunk = table.slice(ids, i, i + chunk_size - 1)

    Container:where({ static_entity_id = chunk }):preload('container_currencies'):get(add):on_error(fail):fetch()

    if failed then
      table.Empty(records)
      table.Empty(by_static_id)

      return false
    end
  end

  self.records_loaded = true

  return true
end

--- Returns the row of the container whose prop is a static entity.
-- @param static_id [Number row id of the static entity]
-- @return [Container the row, nil if the static entity is no container]
function Containers:find_record(static_id)
  return by_static_id[static_id]
end

--- Checks whether the static entity of a container is removed. Its row, its balances and its
-- items are kept until the static entity is deleted for good.
-- @param container_id [Number]
-- @return [Boolean]
function Containers:is_removed(container_id)
  local record = records[container_id]

  return record != nil and StaticEnts.records[record.static_entity_id]?.deleted_at != nil
end

--- Gives a container prop that has been spawned from its static entity what its row holds: its
-- number, its name, its message, its password and its balances, and networks them.
-- @param entity [Entity the container prop]
-- @param record [Container]
function Containers:apply_record(entity, record)
  entity.container_id = record.id
  entity.container_name = record.name
  entity.container_message = record.message
  entity.container_password_hash = record.password_hash
  entity.container_password_salt = record.password_salt

  if !table.IsEmpty(record.balances) then
    entity.currencies = table.Copy(record.balances)
    entity:set_nv('fl_currencies', entity.currencies)
  end

  self:update_netvars(entity)
end

--- Writes the row of a container now: its name, its message and its password. A container prop
-- without a number gets one, and one that is no static entity yet is made static with
-- `StaticEnts:save_entity`, whose StaticEntityAdded hook inserts the row of the container once
-- the row of the static entity is there. Does nothing until the data of the server has loaded.
-- @param entity [Entity the container prop]
function Containers:save_container(entity)
  if !Flux.data_loaded then return end

  local id = entity.container_id

  if !id then
    id = Item.generate_id()

    if !id then return end

    entity.container_id = id
  end

  local record = records[id]

  if record then
    assign(record, entity)
    self:save_record(record)
  elseif StaticEnts:get_static_id(entity) then
    self:insert_container(entity)
  else
    StaticEnts:save_entity(entity)
  end
end

--- Remembers the changed balance of a container in a currency and writes it a second from now, so
-- that the changes of that second are written once. A container without a row writes its
-- balances when its row is inserted. Nothing is written until the data of the server has loaded.
-- @param container_id [Number]
-- @param currency_id [String]
-- @param amount [Number the balance it has changed to]
function Containers:queue_balance(container_id, currency_id, amount)
  local record = records[container_id]

  if !record then return end

  local unsaved = unsaved_balances[container_id] or {}

  record.balances[currency_id] = amount
  unsaved[currency_id] = true
  unsaved_balances[container_id] = unsaved

  timer.Create('fl_container_balance_'..container_id..'_'..currency_id, balance_delay, 1, function()
    self:save_balance(container_id, currency_id)
  end)
end

--- Writes the balance of a container in a currency now, with one upsert of its row of
-- `container_currencies`, and cancels the write that `Containers:queue_balance` has queued for
-- it. This is the only place that writes a balance of a container; the SaveEntityMoney handler
-- calls it inside the transaction that writes money moved between a container and another
-- holder. A balance whose write fails is written again with the next data save. Does nothing
-- until the data of the server has loaded.
-- @param container_id [Number]
-- @param currency_id [String]
function Containers:save_balance(container_id, currency_id)
  if !Flux.data_loaded then return end

  timer.Remove('fl_container_balance_'..container_id..'_'..currency_id)

  local record = records[container_id]
  local unsaved = unsaved_balances[container_id]

  if unsaved then
    unsaved[currency_id] = nil
  end

  if !record then return end

  local attributes = {
    container_id = container_id,
    currency_id = currency_id,
    amount = record.balances[currency_id] or 0
  }

  ContainerCurrency:upsert(attributes, { unique_by = { 'container_id', 'currency_id' }, returning = false }, nil,
    function(error_text)
      local failed = unsaved_balances[container_id] or {}

      failed[currency_id] = true
      unsaved_balances[container_id] = failed

      ErrorNoHalt('Containers - The balance of container #'..container_id..' in '..currency_id
        ..' could not be written: '..tostring(error_text)..'\n')
    end)
end

--- Writes what has not been written: the rows and balances whose write is queued or has failed,
-- and the rows of the static container props that have none.
function Containers:save()
  for id in pairs(dirty) do
    local record = records[id]

    if record then
      self:save_record(record)
    else
      dirty[id] = nil
    end
  end

  for _, container_id in ipairs(table.GetKeys(unsaved_balances)) do
    local currencies = unsaved_balances[container_id]

    unsaved_balances[container_id] = nil

    for currency_id in pairs(currencies) do
      self:save_balance(container_id, currency_id)
    end
  end

  for _, entity in ents.Iterator() do
    local id = entity.container_id

    if id and !records[id] and self:is_container(entity) and StaticEnts:get_static_id(entity) then
      self:insert_container(entity)
    end
  end
end

--- Forgets the row of a container whose static entity has been deleted for good, along with its
-- balances, which the database has deleted with it.
-- @param record [Container]
function Containers:forget_record(record)
  local id = record.id

  for currency_id in pairs(record.balances) do
    timer.Remove('fl_container_balance_'..id..'_'..currency_id)
  end

  records[id] = nil
  by_static_id[record.static_entity_id] = nil
  dirty[id] = nil
  unsaved_balances[id] = nil
end
