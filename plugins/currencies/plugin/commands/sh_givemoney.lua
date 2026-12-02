--- Command that gives an amount of the player's money to the entity they are looking at.

CMD.name = 'GiveMoney'
CMD.description = 'command.givemoney.description'
CMD.syntax = 'command.givemoney.syntax'
CMD.category = 'permission.categories.general'
CMD.arguments = 1
CMD.arg_types = { 'text', 'currency' }
CMD.aliases = { 'givecash', 'givetokens' }

--- Returns the translated command description with the available currency IDs listed.
-- @return [String]
function CMD:get_description()
  return t(self.description, { currencies = table.concat(Currencies:get_visible(PLAYER), ', ') })
end

--- Gives money to the entity the player is looking at.
-- @param actor [Player the player who ran the command]
-- @param amount [String amount to give as it was typed, read with `Currencies:parse`]
-- @param currency=nil [String currency ID; the default currency is used when it is
--   omitted, see `Currencies:get_default_currency`]
function CMD:on_run(actor, amount, currency)
  currency = Currencies:resolve_currency(currency)

  if !currency then
    actor:notify('error.invalid_currency')

    return
  end

  local value = Currencies:parse(currency, amount)

  if !value then
    actor:notify('error.invalid_amount')

    return
  end

  local success, err = actor:give_money_to(nil, currency, value)

  if success == false and err then
    actor:notify(err)
  end
end
