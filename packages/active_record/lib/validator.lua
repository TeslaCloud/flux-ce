--- Validations of model objects. `ActiveRecord::Base#validates` attaches validations to a
-- column of a model, and `ActiveRecord::Base#save` runs them through `validate_model`
-- before anything is written: the object is saved only if all of them pass, otherwise its
-- `invalid` callback receives the column, the id of the validation that failed and the message
-- given to the validation, if any. The validations of a column run one after another in the
-- order in which `validates` has put them, the columns in the order of their first `validates`
-- call, and the first that fails ends the save.
--
-- The built-in validations, by id, with the setting that `validates` takes for each:
-- - `presence = true`: the value is not nil.
-- - `absence = true`: the value is nil.
-- - `length = { minimum = 2, maximum = 30, is = 8, within = { 2, 30 } }`: the length of the
--   value, in UTF-8 characters for text and in elements for a list; nil counts as 0.
--   `min_length = 2` and `max_length = 30` are the same as `length` with only that bound.
-- - `numericality = true` or `{ only_integer = true, greater_than = 0, greater_than_or_equal_to =
--   0, equal_to = 1, less_than = 10, less_than_or_equal_to = 10, other_than = 5, odd = true, even
--   = true, within = { 1, 10 } }`: the value is a number, or text that reads as one, and meets
--   every condition given.
-- - `comparison = { greater_than = 'starts_at', ... }` with the keys of numericality's
--   comparisons: the value compares so with the other side, which is another column of the
--   object when it is a String, what a Function returns when given the object, and the value as
--   it is otherwise. A nil on either side, or two sides of different types, fail.
-- - `inclusion = { 'small', 'large' }` or `{ within = { ... } }`: the value is one of the list.
-- - `exclusion`: the same, with the value not in the list.
-- - `format = '^%d+$'` or `{ with = '^%a', without = '%s' }`: the value, as text, matches the Lua
--   pattern given as `with` and not the one given as `without`. A pattern matches anywhere in
--   the text unless it is anchored with ^ and $. nil fails.
-- - `uniqueness = true` or `{ case_sensitive = true }`: no other row of the table holds the same
--   value, ignoring case unless `case_sensitive` is true, on MySQL as well, whose text columns
--   ignore case otherwise; a nil value passes. It runs a query, which the save waits for, outside
--   of a transaction until a later frame. Two saves at once can both pass it: only a unique index
--   of the database keeps two rows from holding the same value.
--
-- The keys are `within` rather than `in`, which is a word of Lua. Every validation takes
-- `allow_nil = true`, which lets a nil value pass it, and `message`, the text that the callback of
-- the save gets when it fails; both can be given in its settings or once for every validation of
-- the `validates` call. More can be registered with `add`.

class 'ActiveRecord::Validator'

ActiveRecord.Validator.validators = {}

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
-- A validator has to call exactly one of the two callbacks it is given.
-- ```
-- ActiveRecord.Validator:add('presence', function(model, column, val, opts, success, fail)
--   if model[column] != nil then
--     success(model)
--   else
--     fail(model, column, 'presence')
--   end
-- end)
-- ```
-- @param id [String name of the validation, the key used in the options of #validates]
-- @param callback [Function receives the model, the column name, the value given for
--   this validation, all validation options of the column, a success callback and an
--   error callback]
-- @return [ActiveRecord::Validator(self)]
function ActiveRecord.Validator:add(id, callback)
  self.validators[id] = callback
  return self
end

local comparisons = {}
local no_settings = {}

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
end)

ActiveRecord.Validator:add('absence', function(model, column, _val, _opts, success_callback, error_callback)
  if model[column] == nil then
    success_callback(model)
  else
    error_callback(model, column, 'absence')
  end
end)

ActiveRecord.Validator:add('length', function(model, column, val, _opts, success_callback, error_callback)
  if length_fits(value_length(model[column]), val) then
    success_callback(model)
  else
    error_callback(model, column, 'length')
  end
end)

ActiveRecord.Validator:add('min_length', function(model, column, val, _opts, success_callback, error_callback)
  if value_length(model[column]) >= val then
    success_callback(model)
  else
    error_callback(model, column, 'min_length')
  end
end)

ActiveRecord.Validator:add('max_length', function(model, column, val, _opts, success_callback, error_callback)
  if value_length(model[column]) <= val then
    success_callback(model)
  else
    error_callback(model, column, 'max_length')
  end
end)

ActiveRecord.Validator:add('numericality', function(model, column, val, _opts, success_callback, error_callback)
  local value = model[column]
  local number = isnumber(value) and value or (isstring(value) and tonumber(value)) or nil
  local settings = istable(val) and val or no_settings
  local valid = number != nil and number == number

  if valid then
    local range = settings.within

    valid = !(settings.only_integer and number % 1 != 0) and !(settings.odd and number % 2 != 1)
      and !(settings.even and number % 2 != 0) and !(range and (number < range[1] or number > range[2]))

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
end)

ActiveRecord.Validator:add('comparison', function(model, column, val, _opts, success_callback, error_callback)
  local value = model[column]
  local valid = value != nil

  for key, compare in pairs(comparisons) do
    local other = val[key]

    if valid and other != nil then
      if isstring(other) then
        other = model[other]
      elseif isfunction(other) then
        other = other(model)
      end

      valid = type(other) == type(value) and compare(value, other)
    end
  end

  if valid then
    success_callback(model)
  else
    error_callback(model, column, 'comparison')
  end
end)

ActiveRecord.Validator:add('inclusion', function(model, column, val, _opts, success_callback, error_callback)
  if listed(val.within or val, model[column]) then
    success_callback(model)
  else
    error_callback(model, column, 'inclusion')
  end
end)

ActiveRecord.Validator:add('exclusion', function(model, column, val, _opts, success_callback, error_callback)
  if !listed(val.within or val, model[column]) then
    success_callback(model)
  else
    error_callback(model, column, 'exclusion')
  end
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
    m = model:where('BINARY '..column..' = ?', tostring(model[column]))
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
end)
