--- Purchases and sales: carries out the trades that the trade panel asks for, checking the
-- session of the customer, the stock and the money of both sides and the room in the
-- inventory of the customer.
--
-- A trade changes memory first and then writes, in one transaction, the balance of the
-- customer, the money pool of the vendor and the stock of the item (`Vendors:commit_trade`). If
-- the transaction rolls back, the balance, the money pool, the stock and the item are put back
-- and the customer is told. A trade that changes none of them writes nothing. The server waits
-- while a transaction runs, so a player trades at most once a second. The item instance that a
-- trade creates or removes is written by the items storage on its own schedule.

if !Vendors then
  PLUGIN:set_global('Vendors')
end

--- How many seconds a player waits after a trade before the next one.
const trade_interval = 1

--- Writes a trade in one transaction: the balance of the customer, if money has changed hands,
-- and the side of the vendor (see `Vendors:save_trade`). Nothing is written when no money has
-- changed hands and the stock of the item is unlimited. If the transaction rolls back, the
-- failure is printed, revert puts memory back, the vendor is marked to be written in full by the
-- next save, as the side of the vendor may have been committed when the outcome of the commit
-- is unknown, and the customer is told. Joins the transaction that is open, if any; on_commit
-- and revert then run on the outcome of that one, after this has returned.
-- @param actor [Player the customer]
-- @param vendor [Entity]
-- @param currency [String currency ID]
-- @param amount [Number the money that has changed hands]
-- @param item_id=nil [String ID of the item whose stock has changed]
-- @param revert [Function puts memory back]
-- @param on_commit=nil [Function called once the trade has been written, or at once when there
--   is nothing to write]
-- @return [Boolean false if the trade has been rolled back by the time this returns, true if
--   it has been committed, has joined a transaction that is open or had nothing to write]
function Vendors:commit_trade(actor, vendor, currency, amount, item_id, revert, on_commit)
  local entry = item_id and vendor.vendor_data.sells[item_id]

  if amount <= 0 and !entry?.stock then
    if on_commit then
      on_commit()
    end

    return true
  end

  local failed = false

  --- Prints the failure, puts memory back, leaves the vendor to the next save and tells the
  -- customer.
  -- @param error_text [String]
  local function rolled_back(error_text)
    local record = vendor.vendor_record

    failed = true

    ErrorNoHalt('Vendors - A trade with vendor '..tostring(record?.id)..' could not be written: '
      ..tostring(error_text)..'\n')

    revert()

    if record then
      record.dirty = true
    end

    actor:notify('error.money_not_saved')
  end

  Vendor:transaction(function(transaction)
    if on_commit then
      transaction:after_commit(on_commit)
    end

    transaction:after_rollback(rolled_back)

    if amount > 0 then
      Currencies:save_balance(actor, currency)
    end

    self:save_trade(vendor, item_id)
  end)

  return !failed
end

--- Checks the things that every trade starts with: the session of the player, the time since
-- their last trade and the currency of the vendor.
-- @param actor [Player]
-- @param vendor [Entity]
-- @return [Map the session of the player, or nil if no trade may happen right now]
function Vendors:begin_trade(actor, vendor)
  if !IsValid(actor) then return end

  local session = self:check_session(actor, vendor)

  if !session then return end

  local cur_time = CurTime()

  if actor.next_vendor_trade and actor.next_vendor_trade > cur_time then return end

  actor.next_vendor_trade = cur_time + trade_interval

  if !Currencies:find_currency(vendor.vendor_data.currency) then
    actor:notify('error.invalid_currency')

    return
  end

  return session
end

--- Sells an item of a vendor to a player who is trading with it. Refused if the vendor does
-- not sell the item or has none left, if the PlayerCanBuyFromVendor hook vetoes it, if the
-- player cannot afford the item, if the CanItemTransfer hook keeps it out of their default
-- inventory (as it does while that inventory is disabled) or if they have no room for it,
-- where the hook is given the template of the item. Otherwise a new item instance goes to
-- the default inventory of the player, the price is taken from them and added to the money
-- pool of the vendor, the stock goes down by one, and the trade is written.
-- @param actor [Player the customer]
-- @param vendor [Entity]
-- @param item_id [String]
-- @return [Boolean whether the item has been sold]
function Vendors:buy(actor, vendor, item_id)
  local session = self:begin_trade(actor, vendor)

  if !session then return false end

  local data = vendor.vendor_data
  local entry = data.sells[item_id]
  local item_table = entry and Item.find_by_id(item_id)

  if !item_table then return false end

  if entry.stock and entry.stock < 1 then
    self:say(vendor, actor, 'no_stock')

    return false
  end

  local currency = data.currency
  local price = self:get_sell_price(vendor, item_id, actor)

  --- Decides whether a player may buy an item from a vendor. Called on the server once the
  -- vendor is known to sell the item and to have it in stock, before the money and the
  -- inventory of the player are checked; those checks are made whatever the hook returns,
  -- so returning true does not let a purchase through that they refuse.
  -- @param actor [Player The customer]
  -- @param vendor [Entity The vendor]
  -- @param item_table [Item The template of the item]
  -- @param price [Number What the player is going to pay]
  -- @return [Boolean Return false to refuse the purchase, String Error phrase to notify
  --   the player with, Map Arguments of that phrase]
  local allowed, reason, arguments = hook.Run('PlayerCanBuyFromVendor', actor, vendor, item_table, price)

  if allowed == false then
    actor:notify(reason or 'error.vendor.cannot_buy', arguments)

    return false
  end

  if !actor:has_money(currency, price) then
    self:say(vendor, actor, 'no_money')

    return false
  end

  local inventory = actor:get_inventories()[actor.default_inventory or 'main_inventory']

  if !inventory then return false end

  local transferable, transfer_error = hook.Run('CanItemTransfer', item_table, inventory)

  if transferable == false then
    actor:notify(transfer_error or 'error.vendor.cannot_buy')

    return false
  end

  local width, height = inventory:get_item_size(item_table)

  if !inventory:find_position(item_table, width, height) then
    actor:notify('error.inventory.no_space')

    return false
  end

  local item_obj = Item.create(item_id)

  if !item_obj then return false end

  local success, error_text = actor:add_item(item_obj, inventory.type)

  if !success then
    Item.remove(item_obj)
    actor:notify(error_text or 'error.inventory.no_space')

    return false
  end

  if price > 0 then
    actor:take_money(currency, price)
  end

  local money = data.money

  if money then
    data.money = math.min(money + price, self.max_price)
  end

  if entry.stock then
    entry.stock -= 1
  end

  local saved = self:commit_trade(actor, vendor, currency, price, item_id, function()
    if price > 0 then
      actor:set_money(currency, actor:get_money(currency) + price)
    end

    data.money = money

    if entry.stock then
      entry.stock += 1
    end

    local item_inventory = Inventories.find_by_item(item_obj)

    if item_inventory then
      item_inventory:destroy_item(item_obj)
    else
      Item.remove(item_obj)
    end
  end)

  if !saved then
    self:send_trade_change(vendor, actor, item_id)

    return false
  end

  session.traded = true

  actor:notify('notification.vendor.bought', {
    item = item_obj:get_name(),
    price = Currencies:format_amount(currency, price),
    currency = Currencies:find_currency(currency).name
  })

  --- Called on the server after a player has bought an item from a vendor: the item is in
  -- their inventory and the money has changed hands.
  -- @param actor [Player The customer]
  -- @param vendor [Entity The vendor]
  -- @param item_obj [Item The new item instance]
  -- @param price [Number What the player has paid]
  hook.Run('PlayerBoughtFromVendor', actor, vendor, item_obj, price)

  self:send_trade_change(vendor, actor, item_id)

  return true
end

--- Buys an item from a player who is trading with a vendor. Refused if the player does not
-- have the item, if the vendor does not take it, if the PlayerCanDropItem or the
-- PlayerCanSellToVendor hook vetoes it, if the money pool of the vendor does not cover the
-- price or if the CanEntityReceiveMoney hook refuses the money. The item is taken out of the
-- inventory of the player, then the player is paid and the money pool of the vendor goes down
-- by what the player has received, which the GetReceivedMoney hook may have lowered. Once the
-- trade has been written the item is removed and the payment is reported with the
-- EntityMoneyReceived hook; if the write fails, the item goes back where it was and the payment
-- is taken back.
-- @param actor [Player the customer]
-- @param vendor [Entity]
-- @param instance_id [Number instance ID of the item]
-- @return [Boolean whether the item has been bought]
-- @see [Vendors#can_buy_item]
function Vendors:sell(actor, vendor, instance_id)
  local session = self:begin_trade(actor, vendor)

  if !session or !isnumber(instance_id) then return false end

  local has_item, item_obj = actor:has_item_by_id(instance_id)

  if !has_item or !item_obj then return false end

  local inventory = Inventories.find(item_obj.inventory_id)

  if !inventory or inventory.owner != actor then return false end

  local data = vendor.vendor_data
  local currency = data.currency
  local accepted, error_text = self:can_buy_item(vendor, item_obj)

  if !accepted then
    if error_text then
      actor:notify(error_text)
    end

    return false
  end

  if hook.Run('PlayerCanDropItem', actor, item_obj) == false then
    actor:notify('error.vendor.cannot_sell')

    return false
  end

  local price = self:get_buy_price(vendor, item_obj, actor)

  --- Decides whether a player may sell an item to a vendor. Called on the server once the
  -- vendor is known to take the item, before its money pool is checked; that check is made
  -- whatever the hook returns, so returning true does not let a sale through that it
  -- refuses.
  -- @param actor [Player The customer]
  -- @param vendor [Entity The vendor]
  -- @param item_obj [Item The item instance of the player]
  -- @param price [Number What the player is going to be paid]
  -- @return [Boolean Return false to refuse the sale, String Error phrase to notify the
  --   player with, Map Arguments of that phrase]
  local allowed, reason, arguments = hook.Run('PlayerCanSellToVendor', actor, vendor, item_obj, price)

  if allowed == false then
    actor:notify(reason or 'error.vendor.cannot_sell', arguments)

    return false
  end

  if data.money and data.money < price then
    self:say(vendor, actor, 'broke')

    return false
  end

  local item_name = item_obj:get_name()
  local paid = 0

  if price > 0 then
    paid = Currencies:adjust_received(actor, currency, price, vendor)

    if paid == false then
      actor:notify('error.money_refused')

      return false
    end
  end

  local x, y = item_obj.x, item_obj.y

  if !inventory:release_item(item_obj) then
    inventory:sync()

    return false
  end

  if paid > 0 then
    actor:set_money(currency, actor:get_money(currency) + paid)
  end

  local money = data.money

  if money then
    data.money = math.max(money - paid, 0)
  end

  local saved = self:commit_trade(actor, vendor, currency, paid, nil, function()
    if paid > 0 then
      actor:set_money(currency, actor:get_money(currency) - paid)
    end

    data.money = money

    inventory:add_item(item_obj, x, y)
  end, function()
    Currencies:report_received(actor, currency, paid, vendor)
  end)

  inventory:sync()

  if !saved then
    self:send_trade_change(vendor, actor)

    return false
  end

  Item.remove(item_obj)

  session.traded = true

  actor:notify('notification.vendor.sold', {
    item = item_name,
    price = Currencies:format_amount(currency, paid),
    currency = Currencies:find_currency(currency).name
  })

  --- Called on the server after a player has sold an item to a vendor: the item has been
  -- taken from their inventory and removed, and the money has changed hands.
  -- @param actor [Player The customer]
  -- @param vendor [Entity The vendor]
  -- @param item_obj [Item The item instance that was sold; it does not exist anymore]
  -- @param price [Number What the player has been paid, after the GetReceivedMoney hook]
  hook.Run('PlayerSoldToVendor', actor, vendor, item_obj, paid)

  self:send_trade_change(vendor, actor)

  return true
end
