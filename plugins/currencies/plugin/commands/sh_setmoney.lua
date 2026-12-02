--- Staff command that sets how much of a currency one or more players have.

CMD.name = 'SetMoney'
CMD.description = 'command.setmoney.description'
CMD.syntax = 'command.setmoney.syntax'
CMD.category = 'permission.categories.character_management'
CMD.arguments = 2
CMD.arg_types = { 'player', 'text', 'currency' }
CMD.aliases = { 'setcash', 'settokens' }

--- Returns the translated command description with every registered currency ID listed.
-- @return [String]
function CMD:get_description()
  local currencies = {}

  for currency_id in pairs(Currencies:all()) do
    table.insert(currencies, currency_id)
  end

  return t(self.description, { currencies = table.concat(currencies, ', ') })
end

--- Sets the balance of a currency for every target and notifies the targets and staff.
-- @param actor [Player the player who ran the command]
-- @param targets [List<Player> players matched by the first command argument]
-- @param amount [String new balance as it was typed, read with `Currencies:parse`]
-- @param currency=nil [String currency ID; the default currency is used when it is
--   omitted, see `Currencies:get_default_currency`]
function CMD:on_run(actor, targets, amount, currency)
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

  local currency_data = Currencies:find_currency(currency)
  local shown = Currencies:format_amount(currency, value)

  for _, target in ipairs(targets) do
    target:set_money(currency, value)
    target:notify('notification.currency.set', { value = shown, currency = currency_data.name })
  end

  self:notify_staff('command.setmoney.message', {
    player = get_player_name(actor),
    target = util.player_list_to_string(targets),
    value = shown,
    currency = currency_data.name
  })
end
