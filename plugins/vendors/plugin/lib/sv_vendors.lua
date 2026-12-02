--- Life of vendors on the map and their rows in the database: creating, changing, moving and
-- removing them, loading them and spawning them again after a map cleanup.
--
-- Every vendor has a `Vendor` row in the `vendors` table of its map, with a `VendorItem` row for
-- every item it sells or buys and a `VendorFaction` row for every faction that may trade with
-- it. The records of the map are kept in `Vendors.records` as the working copy of the rows, each
-- with the settings of the vendor in its `vendor_data` field and its entity in `entity`; the
-- entity has its record in its `vendor_record` field. The vendors of the map are loaded and
-- spawned once, when the data loads. A vendor keeps the currency of its row even when that
-- currency is not registered, and refuses to trade until it is.
--
-- `Vendors:create` inserts the vendor with its items and factions, and `Vendors:apply` writes
-- the vendor and the item and faction rows that have changed, each in one transaction;
-- `Vendors:move` and a drop from the physics gun write where the vendor stands
-- (`Vendors:save_position`), a trade writes its money and stock (`Vendors:save_trade`), and a
-- vendor that is removed, but not by a map cleanup or the shutdown of the server, has its row
-- deleted. A write that fails is printed and the vendor is written in full by the next flush
-- (`Vendors:flush`), which also writes where a vendor stands if it has been moved otherwise.

if !Vendors then
  PLUGIN:set_global('Vendors')
end

local IsValid = IsValid
local ipairs = ipairs
local pairs = pairs

local records = Vendors.records or {}
Vendors.records = records

--- Prints that a write of the Vendors plugin has failed.
-- @param what [String what could not be written]
-- @param error_text [String]
local function report_failure(what, error_text)
  ErrorNoHalt('Vendors - '..what..' could not be written: '..tostring(error_text)..'\n')
end

--- Copies where a vendor stands and its settings into its record.
-- @param record [Vendor]
-- @param vendor [Entity]
local function copy_columns(record, vendor)
  local data = vendor.vendor_data
  local position = vendor:GetPos()
  local angles = vendor:GetAngles()

  record.pos_x, record.pos_y, record.pos_z = position.x, position.y, position.z
  record.pitch, record.yaw, record.roll = angles.p, angles.y, angles.r
  record.name = data.name
  record.description = data.description
  record.model = data.model
  record.animation = data.animation
  record.currency_id = data.currency
  record.money = data.money or nil
  record.buy_rate = data.buy_rate
  record.phrases = data.phrases
  record.vendor_data = data
end

--- Builds the item rows of vendor settings, by item ID.
-- @param vendor_id [Number]
-- @param data [Map vendor settings]
-- @return [Map item ID to the column values of its row]
local function item_rows(vendor_id, data)
  local null = ActiveRecord.null
  local rows = {}

  for template_id, entry in pairs(data.sells) do
    rows[template_id] = {
      vendor_id = vendor_id,
      template_id = template_id,
      sells = true,
      sell_price = entry.price or null,
      stock = entry.stock or null,
      buys = false,
      buy_price = null
    }
  end

  for template_id, entry in pairs(data.buys) do
    local row = rows[template_id] or {
      vendor_id = vendor_id,
      template_id = template_id,
      sells = false,
      sell_price = null,
      stock = null
    }

    row.buys = true
    row.buy_price = entry.price or null
    rows[template_id] = row
  end

  return rows
end

--- Builds the faction rows of vendor settings, by faction ID.
-- @param vendor_id [Number]
-- @param data [Map vendor settings]
-- @return [Map faction ID to the column values of its row]
local function faction_rows(vendor_id, data)
  local rows = {}

  for faction_id in pairs(data.factions) do
    rows[faction_id] = { vendor_id = vendor_id, faction_id = faction_id }
  end

  return rows
end

--- Checks whether two rows have the same column values.
-- @param row [Map]
-- @param other=nil [Map]
-- @return [Boolean]
local function same_row(row, other)
  if !other then return false end

  for column, value in pairs(row) do
    if other[column] != value then return false end
  end

  return true
end

--- Writes the item or faction rows of a vendor: the rows that differ from those of the settings
-- it had are upserted and the rows that it does not have anymore deleted. Without the settings
-- it had, every row is upserted and every other row of the vendor deleted.
-- @param model [ActiveRecord::Base VendorItem or VendorFaction]
-- @param key [String the column that tells the rows of a vendor apart]
-- @param vendor_id [Number]
-- @param rows [Map the rows of the settings of the vendor, by key]
-- @param old_rows=nil [Map the rows of the settings it had, by key]
local function write_rows(model, key, vendor_id, rows, old_rows)
  local upserts = {}

  for _, row in SortedPairs(rows) do
    if !old_rows or !same_row(row, old_rows[row[key]]) then
      upserts[#upserts + 1] = row
    end
  end

  if old_rows then
    local removed = {}

    for old_key in pairs(old_rows) do
      if !rows[old_key] then
        removed[#removed + 1] = old_key
      end
    end

    if #removed > 0 then
      model:where({ vendor_id = vendor_id, [key] = removed }):delete_all()
    end
  else
    model:where('vendor_id', vendor_id):where_not(key, table.GetKeys(rows)):delete_all()
  end

  if #upserts > 0 then
    model:upsert_all(upserts, { unique_by = { 'vendor_id', key } })
  end
end

--- Writes a vendor in one transaction: inserts or updates its row and writes its item and
-- faction rows, those that differ from the settings it had or, without them, all of them. A
-- vendor whose last write has failed or that has no row yet is written in full. The
-- transaction rolls back if the row has no ID once it is saved. If the transaction rolls back,
-- the failure is printed and the vendor is written in full by the next flush. Does nothing for
-- a vendor that has no record.
-- @param vendor [Entity]
-- @param old_data=nil [Map the settings that the vendor had before the change to write]
function Vendors:save_vendor(vendor, old_data)
  local record = vendor.vendor_record

  if !record then return end

  if record.dirty or !record.fetched then
    old_data = nil
  end

  local inserting = !record.fetched

  copy_columns(record, vendor)

  record.dirty = true

  --- Prints the failure and leaves the vendor to the next flush, without the row that the
  -- transaction has inserted.
  -- @param error_text [String]
  local function rolled_back(error_text)
    if inserting then
      record.id = nil
      record.fetched = false
    end

    report_failure('Vendor '..record.name, error_text)
  end

  local ran = false
  local _committed, error_text = Vendor:transaction(function(transaction)
    ran = true

    record:save()

    local id = record.id

    if !id then
      error('the row has no ID to write the items and factions with')
    end

    local data = record.vendor_data

    write_rows(VendorItem, 'template_id', id, item_rows(id, data), old_data and item_rows(id, old_data))
    write_rows(VendorFaction, 'faction_id', id, faction_rows(id, data), old_data and faction_rows(id, old_data))

    transaction:after_commit(function()
      record.dirty = nil
    end)

    transaction:after_rollback(rolled_back)
  end)

  if !ran then
    rolled_back(error_text)
  end
end

--- Writes what a trade changes on the side of a vendor: its money pool, unless it has
-- unlimited money, and the stock of an item, if one is given and its stock is limited. Issues
-- its statements in the transaction that is open, which writes the other side of the trade. A
-- vendor that has no row yet is marked to be written in full by the next flush instead.
-- @param vendor [Entity]
-- @param item_id=nil [String ID of the item whose stock has changed]
function Vendors:save_trade(vendor, item_id)
  local record = vendor.vendor_record

  if !record then return end

  if !record.id then
    record.dirty = true

    return
  end

  local data = vendor.vendor_data
  local entry = item_id and data.sells[item_id]

  if data.money then
    Vendor:where('id', record.id):update_all({ money = data.money })
  end

  if entry and entry.stock then
    VendorItem:where({ vendor_id = record.id, template_id = item_id }):update_all({ stock = entry.stock })
  end
end

--- Spawns the entity of a vendor record where it stands, with the settings of the record, and
-- ties the two together.
-- @param record [Vendor]
-- @param position [Vector]
-- @param angles [Angle]
-- @return [Entity the vendor, or nil if the entity could not be created]
local function spawn_vendor(record, position, angles)
  local vendor = ents.Create(Vendors.entity_class)

  if !IsValid(vendor) then return end

  local data = record.vendor_data

  vendor.vendor_data = data
  vendor.vendor_record = record
  record.entity = vendor

  vendor:SetModel(data.model)
  vendor:SetPos(position)
  vendor:SetAngles(angles)
  vendor:Spawn()
  vendor:set_vendor_data(data)

  return vendor
end

--- Spawns the entity of a record that has been loaded or that a map cleanup has removed.
-- @param record [Vendor]
local function spawn_record(record)
  spawn_vendor(record, Vector(record.pos_x, record.pos_y, record.pos_z), Angle(record.pitch, record.yaw, record.roll))
end

--- Creates a vendor and inserts its row with its items and factions.
-- ```
-- local vendor = Vendors:create(trace.HitPos, Angle(0, 90, 0), {
--   name = 'Grocer',
--   sells = { canned_food = { price = 15, stock = 20 } },
--   buys = { canned_food = { price = false } }
-- })
-- ```
-- @param position [Vector where the vendor stands]
-- @param angles=Angle(0, 0, 0) [Angle]
-- @param data=nil [Map vendor settings; whatever is left out gets its default]
-- @return [Entity the vendor, or nil if the entity could not be created]
-- @see [Vendors#sanitize]
function Vendors:create(position, angles, data)
  local record = Vendor.new()
    record.map = game.GetMap()
    record.vendor_items = nil
    record.vendor_factions = nil
    record.vendor_data = self:sanitize(data)

  local vendor = spawn_vendor(record, position, angles or Angle(0, 0, 0))

  if !IsValid(vendor) then return end

  records[record] = true

  self:save_vendor(vendor)

  return vendor
end

--- Changes the settings of a vendor, writes them and sends the prices and stock that follow
-- from them to its customers.
-- @param vendor [Entity]
-- @param data [Map the settings to change; whatever is left out stays as it is]
-- @return [Map the settings of the vendor after the change, or nil if it is not a vendor]
-- @see [Vendors#sanitize]
function Vendors:apply(vendor, data)
  if !self:is_vendor(vendor) then return end

  local old_data = vendor.vendor_data

  data = self:sanitize(data, old_data)

  vendor:set_vendor_data(data)

  self:save_vendor(vendor, old_data)
  self:update_customers(vendor)

  return data
end

--- Moves a vendor to another spot and writes its row. Its customers stop trading once they are
-- out of reach.
-- @param vendor [Entity]
-- @param position [Vector where the vendor is going to stand]
-- @param angles=nil [Angle new angles; the vendor keeps its own if nil]
-- @return [Boolean false if it is not a vendor]
function Vendors:move(vendor, position, angles)
  if !self:is_vendor(vendor) then return false end

  vendor:SetPos(position)

  if angles then
    vendor:SetAngles(angles)
  end

  vendor:setup_physics()

  self:save_position(vendor)

  return true
end

--- Writes the row of a vendor with the place where it stands, unless it has none yet, in which
-- case the next flush writes the vendor in full. A failed write is printed and the vendor is
-- written in full by the next flush.
-- @param vendor [Entity]
function Vendors:save_position(vendor)
  local record = vendor.vendor_record

  if !record then return end

  copy_columns(record, vendor)

  if !record.id then
    record.dirty = true

    return
  end

  record:save(function(success, error_text)
    if !success then
      record.dirty = true

      report_failure('The position of vendor '..record.id, error_text)
    end
  end)
end

--- Checks whether a vendor stands more than a unit away from where its record says, or is
-- turned by more than a degree, beyond what storing the numbers rounds away.
-- @param record [Vendor]
-- @param vendor [Entity]
-- @return [Boolean]
local function position_changed(record, vendor)
  local position = vendor:GetPos()
  local angles = vendor:GetAngles()
  local dx, dy, dz = position.x - record.pos_x, position.y - record.pos_y, position.z - record.pos_z

  return dx * dx + dy * dy + dz * dz > 1
    or math.abs(math.angle_difference(angles.p, record.pitch)) > 1
    or math.abs(math.angle_difference(angles.y, record.yaw)) > 1
    or math.abs(math.angle_difference(angles.r, record.roll)) > 1
end

--- Removes a vendor from the map and closes the trade panel of its customers. Its row is deleted
-- once the entity is gone (see `Vendors:vendor_removed`).
-- @param vendor [Entity]
-- @return [Boolean false if it is not a vendor]
function Vendors:remove(vendor)
  if !self:is_vendor(vendor) then return false end

  for _, customer in ipairs(self:get_customers(vendor)) do
    self:close(customer, false, true)
  end

  vendor:Remove()

  return true
end

--- Deletes the row of a vendor record and forgets the record once it is gone. A record that has
-- no row is forgotten at once, and a failed delete is tried again by the next flush.
-- @param record [Vendor]
local function delete_record(record)
  record.removed = true
  record.dirty = nil

  if !record.id then
    records[record] = nil

    return
  end

  Vendor:where('id', record.id):delete_all(function()
    records[record] = nil
  end, function(error_text)
    record.dirty = true

    report_failure('The deletion of vendor '..record.id, error_text)
  end)
end

--- Deletes the row of a vendor that has been removed from the map for any reason but a map
-- cleanup or the shutdown of the server.
-- @param vendor [Entity]
function Vendors:vendor_removed(vendor)
  local record = vendor.vendor_record

  if !record or record.entity != vendor then return end

  record.entity = nil

  if Flux.shutting_down or self.cleaning_up then return end

  delete_record(record)
end

--- Builds the settings of a vendor out of its loaded row and its items and factions, in the form
-- that `Vendors:sanitize` takes.
-- @param record [Vendor]
-- @return [Map]
local function build_data(record)
  local sells, buys, factions = {}, {}, {}

  for _, item in ipairs(record.vendor_items or {}) do
    if item.sells then
      sells[item.template_id] = { price = item.sell_price ?? false, stock = item.stock ?? false }
    end

    if item.buys then
      buys[item.template_id] = { price = item.buy_price ?? false }
    end
  end

  for _, faction in ipairs(record.vendor_factions or {}) do
    factions[faction.faction_id] = true
  end

  return {
    name = record.name,
    description = record.description,
    model = record.model,
    animation = record.animation,
    currency = record.currency_id,
    money = record.money ?? false,
    buy_rate = record.buy_rate,
    sells = sells,
    buys = buys,
    factions = factions,
    phrases = record.phrases
  }
end

--- Loads the vendors of the map with their items and factions and spawns them. A failed query
-- aborts the data load.
function Vendors:load()
  Vendor:where('map', game.GetMap()):preload('vendor_items', 'vendor_factions'):get(function(loaded)
    for _, record in ipairs(loaded) do
      local data = self:sanitize(build_data(record))
      local currency = record.currency_id

      if isstring(currency) and currency != '' then
        data.currency = currency
      end

      record.vendor_data = data
      record.vendor_items = nil
      record.vendor_factions = nil
      records[record] = true

      spawn_record(record)
    end
  end):on_error(function(error_text)
    Flux.abort_data_load('the vendors could not be loaded: '..tostring(error_text))
  end):fetch()
end

--- Spawns the vendors that a map cleanup has removed, each record once.
function Vendors:respawn()
  for record in pairs(records) do
    local vendor = record.entity

    if !record.removed and (!IsValid(vendor) or vendor:IsMarkedForDeletion()) then
      record.entity = nil

      spawn_record(record)
    end
  end
end

--- Writes the vendors whose last write has failed, in full, deletes again the rows whose
-- deletion has failed, and writes where the vendors stand that have been moved without
-- `Vendors:move`.
function Vendors:flush()
  for record in pairs(records) do
    local vendor = record.entity

    if record.dirty then
      if record.removed then
        delete_record(record)
      elseif IsValid(vendor) then
        self:save_vendor(vendor)
      end
    elseif IsValid(vendor) and record.id and position_changed(record, vendor) then
      self:save_position(vendor)
    end
  end
end
