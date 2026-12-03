--- The relations of an object that have not been loaded. An object loaded from the database
-- holds an `ActiveRecord::Relation` in the field of each of its relations (see
-- `ActiveRecord::Base#has_many`, `#has_one` and `#belongs_to`) until the relation is loaded with
-- `ActiveRecord::Base#preload`, `ActiveRecord::Base#load_relations` or `load` on the relation
-- object, which puts the loaded data into the field in its place. `ActiveRecord.is_loaded` tells
-- a relation object from loaded data. Relation objects exist on the server only: the client
-- has no objects of models.
-- @module [ActiveRecord]

--- Stands in the field of a relation that has not been loaded, and loads it with #load.
--
-- A relation object is an empty table whose metatable holds its object and its relation, so
-- that it cannot be taken for the data. Reading any key from it that is not a member of the
-- class (`items[1]`, `user.name`, `user:save()`, `IsValid(user)`) and writing a key into it
-- raise an error that names the model, the relation and how to load it, at the code that does
-- it; so does taking its length with `#` on a VM that runs `__len` for tables, which the VM of
-- the game server does not: there `#` gives 0. The members of the class, such as `load`,
-- `class_name` and `static_class`, read without an error. Other uses cannot be caught: it is
-- true in a condition, `istable` holds for it and it differs from nil, so `if character.user
-- then` takes the branch, and `pairs`, `ipairs`, `next` and `unpack` find nothing in it while
-- nothing has been inserted into it. `table.insert` stores its value in the relation object
-- itself without an error: reads of that index return it, `pairs`, `ipairs`, `next` and `#` on
-- the game server see it, it is never saved and loading the relation drops it, so a relation
-- is loaded before anything is added to it. Saving the object and loading the relation print
-- an error, once per relation object, when it holds such values.
-- Code that is not sure that a relation is loaded asks
-- `ActiveRecord::Base#is_relation_loaded` or `ActiveRecord.is_loaded` before it uses the field.
-- ```
-- Character:find(id):expect(function(character)
--   character.items:load(function(items)
--     print(#items)
--   end)
-- end):load()
-- ```
class 'ActiveRecord::Relation'

--- @ignore
-- Raises the error of a use of a relation object as data, at the code that used it.
local function not_loaded(relation, use)
  local meta = getmetatable(relation)
  local model = meta.owner.class_name
  local name = meta.relation.as

  error('ActiveRecord - '..model..'#'..name..' is not loaded, so '..use..': load it with :load(callback), '
    ..'or name it with preload(\''..name..'\') in the query that loads the '..model, 3)
end

--- @ignore
-- Gives the members of the class, and raises an error for any other key.
local function member(relation, key)
  local value = ActiveRecord.Relation[key]

  if value == nil then
    not_loaded(relation, '\''..tostring(key)..'\' cannot be read from it')
  end

  return value
end

--- @ignore
-- Raises the error of a write into a relation object.
local function refuse_write(relation, key)
  not_loaded(relation, '\''..tostring(key)..'\' cannot be written into it')
end

--- @ignore
-- Raises the error of taking the length of a relation object, on a VM that runs `__len` for
-- tables.
local function refuse_length(relation)
  not_loaded(relation, 'it has no length')
end

--- @ignore
-- Gives the text that `tostring` shows for a relation object.
local function describe(relation)
  local meta = getmetatable(relation)

  return '#<ActiveRecord::Relation '..meta.owner.class_name..'#'..meta.relation.as..' not loaded>'
end

--- Makes the object that stands for a relation of an object that has not been loaded. The
-- relation object is an empty table: the object, the relation and the loads that are
-- pending are kept in its metatable, whose `__name` is `ActiveRecord::Relation`.
-- @param owner [ActiveRecord::Base the object the relation belongs to]
-- @param relation [Map the relation, as ActiveRecord::Base#has and #belongs_to declare it]
-- @return [ActiveRecord::Relation]
function ActiveRecord.Relation.new(owner, relation)
  return setmetatable({}, {
    __index = member,
    __newindex = refuse_write,
    __len = refuse_length,
    __tostring = describe,
    __name = 'ActiveRecord::Relation',
    owner = owner,
    relation = relation
  })
end

--- Tells whether a value read from the field of a relation is loaded data: false for an
-- ActiveRecord::Relation, which stands for a relation that has not been loaded, and true for
-- anything else, nil included, which a loaded `has_one` or `belongs_to` without a row holds.
-- It takes any value, which suits code that is handed either an object of a model or a plain
-- table.
-- ```
-- local skills = character.skills
--
-- if istable(skills) and ActiveRecord.is_loaded(skills) then
--   ...
-- end
-- ```
-- @param value [Any]
-- @return [Boolean]
function ActiveRecord.is_loaded(value)
  local meta = istable(value) and getmetatable(value)

  return !meta or meta.__name != 'ActiveRecord::Relation'
end

--- @warning [Internal]
-- Prints an error when values have been put into the relation object, as `table.insert` puts
-- them, once per relation object: nothing saves them, and loading the relation drops them.
-- Called when the object is saved and when the relation is loaded.
function ActiveRecord.Relation:_report_added()
  if next(self) == nil then return end

  local meta = getmetatable(self)

  if meta.reported then return end

  meta.reported = true

  local model = meta.owner.class_name
  local name = meta.relation.as

  ErrorNoHalt('ActiveRecord - '..model..'#'..name..' holds values that were added to it while it was not loaded, '
    ..'as table.insert adds them: they are not saved and loading the relation drops them; load it with '
    ..':load(callback), or name it with preload(\''..name..'\') in the query that loads the '..model
    ..', before adding to it\n')
end

--- @ignore
-- Runs a function of a load of a relation, printing an error that it raises (see
-- ActiveRecord::Adapters::Abstract#callback_failed), so that the loads after it are called back.
local function call_back(callback, ...)
  if !isfunction(callback) then return end

  local success, exception = pcall(callback, ...)

  if !success then
    ActiveRecord.adapter:callback_failed(exception)
  end
end

--- @ignore
-- Calls back a load of a relation with what has been loaded, once the nested relations that
-- it names are loaded too, when they have not been loaded along with the relation.
local function deliver(request, value, load_nested)
  if load_nested and request.preloads != nil and value != nil then
    call_back(ActiveRecord.Base.load_relations, value, request.preloads, request.callback, request.error_callback)
  else
    call_back(request.callback, value)
  end
end

--- Loads the relation with the batched query of ActiveRecord::Base#load_relations, puts what
-- has been loaded into the field of the object in place of the relation object and calls the
-- callback with it: the list of a `has_many`, empty without rows, or the object of a
-- `has_one` or `belongs_to`, nil without a row. A call made while a load of the relation is
-- pending sends no query: it is called back with the outcome of the pending load, after the
-- calls before it, and the nested relations that it names are loaded after the relation. A
-- relation object whose relation has been loaded in the meantime calls back with what the
-- field holds, without a query for the relation. When a query fails, it is printed, the field
-- keeps the relation object, the error callback of every pending call is called in place of
-- its callback, and a later call loads the relation again. An error raised by a callback is
-- printed and does not keep the other callbacks from being called. Preloads that name a
-- relation that the loaded objects do not have raise an error at the call.
-- ```
-- character.items:load(function(items)
--   for _, item in ipairs(items) do
--     ...
--   end
-- end)
--
-- character.attributes:load(function(attributes)
--   ...
-- end, function(error_text)
--   ...
-- end, 'attribute_boosts')
-- ```
-- @param callback=nil [Function receives the loaded List, object or nil]
-- @param error_callback=nil [Function receives the error text if a query fails]
-- @param preloads=nil [String/Map relations of the loaded objects to load along with them, as
--   ActiveRecord::Base#preload takes them]
-- @return [ActiveRecord::Relation(self)]
function ActiveRecord.Relation:load(callback, error_callback, preloads)
  local meta = getmetatable(self)
  local owner = meta.owner
  local name = meta.relation.as

  if preloads != nil then
    local message = owner:_preload_error({ [name] = preloads })

    if message then
      error(message, 2)
    end
  end

  local request = { callback = callback, error_callback = error_callback, preloads = preloads }

  if owner:is_relation_loaded(name) then
    deliver(request, owner[name], true)

    return self
  end

  local pending = meta.pending

  if pending then
    pending[#pending + 1] = request

    return self
  end

  local answered = false

  pending = { request }

  owner:load_relations(preloads != nil ? { [name] = preloads } : name, function()
    answered = true
    meta.pending = nil

    local value = owner[name]

    for index, waiting in ipairs(pending) do
      deliver(waiting, value, index > 1)
    end
  end, function(error_text)
    answered = true
    meta.pending = nil

    for _, waiting in ipairs(pending) do
      call_back(waiting.error_callback, error_text)
    end
  end)

  if !answered then
    meta.pending = pending
  end

  return self
end
