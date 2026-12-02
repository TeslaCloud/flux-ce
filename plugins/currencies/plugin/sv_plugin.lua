--- Server-side functions of the Currencies plugin: puts money into the world, hands it to the
-- players who pick it up, writes the balances that change hands, keeps the money that lies in
-- the world and decides who is sent the balances of a player.
--
-- While the `currencies_save_dropped_money` config is on, every fl_money entity has a
-- `DroppedMoney` row in the `dropped_money` table of the map, inserted when the money is put
-- into the world and deleted when it is picked up or removed. The records are kept in
-- `Currencies.dropped_money`, each with the entity it stands for in its `entity` field and
-- the entity with its record in its `dropped_money` field; the row id is the `id` of the
-- record. A map cleanup and a restart spawn the money again from the records, and a flush
-- (`SaveData`, `PreCleanupMap`) writes the records of money that has moved and the writes
-- that have failed.
--
-- Money that changes hands is changed in memory first, then both sides are written in one
-- transaction: a drop writes the balance of the player and inserts the row of the money, a
-- pickup writes the balance and deletes the row, and money given from one holder to another
-- writes both balances. If the transaction rolls back, the balances are set back with
-- `Entity:set_money`, the money is put back or taken away again, and the player is told.

local IsValid = IsValid
local isstring = isstring
local isnumber = isnumber
local pairs = pairs
local ipairs = ipairs
local math_abs = math.abs

local records = Currencies.dropped_money or {}
Currencies.dropped_money = records

--- How far money has to have moved from where its record says it is for a flush to write it:
-- two units along an axis, or five degrees of turn, as the cosine of that angle. Money that is
-- spawned again settles by less than that.
const position_tolerance = 2
const turn_tolerance = math.cos(math.rad(5))

--- Prints that a write of the Currencies plugin has failed.
-- @param what [String what could not be written]
-- @param error_text [String]
local function report_failure(what, error_text)
  ErrorNoHalt('Currencies - '..what..' could not be written: '..tostring(error_text)..'\n')
end

--- Returns the name of the timer that saves the balance record of a character in a currency.
-- @param char_id [Number]
-- @param currency_id [String]
-- @return [String]
local function balance_timer(char_id, currency_id)
  return 'fl_money_save_'..char_id..'_'..currency_id
end

--- Returns the balance record of a character in a currency.
-- @param char [Character]
-- @param currency_id [String currency ID in lower case]
-- @return [Currency the record, or nil if the character has none for the currency or its
--   records have not been loaded]
function Currencies:find_balance_record(char, currency_id)
  local balances = char.currencies

  if !istable(balances) then return end

  for _, record in pairs(balances) do
    if record.currency_id == currency_id then
      return record
    end
  end
end

--- Saves the balance record of a character a second from now, so that a changed balance
-- reaches the database without waiting for the next save of the character. Changes of the
-- same balance within that second are saved together. A character that has not been saved
-- yet gets its records with its own first save.
-- @param char [Character]
-- @param record [Currency the record of the balance that has changed]
function Currencies:queue_balance_save(char, record)
  local char_id = char.id

  if !char_id then return end

  timer.Create(balance_timer(char_id, record.currency_id), 1, 1, function()
    record.character_id = char_id
    record:save(function(success, error_text)
      if !success then
        report_failure('The balance of character '..char_id..' in '..record.currency_id, error_text)
      end
    end)
  end)
end

--- Writes the balance of the active character of a player in a currency now, and cancels the
-- save that a change of the balance has queued. It issues one statement, an update of the
-- record, and belongs in the function of a transaction (`ActiveRecord::Base#transaction`),
-- where it writes the side of a player of money that changes hands. Does nothing when the
-- character or its record of the currency has no row yet: the record is then written by the
-- queued save or with the first save of the character.
-- ```
-- local committed = Door:transaction(function()
--   Currencies:save_balance(actor, 'tokens')
--   door_record:save()
-- end)
-- ```
-- @param actor [Player]
-- @param currency_id [String currency ID, letter case is ignored]
function Currencies:save_balance(actor, currency_id)
  local char = actor:get_character()
  local char_id = char and char.id

  if !char_id or !isstring(currency_id) then return end

  currency_id = currency_id:lower()

  local record = self:find_balance_record(char, currency_id)

  if !record or !record.id then return end

  timer.Remove(balance_timer(char_id, currency_id))

  record.character_id = char_id
  record:save(function(success, error_text)
    if !success then
      report_failure('The balance of character '..char_id..' in '..currency_id, error_text)
    end
  end)
end

--- Writes the side of one holder of money that changes hands: the balance of the active
-- character of a player, or whatever the plugin that owns another holder writes.
-- @param holder [Entity a player or another entity that holds money]
-- @param currency_id [String currency ID in lower case]
local function save_holder(holder, currency_id)
  if holder:IsPlayer() then
    Currencies:save_balance(holder, currency_id)

    return
  end

  --- Called on the server inside the body of the transaction that writes money moved between
  -- an entity that is not a player, such as a container, and another holder, once the balance
  -- of the entity has been changed in memory with `Entity:set_money`. The plugin that keeps the
  -- money of the entity issues the statement that writes its balance in the currency (an
  -- `upsert` or a `save`) and cancels any save of it that it has queued. If the transaction
  -- rolls back, Currencies sets the balance back with `Entity:set_money` and the player is
  -- told. The return value is ignored.
  -- @param entity [Entity the holder that is not a player]
  -- @param currency [String currency ID in lower case]
  hook.Run('SaveEntityMoney', holder, currency_id)
end

--- Returns a function that sets the balance of a holder in a currency back by an amount, if
-- the holder still holds the money it held: the same character for a player, the same entity
-- otherwise.
-- @param holder [Entity]
-- @param currency_id [String]
-- @param change [Number the amount to add to the balance, negative to take it away]
-- @return [Function]
local function balance_reverter(holder, currency_id, change)
  local char_id = holder:IsPlayer() and holder:get_character_id()

  return function()
    if !IsValid(holder) or char_id and holder:get_character_id() != char_id then return end

    holder:set_money(currency_id, holder:get_money(currency_id) + change)
  end
end

--- Tells a player that money could not be moved, if it is a valid player.
-- @param target [Entity]
local function notify_failure(target)
  if IsValid(target) and target:IsPlayer() then
    target:notify('error.money_not_saved')
  end
end

--- Writes both sides of money that has been moved in memory from one holder to another in
-- one transaction (see `Entity:give_money_to`). If the transaction rolls back or cannot start,
-- the giver gets the money back, the receiver loses what it got, and the players among them
-- are told. Joins the transaction that is open, if any, and then follows its outcome.
-- @param giver [Entity the player or other entity that has paid]
-- @param receiver [Entity the player or other entity that has received the money]
-- @param currency_id [String currency ID in lower case]
-- @param paid [Number what the giver has paid]
-- @param received [Number what the receiver has got]
-- @param on_commit=nil [Function called once both sides have been written]
function Currencies:save_transfer(giver, receiver, currency_id, paid, received, on_commit)
  local refund_giver = balance_reverter(giver, currency_id, paid)
  local charge_receiver = balance_reverter(receiver, currency_id, -received)

  --- Prints the failure, sets both balances back and tells the players among the holders.
  -- @param error_text [String]
  local function rolled_back(error_text)
    report_failure('Money given in '..currency_id, error_text)
    refund_giver()
    charge_receiver()
    notify_failure(giver)
    notify_failure(receiver)
  end

  local ran = false
  local _committed, error_text = Currency:transaction(function(transaction)
    ran = true

    save_holder(giver, currency_id)
    save_holder(receiver, currency_id)

    if on_commit then
      transaction:after_commit(on_commit)
    end

    transaction:after_rollback(rolled_back)
  end)

  if !ran then
    rolled_back(error_text)
  end
end

--- Creates an fl_money entity with the model that the currency has for the amount.
-- @param currency [String currency ID]
-- @param amount [Number]
-- @param position [Vector]
-- @param angles=nil [Angle]
-- @param normal=nil [Vector the direction to move the money in by the height of its bounds]
-- @return [Entity the entity; nil if the currency is not registered, the amount or the
--   position is invalid, or the entity could not be created]
local function create_money(currency, amount, position, angles, normal)
  if !Currencies:find_currency(currency) then return end
  if !math.is_finite(amount) or amount <= 0 then return end
  if !isvector(position) then return end

  local money_ent = ents.Create('fl_money')

  if !IsValid(money_ent) then return end

  currency = currency:lower()

  money_ent:set_currency(currency)
  money_ent:set_currency_amount(amount)
  money_ent:SetModel(Currencies:get_money_model(currency, amount))

  local _mins, maxs = money_ent:GetCollisionBounds()

  money_ent:SetPos(position + (isvector(normal) ? normal : vector_up) * maxs.z)

  if isangle(angles) then
    money_ent:SetAngles(angles)
  end

  money_ent:Spawn()

  return money_ent
end

--- Copies where an entity lies into its record, and whether it is frozen.
-- @param record [DroppedMoney]
-- @param entity [Entity]
local function copy_placement(record, entity)
  local position = entity:GetPos()
  local angles = entity:GetAngles()
  local phys_obj = entity:GetPhysicsObject()

  record.pos_x, record.pos_y, record.pos_z = position.x, position.y, position.z
  record.pitch, record.yaw, record.roll = angles.p, angles.y, angles.r
  record.motion_disabled = IsValid(phys_obj) and !phys_obj:IsMotionEnabled()
end

--- Checks whether an entity has moved away from where its record says it lies, or has been
-- frozen or unfrozen. Turns are compared by the directions the entity faces, since angles
-- that differ can stand for the same turn.
-- @param record [DroppedMoney]
-- @param entity [Entity]
-- @return [Boolean]
local function placement_changed(record, entity)
  local position = entity:GetPos()
  local angles = entity:GetAngles()
  local stored = Angle(record.pitch, record.yaw, record.roll)
  local phys_obj = entity:GetPhysicsObject()

  return math_abs(position.x - record.pos_x) > position_tolerance
    or math_abs(position.y - record.pos_y) > position_tolerance
    or math_abs(position.z - record.pos_z) > position_tolerance
    or angles:Forward():Dot(stored:Forward()) < turn_tolerance
    or angles:Up():Dot(stored:Up()) < turn_tolerance
    or (IsValid(phys_obj) and !phys_obj:IsMotionEnabled()) != record.motion_disabled
end

--- Ties a record and the entity it stands for together and keeps the record in memory.
-- @param record [DroppedMoney]
-- @param entity [Entity]
local function attach(record, entity)
  record.entity = entity
  entity.dropped_money = record
  records[record] = true
end

--- Builds the record of an fl_money entity, kept in memory but not written.
-- @param entity [Entity]
-- @return [DroppedMoney]
local function build_record(entity)
  local record = DroppedMoney.new()
    record.map = game.GetMap()
    record.currency_id = entity:get_currency()
    record.amount = entity:get_currency_amount()
  copy_placement(record, entity)
  attach(record, entity)

  return record
end

--- Writes a record, inserting its row if it has none. A failed write leaves the record dirty
-- for the next flush.
-- @param record [DroppedMoney]
local function save_record(record)
  record.dirty = nil

  record:save(function(success, error_text)
    if !success then
      record.dirty = true

      report_failure('Dropped money of '..record.amount..' '..record.currency_id, error_text)
    end
  end)
end

--- Deletes the row of a record that has been picked up or removed, and forgets the record
-- once it is gone. A record whose insert is still running is deleted once the insert has
-- returned (`DroppedMoney:after_create`), and a record whose insert has failed has no row and
-- is forgotten at once. A failed delete is tried again by the next flush. Server only.
-- @param record [DroppedMoney]
function Currencies:delete_dropped_money(record)
  record.removed = true
  record.dirty = nil

  if !record.fetched then
    records[record] = nil

    return
  end

  if !record.id then return end

  DroppedMoney:where('id', record.id):delete_all(function()
    records[record] = nil
  end, function(error_text)
    record.dirty = true

    report_failure('The deletion of dropped money '..record.id, error_text)
  end)
end

--- Spawns the entity of a record where the record says it lies, frozen if it was, and ties
-- the two together.
-- @param record [DroppedMoney]
local function spawn_record(record)
  local position = Vector(record.pos_x, record.pos_y, record.pos_z)
  local money_ent = create_money(record.currency_id, record.amount, position,
    Angle(record.pitch, record.yaw, record.roll))

  if !IsValid(money_ent) then return end

  money_ent:SetPos(position)

  if record.motion_disabled then
    local phys_obj = money_ent:GetPhysicsObject()

    if IsValid(phys_obj) then
      phys_obj:EnableMotion(false)
    end
  end

  attach(record, money_ent)
end

--- Takes an entity away whose record has been rolled back, without deleting a row.
-- @param record [DroppedMoney]
local function discard_record(record)
  local money_ent = record.entity

  records[record] = nil
  record.removed = true
  record.entity = nil

  if IsValid(money_ent) then
    money_ent.dropped_money = nil
    money_ent:Remove()
  end
end

--- Puts an amount of a currency into the world as an fl_money entity, with the model that
-- the currency has for that amount. Nobody is charged for it: `Entity:drop_money` is what
-- takes the money out of the pocket of a player. While the `currencies_save_dropped_money`
-- config is on, the row of the money is inserted. Server only.
-- ```
-- local trace = actor:GetEyeTraceNoCursor()
-- local money_ent = Currencies:spawn_money('tokens', 50, trace.HitPos)
-- ```
-- @param currency [String currency ID, letter case is ignored]
-- @param amount [Number whole amount the entity holds, has to be above 0]
-- @param position [Vector where to put the money; it is moved away from it by the height of
--   its bounds]
-- @param angles=nil [Angle]
-- @param normal=nil [Vector the direction to move the money in, such as the normal of the
--   surface it is put on; straight up if nil]
-- @return [Entity the fl_money entity; nil if the currency is not registered, the amount or
--   the position is invalid, or the entity could not be created]
function Currencies:spawn_money(currency, amount, position, angles, normal)
  local money_ent = create_money(currency, amount, position, angles, normal)

  if IsValid(money_ent) and Config.get('currencies_save_dropped_money') then
    save_record(build_record(money_ent))
  end

  return money_ent
end

--- Puts money that a player drops into the world and takes it from the player. While the
-- `currencies_save_dropped_money` config is on, the balance of the player and the row of the
-- money are written in one transaction; if it rolls back, the money is taken away again, the
-- player gets it back and is told. Money that has been picked up or removed by then stays
-- gone, and the lower balance of the player is written again. The amount and the drop have been checked by
-- `Entity:drop_money`, which calls this. Server only.
-- @param actor [Player]
-- @param currency [String ID of a registered currency in lower case]
-- @param amount [Number whole amount to drop]
-- @param position [Vector]
-- @param normal=nil [Vector the normal of the surface the money is put on]
-- @return [Boolean false if the money could not be put into the world, String error phrase;
--   nothing otherwise]
function Currencies:drop_money(actor, currency, amount, position, normal)
  local money_ent = create_money(currency, amount, position, nil, normal)

  if !IsValid(money_ent) then
    return false, 'error.invalid_amount'
  end

  local cur_time = CurTime()
  local currency_data = self:find_currency(currency)

  money_ent.next_pickup = cur_time + 0.5
  actor.next_money_drop = cur_time + 0.5
  actor:take_money(currency, amount)

  local function notify_drop()
    if IsValid(actor) then
      actor:notify('notification.currency.drop', {
        value = self:format_amount(currency, amount),
        currency = currency_data.name
      }, Color('salmon'))
    end
  end

  if !Config.get('currencies_save_dropped_money') then
    notify_drop()

    return
  end

  local record = build_record(money_ent)
  local refund = balance_reverter(actor, currency, amount)
  local rewrite = balance_reverter(actor, currency, 0)

  --- Prints the failure, takes the money away again and gives it back to the player, or
  -- writes the lower balance again if it has been picked up or removed, and tells the player.
  -- @param error_text [String]
  local function rolled_back(error_text)
    report_failure('Dropped money of '..amount..' '..currency, error_text)

    if IsValid(record.entity) then
      discard_record(record)
      refund()
    else
      records[record] = nil
      rewrite()
    end

    notify_failure(actor)
  end

  local ran = false
  local _committed, error_text = DroppedMoney:transaction(function(transaction)
    ran = true

    self:save_balance(actor, currency)
    record:save()

    transaction:after_commit(notify_drop)
    transaction:after_rollback(rolled_back)
  end)

  if !ran then
    rolled_back(error_text)
  end
end

--- Writes the pickup of money that has a record: the balance of the player and the deletion
-- of the row in one transaction. If it rolls back, the money comes back where it was and the
-- player loses what they got. Money whose insert is still running has no row to delete yet:
-- the balance is written alone, and the row is deleted once the insert has returned.
-- @param actor [Player]
-- @param record [DroppedMoney the record of the money, detached from its entity]
-- @param received [Number what the player has got]
-- @param on_commit [Function called once the pickup has been written]
local function save_pickup(actor, record, received, on_commit)
  local currency = record.currency_id

  if !record.id then
    Currencies:delete_dropped_money(record)
    Currencies:save_balance(actor, currency)
    on_commit()

    return
  end

  local charge = balance_reverter(actor, currency, -received)

  record.removed = true

  --- Prints the failure, puts the money back where it was and takes from the player what they
  -- got.
  -- @param error_text [String]
  local function rolled_back(error_text)
    report_failure('The pickup of dropped money '..record.id, error_text)

    record.removed = nil

    spawn_record(record)
    charge()
    notify_failure(actor)
  end

  local ran = false
  local _committed, error_text = DroppedMoney:transaction(function(transaction)
    ran = true

    Currencies:save_balance(actor, currency)
    DroppedMoney:where('id', record.id):delete_all()

    transaction:after_commit(function()
      records[record] = nil

      on_commit()
    end)

    transaction:after_rollback(rolled_back)
  end)

  if !ran then
    rolled_back(error_text)
  end
end

--- Gives the contents of a money entity to a player, notifies them once it has been written
-- and starts their pickup cooldown. Once it has returned true, the record of the money is
-- detached from the entity, so the entity is removed without deleting a row: the pickup has
-- written that. The entity is not removed here. Server only.
-- @param actor [Player]
-- @param entity [Entity the fl_money entity]
-- @return [Boolean true if the player has received the money; false if the entity holds no
--   registered currency or the CanEntityReceiveMoney hook has refused the money, in which
--   case the money stays where it is]
function Currencies:pickup_money(actor, entity)
  local currency = entity:get_currency()
  local amount = entity:get_currency_amount()
  local currency_data = isstring(currency) and self:find_currency(currency)

  if !currency_data or !isnumber(amount) then return false end

  local received = actor:give_money(currency, amount, entity)

  actor.next_money_pickup = CurTime() + 0.5

  if received == false then
    return false
  end

  local function notify_pickup()
    if IsValid(actor) then
      actor:notify('notification.currency.pickup', {
        value = self:format_amount(currency, received),
        currency = currency_data.name
      }, Color('lightgreen'))
    end
  end

  local record = entity.dropped_money

  if record then
    entity.dropped_money = nil
    record.entity = nil

    save_pickup(actor, record, received, notify_pickup)
  else
    notify_pickup()
  end

  entity:EmitSound('physics/cardboard/cardboard_box_impact_bullet'..math.random(1, 5)..'.wav', 55)

  return true
end

--- Deletes the row of money that is removed from the world for any reason but a pickup, a map
-- cleanup or the shutdown of the server. Called by the OnRemove of fl_money. Server only.
-- @param entity [Entity the fl_money entity]
function Currencies:dropped_money_removed(entity)
  local record = entity.dropped_money

  if !record or record.entity != entity then return end

  record.entity = nil

  if Flux.shutting_down or self.cleaning_up then return end

  self:delete_dropped_money(record)
end

--- Loads the dropped money of the map and spawns it. A failed query aborts the data load.
-- Records of currencies that are not registered are kept but not spawned. Server only.
function Currencies:load_dropped_money()
  DroppedMoney:where('map', game.GetMap()):get(function(loaded)
    for _, record in ipairs(loaded) do
      records[record] = true

      spawn_record(record)
    end
  end):on_error(function(error_text)
    Flux.abort_data_load('the dropped money could not be loaded: '..tostring(error_text))
  end):fetch()
end

--- Spawns the dropped money that a map cleanup has removed, each record once. Server only.
function Currencies:respawn_dropped_money()
  for record in pairs(records) do
    local money_ent = record.entity

    if !record.removed and (!IsValid(money_ent) or money_ent:IsMarkedForDeletion()) then
      record.entity = nil

      spawn_record(record)
    end
  end
end

--- Writes the records of money that has moved or been frozen or unfrozen since it was last
-- written, and the records whose last write or delete has failed. Records whose insert is
-- still running are left to it. Server only.
function Currencies:flush_dropped_money()
  for record in pairs(records) do
    if record.fetched and !record.id then continue end

    local money_ent = record.entity

    if record.removed then
      if record.dirty then
        self:delete_dropped_money(record)
      end
    elseif IsValid(money_ent) and placement_changed(record, money_ent) then
      copy_placement(record, money_ent)
      save_record(record)
    elseif record.dirty then
      save_record(record)
    end
  end
end

--- Inserts the rows of the fl_money entities of the map that have none. Called when the
-- `currencies_save_dropped_money` config is turned on. Server only.
function Currencies:record_dropped_money()
  for _, money_ent in ipairs(ents.FindByClass('fl_money')) do
    if !money_ent.dropped_money and !money_ent:IsMarkedForDeletion() then
      save_record(build_record(money_ent))
    end
  end
end

--- Deletes the rows of the dropped money of the map and forgets the records, leaving the
-- money in the world. Called when the `currencies_save_dropped_money` config is turned off,
-- and when the data loads while it is off. Server only.
function Currencies:forget_dropped_money()
  for record in pairs(records) do
    local money_ent = record.entity

    if IsValid(money_ent) then
      money_ent.dropped_money = nil
    end

    record.entity = nil
    record.removed = true
    records[record] = nil
  end

  DroppedMoney:where('map', game.GetMap()):delete_all(nil, function(error_text)
    report_failure('The deletion of the dropped money of the map', error_text)
  end)
end

--- Finds an inventory of an entity that is open for a player, which is what entitles the
-- player to see and take the money of that entity.
-- @param actor [Player the player who wants the money]
-- @param entity [Entity the container or the player that holds the money]
-- @return [Inventory the open inventory, or nil if the entity has none open for the player]
function Currencies:find_open_inventory(actor, entity)
  if entity:IsPlayer() then
    for _, inventory in pairs(entity:get_inventories()) do
      if inventory:has_receiver(actor) then
        return inventory
      end
    end
  elseif entity.inventory and entity.inventory:has_receiver(actor) then
    return entity.inventory
  end
end

--- Sends the balances of a player to the player and to everyone who has one of the
-- inventories of that player open, such as someone who searches them, and to nobody else.
-- @param target [Player the player whose balances are sent]
function Currencies:update_balance_recipients(target)
  local recipients = { target }

  for _, inventory in pairs(target:get_inventories()) do
    for _, receiver in ipairs(inventory.receivers) do
      if IsValid(receiver) and !table.HasValue(recipients, receiver) then
        recipients[#recipients + 1] = receiver
      end
    end
  end

  target:set_nv_recipients('fl_currencies', recipients)
end
