--- Server-side receivers of the Currencies plugin: the requests of the money panel to give,
-- drop and take money. Money can only be taken from an entity that has an inventory open for
-- the player who asks: a container, or another player whose inventories are being viewed.
-- The receivers check the types of what they are sent; `Entity:give_money_to` and
-- `Entity:drop_money` check the currencies and refuse an amount that is not a whole number.

local IsValid = IsValid
local CurTime = CurTime
local cable_send = Cable.send

local give_interval = 0.5

Cable.receive('fl_currency_give', function(actor, amount, currency, target)
  if !isnumber(amount) or !isstring(currency) then return end
  if target != nil and !isentity(target) then return end

  local cur_time = CurTime()

  if actor.next_money_give and actor.next_money_give > cur_time then
    actor:notify('error.wait')

    return
  end

  actor.next_money_give = cur_time + give_interval

  local success, err = actor:give_money_to(target, currency, amount)

  if success == false and err then
    actor:notify(err)
  end

  cable_send(actor, 'fl_rebuild_currency_panel')
end)

Cable.receive('fl_currency_drop', function(actor, amount, currency)
  if !isnumber(amount) or !isstring(currency) then return end

  local success, err = actor:drop_money(currency, amount)

  if success == false and err then
    actor:notify(err)
  end

  cable_send(actor, 'fl_rebuild_currency_panel')
end)

Cable.receive('fl_currency_take', function(actor, entity, amount, currency)
  if !isnumber(amount) or !isstring(currency) then return end
  if !isentity(entity) or !IsValid(entity) or entity == actor then return end

  local inventory = Currencies:find_open_inventory(actor, entity)

  if !inventory then return end

  local success, err = entity:give_money_to(actor, currency, amount)

  if success == false and err then
    actor:notify(err)
  end

  cable_send(inventory.receivers, 'fl_rebuild_currency_panel')
end)
