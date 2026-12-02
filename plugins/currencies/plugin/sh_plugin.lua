--- Currencies gives characters and containers money in any number of currencies.
-- A currency is registered with `Currencies:register_currency`. A character gets a `Currency`
-- record with a balance for every registered currency when it is created, and containers hold
-- money as well. Balances are read and changed through the `Entity` extensions, such as
-- `Entity:get_money`, `Entity:give_money` and `Entity:give_money_to`. Players give money to
-- what they are looking at, drop it as an fl_money entity, and move it in and out of
-- containers with the money panel next to their inventory.
--
-- An amount is a whole number of the smallest unit of its currency, in memory, on the network
-- and in the database. How it is shown and typed is up to the currency, which can have 150
-- shown as `$1.50` (its `decimals` and `format`): `Currencies:format` and
-- `Currencies:format_amount` write an amount for a person to read, `Currencies:parse` reads
-- one that a person has typed, and nothing else knows about it.
--
-- One currency is the default one: the money commands use it when no currency is named, and
-- so can any other plugin, by calling `Currencies:get_default_currency`. It is named by the
-- `currencies_default` config; while that config is not set, the only registered currency is
-- the default one.
--
-- A new character starts with the `starting_amount` of every currency, which is 0 unless the
-- currency is registered with another one. The `currencies_starting_money` config replaces it for the
-- default currency, and the `GetStartingMoney` hook has the last word.
--
-- Money that lies in the world is kept in the `dropped_money` table of the map while the
-- `currencies_save_dropped_money` config is on, and comes back after a restart and a map
-- cleanup. Money that changes hands between two holders, dropped or picked up, is written
-- for both sides in one transaction: `Currencies:save_balance` writes the side of a player,
-- the `SaveEntityMoney` hook that of any other holder. The server waits while such a
-- transaction runs, so a player moves money at most once every half second
-- (`Currencies:is_throttled`). Money is neither dropped, picked up nor given, and no row of
-- dropped money is written, before the data of the server has loaded (`Flux.data_loaded`); the
-- player who asks is told so.
--
-- Hooks decide what is allowed: `CanEntityContainMoney` names the entities that can hold
-- money, `CanEntitySpendMoney`, `CanEntityGiveMoney`, `PlayerCanDropMoney` and
-- `PlayerCanPickupMoney` can refuse to move it, `PrePlayerPickupMoney` can still cancel an
-- allowed pickup, `CanEntityReceiveMoney` refuses and `GetReceivedMoney` changes the money
-- that an entity is given, `EntityMoneyReceived` reports the money it was given once that
-- has been written, and
-- `EntityMoneyChanged` reports every change of a balance.

local isstring = isstring
local math_abs = math.abs
local math_floor = math.floor
local string_format = string.format
local string_rep = string.rep

PLUGIN:set_global('Currencies')

local stored = Currencies.stored or {}
Currencies.stored = stored

local fallback_model = 'models/props_lab/box01a.mdl'

--- The largest amount that `Currencies:is_valid_amount` accepts, 2^53 - 1, the last whole number
-- up to which every whole number is exact.
const max_amount = 9_007_199_254_740_991

do
  --- Registers a currency. Characters created afterward get a balance record for it.
  -- ```
  -- Currencies:register_currency('dollars', {
  --   name = 'currency.dollars.name',
  --   symbol = '$',
  --   -- 150 is shown as $1.50 and 1.50 typed by a player is 150.
  --   decimals = 2,
  --   format = '{symbol}{amount}',
  --   hidden = false,
  --   -- How much of it a new character starts with, in cents.
  --   starting_amount = 10_000,
  --   -- Model of dropped money, and optionally models for larger amounts.
  --   model = 'models/props_lab/box01a.mdl',
  --   model_table = { [50_000] = 'models/props_c17/briefcase001a.mdl' }
  -- })
  -- ```
  -- @param id [String currency ID; it is stored in lower case, and lookups lower-case the ID
  --   they are given]
  -- @param data [Map currency definition: name (phrase), symbol, decimals (how many digits of
  --   an amount are shown behind the point, 0 if left out), format (the pattern of a full
  --   amount with {amount}, {symbol} and {name}; '{amount} {symbol}' if left out, or
  --   '{amount} {name}' without a symbol), hidden, starting_amount, model, model_table.
  --   Amounts are whole numbers of the smallest unit]
  function Currencies:register_currency(id, data)
    if !isstring(id) or id == '' or !istable(data) then
      ErrorNoHalt('Currencies: register_currency needs a currency ID and a table that defines the currency.\n')

      return
    end

    stored[id:lower()] = data
  end

  --- Returns every registered currency.
  -- @return [Map currency definitions keyed by currency ID]
  function Currencies:all()
    return stored
  end

  --- Returns the definition of a registered currency.
  -- @param id [String currency ID, letter case is ignored]
  -- @return [Map currency definition, or nil if it is not registered]
  function Currencies:find_currency(id)
    return isstring(id) and stored[id:lower()] or nil
  end

  --- Rounds an amount of money to a whole number of the smallest unit of its currency, which is
  -- what every currency counts.
  -- ```
  -- Currencies:round(12.5)       -- 13
  -- Currencies:round(12.5, true) -- 12
  -- ```
  -- @param amount [Number]
  -- @param down=false [Boolean round down instead of to the nearest value, for amounts that
  --   are paid out]
  -- @return [Number the rounded amount]
  function Currencies:round(amount, down)
    if down then
      return math_floor(amount + 0.000001)
    end

    return math.round(amount)
  end

  --- Checks whether a value is an amount of money: a whole number from 0 to 2^53 - 1, beyond
  -- which numbers are not exact. NaN and the infinities are not amounts.
  -- ```
  -- Currencies:is_valid_amount(150) -- true
  -- Currencies:is_valid_amount(1.5) -- false
  -- Currencies:is_valid_amount(-1)  -- false
  -- ```
  -- @param amount [Any]
  -- @return [Boolean]
  function Currencies:is_valid_amount(amount)
    return isnumber(amount) and amount >= 0 and amount <= max_amount and amount == math_floor(amount)
  end

  --- Writes an amount of a currency as a person reads the number: the last `decimals` digits
  -- of the currency stand behind the point, and a negative amount has a minus sign in front.
  -- No digits are grouped.
  -- ```
  -- Currencies:format_amount('dollars', 150) -- '1.50' with two decimals
  -- Currencies:format_amount('dollars', 5)   -- '0.05'
  -- Currencies:format_amount('tokens', 150)  -- '150' without decimals
  -- ```
  -- @param id [String currency ID, letter case is ignored; a currency that is not registered
  --   has no decimals]
  -- @param amount [Number whole number of the smallest unit]
  -- @return [String]
  function Currencies:format_amount(id, amount)
    local currency_data = self:find_currency(id)
    local decimals = currency_data and currency_data.decimals or 0
    local digits = string_format('%.0f', math_abs(amount))

    if decimals > 0 then
      if #digits <= decimals then
        digits = string_rep('0', decimals - #digits + 1)..digits
      end

      digits = digits:sub(1, -decimals - 1)..'.'..digits:sub(-decimals)
    end

    return amount < 0 ? '-'..digits : digits
  end

  --- Returns the pattern that `Currencies:format` fills in for a currency: its `format`, or
  -- `'{amount} {symbol}'` if it has a symbol and `'{amount} {name}'` if it has none.
  -- ```
  -- local text = Currencies:format('tokens', 50)
  --
  -- if !Currencies:get_format('tokens'):find('{name}', 1, true) then
  --   text = t('ui.currency.balance', { currency = t'currency.tokens', amount = text })
  -- end
  -- ```
  -- @param id [String currency ID, letter case is ignored]
  -- @return [String the pattern, nil if the currency is not registered]
  function Currencies:get_format(id)
    local currency_data = self:find_currency(id)

    if !currency_data then return end

    return currency_data.format or (currency_data.symbol ? '{amount} {symbol}' : '{amount} {name}')
  end

  local fields = {}

  --- Writes an amount of a currency as a person reads it, with the pattern of
  -- `Currencies:get_format`: `{amount}` is the number of `Currencies:format_amount`,
  -- `{symbol}` the symbol of the currency and `{name}` its name, translated into the language
  -- of the realm the function runs on, so the `{name}` form is meant for the client. The minus
  -- sign of a negative amount goes in front of the whole text.
  -- ```
  -- Currencies:format('dollars', 150)  -- '$1.50' with the format '{symbol}{amount}'
  -- Currencies:format('dollars', -150) -- '-$1.50'
  -- Currencies:format('tokens', 50)    -- '50 ₮' with the symbol '₮' and no format
  -- ```
  -- @param id [String currency ID, letter case is ignored]
  -- @param amount [Number whole number of the smallest unit]
  -- @return [String the filled-in pattern; the number alone if the currency is not
  --   registered]
  function Currencies:format(id, amount)
    local pattern = self:get_format(id)

    if !pattern then
      return self:format_amount(id, amount)
    end

    local currency_data = self:find_currency(id)

    fields.amount = self:format_amount(id, math_abs(amount))
    fields.symbol = currency_data.symbol or ''
    fields.name = t(currency_data.name)

    local text = pattern:gsub('{(%a+)}', fields)

    return amount < 0 ? '-'..text : text
  end

  --- Reads an amount of a currency that a person has typed, such as `1.50` for 150 of a
  -- currency with two decimals. The text is digits with at most one point and at least one
  -- digit, with no more digits behind the point than the currency has decimals; spaces
  -- around it are ignored. Nothing is rounded: anything else, a sign included, is refused, and
  -- so is an amount that `Currencies:is_valid_amount` refuses.
  -- ```
  -- Currencies:parse('dollars', '1.5')   -- 150
  -- Currencies:parse('dollars', '1.505') -- nil
  -- Currencies:parse('tokens', '50')     -- 50
  -- ```
  -- @param id [String currency ID, letter case is ignored; a currency that is not registered
  --   has no decimals]
  -- @param text [String what was typed]
  -- @return [Number the whole amount of the smallest unit, 0 included; nil if the text is not
  --   an amount of the currency]
  function Currencies:parse(id, text)
    if !isstring(text) then return end

    local whole, fraction = text:Trim():match('^(%d*)%.?(%d*)$')

    if !whole or whole == '' and fraction == '' then return end

    local currency_data = self:find_currency(id)
    local decimals = currency_data and currency_data.decimals or 0

    if #fraction > decimals then return end

    local amount = tonumber(whole..fraction..string_rep('0', decimals - #fraction))

    if self:is_valid_amount(amount) then
      return amount
    end
  end

  --- Returns the currencies that are shown for the money of an entity: those that are not
  -- hidden, and the hidden ones that the entity holds money in.
  -- @param entity [Entity the player or container whose money is shown]
  -- @return [List<String> currency IDs, sorted]
  function Currencies:get_visible(entity)
    local ids = {}

    for currency_id, currency_data in pairs(stored) do
      if !currency_data.hidden or entity:get_money(currency_id) > 0 then
        ids[#ids + 1] = currency_id
      end
    end

    table.sort(ids)

    return ids
  end

  --- Returns the ID of the default currency: the one named by the `currencies_default` config
  -- if it is registered, otherwise the only registered currency.
  -- ```
  -- local currency = Currencies:get_default_currency()
  --
  -- if currency and actor:has_money(currency, 50) then
  --   actor:take_money(currency, 50)
  -- end
  -- ```
  -- @return [String currency ID in lower case; nil if the config does not name a registered
  --   currency while none or more than one are registered]
  function Currencies:get_default_currency()
    local id = Config.get('currencies_default')
    local lower_id = isstring(id) and id:lower()

    if lower_id and stored[lower_id] then
      return lower_id
    end

    local only = next(stored)

    if only != nil and next(stored, only) == nil then
      return only
    end
  end

  --- Returns the ID of the currency that a player has named, for instance as the argument
  -- of a command, or the ID of the default currency if they have named none.
  -- @param id=nil [String currency ID as it was typed, letter case is ignored]
  -- @return [String currency ID in lower case, or nil if the named currency is not
  --   registered, or if none is named and there is no default currency]
  -- @see [Currencies:get_default_currency]
  function Currencies:resolve_currency(id)
    if !isstring(id) or id == '' then
      return self:get_default_currency()
    end

    local lower_id = id:lower()

    if stored[lower_id] then
      return lower_id
    end
  end

  --- Returns how much of a currency a new character starts with: the `starting_amount` the
  -- currency is registered with, or the `currencies_starting_money` config for the default currency if
  -- that config is above 0. The GetStartingMoney hook may still change the amount for a
  -- particular character.
  -- @param id [String currency ID, letter case is ignored]
  -- @return [Number whole amount; 0 if the currency is not registered]
  function Currencies:get_starting_amount(id)
    local lower_id = isstring(id) and id:lower()
    local currency_data = lower_id and stored[lower_id]

    if !currency_data then
      return 0
    end

    local amount = tonumber(currency_data.starting_amount) or 0
    local override = Config.get('currencies_starting_money')

    if isnumber(override) and override > 0 and lower_id == self:get_default_currency() then
      amount = override
    end

    return math.max(0, self:round(amount))
  end

  --- Returns the model that an amount of a currency has while it lies in the world: the
  -- model of the largest threshold in the `model_table` of the currency that the amount
  -- reaches, or else its `model`.
  -- @param id [String currency ID, letter case is ignored]
  -- @param amount [Number]
  -- @return [String model path; a small box if the currency has no model for the amount,
  --   nil if the currency is not registered]
  function Currencies:get_money_model(id, amount)
    local currency_data = isstring(id) and stored[id:lower()]

    if !currency_data then return end

    local model = currency_data.model

    if istable(currency_data.model_table) then
      for min_amount, model_path in SortedPairs(currency_data.model_table) do
        if min_amount <= amount then
          model = model_path
        end
      end
    end

    return model or fallback_model
  end
end

--- Completes arguments of the 'currency' type with currency IDs: every currency for staff and
-- the server console, and for other players the currencies that are not hidden along with
-- the hidden ones they have money in.
-- @param actor [Player the player who is typing, nil for the server console]
-- @return [List<String> currency IDs, sorted]
local function complete_currency(actor)
  if IsValid(actor) and !actor:can('staff') then
    return Currencies:get_visible(actor)
  end

  local ids = table.GetKeys(stored)

  table.sort(ids)

  return ids
end

Flux.Command:add_completer('currency', complete_currency)

require_relative 'cl_hooks'
require_relative 'sv_plugin'
require_relative 'sv_hooks'
