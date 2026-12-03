--- Buying and selling of ownable doors, serverside.
-- `Doors:buy` and `Doors:sell` are what the door menu of a player asks for: they check the
-- rules, ask the PlayerCanBuyDoor and PlayerCanSellDoor hooks, move the money through the
-- Currencies plugin and write the doors. `Doors:get_refund` is what the owner gets back for a
-- sale, the doors_sell_share percent of what was paid.
--
-- A purchase or a sale changes the owner and the balance of the player in memory first and
-- then writes, in one transaction, the balance of the player, the row of the main door and,
-- for a sale, the deletion of its access rows. If the transaction rolls back, the owner, the
-- locks and the balance are set back and the purchase or sale is refused. A door that changes
-- hands without money is written without a transaction. The server waits while a transaction
-- runs, so a player buys or sells a door at most once a second (`Doors:is_throttled`).

if !Doors then
  PLUGIN:set_global('Doors')
end

local Color = Color
local CurTime = CurTime

--- How many seconds a player waits after asking to buy or sell a door before they can ask
-- again.
const trade_interval = 1

--- Checks whether a player has asked to buy or sell a door less than a second ago, and starts
-- their wait for the next time when they have not.
-- @param actor [Player]
-- @return [Boolean true if the player has to wait]
function Doors:is_throttled(actor)
  local cur_time = CurTime()

  if actor.next_door_trade and actor.next_door_trade > cur_time then
    return true
  end

  actor.next_door_trade = cur_time + trade_interval

  return false
end

--- Returns what the owner of a door gets back for selling it: the doors_sell_share percent
-- of what the door was bought for, rounded down to a whole amount.
-- @param entity [Entity the door]
-- @return [Number the refund, 0 if there is none, String ID of the currency of the refund,
--   nil if there is none]
function Doors:get_refund(entity)
  local owner = self:get_owner(entity)

  if !owner or !Currencies or !isstring(owner.currency) then return 0 end

  if !Currencies:find_currency(owner.currency) then return 0 end

  local share = math.Clamp(tonumber(Config.get('doors_sell_share')) or 0, 0, 100)
  local refund = Currencies:round((tonumber(owner.paid) or 0) * share / 100, true)

  if refund <= 0 then return 0 end

  return refund, owner.currency
end

--- Sets the owner, the access list and the text of a group of doors back to what they were
-- before a purchase or a sale that has been rolled back, and locks the doors again that were
-- locked. Writes nothing; the doors it locks again are marked for the next save.
-- @param root [Entity the main door of the group]
-- @param owner=nil [Map the owner to put back]
-- @param access=nil [Map the access list to put back]
-- @param text=nil [String the text to put back]
-- @param locked=nil [List<Entity> the doors of the group to lock again]
function Doors:restore_owner(root, owner, access, text, locked)
  local state = self:get_state(root)
  local current = state.owner

  state.owner = owner
  state.access = access
  state.text = text

  for _, door in ipairs(locked or {}) do
    if IsValid(door) then
      self.properties['locked'].on_load(door, true)
      self:mark_dirty(door)
    end
  end

  self:sync(root)

  hook.Run('DoorOwnerChanged', root, owner, current)
end

--- Writes a purchase or a sale in one transaction: the balance of the player in a currency, the
-- row of the main door and, for a sale, the deletion of its access rows. If the transaction
-- rolls back, the failure is printed, revert puts memory back and the door is written again by
-- the next save. Joins the transaction that is open, if any; on_commit and revert then run on
-- the outcome of that one, after this has returned.
-- @param actor [Player]
-- @param root [Entity the main door of the group]
-- @param currency [String ID of the currency of the balance to write]
-- @param sold [Boolean whether the door has been sold]
-- @param revert [Function puts memory back]
-- @param on_commit=nil [Function called once the trade has been written]
-- @return [Boolean false if the trade has been rolled back by the time this returns, true if it
--   has been committed or has joined a transaction that is open]
function Doors:save_trade(actor, root, currency, sold, revert, on_commit)
  local record = self:find_record(root)
  local failed = false

  --- Prints the failure, puts memory back and leaves the door to the next save.
  -- @param error_text [String]
  local function rolled_back(error_text)
    failed = true

    ErrorNoHalt('Doors - The '..(sold ? 'sale' : 'purchase')..' of a door could not be written: '
      ..tostring(error_text)..'\n')

    revert()

    if record then
      record.dirty = true
    end
  end

  Door:transaction(function(transaction)
    if on_commit then
      transaction:after_commit(on_commit)
    end

    transaction:after_rollback(rolled_back)

    Currencies:save_balance(actor, currency)
    self:save_door(root)

    if sold then
      self:save_accesses(root)
    end
  end)

  return !failed
end

--- Makes the active character of a player buy a door and the doors linked with it: checks
-- that the player has not asked to buy or sell a door less than a second ago, that the door
-- is for sale, the door limit of the character and their money, asks the PlayerCanBuyDoor
-- hook, takes the price, makes the character the owner and writes the purchase. The player is
-- told about a purchase; a refusal is returned for the caller to tell.
-- ```
-- local success, reason, arguments = Doors:buy(actor, entity)
--
-- if !success then
--   actor:notify(reason, arguments)
-- end
-- ```
-- @param actor [Player]
-- @param entity [Entity the door]
-- @return [Boolean whether the door was bought, String error phrase if it was not, Map
--   arguments of the phrase]
function Doors:buy(actor, entity)
  if self:is_throttled(actor) then return false, 'error.wait' end

  local root = self:get_root(entity)
  local state = self:get_state(root)

  if !state.ownable then return false, 'error.door.not_ownable' end
  if state.owner then return false, 'error.door.already_owned' end

  local character_id = self:get_character_id(actor)

  if !character_id then return false, 'error.cant_now' end

  local limit = tonumber(Config.get('doors_limit')) or 0

  if limit > 0 and self:count_owned(character_id) >= limit then
    return false, 'error.door.limit', { limit = limit }
  end

  local price, currency = self:get_price(root)
  local currency_data = currency and Currencies:find_currency(currency)

  if price > 0 and !actor:has_money(currency, price) then
    return false, 'error.door.cant_afford', {
      value = Currencies:format_amount(currency, price),
      currency = currency_data.name
    }
  end

  --- Asks whether a player may buy a door. Called on the server once the door is known to
  -- be for sale, the character to be under its door limit and the player to have the
  -- money, before anything is taken.
  -- @param actor [Player]
  -- @param entity [Entity the door, or the main door of its group]
  -- @param price [Number what the player is about to pay, 0 if the door is free]
  -- @param currency [String ID of the currency of the price, nil if there is none]
  -- @return [Boolean return false to refuse the purchase, String error phrase to show the
  --   player, Map arguments of the phrase]
  local allowed, reason, arguments = hook.Run('PlayerCanBuyDoor', actor, root, price, currency)

  if allowed == false then
    return false, reason or 'error.door.cannot_buy', arguments
  end

  if price <= 0 then
    self:set_owner(root, character_id)
    self:save_door(root)

    actor:notify('notification.door.taken', nil, Color('lightgreen'))

    return true
  end

  actor:take_money(currency, price)

  self:set_owner(root, character_id, price, currency)

  local saved = self:save_trade(actor, root, currency, false, function()
    self:restore_owner(root)

    actor:set_money(currency, actor:get_money(currency) + price)
  end)

  if !saved then
    return false, 'error.door.not_saved'
  end

  actor:notify('notification.door.bought', {
    value = Currencies:format_amount(currency, price),
    currency = currency_data.name
  }, Color('lightgreen'))

  return true
end

--- Makes a player sell a door that their active character owns, together with the doors
-- linked with it: asks the PlayerCanSellDoor hook, pays the refund, releases the door and
-- writes the sale. Nothing changes if the CanEntityReceiveMoney hook refuses the refund, or
-- if the player has asked to buy or sell a door less than a second ago. The refund is reported
-- with the EntityMoneyReceived hook once the sale has been written. The player is told about a
-- sale, with the refund they have actually received; a refusal is returned for the caller to
-- tell.
-- @param actor [Player]
-- @param entity [Entity the door]
-- @return [Boolean whether the door was sold, String error phrase if it was not, Map
--   arguments of the phrase]
function Doors:sell(actor, entity)
  if self:is_throttled(actor) then return false, 'error.wait' end

  local root = self:get_root(entity)

  if self:get_access_level(actor, root) < DOOR_ACCESS_OWNER then
    return false, 'error.door.not_owner'
  end

  local refund, currency = self:get_refund(root)

  --- Asks whether a player may sell a door that their character owns. Called on the
  -- server before the door is released.
  -- @param actor [Player]
  -- @param entity [Entity the door, or the main door of its group]
  -- @param refund [Number what the player is about to get back, 0 if nothing]
  -- @param currency [String ID of the currency of the refund, nil if there is none]
  -- @return [Boolean return false to refuse the sale, String error phrase to show the
  --   player, Map arguments of the phrase]
  local allowed, reason, arguments = hook.Run('PlayerCanSellDoor', actor, root, refund, currency)

  if allowed == false then
    return false, reason or 'error.door.cannot_sell', arguments
  end

  local received = 0

  if refund > 0 then
    received = Currencies:adjust_received(actor, currency, refund, 'door_sale')

    if received == false then
      return false, 'error.money_refused'
    end

    if received > 0 then
      actor:set_money(currency, actor:get_money(currency) + received)
    end
  end

  local state = self:get_state(root)
  local owner, access, text = state.owner, state.access, state.text
  local locked = {}

  for _, door in ipairs(self:get_group(root)) do
    if door:get_nv('fl_locked') then
      locked[#locked + 1] = door
    end
  end

  self:clear_owner(root)

  if received <= 0 then
    self:save_door(root)
    self:save_accesses(root)

    actor:notify('notification.door.abandoned')

    return true
  end

  local saved = self:save_trade(actor, root, currency, true, function()
    self:restore_owner(root, owner, access, text, locked)

    actor:set_money(currency, actor:get_money(currency) - received)
  end, function()
    Currencies:report_received(actor, currency, received, 'door_sale')
  end)

  if !saved then
    return false, 'error.door.not_saved'
  end

  actor:notify('notification.door.sold', {
    value = Currencies:format_amount(currency, received),
    currency = Currencies:find_currency(currency).name
  }, Color('lightgreen'))

  return true
end
