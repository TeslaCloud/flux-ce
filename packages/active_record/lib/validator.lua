--- Validations of model objects. `ActiveRecord::Base#validates` attaches validations to a
-- column of a model, and `ActiveRecord::Base#save` runs them through `validate_model`
-- before anything is written: the object is saved only if all of them pass, otherwise its
-- `invalid` callback receives the column, the id of the validation that failed and the message
-- given to the validation, if any. The validations of a column run one after another in the
-- order in which `validates` has put them, the columns in the order of their first `validates`
-- call, and the first that fails ends the save. The validations of one `validates` call run in the
-- order in which they have been registered with `add`: the built-in ones in the order of the list
-- below, then the others in the order of their `add` calls.
--
-- The built-in validations, by id, with the setting that `validates` takes for each:
-- - `presence = true`: the value is not nil.
-- - `absence = true`: the value is nil.
-- - `length = { minimum = 2, maximum = 30, is = 8, within = { 2, 30 } }`: the length of the
--   value, in UTF-8 characters for text and in elements for a list; nil counts as 0.
--   `min_length = 2` and `max_length = 30` are the same as `length` with only that bound.
-- - `numericality = true` or `{ only_integer = true, greater_than = 0, greater_than_or_equal_to =
--   0, equal_to = 1, less_than = 10, less_than_or_equal_to = 10, other_than = 5, odd = true, even
--   = true, within = { 1, 10 } }`: the value is a finite number, or text that is a decimal number
--   without spaces around it (digits with an optional sign, decimal point and exponent; not
--   hexadecimal, inf or nan), and meets every condition given; with `only_integer` a number
--   without a fraction, or text of digits with an optional sign.
-- - `comparison = { greater_than = 'starts_at', ... }` with the keys of numericality's
--   comparisons: the value compares so with the other side, which is another column of the
--   object when it is a String, what a Function returns when given the object, and the value as
--   it is otherwise, which is a number. When either side is a datetime or timestamp
--   column, text on both sides is read as a unix time (see time_from_timestamp), so that the
--   forms of different databases compare right; a function may return either. A `created_at` or
--   `updated_at` column of the table that is nil, as on an object that has not been saved,
--   compares as the current time, which the save writes into it, whether it is the column that is
--   validated or the other side. A nil on either side otherwise, or two sides of different types,
--   fail.
-- - `inclusion = { 'small', 'large' }` or `{ within = { ... } }`: the value is one of the list.
-- - `exclusion`: the same, with the value not in the list.
-- - `format = '^%d+$'` or `{ with = '^%a', without = '%s' }`: the value, as text, matches the Lua
--   pattern given as `with` and not the one given as `without`. A pattern matches anywhere in
--   the text unless it is anchored with ^ and $. nil fails.
-- - `uniqueness = true` or `{ case_sensitive = true }`: no other row of the table holds the same
--   value, ignoring case unless `case_sensitive` is true, on MySQL as well, where the two sides
--   are then compared as bytes, as its text columns ignore case otherwise; a nil value passes. It
--   runs a query, which the save waits for, outside of a transaction until a later frame. Two
--   saves at once can both pass it: only a unique index of the database keeps two rows from
--   holding the same value.
--
-- The keys are `within` rather than `in`, which is a word of Lua. Every validation takes
-- `allow_nil = true`, which lets a nil value pass it, and `message`, the text that the callback of
-- the save gets when it fails; both can be given in its settings or once for every validation of
-- the `validates` call. A setting of the wrong shape, an unknown option and an unknown
-- validation raise an error in `validates`. More can be registered with `add`.

class 'ActiveRecord::Validator'

ActiveRecord.Validator.validators = {}
ActiveRecord.Validator.ranks = {}
ActiveRecord.Validator.setting_checks = {}

local function run_validation(model, column, v_opts, v_id, success_callback, error_callback)
  local function process_next()
    if v_opts[v_id + 1] then
      run_validation(model, column, v_opts, v_id + 1, success_callback, error_callback)
    else
      success_callback(model)
    end
  end

  local vo = v_opts[v_id]

  if vo then
    local validator = ActiveRecord.Validator.validators[vo.id]

    if isfunction(validator) then
      if vo.allow_nil and model[column] == nil then
        return process_next()
      end

      local message = vo.message
      local fail = error_callback

      if message then
        fail = |object, failed_column, err_code| -> error_callback(object, failed_column, err_code, message)
      end

      return validator(model, column, vo.value, v_opts, process_next, fail)
    end
  end

  process_next()
end

local function validate_column(model, schema, validations, index, success_callback, error_callback)
  local column = validations[index]

  while column != nil and (schema[column] == nil or !validations[column]) do
    index += 1
    column = validations[index]
  end

  if column == nil then
    return success_callback(model)
  end

  run_validation(model, column, validations[column], 1, function()
    validate_column(model, schema, validations, index + 1, success_callback, error_callback)
  end, error_callback)
end

--- Runs the validations defined on a model, one column of its table at a time in the order in
-- which ActiveRecord::Base#validates was first called for each. Validators may be
-- asynchronous, so the outcome is reported through the callbacks.
-- @param model [ActiveRecord::Base object to validate]
-- @param success_callback [Function called with the model once every validation passed]
-- @param error_callback [Function called with the model, the column name, an error code and the
--   message of the validation, if it has one, as soon as a validation fails]
-- @return [ActiveRecord::Validator/Boolean self, or false if the model has no schema]
function ActiveRecord.Validator:validate_model(model, success_callback, error_callback)
  local schema = model:get_schema()
  local validations = model.validations or {}

  if !schema then error_callback(model, 'schema', 'schema_invalid') return false end

  if model.before_validation then
    model:before_validation(!model.fetched)
  end

  local after_validation = function(succeeded)
    if model.after_validation then
      model:after_validation(succeeded, !model.fetched)
    end
  end

  local _on_success = function(...)
    after_validation(true)
    return success_callback(...)
  end

  local _on_fail = function(...)
    after_validation(false)
    return error_callback(...)
  end

  validate_column(model, schema, validations, 1, _on_success, _on_fail)

  return self
end

--- Registers a validator, which can then be used with ActiveRecord::Base#validates.
-- A validator has to call exactly one of the two callbacks it is given. Among the
-- validations of one #validates call, it runs after those registered before it; registering an
-- id again keeps its place.
-- ```
-- ActiveRecord.Validator:add('multiple_of', function(model, column, step, opts, success, fail)
--   if isnumber(model[column]) and model[column] % step == 0 then
--     success(model)
--   else
--     fail(model, column, 'multiple_of')
--   end
-- end, |step| -> !isnumber(step) ? 'takes a number' : nil)
-- ```
-- @param id [String name of the validation, the key used in the options of #validates]
-- @param callback [Function receives the model, the column name, the value given for
--   this validation, all validation options of the column, a success callback and an
--   error callback]
-- @param check=nil [Function receives the value given for this validation in #validates and
--   returns the text of the error that #validates raises when the value is of the wrong shape,
--   or nil when it is right]
-- @return [ActiveRecord::Validator(self)]
function ActiveRecord.Validator:add(id, callback, check)
  if !self.ranks[id] then
    self.ranks[id] = table.Count(self.ranks) + 1
  end

  self.validators[id] = callback
  self.setting_checks[id] = check

  return self
end

--- Returns the place of a validation among those of one ActiveRecord::Base#validates call: the
-- order of the first #add call of its id.
-- @param id [String]
-- @return [Number, or nil for an id that is not registered]
function ActiveRecord.Validator:rank(id)
  return self.ranks[id]
end

--- Returns the text of the error that ActiveRecord::Base#validates raises for the value given for
-- a validation, or nil if the validation is registered and the value is of the right shape.
-- @param id [Any the key used in the options of #validates]
-- @param value [Any]
-- @return [String, or nil if the value is of the right shape]
function ActiveRecord.Validator:setting_error(id, value)
  if !self.validators[id] then
    return 'there is no validation named '..tostring(id)
  end

  local check = self.setting_checks[id]
  local error_text = check and check(value)

  return error_text and 'the '..id..' validation '..error_text or nil
end

local comparisons = {}
local no_settings = {}
local shared_settings = { allow_nil = true, message = true }
local time_types = { datetime = true, timestamp = true }
local filled_by_save = { created_at = true, updated_at = true }

comparisons.greater_than = |value, other| -> value > other
comparisons.greater_than_or_equal_to = |value, other| -> value >= other
comparisons.equal_to = |value, other| -> value == other
comparisons.less_than = |value, other| -> value < other
comparisons.less_than_or_equal_to = |value, other| -> value <= other
comparisons.other_than = |value, other| -> value != other

--- Returns the length of a value as the length validations count it: the UTF-8 characters of
-- its text, the elements of a list, and 0 for nil.
local function value_length(value)
  if value == nil then
    return 0
  elseif istable(value) then
    return #value
  end

  local text = tostring(value)

  return utf8.len(text) or #text
end

--- Checks whether a length meets the bounds of a length validation.
local function length_fits(length, settings)
  local range = settings.within

  return (!settings.minimum or length >= settings.minimum) and (!settings.maximum or length <= settings.maximum)
    and (!settings.is or length == settings.is) and (!range or (length >= range[1] and length <= range[2]))
end

--- Returns the text of the error for a table of settings that holds a key that is neither one of
-- the allowed ones, allow_nil, message nor, for a list, an index.
local function unknown_setting(settings, allowed, list)
  for key in pairs(settings) do
    if !allowed[key] and !shared_settings[key] and !(list and isnumber(key)) then
      return 'has no option '..tostring(key)
    end
  end
end

--- Returns the text of the error for a setting that is true or a table of the given options.
local function check_switch(value, allowed)
  if value == true then return end

  if !istable(value) then
    return 'takes true or a table of options'
  end

  return unknown_setting(value, allowed or no_settings)
end

local function is_range(range)
  return istable(range) and isnumber(range[1]) and isnumber(range[2])
end

--- Reads a number as numericality does: a finite number, or text of a decimal number without
-- spaces around it, and with only_integer a number without a fraction or text of digits.
local function read_number(value, only_integer)
  local number = nil

  if isnumber(value) then
    number = value
  elseif !isstring(value) then
    return
  elseif only_integer then
    number = value:find('^[+-]?%d+$') and tonumber(value)
  else
    local mantissa = value:gsub('[eE][+-]?%d+$', '', 1)

    number = (mantissa:find('^[+-]?%d+%.?%d*$') or mantissa:find('^[+-]?%.%d+$')) and tonumber(value)
  end

  if !number or number != number or number == math.huge or number == -math.huge then return end

  if only_integer and number % 1 != 0 then return end

  return number
end

--- Returns the value of a column as comparison reads it: the current time for a created_at or
-- updated_at column of the table that is still nil, as the save writes it into the column.
local function column_value(model, name, column_type)
  local value = model[name]

  if value == nil and filled_by_save[name] and time_types[column_type] then
    return os.time()
  end

  return value
end

--- Returns a side of a comparison as it is compared: text as a unix time when one of the sides
-- is a datetime or timestamp column.
local function comparable(value, as_time)
  if as_time and isstring(value) then
    return time_from_timestamp(value)
  end

  return value
end

local function listed(list, value)
  for i = 1, #list do
    if list[i] == value then return true end
  end

  return false
end

ActiveRecord.Validator:add('presence', function(model, column, _val, _opts, success_callback, error_callback)
  if model[column] != nil then
    success_callback(model)
  else
    error_callback(model, column, 'presence')
  end
end, check_switch)

ActiveRecord.Validator:add('absence', function(model, column, _val, _opts, success_callback, error_callback)
  if model[column] == nil then
    success_callback(model)
  else
    error_callback(model, column, 'absence')
  end
end, check_switch)

ActiveRecord.Validator:add('length', function(model, column, val, _opts, success_callback, error_callback)
  if length_fits(value_length(model[column]), val) then
    success_callback(model)
  else
    error_callback(model, column, 'length')
  end
end, function(settings)
  if !istable(settings) or !(settings.minimum or settings.maximum or settings.is or settings.within) then
    return 'takes a table of minimum, maximum, is or within'
  end

  for _, key in ipairs({ 'minimum', 'maximum', 'is' }) do
    if settings[key] != nil and !isnumber(settings[key]) then
      return 'takes a number for '..key
    end
  end

  if settings.within != nil and !is_range(settings.within) then
    return 'takes a list of two numbers for within'
  end

  return unknown_setting(settings, { minimum = true, maximum = true, is = true, within = true })
end)

ActiveRecord.Validator:add('min_length', function(model, column, val, _opts, success_callback, error_callback)
  if value_length(model[column]) >= val then
    success_callback(model)
  else
    error_callback(model, column, 'min_length')
  end
end, |minimum| -> !isnumber(minimum) ? 'takes a number' : nil)

ActiveRecord.Validator:add('max_length', function(model, column, val, _opts, success_callback, error_callback)
  if value_length(model[column]) <= val then
    success_callback(model)
  else
    error_callback(model, column, 'max_length')
  end
end, |maximum| -> !isnumber(maximum) ? 'takes a number' : nil)

ActiveRecord.Validator:add('numericality', function(model, column, val, _opts, success_callback, error_callback)
  local settings = istable(val) and val or no_settings
  local number = read_number(model[column], settings.only_integer)
  local valid = number != nil

  if valid then
    local range = settings.within

    valid = !(settings.odd and number % 2 != 1) and !(settings.even and number % 2 != 0)
      and !(range and (number < range[1] or number > range[2]))

    for key, compare in pairs(comparisons) do
      if valid and settings[key] != nil then
        valid = compare(number, settings[key])
      end
    end
  end

  if valid then
    success_callback(model)
  else
    error_callback(model, column, 'numericality')
  end
end, function(settings)
  local error_text = check_switch(settings, {
    only_integer = true, odd = true, even = true, within = true, greater_than = true, greater_than_or_equal_to = true,
    equal_to = true, less_than = true, less_than_or_equal_to = true, other_than = true
  })

  if error_text or settings == true then return error_text end

  for key in pairs(comparisons) do
    if settings[key] != nil and !isnumber(settings[key]) then
      return 'takes a number for '..key
    end
  end

  if settings.within != nil and !is_range(settings.within) then
    return 'takes a list of two numbers for within'
  end
end)

ActiveRecord.Validator:add('comparison', function(model, column, val, _opts, success_callback, error_callback)
  local schema = model:get_schema()
  local column_type = schema[column]?.type
  local raw_value = column_value(model, column, column_type)
  local valid = raw_value != nil

  for key, compare in pairs(comparisons) do
    local other = val[key]

    if valid and other != nil then
      local other_type = nil

      if isstring(other) then
        other_type = schema[other]?.type
        other = column_value(model, other, other_type)
      elseif isfunction(other) then
        other = other(model)
      end

      local as_time = time_types[column_type] or time_types[other_type]
      local value = comparable(raw_value, as_time)

      other = comparable(other, as_time)
      valid = value != nil and other != nil and type(other) == type(value) and compare(value, other)
    end
  end

  if valid then
    success_callback(model)
  else
    error_callback(model, column, 'comparison')
  end
end, function(settings)
  if !istable(settings) then
    return 'takes a table of comparisons'
  end

  local given = false

  for key in pairs(comparisons) do
    local other = settings[key]

    if other != nil then
      if !isstring(other) and !isfunction(other) and !isnumber(other) then
        return 'takes a column name, a function or a number for '..key
      end

      given = true
    end
  end

  if given then
    return unknown_setting(settings, comparisons)
  end

  return 'takes at least one of greater_than, greater_than_or_equal_to, equal_to, less_than, '
    ..'less_than_or_equal_to and other_than'
end)

ActiveRecord.Validator:add('inclusion', function(model, column, val, _opts, success_callback, error_callback)
  if listed(val.within or val, model[column]) then
    success_callback(model)
  else
    error_callback(model, column, 'inclusion')
  end
end, function(settings)
  if !istable(settings) or !(istable(settings.within) or settings[1] != nil) then
    return 'takes a list, or a table with a list as within'
  end

  return unknown_setting(settings, { within = true }, true)
end)

ActiveRecord.Validator:add('exclusion', function(model, column, val, _opts, success_callback, error_callback)
  if !listed(val.within or val, model[column]) then
    success_callback(model)
  else
    error_callback(model, column, 'exclusion')
  end
end, function(settings)
  if !istable(settings) or !(istable(settings.within) or settings[1] != nil) then
    return 'takes a list, or a table with a list as within'
  end

  return unknown_setting(settings, { within = true }, true)
end)

ActiveRecord.Validator:add('format', function(model, column, val, _opts, success_callback, error_callback)
  local c = model[column]
  local with, without = val, nil

  if istable(val) then
    with, without = val.with, val.without
  end

  local text = c != nil and tostring(c)

  if text and (!with or text:match(with)) and !(without and text:match(without)) then
    success_callback(model)
  else
    error_callback(model, column, 'format')
  end
end, function(settings)
  if isstring(settings) then return end

  local with, without = istable(settings) and settings.with, istable(settings) and settings.without

  if !(isstring(with) or isstring(without)) or (with and !isstring(with)) or (without and !isstring(without)) then
    return 'takes a Lua pattern, or a table with a pattern as with or without'
  end

  return unknown_setting(settings, { with = true, without = true })
end)

ActiveRecord.Validator:add('uniqueness', function(model, column, val, opts, success_callback, error_callback)
  if model[column] == nil then
    success_callback(model)

    return
  end

  local m = nil

  if !opts.case_sensitive and !(istable(val) and val.case_sensitive) then
    m = model:where('lower('..column..') = ?', string.lower(tostring(model[column])))
  elseif ActiveRecord.adapter:is_mysql() then
    m = model:where('CAST('..column..' AS BINARY) = CAST(? AS BINARY)', tostring(model[column]))
  else
    m = model:where(column, tostring(model[column]))
  end

  if model.id then
    m:where('id != ?', model.id)
  end

  m:limit(1):get(function()
    error_callback(model, column, 'uniqueness')
  end):rescue(function()
    success_callback(model)
  end)
end, |settings| -> check_switch(settings, { case_sensitive = true }))
