--- The model class of ActiveRecord. A model is a class that extends `ActiveRecord::Base`;
-- it is tied to the database table named after the lowercase plural of its class name,
-- and each of its objects stands for one row, with the columns of the table as fields.
--
-- Objects are loaded by chaining query methods (`where`, `order`, `limit`, `preload` and so
-- on) on the class, naming a callback with `expect` (a single object, nil when nothing is
-- found) or `get` (a list, empty when nothing is found) and then launching the query with
-- `load`, or with `rescue`, which also names the callback for when nothing is found and
-- hands it a new object instead. Every chain builds a query of its own: the first query
-- method called on a class or an object starts a new query object, which inherits
-- everything else from the class or object, and the methods after it add to that query
-- object. Queries built at the same time, or one that is never launched, do not affect each
-- other. `update_all` and `delete_all` change or delete every row the conditions of a chain
-- match with one query, and `count` counts them, without loading any object. `upsert` and
-- `upsert_all` insert rows with one statement and update the rows there that they hit by a
-- unique index, `insert` and `insert_all` leave those rows alone, and `find_or_create_by` and
-- `create_or_find_by` find an object by its column values or create it. `transaction` writes
-- the statements of a function together or not at all.
--
-- Models are related to each other with `has_many`, `has_one` and `belongs_to`. A query
-- loads the rows of its own table only: the relations of the loaded objects are loaded when
-- the query names them with `preload`, nested relations included, `load_relations` loads them
-- for objects that are loaded already, and `load` on the field of a relation loads that one.
-- Until then the field of a relation of an object loaded from the database holds an
-- ActiveRecord::Relation, which raises an error when it is used as the data. A loaded
-- `has_many` is a list, empty without rows, and a loaded `has_one` or `belongs_to` is the
-- object, or nil without a row. `is_relation_loaded` and `ActiveRecord.is_loaded` tell
-- whether a relation is loaded. The relations of a new object count as loaded: it starts with
-- empty `has_many` lists and nil in the others.
-- ```
-- character.items:load(function(items)
--   print(#items)
-- end)
-- ```
--
-- `save` validates an object, inserts or updates its row with the columns that have changed and
-- saves the objects of its loaded `has_many` and `has_one` relations; relations that were not
-- loaded are left alone. `destroy` deletes the row of the object alone. Models are validated
-- with `validates`, and may define the `before_save`, `before_create`, `after_create`,
-- `after_save` and `restored` callbacks. `restored` runs once the columns of a loaded object have
-- been read, and what it leaves in them counts as what the row holds.
--
-- The file is also sent to the client, where the methods that need the database are
-- replaced by stubs.

local concat = table.concat
local istable = istable
local isfunction = isfunction

--- Base class for ActiveRecord database-tied objects.
-- These objects are also referred to as "models".
class 'ActiveRecord::Base'

--- Database table the object is tied to.
-- @return [String]
ActiveRecord.Base.table_name  = ''

--- Database schema of the object.
-- This table contains all the columns that are written to the database.
-- @return [Map]
ActiveRecord.Base.schema      = nil

--- @warning [Internal]
-- Class relations of the object.
-- Serves as a list of objects that are children to this object
-- or that this object is a child to.
-- @return [Map]
ActiveRecord.Base.relations   = {}

--- @warning [Internal]
-- Class relations of the object keyed by the field they are stored in.
-- @return [Map]
ActiveRecord.Base.relations_by_field = {}

--- @warning [Internal]
-- Validations to be run when the object is being saved: the names of the validated columns
-- as a list, in the order of their first #validates call, and each name mapped to the list of
-- its validations and some internal data related to them.
-- @return [Map]
ActiveRecord.Base.validations = {}

--- @warning [Internal]
-- Sets up basic variables. A new object has no children yet, so its relations count as
-- loaded and empty (see relation_index).
function ActiveRecord.Base:init()
  self.fetched = false
  self.saving = false
end

--- @ignore
-- Reads a field that an object of a model does not hold. A relation field of an object loaded
-- from the database gives the ActiveRecord::Relation that stands for it until the relation is
-- loaded, made on the first read and kept in the `_relations` field of the object, which also
-- marks the relations that have been loaded. A relation field of a new object, which has no
-- `_relations`, counts as loaded: a `has_many` gives an empty list that the object keeps, the
-- others nil. Any other field gives nil.
local function relation_index(object, key)
  local relations = rawget(object, 'relations_by_field')
  local relation = relations and relations[key]

  if !relation then return end

  local state = rawget(object, '_relations')

  if !state then
    if relation.many then
      local list = {}

      object[key] = list

      return list
    end

    return
  end

  local value = state[key]

  if value == true then return end

  if !value then
    value = ActiveRecord.Relation.new(object, relation)
    state[key] = value
  end

  return value
end

--- @warning [Internal]
-- When the ActiveRecord::Base class is extended,
-- the new model is added to the global models list,
-- and its table name is determined based on the class name.
-- Make sure you create a table that is named as a lowercase plural
-- of the class name, or else this will fail!
-- A model whose table is in the schema already, as every model is when a code refresh defines it
-- again, gets its schema and its find_by_<column> helpers at once (see
-- ActiveRecord::Model#populate_model). The objects of the model read the fields of their
-- relations that they do not hold through relation_index.
-- @param new_class [ActiveRecord::Base the model class that is being created]
function ActiveRecord.Base:class_extended(new_class)
  new_class.__index = relation_index
  new_class.table_name = ActiveRecord.Inflector:pluralize(new_class.class_name:underscore())

  ActiveRecord.Model:add(new_class)
  ActiveRecord.Model:populate_model(new_class)
end

--- Returns the database schema, or attempts to get it from the global schema
-- storage in case the object hasn't been properly initialized yet.
-- @return [Map schema]
function ActiveRecord.Base:get_schema()
  self.schema = self.schema or ActiveRecord.schema[self.table_name] or {}
  return self.schema
end

--- Dump the object as a simple data table.
-- This simply dumps all the values of the variables defined in the schema.
-- @return [Map schema, ActiveRecord::Base(self)]
function ActiveRecord.Base:dump()
  local ret = {}

  for column in pairs(self:get_schema()) do
    ret[column] = self[column]
  end

  return ret, self
end

--- @category [Query Engine]
-- Provides utility functions for abstracted database querying.

--- @ignore
-- Returns the query object that a query method works on. A model class or object starts a
-- new query object, which holds the state of the query (the conditions in its query_map and
-- the callbacks) and inherits everything else from the class or object through __index. A
-- query object is returned as it is, so that every method of a chain adds to the same query.
local function query_of(self)
  if rawget(self, 'is_query') then
    return self
  end

  return setmetatable({ is_query = true, query_map = a{} }, { __index = self })
end

local function bind_list(values, list)
  local placeholders = {}

  for index, value in ipairs(list) do
    values[#values + 1] = value
    placeholders[index] = '?'
  end

  return concat(placeholders, ', ')
end

--- @ignore
-- Quotes a column name of a condition, leaving anything that is not a plain name, such as
-- an SQL expression, as it is.
local function column_sql(column)
  if isstring(column) and column:find('^[%a_][%w_]*$') then
    return sql_quote_name(column)
  end

  return column
end

--- @ignore
-- Builds an IN or NOT IN condition, which an empty list turns into a condition that is never
-- or always true, since an empty IN () is no valid SQL on every database.
local function in_list(values, column, list, negate)
  if #list == 0 then
    return negate ? '1 = 1' : '1 = 0'
  end

  return column_sql(column)..(negate ? ' NOT IN (' : ' IN (')..bind_list(values, list)..')'
end

--- @ignore
-- Adds the relation names of a preload specification to a preload tree, which maps every
-- relation name to the tree of its own nested relations. A specification is a relation name,
-- or a table whose list part holds specifications and whose hash part maps relation names to
-- the specification of their nested relations.
local function merge_preloads(tree, spec)
  if isstring(spec) then
    tree[spec] = tree[spec] or {}
  elseif istable(spec) then
    for key, value in pairs(spec) do
      if isnumber(key) then
        merge_preloads(tree, value)
      elseif isstring(key) then
        local nested = tree[key] or {}

        tree[key] = nested

        merge_preloads(nested, value)
      end
    end
  end

  return tree
end

--- @ignore
-- Returns why a preload tree cannot be loaded for a model, nested relations included: a
-- relation that the model does not have or that has no model to load.
local function preload_error(model, tree)
  for name, nested in pairs(tree) do
    local relation = model.relations_by_field[name]
    local target = relation and (relation.child and relation.target_class or relation.model)

    if !relation then
      return model.class_name..' has no relation named \''..tostring(name)..'\''
    elseif !target then
      return 'relation \''..name..'\' of '..model.class_name..' has no model'
    end

    local nested_error = preload_error(target, nested)

    if nested_error then
      return nested_error
    end
  end
end

--- @ignore
-- Raises an error at the caller of a query method when the preload tree, or a tree nested
-- in it, names a relation that cannot be loaded.
local function check_preloads(model, tree)
  local message = preload_error(model, tree)

  if message then
    error(message, 3)
  end
end

--- @ignore
-- Raises an error at the caller of a query method that has been given a condition map without
-- a key, as a map whose every value is nil is.
local function check_conditions(conditions, method)
  if istable(conditions) and next(conditions) == nil then
    error('ActiveRecord - '..method..' was given an empty condition map: a key whose value is nil is not part '
      ..'of the map, so it leaves no condition; ActiveRecord.null stands for IS NULL', 3)
  end
end

--- Specifies a WHERE condition in the query.
-- The values are passed to the database as bind parameters, so they need no escaping. A key whose
-- value is nil is not part of a condition map: a map without any other key raises an error, and
-- one with other keys leaves that column out of the condition, which cannot be noticed; give
-- ActiveRecord.null for IS NULL.
-- ```
-- Object:where('column', 'value')
-- Object:where('column > ?', 100)
-- Object:where({ ['column'] = 'value', ['column2'] = { 'value', 'value2' } })
-- ```
-- @param condition [String/Map column name, SQL condition (which may use ? placeholders),
--   or a hash of column-value pairs in which a List value stands for IN (...) and
--   ActiveRecord.null for IS NULL; an empty List matches no row]
-- @param ... [Vararg value to compare the column with (nil or ActiveRecord.null stands for
--   IS NULL), or the values that replace the ? placeholders]
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:where(condition, ...)
  check_conditions(condition, 'where')

  local arg_count = select('#', ...)
  local args = { ... }
  local query_str = ''
  local values = nil

  if arg_count > 0 then
    if condition:find('[=<>?]') then
      values = args
      query_str = condition
    elseif arg_count == 1 and (args[1] == nil or args[1] == ActiveRecord.null) then
      query_str = column_sql(condition)..' IS NULL'
    else
      values = args
      query_str = column_sql(condition)..' = ?'
    end
  elseif istable(condition) then
    local parts = {}

    values = {}

    for column, value in pairs(condition) do
      if value == ActiveRecord.null then
        parts[#parts + 1] = column_sql(column)..' IS NULL'
      elseif !istable(value) then
        parts[#parts + 1] = column_sql(column)..' = ?'
        values[#values + 1] = value
      else
        parts[#parts + 1] = in_list(values, column, value, false)
      end
    end

    query_str = concat(parts, ' AND ')
  elseif isstring(condition) then
    query_str = condition
  end

  local query = query_of(self)

  query.query_map:insert { 'where', query_str, values }

  return query
end

--- Specifies a WHERE NOT condition in the query.
-- Works exactly the same as #where, except that it does the opposite. A key whose value is nil is
-- not part of a condition map: a map without any other key raises an error, and one with other
-- keys leaves that column out of the condition, which cannot be noticed; give ActiveRecord.null
-- for IS NOT NULL.
-- ```
-- Object:where_not('column', 'value')
-- Object:where_not('column > ?', 100)
-- Object:where_not({ ['column'] = 'value', ['column2'] = { 'value', 'value2' } })
-- ```
-- @param condition [String/Map column name, SQL condition (which may use ? placeholders),
--   or a hash of column-value pairs in which a List value stands for NOT IN (...) and
--   ActiveRecord.null for IS NOT NULL; an empty List matches every row]
-- @param ... [Vararg value to compare the column with (nil or ActiveRecord.null stands for
--   IS NOT NULL), or the values that replace the ? placeholders]
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:where_not(condition, ...)
  check_conditions(condition, 'where_not')

  local arg_count = select('#', ...)
  local args = { ... }
  local query_str = ''
  local values = nil

  if arg_count > 0 then
    if condition:find('[=<>?]') then
      values = args
      query_str = 'NOT ('..condition..')'
    elseif arg_count == 1 and (args[1] == nil or args[1] == ActiveRecord.null) then
      query_str = column_sql(condition)..' IS NOT NULL'
    else
      values = args
      query_str = 'NOT ('..column_sql(condition)..' = ?)'
    end
  elseif istable(condition) then
    local parts = {}

    values = {}

    for column, value in pairs(condition) do
      if value == ActiveRecord.null then
        parts[#parts + 1] = column_sql(column)..' IS NOT NULL'
      elseif !istable(value) then
        parts[#parts + 1] = column_sql(column)..' != ?'
        values[#values + 1] = value
      else
        parts[#parts + 1] = in_list(values, column, value, true)
      end
    end

    query_str = concat(parts, ' AND ')
  elseif isstring(condition) then
    query_str = 'NOT ('..condition..')'
  end

  local query = query_of(self)

  query.query_map:insert { 'where', query_str, values }

  return query
end

--- Returns the first object stored in the database.
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:first()
  return self:order('id'):limit(1)
end

--- Returns the last object stored in the database.
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:last()
  return self:order('id', 'desc'):limit(1)
end

--- Returns all of the objects stored in the database.
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:all()
  return self:order('id')
end

--- Inserts an ORDER BY condition into the query.
-- ```
-- Object:order('id', 'asc')
-- ```
-- @param column [String column to sort by]
-- @param direction=nil [String lowercase 'asc' or 'desc'; sorts in ascending order
--   if omitted]
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:order(column, direction)
  local query = query_of(self)

  query.query_map:insert { 'order', column, direction }

  return query
end

--- Finds an object in the database by its ID.
-- Optionally also names the #expect callback; the query runs with #load.
-- ```
-- Object:find(1)
-- Object:find(1, function(obj) ... end):load()
-- ```
-- @param id [Number]
-- @param callback=nil [Function passed to #expect, receives the object that was found, or nil
--   when nothing was found]
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:find(id, callback)
  if !callback then
    return self:where('id', id):limit(1)
  else
    return self:find(id):expect(callback)
  end
end

--- Finds an object in the database by a column value.
-- Optionally also names the #expect callback; the query runs with #load.
-- ```
-- Object:find_by('id', 1)
-- Object:find_by('id', 1, function(obj) ... end):load()
-- ```
-- @param column [String]
-- @param value [Any value to look for]
-- @param callback=nil [Function passed to #expect, receives the object that was found, or nil
--   when nothing was found]
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:find_by(column, value, callback)
  if !callback then
    return self:where(column, value):limit(1)
  else
    return self:find_by(column, value):expect(callback)
  end
end

--- Inserts a LIMIT condition into the query.
-- The code in the example below will find the first 10 entries
-- that have more than "100" money.
-- ```
-- Object:where('money > 100'):limit(10)
-- ```
-- @param amt [Number maximum amount of objects to load]
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:limit(amt)
  local query = query_of(self)

  query.query_map:insert { 'limit', amt }

  return query
end

--- Inserts an OFFSET condition into the query.
-- The code in the example below will return the SECOND entry in the database:
-- ```
-- Object:where('money > 100'):skip(1):limit(1)
-- ```
-- @param amt [Number amount of objects to skip]
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:skip(amt)
  local query = query_of(self)

  query.query_map:insert { 'offset', amt }

  return query
end

--- Names the relations that are loaded together with the objects of the query. Without it a
-- query loads none: the field of a relation that was not loaded holds an ActiveRecord::Relation,
-- on the objects and on their children alike, which loads it with `load`. Each relation is
-- loaded with one query for up to 500 objects at a time; nested relations are named in a table
-- under the name of their parent relation. Calling it again adds to the relations named before.
-- Prefer it to loading the relation of each object afterward whenever the code that runs the
-- query needs the relation: it loads the relation of every object with one query, before the
-- callback of the query is called.
-- ```
-- User:where('steam_id', steam_id):preload('characters', 'whitelists'):expect(function(user)
--   print(#user.characters)
-- end):load()
--
-- User:all():preload({ characters = { 'skills', attributes = { 'attribute_boosts' } } }):get(function(users)
--   ...
-- end):load()
-- ```
-- @param ... [Vararg relation names, as the fields they are stored in, or tables that list
--   them and map a relation name to the relations to load for its objects]
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:preload(...)
  local tree = merge_preloads({}, { ... })

  check_preloads(self, tree)

  local query = query_of(self)

  query.query_map:insert { 'preload', tree }

  return query
end

--- @warning [Internal]
-- Internal function to process child objects or the current object as a child to another object.
-- @param obj [ActiveRecord::Base parent object]
-- @param target_class [ActiveRecord::Base class of the parent object]
-- @return [ActiveRecord::Base(self)]
function ActiveRecord.Base:_process_child(obj, target_class)
  local should_stop = false

  if isfunction(self.as_child) then
    should_stop = self:as_child(obj, target_class)
  end

  if isfunction(obj.as_parent) then
    should_stop = obj:as_parent(self, self.class)
  end

  if !should_stop then
    for _, relation in ipairs(self.relations) do
      if relation.child and relation.target_class == target_class then
        self[relation.as] = obj
        break
      end
    end
  end

  return self
end

local relation_batch_size = 500

--- @ignore
-- Loads one relation of a list of objects, with one query for up to 500 of them at a time,
-- and the nested relations of the loaded objects with it. Once the query has answered, the
-- relation of each object of the batch counts as loaded: a `has_many` field becomes a list,
-- empty when there are no rows, and a `has_one` or `belongs_to` field the object, or nil
-- without a row. A failed query leaves the fields of its batch and of the batches after it
-- as they were.
-- @param relation [Map]
-- @param objects [List<ActiveRecord::Base>]
-- @param nested [Map preload tree of the loaded objects, nil to load no nested relations]
-- @param callback [Function called once the relation of every object has been loaded]
-- @param offset=0 [Number amount of objects whose relation has been loaded already]
-- @param on_error=nil [Function called with the error text if a query fails]
local function fetch_relation(relation, objects, nested, callback, offset, on_error)
  offset = offset or 0

  local child = relation.child
  local field = relation.as
  local key_column = child ? 'id' : relation.column_name
  local last = math.min(offset + relation_batch_size, #objects)
  local owners_by_key = {}
  local keys = {}

  for i = offset + 1, last do
    local object = objects[i]
    local key = nil

    if child then
      key = object[relation.column_name]
    else
      key = object.id
    end

    if key != nil then
      local id = tostring(key)
      local owners = owners_by_key[id]

      if !owners then
        owners = {}
        owners_by_key[id] = owners
        keys[#keys + 1] = key
      end

      owners[#owners + 1] = object
    end
  end

  local function assign(rows)
    for i = offset + 1, last do
      objects[i]:_reset_relation(relation)
    end

    for _, row in ipairs(rows) do
      local owners = owners_by_key[tostring(row[key_column])]

      if !owners then continue end

      for _, owner in ipairs(owners) do
        if child then
          owner[field] = row
        elseif relation.many then
          local list = owner[field]

          list[#list + 1] = row
          row:_process_child(owner, owner.class)
        elseif rawget(owner, field) == nil then
          owner[field] = row
          row:_process_child(owner, owner.class)
        end
      end
    end

    if last < #objects then
      return fetch_relation(relation, objects, nested, callback, last, on_error)
    end

    callback()
  end

  if #keys == 0 then
    return assign({})
  end

  local query = (child and relation.target_class or relation.model):where({ [key_column] = keys }):order('id')

  if nested then
    query:preload(nested)
  end

  if on_error then
    query:on_error(on_error)
  end

  query:get(assign):load()
end

--- @warning [Internal]
-- Empties a relation of the object and marks it as loaded, as one loaded without rows: a
-- `has_many` gets an empty list, the others nil. A relation object that stood in its field and
-- holds values added to it reports them (see ActiveRecord::Relation#_report_added).
-- @param relation [Map the relation, as #has and #belongs_to declare it]
function ActiveRecord.Base:_reset_relation(relation)
  local field = relation.as
  local state = rawget(self, '_relations')

  if state then
    local held = state[field]

    if held and held != true then
      held:_report_added()
    end

    state[field] = true
  end

  self[field] = relation.many ? {} : nil
end

--- Tells whether a relation of the object is loaded, without loading it or reading its field:
-- false while the field holds an ActiveRecord::Relation, true once the relation has been
-- loaded, even when it is a `has_one` or `belongs_to` without a row, and once the field has
-- been given a value. The relations of a new object are loaded. A name that is not a relation
-- of the model raises an error.
-- ```
-- if character:is_relation_loaded('skills') then
--   ...
-- end
-- ```
-- @param name [String the field of the relation]
-- @return [Boolean]
function ActiveRecord.Base:is_relation_loaded(name)
  if !self.relations_by_field[name] then
    error('ActiveRecord - '..self.class_name..' has no relation named \''..tostring(name)..'\'', 2)
  end

  if rawget(self, name) != nil then return true end

  local state = rawget(self, '_relations')

  return !state or state[name] == true
end

--- @warning [Internal]
-- Loads the relations named in a preload tree for a list of objects of the model, one
-- relation after another, and then calls the callback with the objects.
-- @param objects [List<ActiveRecord::Base> objects to load the relations of]
-- @param preloads [Map preload tree: relation names mapped to the trees of their nested
--   relations]
-- @param callback [Function called with the objects once their relations have been loaded]
-- @param on_error=nil [Function called with the error text if one of the queries fails]
-- @return [ActiveRecord::Base(self)]
function ActiveRecord.Base:_fetch_relations(objects, preloads, callback, on_error)
  local names = table.GetKeys(preloads)
  local index = 0

  table.sort(names)

  local function load_next()
    index += 1

    local name = names[index]

    if !name then
      return callback(objects)
    end

    local nested = preloads[name]

    fetch_relation(
      self.relations_by_field[name], objects, next(nested) != nil and nested or nil, load_next, 0, on_error
    )
  end

  load_next()

  return self
end

--- @warning [Internal]
-- Tells why a preload specification cannot be loaded for the model, nested relations
-- included: a relation that it does not have or that has no model to load.
-- @param preloads [String/Map relation name, or a table of them as #preload takes it]
-- @return [String/nil the reason, nil when the relations can be loaded]
function ActiveRecord.Base:_preload_error(preloads)
  return preload_error(self, merge_preloads({}, preloads))
end

--- Loads relations of objects that are loaded already, with the same batched queries as
-- #preload, and replaces whatever their relation fields held, loaded or not. Called on an
-- object it loads the relations of that object; called on a list of objects of one model, as
-- `ActiveRecord.Base.load_relations(objects, ...)`, those of every object in it. A relation of
-- one object that is not loaded is also loaded by `load` on its field (see
-- ActiveRecord::Relation#load).
-- ```
-- character:load_relations('recognizes', function(character)
--   print(#character.recognizes)
-- end)
--
-- ActiveRecord.Base.load_relations(characters, { attributes = { 'attribute_boosts' } }, function(characters)
--   ...
-- end)
-- ```
-- @param preloads [String/Map relation name, or a table of them as #preload takes it]
-- @param callback=nil [Function called with the object or the list once the relations have
--   been loaded]
-- @param error_callback=nil [Function called with the error text if a query fails, in place of
--   the callback; the relations that the failed query was for are left as they were]
-- @return [ActiveRecord::Base/List the object or the list]
function ActiveRecord.Base:load_relations(preloads, callback, error_callback)
  local objects = self.static_class == false ? { self } : self
  local model = objects[1]?.class

  if !model then
    if callback then
      callback(self)
    end

    return self
  end

  local tree = merge_preloads({}, preloads)

  check_preloads(model, tree)

  model:_fetch_relations(objects, tree, function()
    if callback then
      callback(self)
    end
  end, error_callback)

  return self
end

--- @warning [Internal]
-- Runs the query based on the query map of the query object and flushes the query map; a
-- query without conditions loads every row. The callback, the #rescue and #on_error
-- callbacks and the conditions are taken from the query object when the query is sent.
-- When nothing is found, the #rescue callback is called with a new object if there is one,
-- and the callback with an empty list otherwise. The relations named with #preload are
-- loaded before the callback is called.
-- @param callback [Function called with a List of the loaded objects]
-- @return [ActiveRecord::Base(self)]
function ActiveRecord.Base:run_query(callback)
  local query_map = self.query_map

  if istable(query_map) then
    local query = ActiveRecord.Database:select(self.table_name)
    local rescue = self._rescue
    local on_error = self._on_error
    local preloads = nil

    for _, entry in ipairs(query_map) do
      local t, a, b = entry[1], entry[2], entry[3]

      if t == 'where' then
        query:where_raw(a, b)
      elseif t == 'order' then
        if b then
          query:order({ [b] = a })
        else
          query:order(a)
        end
      elseif t == 'limit' then
        query:limit(a)
      elseif t == 'offset' then
        query:offset(a)
      elseif t == 'preload' then
        preloads = merge_preloads(preloads or {}, a)
      end
    end

    self.query_map = a{}
    self._rescue = nil
    self._on_error = nil

    if on_error then
      query:on_error(on_error)
    end

    query:callback(function(results, query_str, time, bindings)
      print_query(self.class_name..' Load ('..time..'s)', query_str, bindings)

      local found = istable(results) and #results > 0

      if !found and isfunction(rescue) then
        local object = self.class.new()

        rescue(object)

        if isfunction(object.created) then
          object:created()
        end

        return
      end

      if !isfunction(callback) then return end

      local objects = {}

      if found then
        for i = 1, #results do
          objects[i] = self:_create_restored(results[i])
        end
      end

      if !preloads or next(preloads) == nil or #objects == 0 then
        return callback(objects)
      end

      ar_add_indent()
      self:_fetch_relations(objects, preloads, callback, on_error)
      ar_sub_indent()
    end)

    query:execute()
  end

  return self
end

--- @warning [Internal]
-- Internal function to create a new instance of the object based on the
-- data from the database. The relations of the instance are not loaded: the field of each
-- holds an ActiveRecord::Relation once it is read. The `restored` callback of the object runs
-- before its columns are remembered as those of its row (see #_remember_attributes).
-- @param data [Map row returned by the database]
-- @return [ActiveRecord::Base(object)]
function ActiveRecord.Base:_create_restored(data)
  local object = self.class.new()
  object.id = data.id
  object.fetched = true

  if next(self.relations_by_field) != nil then
    object._relations = {}
  end

  local schema = ActiveRecord.schema[self.table_name] or {}
  local str_to_type = ActiveRecord.str_to_type

  for column_name, value in pairs(data) do
    local column = schema[column_name]

    object[column_name] = str_to_type(value, column and column.type or 'string')
  end

  if isfunction(object.restored) then
    object:restored()
  end

  object:_remember_attributes()

  return object
end

--- Used when a single return value is expected.
-- Calls the callback with a single object when the object has
-- finished loading from the database, or with nil when nothing was found.
-- ```
-- Object:first():expect(function(obj) ... end):load()
-- ```
-- @param callback [Function receives the loaded object, nil when nothing was found]
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:expect(callback)
  local query = query_of(self)

  query._get = nil
  query._expect = |results| -> callback(results[1])

  return query
end

--- Used when multiple return values are expected.
-- Calls the callback with all objects that were returned from
-- the database once the object has finished loading.
-- ```
-- Object:all():get(function(results) ... end):load()
-- ```
-- @param callback [Function receives a List of the loaded objects, empty when nothing was
--   found]
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:get(callback)
  local query = query_of(self)

  query._expect = nil
  query._get = callback

  return query
end

--- Runs the query.
-- Use this function to actually launch your queries.
-- ```
-- Object:all():get(function(results) ... end):load()
-- ```
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:load()
  local query = query_of(self)
  local callback = nil

  if query._expect then
    query:limit(1)
    callback = query._expect
    query._expect = nil
  elseif query._get then
    callback = query._get
    query._get = nil
  end

  return query:run_query(callback)
end

--- Runs the query like #load, with a callback for when nothing is found in the database
-- instead of the #expect or #get callback. The callback's first argument is a new object of
-- the same class pre-made for you.
-- ```
-- Object:where('id > 100000'):first():expect(function(obj)
--   ...
-- end):rescue(function(new_object)
--   ...
-- end)
-- ```
-- @param callback [Function receives a new, unsaved object of the same class]
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:rescue(callback)
  local query = query_of(self)

  query._rescue = callback

  return query:load()
end

--- Names the function that is called when the query, or one of the queries that load its
-- preloaded relations, fails. Without it a failed query is only reported in the console and
-- neither the #expect, #get nor #rescue callback is called.
-- ```
-- User:where('steam_id', steam_id):expect(function(user)
--   ...
-- end):on_error(function(error_text)
--   ...
-- end):load()
-- ```
-- @param callback [Function receives the error text]
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:on_error(callback)
  local query = query_of(self)

  query._on_error = callback

  return query
end

--- @ignore
-- Collects the WHERE conditions of a query map into a query of the Database layer for
-- #update_all, #delete_all and #count, and raises an error at their caller for a LIMIT or
-- OFFSET, which those statements do not take on every database or would not count by. ORDER
-- BY is left out.
local function apply_conditions(query, query_map, method)
  for _, entry in ipairs(query_map) do
    local kind = entry[1]

    if kind == 'where' then
      query:where_raw(entry[2], entry[3])
    elseif kind == 'limit' or kind == 'offset' then
      error(method..' does not take a '..kind, 3)
    end
  end
end

--- Changes columns of every row that the conditions of the query match, with a single
-- UPDATE and without loading any object, running callbacks or validations. `updated_at` is
-- only changed when it is among the columns given. A column given ActiveRecord.null becomes
-- NULL. Objects that are loaded already keep their values. Without conditions every row is
-- changed; a condition map whose values are all nil raises an error in #where instead of
-- leaving the query without conditions.
-- ```
-- User:where('steam_id', steam_id):update_all({ role = 'admin' }, function(count) ... end)
-- ```
-- @param fields [Map new values keyed by column name]
-- @param callback=nil [Function called with the number of rows the statement has changed; MySQL
--   leaves out the rows whose values it has not changed]
-- @param error_callback=nil [Function called with the error text if the statement fails]
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:update_all(fields, callback, error_callback)
  local query = query_of(self)
  local schema = self:get_schema()
  local type_to_db = ActiveRecord.type_to_db
  local statement = ActiveRecord.Database:update(self.table_name)

  apply_conditions(statement, query.query_map, 'update_all')

  for column, value in pairs(fields) do
    local column_data = schema[column]

    if column_data then
      value = type_to_db(value, column_data.type)
    end

    statement:update(column, value)
  end

  query.query_map = a{}

  statement:callback(function(_result, query_str, time, bindings, affected)
    print_query(self.class_name..' Update All ('..time..'s)', query_str, bindings)

    if isfunction(callback) then
      callback(affected or 0)
    end
  end)

  statement:on_error(error_callback)
  statement:execute()

  return query
end

--- Deletes every row that the conditions of the query match, with a single DELETE and
-- without loading any object or running their callbacks. Without conditions every row is
-- deleted; a condition map whose values are all nil raises an error in #where instead of
-- leaving the query without conditions.
-- ```
-- CharacterPermission:where('character_id', id):delete_all()
-- ```
-- @param callback=nil [Function called with the number of rows the statement has deleted]
-- @param error_callback=nil [Function called with the error text if the statement fails]
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:delete_all(callback, error_callback)
  local query = query_of(self)
  local statement = ActiveRecord.Database:delete(self.table_name)

  apply_conditions(statement, query.query_map, 'delete_all')

  query.query_map = a{}

  statement:callback(function(_result, query_str, time, bindings, affected)
    print_query(self.class_name..' Delete All ('..time..'s)', query_str, bindings)

    if isfunction(callback) then
      callback(affected or 0)
    end
  end)

  statement:on_error(error_callback)
  statement:execute()

  return query
end

--- Counts the rows that the conditions of the query match, with a single SELECT COUNT(*) and
-- without loading any object. Without conditions every row of the table is counted. A query
-- given a limit or an offset raises an error, as #update_all does; an order is left out.
-- ```
-- Character:where('user_id', user.id):count(function(amount) ... end)
-- ```
-- @param callback=nil [Function called with the number of rows, 0 when none matches]
-- @param error_callback=nil [Function called with the error text if the query fails]
-- @return [ActiveRecord::Base query object]
function ActiveRecord.Base:count(callback, error_callback)
  local query = query_of(self)
  local statement = ActiveRecord.Database:select(self.table_name)

  apply_conditions(statement, query.query_map, 'count')
  statement:select_raw('COUNT(*) AS '..statement:quote_column('row_count'))

  query.query_map = a{}

  statement:callback(function(results, query_str, time, bindings)
    print_query(self.class_name..' Count ('..time..'s)', query_str, bindings)

    if isfunction(callback) then
      local row = istable(results) and results[1]

      callback(row and tonumber(row.row_count) or 0)
    end
  end)

  statement:on_error(error_callback)
  statement:execute()

  return query
end

--- @ignore
-- The unique indexes of each table, by name and by columns, as ActiveRecord.metadata describes
-- them at the count of changes in ActiveRecord.metadata_changes.
local index_cache = {}

--- @ignore
-- Returns the unique indexes of a table: how many there are besides the primary key, and each
-- by its name and by its columns joined with commas, the primary key by 'id'.
local function unique_indexes(table_name)
  local indexes = ActiveRecord.metadata.indexes

  if index_cache.indexes != indexes or index_cache.changes != ActiveRecord.metadata_changes then
    index_cache = { indexes = indexes, changes = ActiveRecord.metadata_changes, tables = {} }
  end

  local found = index_cache.tables[table_name]

  if found then return found end

  found = { count = 0, by_name = {}, by_columns = { id = { columns = { 'id' }, primary = true } } }

  for name, index in pairs(indexes) do
    if index.table == table_name and index.unique then
      found.count += 1
      found.by_name[name] = index
      found.by_columns[concat(index.columns, ',')] = index
    end
  end

  index_cache.tables[table_name] = found

  return found
end

--- @ignore
-- Returns the unique index of the table of a model that unique_by names, by its name or by its
-- columns in their order, and raises an error at the caller of #upsert or #insert when there is
-- none. MySQL takes whichever unique index a row hits, so there it only accepts the one unique
-- index of a table that has a single one besides the primary key, or the primary key of a table
-- that has none.
local function find_unique_index(model, unique_by)
  local match = istable(unique_by) ? unique_by : { unique_by }
  local key = concat(match, ',')
  local indexes = unique_indexes(model.table_name)
  local index = indexes.by_columns[key]

  if #match == 1 then
    index = indexes.by_name[match[1]] or index
  end

  if !index then
    error('ActiveRecord - '..model.table_name..' has no unique index for '..key, 4)
  end

  if !ActiveRecord.adapter:supports_insert_conflict_target() and indexes.count != (index.primary ? 0 : 1) then
    error('ActiveRecord - '..ActiveRecord.adapter:get_sql_std()..' takes whichever unique index a row hits, so '
      ..'unique_by has to name the only unique index of '..model.table_name, 4)
  end

  return index
end

--- @ignore
-- Works out the RETURNING list of #upsert_all and #insert_all: the primary key when the
-- database can return columns and nothing was asked for, none for false or an empty list.
-- Raises an error at their caller when columns are asked for of a database that cannot return
-- them.
local function returning_list(adapter, schema, returning)
  if returning == nil then
    if adapter:supports_insert_returning() and schema.id then
      return { 'id' }
    end

    return
  elseif returning == false or (istable(returning) and #returning == 0) then
    return
  elseif !adapter:supports_insert_returning() then
    error('ActiveRecord - '..adapter:get_sql_std()..' cannot return the columns of the rows an insert writes', 4)
  end

  return returning
end

--- @ignore
-- Works out what #upsert_all does with a row that hits a unique index, or that #insert_all
-- leaves it alone, see ActiveRecord::Query#upsert.
local function conflict_options(model, options, skip, columns, given, index, now)
  local schema = model:get_schema()
  local on_duplicate = options.on_duplicate or 'update'
  local update_only = options.update_only
  local conflict = {}

  if istable(update_only) and #update_only == 0 then
    update_only = nil
  end

  if skip then
    conflict.skip = true
  elseif on_duplicate == 'skip' then
    error('ActiveRecord - on_duplicate takes \'update\' or SQL; insert and insert_all skip the duplicates', 4)
  elseif on_duplicate != 'update' then
    if update_only != nil then
      error('ActiveRecord - update_only and the SQL of on_duplicate cannot be given together', 4)
    end

    conflict.sql = on_duplicate
  else
    local update = {}

    if update_only != nil then
      update = istable(update_only) ? update_only : { update_only }
    else
      local fixed = { id = true }

      for _, column in ipairs(index?.columns or {}) do
        fixed[column] = true
      end

      for _, column in ipairs(columns) do
        if given[column] and !fixed[column] then
          update[#update + 1] = column
        end
      end
    end

    if #update == 0 then
      conflict.skip = true
    else
      local text_columns = {}

      for _, column in ipairs(update) do
        if schema[column]?.type == 'json' then
          text_columns[column] = true
        end
      end

      conflict.update = update
      conflict.text_columns = text_columns

      if options.record_timestamps != false and schema.updated_at and !table.HasValue(update, 'updated_at') then
        conflict.touch = { 'updated_at' }
        conflict.touch_value = now
      end
    end
  end

  if ActiveRecord.adapter:supports_insert_conflict_target() then
    if index then
      conflict.target = index.columns
      conflict.where = index.where
    elseif !conflict.skip then
      conflict.target = { 'id' }
    end
  end

  return conflict
end

--- @warning [Internal]
-- Writes the rows of #upsert, #upsert_all, #insert and #insert_all with one statement.
-- @param list [List<Map> column values of each row]
-- @param options=nil [Map see #upsert_all and #insert_all]
-- @param skip [Boolean whether to leave the rows that are there alone instead of updating them]
-- @param callback=nil [Function called with the List of the returned rows]
-- @param error_callback=nil [Function called with the error text if the statement fails]
function ActiveRecord.Base:_write_rows(list, options, skip, callback, error_callback)
  options = options or {}

  local adapter = ActiveRecord.adapter
  local schema = self:get_schema()
  local returning = returning_list(adapter, schema, options.returning)
  local index = options.unique_by != nil ? find_unique_index(self, options.unique_by) : nil

  if #list == 0 then
    if isfunction(callback) then
      callback({})
    end

    return
  end

  local now = to_datetime(os.time())
  local columns = table.GetKeys(list[1])
  local given = {}

  if #columns == 0 then
    error('ActiveRecord - An insert needs the value of at least one column', 3)
  end

  table.sort(columns)

  for _, column in ipairs(columns) do
    if !schema[column] then
      error('ActiveRecord - '..self.table_name..' has no column named \''..tostring(column)..'\'', 3)
    end

    given[column] = true
  end

  local given_count = #columns

  if options.record_timestamps != false then
    for _, column in ipairs({ 'created_at', 'updated_at' }) do
      if schema[column] and !given[column] then
        columns[#columns + 1] = column
      end
    end
  end

  local type_to_db = ActiveRecord.type_to_db
  local rows = {}

  for r, attributes in ipairs(list) do
    local count = 0

    for column in pairs(attributes) do
      if !given[column] then
        error('ActiveRecord - Every row of an insert needs the same columns', 3)
      end

      count += 1
    end

    if count != given_count then
      error('ActiveRecord - Every row of an insert needs the same columns', 3)
    end

    local row = {}

    for i, column in ipairs(columns) do
      local value = attributes[column]

      if !given[column] then
        value = now
      end

      row[i] = type_to_db(value, schema[column].type)
    end

    rows[r] = row
  end

  local conflict = conflict_options(self, options, skip, columns, given, index, now)
  local str_to_type = ActiveRecord.str_to_type
  local label = self.class_name..(#list > 1 ? ' Bulk ' : ' ')..(skip ? 'Insert' : 'Upsert')
  local statement = ActiveRecord.Database:upsert(self.table_name)

  statement:upsert(columns, rows, conflict, returning)
  statement:callback(function(result, query_str, time, bindings)
    print_query(label..' ('..time..'s)', query_str, bindings)

    if !isfunction(callback) then return end

    local returned = {}

    if returning and istable(result) then
      for i, row in ipairs(result) do
        local converted = {}

        for column, value in pairs(row) do
          local column_data = schema[column]

          if column_data then
            converted[column] = str_to_type(value, column_data.type)
          else
            converted[column] = value
          end
        end

        returned[i] = converted
      end
    end

    callback(returned)
  end)

  statement:on_error(error_callback)
  statement:execute()
end

--- Writes a row with a single statement that inserts it or, when it hits a unique index of the
-- table, updates the row that is there, without making an object or running validations or
-- callbacks. The row needs no id, so the statement can go into a transaction, and it is
-- correct when another server of the database has inserted the same key in the meantime.
-- The `created_at` and `updated_at` columns are set on insert when the table has them and the
-- row does not give them, and `updated_at` moves on update when an updated column changes value.
-- Columns are written as NULL with ActiveRecord.null. A row without columns raises an error.
-- See #upsert_all for the options.
-- ```
-- ConfigEntry:upsert({ config_key = key, value = value }, { unique_by = 'config_key' })
--
-- DataEntry:upsert({ map = '', data_key = key, value = value }, { unique_by = { 'map', 'data_key' } },
--   function(rows) ... end, function(error_text) ... end)
-- ```
-- @param attributes [Map column values of the row]
-- @param options=nil [Map see #upsert_all]
-- @param callback=nil [Function called with the List of the returned rows once the row has been
--   written]
-- @param error_callback=nil [Function called with the error text if the statement fails]
-- @return [ActiveRecord::Base(self)]
function ActiveRecord.Base:upsert(attributes, options, callback, error_callback)
  self:_write_rows({ attributes }, options, false, callback, error_callback)

  return self
end

--- Writes rows with a single statement as #upsert does. Every row gives the same columns; an
-- empty list writes nothing. A wrong option or column raises an error.
-- ```
-- DataEntry:upsert_all({
--   { map = '', data_key = 'game_time', value = time },
--   { map = '', data_key = 'levels', value = levels }
-- }, { unique_by = { 'map', 'data_key' }, returning = false })
-- ```
-- @param list [List<Map> column values of each row]
-- @param options=nil [Map unique_by (String/List the unique index that decides whether a row
--   is there, by its name or its columns; the primary key without it. MySQL takes whichever
--   unique index is hit, so there it can only name the one unique index of a table that has a
--   single one besides the primary key), on_duplicate ('update' to update the row that is there,
--   the default, or the SQL of the assignments of the update), update_only (String/List the only
--   columns that are updated, every column of the row but the id and those of the unique index
--   without it), returning (List/String columns, or their SQL, that the callback gets of the
--   written rows; the id without it where the database can return columns, PostgreSQL, SQLite
--   from 3.35 and MariaDB; false for none) and record_timestamps (Boolean false to leave
--   created_at and updated_at alone)]
-- @param callback=nil [Function called with the List of the returned rows once the rows have
--   been written]
-- @param error_callback=nil [Function called with the error text if the statement fails]
-- @return [ActiveRecord::Base(self)]
function ActiveRecord.Base:upsert_all(list, options, callback, error_callback)
  self:_write_rows(list, options, false, callback, error_callback)

  return self
end

--- Inserts a row with a single statement and leaves it out when it hits a unique index of the
-- table, without making an object or running validations or callbacks. See #insert_all for the
-- options.
-- ```
-- Whitelist:insert({ user_id = id, faction_id = faction }, { returning = false })
-- ```
-- @param attributes [Map column values of the row]
-- @param options=nil [Map see #insert_all]
-- @param callback=nil [Function called with the List of the returned rows once the statement has
--   run; a row that was left out returns nothing]
-- @param error_callback=nil [Function called with the error text if the statement fails]
-- @return [ActiveRecord::Base(self)]
function ActiveRecord.Base:insert(attributes, options, callback, error_callback)
  self:_write_rows({ attributes }, options, true, callback, error_callback)

  return self
end

--- Inserts rows with a single statement as #insert does, leaving out every row that hits a
-- unique index. Every row gives the same columns; an empty list writes nothing. A wrong option
-- or column raises an error.
-- ```
-- StaticConstraintEntity:insert_all(rows, { unique_by = { 'static_constraint_id', 'static_entity_id' } })
-- ```
-- @param list [List<Map> column values of each row]
-- @param options=nil [Map unique_by (String/List the only unique index whose duplicates are
--   left out, by its name or its columns; any unique index without it. MySQL leaves out the
--   duplicates of every unique index, so there it can only name the one unique index of a
--   table that has a single one besides the primary key), returning (List/String columns, or
--   their SQL, that the callback gets of the inserted rows; the id without it where the database
--   can return columns, PostgreSQL, SQLite from 3.35 and MariaDB; false for none) and
--   record_timestamps (Boolean false to leave created_at and updated_at alone)]
-- @param callback=nil [Function called with the List of the returned rows once the statement has
--   run]
-- @param error_callback=nil [Function called with the error text if the statement fails]
-- @return [ActiveRecord::Base(self)]
function ActiveRecord.Base:insert_all(list, options, callback, error_callback)
  self:_write_rows(list, options, true, callback, error_callback)

  return self
end

--- @warning [Internal]
-- Makes an object of the model with column values and saves it, then calls the callback with the
-- object, whether it was saved, the error text if it was not and whether it failed a validation.
-- @param attributes [Map column values; ActiveRecord.null leaves a column unset]
-- @param callback [Function called with the object, the success, the error text and whether a
--   validation failed]
-- @param expected_failure=nil [Function tells whether an error of the insert is expected, which
--   is then not printed]
function ActiveRecord.Base:_create_record(attributes, callback, expected_failure)
  local record = self.new()
  local invalid = false

  record._expected_insert_failure = expected_failure

  for column, value in pairs(attributes) do
    if value != ActiveRecord.null then
      record[column] = value
    end
  end

  record.invalid = function(object, column, err_code, message)
    invalid = true

    self.invalid(object, column, err_code, message)
  end

  record:save(function(success, error_text)
    record.invalid = nil

    callback(record, success, error_text, invalid)
  end)
end

local unique_violations = {
  'UNIQUE constraint failed', 'duplicate key value violates unique constraint', 'Duplicate entry'
}

local function is_unique_violation(error_text)
  error_text = tostring(error_text)

  for _, text in ipairs(unique_violations) do
    if error_text:find(text, 1, true) then
      return true
    end
  end

  return false
end

local function report_record(callback, record)
  if isfunction(callback) then
    callback(record)
  end
end

local function report_error(error_callback, error_text)
  if isfunction(error_callback) then
    error_callback(error_text)
  end
end

--- Finds the first object whose columns have the values given, or creates and saves one with
-- them. Another server of the database can create the same object between the query and the
-- insert, see #create_or_find_by. An object that fails its validations is handed to the
-- callback unsaved, without an id; inside of a transaction, that fails the transaction (see
-- #save). A key whose value is nil is not part of the map: a map without any other key raises an
-- error, and one with other keys leaves that column out of the query, which cannot be noticed;
-- give ActiveRecord.null for IS NULL.
-- ```
-- Whitelist:find_or_create_by({ user_id = id, faction_id = faction }, function(whitelist) ... end)
-- ```
-- @param attributes [Map column values]
-- @param callback=nil [Function called with the object that was found or created]
-- @param error_callback=nil [Function called with the error text if the query or the insert
--   fails]
-- @return [ActiveRecord::Base(self)]
function ActiveRecord.Base:find_or_create_by(attributes, callback, error_callback)
  check_conditions(attributes, 'find_or_create_by')

  self:where(attributes):expect(function(found)
    if found then
      return report_record(callback, found)
    end

    self:_create_record(attributes, function(record, success, error_text, invalid)
      if success or invalid then
        report_record(callback, record)
      else
        report_error(error_callback, error_text)
      end
    end)
  end):on_error(error_callback):load()

  return self
end

--- Creates and saves an object with the column values given or, when its insert hits a unique
-- index, finds the first object that has them. The insert hitting a unique index is not printed
-- as a failed query. Inside a transaction the insert is made in a savepoint, so that hitting a
-- unique index leaves the transaction as it was, while any other failure of the insert, and a
-- failure of what the callbacks of the object save along with it, fails the transaction. An
-- object that fails its validations is handed to the callback unsaved, without an id, and fails
-- the transaction that is open (see #save). A key whose value is nil is not part of the map: a
-- map without any other key raises an error, and one with other keys leaves that column out of
-- the query, which cannot be noticed; give ActiveRecord.null for IS NULL.
-- ```
-- Recognize:create_or_find_by({ character_id = id, target_id = target }, function(record) ... end)
-- ```
-- @param attributes [Map column values]
-- @param callback=nil [Function called with the object that was created or found]
-- @param error_callback=nil [Function called with the error text if the insert fails for another
--   reason than a unique index, or the query fails]
-- @return [ActiveRecord::Base(self)]
function ActiveRecord.Base:create_or_find_by(attributes, callback, error_callback)
  check_conditions(attributes, 'create_or_find_by')

  local adapter = ActiveRecord.adapter

  local function created(record, success, error_text, invalid)
    if success or invalid then
      return report_record(callback, record)
    elseif !is_unique_violation(error_text) then
      return report_error(error_callback, error_text)
    end

    self:where(attributes):expect(function(found)
      if found then
        report_record(callback, found)
      else
        report_error(error_callback, error_text)
      end
    end):on_error(error_callback):load()
  end

  if !adapter:transaction_open() then
    self:_create_record(attributes, created, is_unique_violation)

    return self
  end

  local savepoint_error = nil

  adapter:raw_query('SAVEPOINT active_record_1;', nil, 'transaction', nil, function(error_text)
    savepoint_error = error_text
  end)

  if savepoint_error != nil then
    report_error(error_callback, savepoint_error)

    return self
  end

  local record, saved, save_error, invalid = nil, false, nil, false

  self:_create_record(attributes, function(new_record, success, error_text, failed_validation)
    record, saved, save_error, invalid = new_record, success, error_text, failed_validation
  end, is_unique_violation)

  if saved or invalid then
    adapter:raw_query('RELEASE SAVEPOINT active_record_1;', nil, 'transaction')
  elseif is_unique_violation(save_error) then
    adapter:raw_query('ROLLBACK TO SAVEPOINT active_record_1;', nil, 'transaction')
  end

  created(record, saved, save_error, invalid)

  return self
end

--- @ignore
local except = {
  id = true, created_at = true, updated_at = true
}

local text_types = {
  string = true, text = true
}

--- @ignore
-- Reads the value of a column default as the schema keeps it, which is the SQL after DEFAULT
-- or the value given to the column in its migration, and converts it to the type of the
-- column. A default that is an SQL expression rather than a value reads as nil.
local function default_value(column)
  local default = column.default

  if isstring(default) then
    local quoted = default:match("^'(.*)'$")
    local lower = default:lower()

    if quoted then
      default = quoted:gsub("''", "'")
    elseif lower == 'true' or lower == 'false' then
      default = lower == 'true'
    else
      default = tonumber(default)
    end
  end

  if default == nil then return end

  if text_types[column.type] then
    return tostring(default)
  end

  return ActiveRecord.str_to_type(default, column.type)
end

--- @warning [Internal]
-- Remembers the values of the columns of the object as the ones in its row, in the form in which
-- they are written to the database (see ActiveRecord.type_to_db), so that #save can tell which of
-- them have been changed since, a table changed in place included. These are the values that
-- the database has confirmed; #save compares with them and with the values of its updates that
-- are pending.
function ActiveRecord.Base:_remember_attributes()
  local type_to_db = ActiveRecord.type_to_db
  local saved = {}

  for column, data in pairs(self:get_schema()) do
    saved[column] = type_to_db(self[column], data.type)
  end

  self._saved_attributes = saved
end

--- @ignore
-- Stands for the value of a column that no statement has confirmed, which differs from every
-- value that a column can be written with.
local unknown_value = {}

--- @ignore
-- Gives the values that the row of the object holds once the updates of it that are pending have
-- run, which #save compares with: those last read from or confirmed for its row, and, for each
-- column that a pending update writes, the value of the last one that writes it. The columns of an
-- object whose row is not known are unknown, apart from those that a pending update writes. Nil
-- when the row is not known and nothing is pending.
-- @return [Map/Nil]
local function compared_attributes(record)
  local saved = record._saved_attributes
  local writes = record._pending_writes

  if !writes then return saved end

  local compared = {}

  if saved then
    for column, value in pairs(saved) do
      compared[column] = value
    end
  else
    for column in pairs(writes[1].written) do
      compared[column] = unknown_value
    end
  end

  for _, write in ipairs(writes) do
    for column in pairs(write.columns) do
      compared[column] = write.written[column]
    end
  end

  return compared
end

--- @ignore
-- Records an update of the object that is about to be sent, with the values of every column in
-- the form in which they are written and the set of the columns that it writes.
local function send_write(record, written, columns, full)
  local writes = record._pending_writes or {}
  local write = { written = written, columns = columns, full = full }

  writes[#writes + 1] = write
  record._pending_writes = writes

  return write
end

--- @ignore
-- Takes the answer to an update of the object (see send_write). When it has run, the columns
-- that it wrote are confirmed, every column when the row was not known as it was sent. When it
-- has failed, the updates sent after it fail with its error as well, since they did not write
-- what they took it to have written.
-- @return [String the error text of the update or of one sent before it; nil when both ran]
local function write_answered(record, write, error_text)
  local writes = record._pending_writes or {}
  local index = #writes + 1

  for i, pending in ipairs(writes) do
    if pending == write then
      index = i

      break
    end
  end

  table.remove(writes, index)

  if #writes == 0 then
    record._pending_writes = nil
  end

  if error_text != nil then
    for i = index, #writes do
      writes[i].error_text = writes[i].error_text ?? error_text
    end

    return error_text
  end

  local saved = record._saved_attributes

  if write.full then
    record._saved_attributes = write.written
  elseif saved then
    local confirmed = {}

    for column, value in pairs(saved) do
      confirmed[column] = value
    end

    for column in pairs(write.columns) do
      confirmed[column] = write.written[column]
    end

    record._saved_attributes = confirmed
  end

  return write.error_text
end

local function report_save(callback, success, error_text)
  if isfunction(callback) then
    callback(success, error_text)
  end
end

--- @ignore
-- Ends a save that is refused before a statement is sent, with false and the reason. Inside of a
-- transaction the refusal first fails the transaction as a failed statement does (see
-- ActiveRecord::Adapters::Abstract#fail_watch), so that the statements of the transaction after
-- it are not sent and the transaction rolls back with the reason.
local function refuse_save(callback, error_text)
  ActiveRecord.adapter:fail_watch(error_text)

  report_save(callback, false, error_text)
end

--- @ignore
-- Calls the callbacks of the saves that were asked for while an insert was running.
local function report_pending(self, success, error_text)
  local callbacks = self._save_pending_callbacks

  self._save_pending_callbacks = nil

  for _, callback in ipairs(callbacks or {}) do
    callback(success, error_text)
  end
end

--- @ignore
-- Ends a save once its row has been written, or when it has nothing to write: runs the callbacks
-- of the object, saves the objects of its loaded relations, reports the values added to its
-- relations that are not loaded (see ActiveRecord::Relation#_report_added), calls the callback
-- and runs the save that was asked for while an insert was pending.
local function finish_save(self, insert, callback)
  self.saving = false

  if insert and self.after_create then
    self:after_create()
  end

  if self.after_save then
    self:after_save()
  end

  if self.id and #self.relations > 0 then
    ar_add_indent()

    local state = rawget(self, '_relations')

    for _, relation in ipairs(self.relations) do
      local held = state and state[relation.as]

      if held and held != true then
        held:_report_added()
      end

      local loaded = !relation.child and rawget(self, relation.as)

      if !istable(loaded) or !ActiveRecord.is_loaded(loaded) then continue end

      if relation.many then
        for _, child in ipairs(loaded) do
          child[relation.column_name] = self.id
          child:save()
        end
      elseif IsValid(loaded) and isfunction(loaded.save) then
        loaded[relation.column_name] = self.id
        loaded:save()
      end
    end

    ar_sub_indent()
  end

  report_save(callback, true)

  if self._save_pending then
    local callbacks = self._save_pending_callbacks

    self._save_pending = nil
    self._save_pending_callbacks = nil

    self:save(callbacks and function(success, error_text)
      for _, pending in ipairs(callbacks) do
        pending(success, error_text)
      end
    end)
  end
end

--- @ignore
-- Ends a save of the object that has updated its row or had nothing to write, with the outcome of
-- the update.
local function end_update(self, callback, error_text)
  if error_text != nil then
    self.saving = false

    report_save(callback, false, error_text)
  else
    finish_save(self, false, callback)
  end
end

--- @ignore
-- Ends a save whose update has been answered (see write_answered), then the saves that had
-- nothing to write while it was pending, with its outcome. An error raised while one of them ends
-- is handled as one that the callback of a query raises (see
-- ActiveRecord::Adapters::Abstract#callback_failed), and the others still end.
local function answer_update(self, write, callback, error_text)
  local outcome = write_answered(self, write, error_text)
  local success, exception = pcall(end_update, self, callback, outcome)

  if !success then
    ActiveRecord.adapter:callback_failed(exception)
  end

  for _, waiting in ipairs(write.waiting or {}) do
    success, exception = pcall(end_update, self, waiting, outcome)

    if !success then
      ActiveRecord.adapter:callback_failed(exception)
    end
  end
end

local function insert_callback(self, callback, written)
  return function(result, query, time, bindings)
    print_query(self.class_name..' Create ('..time..'s)', query, bindings)

    if istable(result) and istable(result[1]) then
      self.id = result[1]['id']
    end

    self._saved_attributes = written

    finish_save(self, true, callback)
  end
end

--- Saves the object to the database.
-- This is the function that actually commits data to the database. An object that is not in the
-- database yet is inserted with the columns that it has a value for, the id included when it has
-- one: the database gives the others their default, and the object takes the defaults that are
-- plain values over. An id that is given does not move the sequence that PostgreSQL takes the next
-- id from. An object that has been loaded is updated with only the columns whose values differ
-- from what its row holds once the statements sent for it have run: the values last read from or
-- confirmed for its row, with, for each column that an update of it that is pending writes, the
-- value of the last one. They are compared in the form in which they are written (see
-- ActiveRecord.type_to_db), so that a table changed in place counts as changed and a number read
-- back as text does not. When none differ, nothing is sent: the save ends at once as a successful
-- one, or, while an update of the object is pending, with the outcome of that update, once it has
-- been answered. An object whose row is not known, as after a transaction whose outcome could not
-- be learned, writes every column. When the table has them, an object that is inserted gets the
-- current time for `created_at` and `updated_at` unless it holds a value for them, and a loaded
-- one gets it for `updated_at` only when a column is written, unless `updated_at` has been given
-- another value, which is written as it is. A failed update leaves the columns that it wrote
-- changed, unless a pending update writes them, so that the next save writes them again, and fails
-- the updates of the object sent after it, which took it to have run. Validations and the
-- `before_save` callback run before every save, the `after_save` callback and the callback of the
-- save after it, whether it has written anything or not. Once the save has ended, the objects of
-- the loaded `has_many` and `has_one` relations are saved as well, each writing only what has
-- changed of it and nothing when nothing has, which keeps a stale loaded object from overwriting
-- what another has written to its row; a relation that was not loaded is left alone. An
-- object that has been destroyed is not saved. Inside of a transaction, the statements started
-- before on the row of the object are waited for first (see #wait_for_pending), and a save that
-- is refused before it sends a statement, because the object is not valid or has been destroyed,
-- fails the transaction as a failed statement does: the statements after it are not sent and the
-- transaction rolls back with the reason, which the callback of the save gets as well; so does
-- an error that the callback of the save raises once its statement has run.
-- ```
-- local obj = Object.new()
--   obj.money = 100
-- obj:save()
--
-- obj:save(function(success, error_text)
--   if !success then print(error_text) end
-- end)
-- ```
-- @param callback=nil [Function called once the row has been written, or when there is nothing
--   to write, after the `after_save` callback of the object, with true; or with false and the
--   error text if the object is not valid, has been destroyed or could not be written, or an
--   update of it sent before has failed]
-- @return [ActiveRecord::Base(self)]
function ActiveRecord.Base:save(callback)
  if self._destroyed then
    refuse_save(callback, self.class_name..' has been destroyed')

    return self
  end

  self:wait_for_pending()

  if self.before_save then
    self:before_save(self.fetched)
  end

  ActiveRecord.Validator:validate_model(self, function()
    local schema = self:get_schema()
    local insert_pending = self.saving

    self.saving = true

    if !self.fetched then
      ActiveRecord.Transaction.remember(self)

      self.fetched = true

      if self.before_create then
        self:before_create()
      end

      local type_to_db = ActiveRecord.type_to_db
      local now = to_datetime(os.time())
      local unset = nil
      local written = {}
      local query = ActiveRecord.Database:insert(self.table_name)
        for column, data in pairs(schema) do
          if except[column] then continue end

          if self[column] == nil then
            self[column] = default_value(data)
          end

          local value = type_to_db(self[column], data.type)

          if value != nil then
            query:insert(column, value)
          else
            unset = unset or column
          end

          written[column] = value
        end

        if self.id != nil then
          query:insert('id', self.id)
        end

        for _, column in ipairs({ 'created_at', 'updated_at' }) do
          if schema[column] then
            self[column] = self[column] ?? now
            written[column] = type_to_db(self[column], schema[column].type)

            query:insert(column, written[column])
          end
        end

        if #query.insert_list == 0 and unset then
          query:insert(unset, nil)
        end

        local function insert_failed(error_text)
          self.fetched = false
          self.saving = false
          self._save_pending = nil

          report_save(callback, false, error_text)
          report_pending(self, false, error_text)
        end

        if self._expected_insert_failure then
          ActiveRecord.adapter:expect_failure(insert_failed, self._expected_insert_failure)

          self._expected_insert_failure = nil
        end

        query:callback(insert_callback(self, callback, written))
        query:on_error(insert_failed)
      query:execute()
    elseif self.id then
      ActiveRecord.Transaction.remember(self)

      local type_to_db = ActiveRecord.type_to_db
      local compared = compared_attributes(self)
      local changes = nil
      local written = {}

      for column, data in pairs(schema) do
        local value = type_to_db(self[column], data.type)

        written[column] = value

        if except[column] or (compared and compared[column] == value) then continue end

        changes = changes or {}
        changes[column] = true
      end

      local updated_at = schema.updated_at

      if updated_at then
        if self.updated_at != nil and (!compared or compared.updated_at != written.updated_at) then
          changes = changes or {}
          changes.updated_at = true
        elseif changes then
          self.updated_at = to_datetime(os.time())
          written.updated_at = type_to_db(self.updated_at, updated_at.type)
          changes.updated_at = true
        end
      end

      if !changes then
        local writes = self._pending_writes

        if !writes then
          finish_save(self, false, callback)

          return
        end

        local last = writes[#writes]

        last.waiting = last.waiting or {}
        last.waiting[#last.waiting + 1] = callback or false

        return
      end

      local write = send_write(self, written, changes, compared == nil)
      local query = ActiveRecord.Database:update(self.table_name)
        query.record_id = self.id
        query:where('id', self.id)

        for column in pairs(changes) do
          query:update(column, written[column])
        end

        query:callback(function(_result, sql, time, bindings)
          print_query(self.class_name..' Update ('..time..'s)', sql, bindings)
          answer_update(self, write, callback)
        end)

        query:on_error(error_text -> answer_update(self, write, callback, error_text))
      query:execute()
    elseif insert_pending then
      self._save_pending = true

      if isfunction(callback) then
        local callbacks = self._save_pending_callbacks or {}

        self._save_pending_callbacks = callbacks
        callbacks[#callbacks + 1] = callback
      end
    else
      self.saving = false

      ErrorNoHalt(self.class_name..' does not have a valid ID after saving. This should never happen!\n')
      ErrorNoHalt('Please report this issue to TeslaCloud along with your logs.\n')

      refuse_save(callback, self.class_name..' has no ID')
    end
  end, function(model, column, err_code, message)
    if model.invalid then
      model:invalid(column, err_code, message)
    end

    refuse_save(callback, message or tostring(column)..' failed the '..tostring(err_code)..' validation')
  end)

  return self
end

--- Waits, inside of a transaction, until no asynchronous statement that was started before on
-- the primary connection is pending on the row of the object, or on its table when it has no id
-- yet, as while its insert is pending, or on a table that is not known, so that the transaction
-- does not write the row before such a statement, which would then overwrite it, and learns the
-- id of an insert that it waits for. The transaction fails when they are still pending after
-- the transaction timeout of the adapter. Does nothing outside of a transaction. #save and
-- #destroy call it.
-- ```
-- ActiveRecord.transaction(function(transaction)
--   record:wait_for_pending()
--
--   if record.id then
--     record:destroy()
--   end
-- end)
-- ```
function ActiveRecord.Base:wait_for_pending()
  ActiveRecord.Transaction.wait_for_pending(self.table_name, self.id)
end

--- Deletes the current object from the database. The rows of its relations are left to
-- the foreign keys of the database. The object is not saved again afterward: #save does
-- nothing for it, unless the row could not be deleted. Inside of a transaction, the statements
-- started before on the row of the object are waited for first (see #wait_for_pending).
-- @warning [Once done, do not attempt saving the object again, since it will cause unpredictable behavior]
-- ```
-- obj:destroy()
-- -- do not use the object after this point.
--
-- obj:destroy(function(success, error_text) ... end)
-- ```
-- @param callback=nil [Function called once the row has been deleted with true, or with
--   false and the error text if it could not be]
function ActiveRecord.Base:destroy(callback)
  local class_name = self.class_name

  self:wait_for_pending()

  ActiveRecord.Transaction.remember(self)

  self._destroyed = true

  local query = ActiveRecord.Database:delete(self.table_name)
    query.record_id = self.id
    query:where('id', self.id)
    query:callback(function(_result, query_str, time, bindings)
      print_query(class_name..' Delete ('..time..'s)', query_str, bindings)

      report_save(callback, true)
    end)

    query:on_error(function(error_text)
      self._destroyed = nil

      report_save(callback, false, error_text)
    end)
  query:execute()
end

--- @category [Database Relations]
-- Provides functions to bind multiple database-tied objects together.

--- Specifies that the object has one or many of another object.
-- The object(s) will be stored in a field with the same name
-- as the child's database table, once the relation is loaded with #preload,
-- #load_relations or ActiveRecord::Relation#load; until then the field of an object loaded
-- from the database holds an ActiveRecord::Relation.
-- ```
-- MyClass:has('users', true)
-- ...
-- MyClass:first():preload('users'):expect(function(obj)
--   print(obj.users) -- table
-- end):load()
-- ```
-- @param what [String/Map table name of the child model, or a hash such as
--   { 'table_name', as = 'field_name' } to store the object(s) in another field]
-- @param many [Boolean true if the object has many of them, false if it has only one]
-- @return [ActiveRecord::Base(self)]
function ActiveRecord.Base:has(what, many)
  local relation = { child = false }
  local table_name = ''
  local should_add = true

  if istable(what) then
    table_name = what[1]:underscore()
    relation.as = what.as or table_name
  elseif isstring(what) then
    table_name = what
    relation.as = table_name
  end

  if self.relations[table_name] then
    relation = self.relations[self.relations[table_name]]

    if !many then
      relation.many = false
    end

    should_add = false
  else
    relation.many = many
  end

  for _, model in pairs(ActiveRecord.Model:all()) do
    if model.table_name == table_name then
      relation.model = model
      break
    end
  end

  relation.table_name = table_name
  relation.column_name = self.class_name:underscore()..'_id'

  if should_add then
    local index = #self.relations + 1

    self.relations[index] = relation
    self.relations[table_name] = index
    self.relations_by_field[relation.as] = relation
  end

  return self
end

--- Specifies that the object has many instances of another object.
-- The objects will be stored in a field with the same name
-- as the child's database table, once the relation is loaded with #preload,
-- #load_relations or ActiveRecord::Relation#load; until then the field of an object loaded
-- from the database holds an ActiveRecord::Relation, and the field of a new object is an
-- empty list.
-- ```
-- MyClass:has_many 'users'
-- ...
-- MyClass:first():preload('users'):expect(function(obj)
--   print(obj.users) -- table
-- end):load()
--
-- MyClass:first():expect(function(obj)
--   obj.users:load(function(users) ... end)
-- end):load()
-- ```
-- @param what [String/Map table name of the child model, or a hash such as
--   { 'table_name', as = 'field_name' } to store the objects in another field]
-- @return [ActiveRecord::Base(self)]
function ActiveRecord.Base:has_many(what)
  return self:has(what, true)
end

--- Specifies that the object has one instance of another object.
-- The object will be stored in a field named after the child model, once the relation is
-- loaded with #preload, #load_relations or ActiveRecord::Relation#load, and nil when there is
-- no such object; until then the field of an object loaded from the database holds an
-- ActiveRecord::Relation, and the field of a new object is nil.
-- ```
-- MyClass:has_one 'user'
-- ...
-- MyClass:first():preload('user'):expect(function(obj)
--   print(obj.user) -- #<User>
-- end):load()
-- ```
-- @param what [String singular underscored name of the child model, e.g. 'ammunition']
-- @return [ActiveRecord::Base(self)]
function ActiveRecord.Base:has_one(what)
  return self:has({ ActiveRecord.Inflector:pluralize(what), as = what }, false)
end

--- Specifies that the object belongs to a parent object. The parent is stored in a field
-- named after the parent model (`user` for 'User'), found by the `<field>_id` column. It is
-- set when the parent loads this object as its child, or when the relation is loaded with
-- #preload, #load_relations or ActiveRecord::Relation#load, and nil when there is no such
-- object; until then the field of an object loaded from the database holds an
-- ActiveRecord::Relation, and the field of a new object is nil.
-- ```
-- MyClass:belongs_to 'User'
-- ...
-- MyClass:first():preload('user'):expect(function(obj)
--   print(obj.user) -- #<User>
-- end):load()
-- ```
-- @param target [String/ActiveRecord::Base class of the parent model, or its name
--   (e.g. 'User')]
-- @param one=false [Boolean true if the parent has only one of this object, rather
--   than many]
-- @return [ActiveRecord::Base(self)]
function ActiveRecord.Base:belongs_to(target, one)
  if isstring(target) then
    target = target:parse_table()
  end

  if istable(target) then
    local field = target.class_name:underscore()

    local relation = {
      child = true,
      as = field,
      column_name = field..'_id',
      target_class = target
    }

    target:has(self.table_name, !one)
    table.insert(self.relations, relation)
    self.relations_by_field[field] = relation
  end

  return self
end

--- Callback that is called if the object's validation fails.
-- @param column [String column that failed the validation]
-- @param err_code [String id of the failed validation, e.g. 'presence']
-- @param message=nil [String the message given to the validation]
function ActiveRecord.Base:invalid(column, err_code, message)
  ErrorNoHalt('ActiveRecord - Validation failed!\n')
  ErrorNoHalt(self.class_name..'#'..tostring(column)..' failed with error code '..tostring(err_code)
    ..(message and ': '..message or '')..'\n')
end

--- @ignore
-- The keys of the options of #validates that are no validation of their own.
local shared_options = { allow_nil = true, message = true, case_sensitive = true }

local function validation_before(a, b)
  return ActiveRecord.Validator:rank(a) < ActiveRecord.Validator:rank(b)
end

--- Specifies validations for a column, which #save runs before it writes anything (see
-- ActiveRecord::Validator for every validation and its settings). The validations of one call
-- run in a fixed order whatever the order of the keys: presence, absence, length, min_length,
-- max_length, numericality, comparison, inclusion, exclusion, format and uniqueness, then those
-- registered with ActiveRecord::Validator#add in the order of their registration; those of a
-- later call run after them. The columns run in the order of their first call. The first that
-- fails ends the save, whose callback gets false and the message of the validation, or
-- '<column> failed the <id> validation' without one. A validation given false is left out. An
-- unknown validation, an unknown option or a setting of the wrong shape raises an error at the
-- caller of #validates.
-- ```
-- Bounty:validates('reason', { presence = true, length = { maximum = 120 } })
-- Bounty:validates('reward', { numericality = { only_integer = true, greater_than = 0 }, message = 'Invalid reward' })
-- Bounty:validates('expires_at', { comparison = { greater_than = 'created_at' }, allow_nil = true })
-- ```
-- The last line refuses an expiry time that is not later than the time the bounty was created
-- at, which is the current time for a bounty that has not been saved yet.
-- @param column [String]
-- @param options [Map validation ids mapped to their settings, e.g. { min_length = 4 }, along with
--   allow_nil (let a nil value pass every validation of the call) and message (the error text
--   of every validation of the call), which the settings of a validation override;
--   case_sensitive = true makes the uniqueness validation of the column compare case]
-- @return [ActiveRecord::Base(self)]
function ActiveRecord.Base:validates(column, options)
  local validations = self.validations
  local ids = {}

  for option, value in pairs(options) do
    if !shared_options[option] and value != false then
      local error_text = ActiveRecord.Validator:setting_error(option, value)

      if error_text then
        error('validates - '..tostring(column)..': '..error_text, 2)
      end

      ids[#ids + 1] = option
    end
  end

  local current_options = validations[column]

  if !current_options then
    current_options = {}
    validations[#validations + 1] = column
  end

  if options.case_sensitive != nil then
    current_options.case_sensitive = options.case_sensitive
  end

  table.sort(ids, validation_before)

  for _, id in ipairs(ids) do
    local value = options[id]
    local settings = istable(value) and value or {}

    current_options[#current_options + 1] = {
      id = id,
      value = value,
      allow_nil = settings.allow_nil ?? options.allow_nil,
      message = settings.message ?? options.message
    }
  end

  validations[column] = current_options
  return self
end
