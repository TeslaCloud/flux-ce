--- Server-side functions of the Currencies plugin: puts money into the world, hands it to the
-- players who pick it up, writes the balances that change hands, keeps the money that lies in
-- the world and decides who is sent the balances of a player.
--
-- While the `currencies_save_dropped_money` config is on, every fl_money entity has a
-- `DroppedMoney` row in the `dropped_money` table of the map, inserted when the money is put
-- into the world and deleted when it is picked up or removed. The records are kept in
-- `Currencies.dropped_money`, each with the entity it stands for in its `entity` field and
-- the entity with its record in its `dropped_money` field; the row id is the `id` of the
-- record. A map cleanup and a restart spawn the money again from the records, and a save
-- (`SaveData`, `PreCleanupMap`) writes the records of money that has moved and the writes
-- that have failed.
--
-- Money that changes hands is changed in memory first, then both sides are written in one
-- transaction: a drop writes the balance of the player and inserts the row of the money, a
-- pickup writes the balance and deletes the row, and money given from one holder to another
-- writes both balances. If the transaction rolls back, the balances are set back with
-- `Entity:set_money`, the money is put back or taken away again, and the player is told. The
-- server waits while the transaction runs, so a player moves money at most once every half
-- second (`Currencies:is_throttled`).
--
-- No row of dropped money is written before the data of the server has loaded: a record that
-- is added or removed until then is written by the first save, and a load that has been
-- aborted never gets there. While the config is off, the rows that the map still has are
-- deleted by the first save; turning the config on deletes them in the transaction that
-- inserts the money that lies in the world, so that no money is stored twice.

local IsValid = IsValid
local CurTime = CurTime
local isstring = isstring
local pairs = pairs
local ipairs = ipairs
local math_abs = math.abs

local records = Currencies.dropped_money or {}
Currencies.dropped_money = records

--- How far money has to have moved from where its record says it is for a save to write it:
-- two units along an axis, or five degrees of turn, as the cosine of that angle. Money that is
-- spawned again settles by less than that.
const position_tolerance = 2
const turn_tolerance = math.cos(math.rad(5))

--- How many seconds a player waits after moving money before they can move money again, and
-- how long money that has just been dropped cannot be picked up.
const money_interval = 0.5

--- Checks whether a player has moved money less than half a second ago, and starts their
-- wait for the next time when they have not. `Entity:give_money_to` checks the player who
-- gives, whoever asks for the transfer, and `Entity:drop_money`, the use of fl_money and the
-- take button of the money panel check the player who asks, since the transaction that writes
-- moved money holds the server until the database has answered. Server only.
-- ```
-- if Currencies:is_throttled(actor) then
--   return false, 'error.wait'
-- end
-- ```
-- @param actor [Player]
-- @return [Boolean true if the player has to wait]
function Currencies:is_throttled(actor)
  local cur_time = CurTime()

  if actor.next_money_move and actor.next_money_move > cur_time then
    return true
  end

  actor.next_money_move = cur_time + money_interval

  return false
end

--- Works out how much of the money that an entity is about to be given it really gets:
-- rounds the amount to a whole number and, if it is above 0, runs the CanEntityReceiveMoney
-- hook, which can refuse it, and the GetReceivedMoney hook, which can change it. Nothing is
-- added here. Server only.
-- @param entity [Entity the entity that receives the money]
-- @param currency [String ID of a registered currency]
-- @param value [Number amount that is given]
-- @param source=nil [Any what the money comes from, as passed to `Entity:give_money`]
-- @return [Number the amount to add, which is never below 0 once a hook has changed it;
--   false if a hook has refused the money]
function Currencies:adjust_received(entity, currency, value, source)
  value = self:round(value)

  if value > 0 then
    --- Decides whether an entity may receive money it is about to be given. Called on the
    -- server by `Entity:give_money`, `Entity:give_money_to` and `Currencies:pickup_money` for
    -- every amount above 0, whatever it comes from: a transfer from a player or a container,
    -- money picked up from the ground, or another plugin. Nothing has been moved yet when it
    -- runs. It is not called when a balance is set directly with `Entity:set_money`.
    -- @param entity [Entity the entity that receives the money: a player, whose active
    --   character gets it, or another entity such as a container]
    -- @param currency [String currency ID]
    -- @param amount [Number whole amount that is about to be added]
    -- @param source [Any what the money comes from, as passed to give_money: the giving
    --   entity, a string that names the reason, or nil if the caller has not said]
    -- @return [Boolean return false to refuse the money: nothing is added, and a transfer or
    --   a pickup it belongs to does not happen]
    if hook.Run('CanEntityReceiveMoney', entity, currency, value, source) == false then
      return false
    end

    --- Asks how much of the money an entity is about to be given it really gets, for
    -- instance to tax it. Called on the server right after `CanEntityReceiveMoney` has
    -- allowed the money; the first handler that returns a number decides.
    -- @param entity [Entity the entity that receives the money]
    -- @param currency [String currency ID]
    -- @param amount [Number whole amount that is about to be added]
    -- @param source [Any what the money comes from, as passed to give_money]
    -- @return [Number amount to add instead; it is rounded to a whole number and never below
    --   0, and whoever gives the money still pays the full amount. Return nothing to leave
    --   the amount as it is]
    local result = hook.Run('GetReceivedMoney', entity, currency, value, source)

    if math.is_finite(result) then
      return math.max(0, self:round(result))
    end
  end

  return value
end

--- Runs the EntityMoneyReceived hook for money that an entity has received, if the amount is
-- above 0: right after `Entity:give_money` has added it, and once the transaction that writes
-- a transfer, a pickup, or a sale to a vendor or of a door has been committed. Server only.
-- @param entity [Entity the entity that has received the money]
-- @param currency [String ID of a registered currency]
-- @param value [Number whole amount that was added]
-- @param source=nil [Any what the money comes from, as passed to `Entity:give_money`]
function Currencies:report_received(entity, currency, value, source)
  if value <= 0 then return end

  --- Called on the server after money has been added to an entity with `Entity:give_money`,
  -- and once a transfer with `Entity:give_money_to`, a pickup of money from the ground, or the
  -- sale of an item to a vendor or of a door has been written; not for money that is set back
  -- because its write has failed. This is the place to log where money comes from.
  -- @param entity [Entity the entity that has received the money]
  -- @param currency [String currency ID]
  -- @param amount [Number amount that was added, after the GetReceivedMoney hook]
  -- @param source [Any what the money comes from, as passed to give_money: the giving entity,
  --   the fl_money entity that was picked up, which may have been removed by then, the vendor
  --   that bought an item, a string that names the reason, such as 'door_sale', or nil if the
  --   caller has not said]
  hook.Run('EntityMoneyReceived', entity, currency, value, source)
end

--- Checks an amount of money that an entity is about to part with, before anything else is
-- asked: the amount has to be above 0 and accepted by `Currencies:is_valid_amount`, the currency
-- has to be registered and the entity has to hold the amount. An amount that is not a whole
-- number is refused rather than rounded, so that both sides of a transfer always change by
-- exactly the same sum. Then runs the CanEntitySpendMoney hook. Server only.
-- @param entity [Entity the entity that parts with the money, a player or a container]
-- @param currency [String currency ID]
-- @param value [Any the amount]
-- @return [Boolean true if the amount may be spent; false and String error phrase, which
--   a hook may leave out, otherwise]
function Currencies:check_spend(entity, currency, value)
  if !self:is_valid_amount(value) or value == 0 then
    return false, 'error.invalid_amount'
  end

  if !self:find_currency(currency) then
    return false, 'error.invalid_currency'
  end

  if !entity:has_money(currency, value) then
    return false, 'error.not_enough_money'
  end

  --- Asks whether an entity may part with an amount of money. Called on the server by
  -- `Entity:drop_money` and `Entity:give_money_to` once the amount is known to be a
  -- positive whole number in a registered currency that the entity holds, and before
  -- PlayerCanDropMoney or CanEntityGiveMoney.
  -- @param actor [Entity the entity that drops or gives the money: a player, or a container
  --   that money is taken out of]
  -- @param amount [Number]
  -- @param currency [String currency ID]
  -- @return [Boolean return false to refuse, String error phrase for the player]
  local allowed, err = hook.Run('CanEntitySpendMoney', entity, value, currency)

  if allowed == false then
    return false, err
  end

  return true
end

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

  if !istable(balances) or !ActiveRecord.is_loaded(balances) then return end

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
-- record or the insert of a record that has no row yet, and belongs in the function of a
-- transaction (`ActiveRecord::Base#transaction`), where it writes the side of a player of
-- money that changes hands. Does nothing when the character has no row yet: its records are
-- then written with its first save.
-- ```
-- Door:transaction(function(transaction)
--   transaction:after_rollback(function(error_text)
--     actor:set_money('tokens', actor:get_money('tokens') + price)
--   end)
--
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

  if !record then return end

  timer.Remove(balance_timer(char_id, currency_id))

  record.character_id = char_id
  record:save(function(success, error_text)
    if !success then
      report_failure('The balance of character '..char_id..' in '..currency_id, error_text)
    end
  end)
end

--- Writes the side of one holder of money that changes hands: the balance of the active
-- character of a player, or whatever the plugin that owns another holder writes through the
-- SaveEntityMoney hook. Belongs in the function of a transaction, as `Currencies:save_balance`
-- does. Server only.
-- @param holder [Entity a player or another entity that holds money]
-- @param currency_id [String currency ID in lower case]
function Currencies:save_holder(holder, currency_id)
  if holder:IsPlayer() then
    self:save_balance(holder, currency_id)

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
-- one transaction (see `Entity:give_money_to`). If the transaction rolls back, the giver gets
-- the money back, the receiver loses what it got, and the players among them
-- are told. Joins the transaction that is open, if any, and then follows its outcome.
-- @param giver [Entity the player or other entity that has paid]
-- @param receiver [Entity the player or other entity that has received the money]
-- @param currency_id [String currency ID in lower case]
-- @param paid [Number what the giver has paid]
-- @param received [Number what the receiver has got]
-- @param on_commit=nil [Function called once both sides have been written]
-- @return [Boolean true once both sides have been written, false if they have been set back;
--   nothing when the transfer has joined an open transaction]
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

  local committed = Currency:transaction(function(transaction)
    if on_commit then
      transaction:after_commit(on_commit)
    end

    transaction:after_rollback(rolled_back)

    self:save_holder(giver, currency_id)
    self:save_holder(receiver, currency_id)
  end)

  return committed
end

--- Creates an fl_money entity with the model that the currency has for the amount, without a
-- record. Server only.
-- @param currency [String currency ID]
-- @param amount [Number]
-- @param position [Vector]
-- @param angles=nil [Angle]
-- @param normal=nil [Vector the direction to move the money in by the height of its bounds]
-- @return [Entity the entity; nil if the currency is not registered, the amount is not a
--   whole number above 0, the position is invalid, or the entity could not be created]
function Currencies:create_money(currency, amount, position, angles, normal)
  if !self:find_currency(currency) then return end
  if !self:is_valid_amount(amount) or amount == 0 then return end
  if !isvector(position) then return end

  local money_ent = ents.Create('fl_money')

  if !IsValid(money_ent) then return end

  currency = currency:lower()

  money_ent:set_currency(currency)
  money_ent:set_currency_amount(amount)
  money_ent:SetModel(self:get_money_model(currency, amount))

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

--- Ties a record of dropped money and the entity it stands for together and keeps the record
-- in memory. Server only.
-- @param record [DroppedMoney]
-- @param entity [Entity the fl_money entity]
function Currencies:attach_dropped_money(record, entity)
  record.entity = entity
  entity.dropped_money = record
  records[record] = true
end

--- Builds the record of an fl_money entity, kept in memory but not written. Server only.
-- @param entity [Entity the fl_money entity]
-- @return [DroppedMoney]
function Currencies:build_dropped_money(entity)
  local record = DroppedMoney.new()
    record.map = game.GetMap()
    record.currency_id = entity:get_currency()
    record.amount = entity:get_currency_amount()
  copy_placement(record, entity)
  self:attach_dropped_money(record, entity)

  return record
end

--- Writes a record of dropped money now, inserting its row if it has none. A failed write leaves
-- the record dirty for the next save, and so does the data of the server not having loaded yet.
-- Server only.
-- @param record [DroppedMoney]
function Currencies:save_dropped_money_record(record)
  if !Flux.data_loaded then
    record.dirty = true

    return
  end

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
-- is forgotten at once. A failed delete is tried again by the next save, and so is a delete
-- before the data of the server has loaded. Server only.
-- @param record [DroppedMoney]
function Currencies:delete_dropped_money(record)
  record.removed = true
  record.dirty = nil

  if !record.fetched then
    records[record] = nil

    return
  end

  if !record.id then return end

  if !Flux.data_loaded then
    record.dirty = true

    return
  end

  DroppedMoney:where('id', record.id):delete_all(function()
    records[record] = nil
  end, function(error_text)
    record.dirty = true

    report_failure('The deletion of dropped money '..record.id, error_text)
  end)
end

--- Spawns the entity of a record of dropped money where the record says it lies, frozen if it
-- was, and ties the two together. Server only.
-- @param record [DroppedMoney]
function Currencies:spawn_dropped_money(record)
  local position = Vector(record.pos_x, record.pos_y, record.pos_z)
  local money_ent = self:create_money(record.currency_id, record.amount, position,
    Angle(record.pitch, record.yaw, record.roll))

  if !IsValid(money_ent) then return end

  money_ent:SetPos(position)

  if record.motion_disabled then
    local phys_obj = money_ent:GetPhysicsObject()

    if IsValid(phys_obj) then
      phys_obj:EnableMotion(false)
    end
  end

  self:attach_dropped_money(record, money_ent)
end

--- Takes the entity of a record of dropped money away and forgets the record, without deleting
-- a row, for a record whose insert has been rolled back. Server only.
-- @param record [DroppedMoney]
function Currencies:discard_dropped_money(record)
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
-- config is on, the row of the money is inserted, or by the first save if the data of the
-- server has not loaded yet. Server only.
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
-- @return [Entity the fl_money entity; nil if the currency is not registered, the amount is
--   not a whole number above 0, the position is invalid, or the entity could not be created]
function Currencies:spawn_money(currency, amount, position, angles, normal)
  local money_ent = self:create_money(currency, amount, position, angles, normal)

  if IsValid(money_ent) and Config.get('currencies_save_dropped_money') then
    self:save_dropped_money_record(self:build_dropped_money(money_ent))
  end

  return money_ent
end

--- Puts money that a player drops into the world and takes it from the player. While the
-- `currencies_save_dropped_money` config is on, the balance of the player and the row of the
-- money are written in one transaction; if it rolls back, the money is taken away again, the
-- player gets it back and is told. Nothing is dropped before the data of the server has
-- loaded. The amount and the drop have been checked by `Entity:drop_money`, which calls this.
-- Server only.
-- @param actor [Player]
-- @param currency [String ID of a registered currency in lower case]
-- @param amount [Number whole amount to drop]
-- @param position [Vector]
-- @param normal=nil [Vector the normal of the surface the money is put on]
-- @return [Boolean false if the money could not be put into the world, String error phrase,
--   left out when the drop has been set back, which the player has been told; nothing
--   otherwise]
function Currencies:drop_money(actor, currency, amount, position, normal)
  if !Flux.data_loaded then
    return false, 'error.data_not_loaded'
  end

  local money_ent = self:create_money(currency, amount, position, nil, normal)

  if !IsValid(money_ent) then
    return false, 'error.invalid_amount'
  end

  local currency_data = self:find_currency(currency)

  money_ent.next_pickup = CurTime() + money_interval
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

  local record = self:build_dropped_money(money_ent)
  local refund = balance_reverter(actor, currency, amount)

  --- Prints the failure, takes the money away again, gives it back to the player and tells
  -- them.
  -- @param error_text [String]
  local function rolled_back(error_text)
    report_failure('Dropped money of '..amount..' '..currency, error_text)
    self:discard_dropped_money(record)
    refund()
    notify_failure(actor)
  end

  local committed = DroppedMoney:transaction(function(transaction)
    transaction:after_commit(notify_drop)
    transaction:after_rollback(rolled_back)

    self:save_balance(actor, currency)
    record:save()
  end)

  if committed == false then
    return false
  end
end

--- Writes the pickup of money that has a record: the balance of the player and the deletion
-- of the row of the money, if it has one, in one transaction. The transaction waits for an
-- insert of the row that is still pending (see `ActiveRecord::Base#wait_for_pending`), so the
-- row is deleted with the pickup, or the pickup fails once the wait times out. If it rolls
-- back, the player loses what they got and is told, and the record is tied to the money
-- again, which has stayed where it was; if the money has been removed by then, as it is when
-- the pickup joins a transaction that rolls back later, it is spawned again where it was
-- picked up. Server only.
-- @param actor [Player]
-- @param entity [Entity the fl_money entity]
-- @param record [DroppedMoney the record of the money]
-- @param received [Number what the player has got]
-- @param on_commit [Function called once the pickup has been written]
-- @return [Boolean true once the pickup has been written, false if it has been set back;
--   nothing when it has joined an open transaction]
function Currencies:save_pickup(actor, entity, record, received, on_commit)
  local currency = record.currency_id
  local charge = balance_reverter(actor, currency, -received)

  copy_placement(record, entity)
  entity.dropped_money = nil
  record.entity = nil

  --- Prints the failure, takes from the player what they got, puts the money back and tells
  -- the player. The record is written again by the next save, since its placement has been
  -- copied from the entity.
  -- @param error_text [String]
  local function rolled_back(error_text)
    report_failure('The pickup of dropped money '..tostring(record.id), error_text)

    record.dirty = true

    if IsValid(entity) and !entity:IsMarkedForDeletion() then
      self:attach_dropped_money(record, entity)
    else
      self:spawn_dropped_money(record)
    end

    charge()
    notify_failure(actor)
  end

  local committed = DroppedMoney:transaction(function(transaction)
    transaction:after_commit(function()
      records[record] = nil
      record.removed = true
      record.dirty = nil

      on_commit()
    end)

    transaction:after_rollback(rolled_back)

    self:save_balance(actor, currency)

    record:wait_for_pending()

    if record.id then
      record:destroy()
    end
  end)

  return committed
end

--- Gives the contents of a money entity to a player and, once that has been written, runs the
-- EntityMoneyReceived hook and notifies them. Once it has returned true, the record of the
-- money is detached from the entity, so the entity is removed without deleting a row: the
-- pickup has written that. The entity is not removed here. Nothing is picked up before the
-- data of the server has loaded. Server only.
-- @param actor [Player]
-- @param entity [Entity the fl_money entity]
-- @return [Boolean true if the player has received the money; false if the entity holds no
--   registered currency, the CanEntityReceiveMoney hook has refused the money or the pickup
--   could not be written, in which case the money stays where it is]
function Currencies:pickup_money(actor, entity)
  local currency = entity:get_currency()
  local amount = entity:get_currency_amount()
  local currency_data = isstring(currency) and self:find_currency(currency)

  if !currency_data or !self:is_valid_amount(amount) or !Flux.data_loaded then return false end

  local received = self:adjust_received(actor, currency, amount, entity)

  if received == false then
    return false
  end

  if received > 0 then
    actor:set_money(currency, actor:get_money(currency) + received)
  end

  local function picked_up()
    self:report_received(actor, currency, received, entity)

    if IsValid(actor) then
      actor:notify('notification.currency.pickup', {
        value = self:format_amount(currency, received),
        currency = currency_data.name
      }, Color('lightgreen'))
    end
  end

  local record = entity.dropped_money

  if !record then
    picked_up()
  elseif self:save_pickup(actor, entity, record, received, picked_up) == false then
    return false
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

      self:spawn_dropped_money(record)
    end
  end):on_error(function(error_text)
    Flux.abort_data_load('the dropped money could not be loaded: '..tostring(error_text))
  end):load()
end

--- Spawns the dropped money that a map cleanup has removed, each record once. Server only.
function Currencies:respawn_dropped_money()
  for record in pairs(records) do
    local money_ent = record.entity

    if !record.removed and (!IsValid(money_ent) or money_ent:IsMarkedForDeletion()) then
      record.entity = nil

      self:spawn_dropped_money(record)
    end
  end
end

--- Deletes the stale rows of the dropped money of the map, and stops counting them as stale
-- once they are gone if the `currencies_save_dropped_money` config is still off. Server only.
function Currencies:delete_stale_dropped_money()
  DroppedMoney:where('map', game.GetMap()):delete_all(function()
    if !Config.get('currencies_save_dropped_money') then
      self.dropped_money_stale = nil
    end
  end, function(error_text)
    report_failure('The deletion of the dropped money of the map', error_text)
  end)
end

do
  --- Leaves every record of the map that has not been removed without a row, to be inserted,
  -- with the placement of its entity.
  local function reset_records()
    for record in pairs(records) do
      if !record.removed then
        local money_ent = record.entity

        record.id = nil
        record.fetched = false
        record.dirty = true

        if IsValid(money_ent) then
          copy_placement(record, money_ent)
        end
      end
    end
  end

  --- Writes the records of the map in place of every row that the map has, in one transaction:
  -- the rows are deleted, and the records of the money that has not been removed are inserted
  -- again. Once it has been committed the rows of the map are up to date and the removed records
  -- are forgotten; if it rolls back, the records are left without rows, and the rows of the map
  -- stay stale for the next save to try again. Server only.
  function Currencies:replace_dropped_money()
    local map = game.GetMap()

    --- Prints the failure and leaves the records to be written again.
    -- @param error_text [String]
    local function rolled_back(error_text)
      report_failure('The dropped money of the map', error_text)

      for record in pairs(records) do
        if !record.removed then
          record.dirty = true
        end
      end
    end

    DroppedMoney:transaction(function(transaction)
      transaction:after_commit(function()
        self.dropped_money_stale = nil

        for record in pairs(records) do
          if record.removed then
            records[record] = nil
          end
        end
      end)

      transaction:after_rollback(rolled_back)

      DroppedMoney:where('map', map):delete_all()
      reset_records()

      for record in pairs(records) do
        if !record.removed then
          record.dirty = nil
          record:save()
        end
      end
    end)
  end
end

--- Writes the records of money that has moved or been frozen or unfrozen since it was last
-- written, and the records whose last write or delete has failed. Records whose insert is
-- still running are left to it. While the rows of the map are stale (see
-- `Currencies:forget_dropped_money`), it deletes them instead if the
-- `currencies_save_dropped_money` config is off, and replaces them with the records if it is
-- on. Does nothing before the data of the server has loaded. Server only.
function Currencies:save_dropped_money()
  if !Flux.data_loaded then return end

  if self.dropped_money_stale then
    if Config.get('currencies_save_dropped_money') then
      self:replace_dropped_money()
    else
      self:delete_stale_dropped_money()
    end

    return
  end

  for record in pairs(records) do
    if record.fetched and !record.id then continue end

    local money_ent = record.entity

    if record.removed then
      if record.dirty then
        self:delete_dropped_money(record)
      end
    elseif IsValid(money_ent) and placement_changed(record, money_ent) then
      copy_placement(record, money_ent)
      self:save_dropped_money_record(record)
    elseif record.dirty then
      self:save_dropped_money_record(record)
    end
  end
end

--- Builds the records of the fl_money entities of the map that have none and writes them in
-- place of the rows that the map has, which are stale, in one transaction. Called when the
-- `currencies_save_dropped_money` config is turned on; before the data of the server has
-- loaded, the rows are left to the first save. Server only.
function Currencies:record_dropped_money()
  for _, money_ent in ipairs(ents.FindByClass('fl_money')) do
    if !money_ent.dropped_money and !money_ent:IsMarkedForDeletion() then
      self:build_dropped_money(money_ent)
    end
  end

  self.dropped_money_stale = true

  if Flux.data_loaded then
    self:replace_dropped_money()
  end
end

--- Forgets the records of the dropped money of the map, leaving the money in the world, and
-- marks the rows of the map as stale in `Currencies.dropped_money_stale`, which is kept
-- across a code refresh. Stale rows are deleted at once once the data of the server has
-- loaded, and by every save until that has worked, while the
-- `currencies_save_dropped_money` config stays off; turning it on replaces them. Called when
-- the config is turned off and when the data loads while it is off. Server only.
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

  self.dropped_money_stale = true

  if Flux.data_loaded then
    self:delete_stale_dropped_money()
  end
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
