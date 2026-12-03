--- Registry of the model classes. Every class that extends `ActiveRecord::Base` is added
-- to it automatically. `populate` hands each model the schema of its table and gives it a
-- `find_by_<column>` shortcut for every column; it runs when the stored schema has been read at
-- startup, after migrations have run and after `db/schema.lua` has been loaded, and
-- `populate_model` does the same for a model class that is defined while the schema is known,
-- as a code refresh defines every model again.

class 'ActiveRecord::Model'

ActiveRecord.Model.models = {}

--- Adds a model class to the global list of models.
-- @param model [ActiveRecord::Base model class]
-- @return [ActiveRecord::Model(self)]
function ActiveRecord.Model:add(model)
  self.models[model.class_name] = model
  return self
end

--- Returns all registered model classes.
-- @return [Map model classes keyed by their class name]
function ActiveRecord.Model:all()
  return self.models
end

--- Adds a find_by_<column> shortcut for ActiveRecord::Base#find_by to a model class:
-- `Model:find_by_<column>(value, callback)` is `Model:find_by(column, value, callback)`, a
-- query for the first row whose column holds the value, which runs with
-- ActiveRecord::Base#load like any other. The callback receives the object that was found, or
-- nil when nothing was found; without it the query object is returned for
-- ActiveRecord::Base#expect or #get.
-- ```
-- ActiveRecord.Model:generate_helpers(User, 'steam_id', 'string')
--
-- User:find_by_steam_id('STEAM_0:1:12345', function(user) ... end):load()
-- ```
-- @param model [ActiveRecord::Base model class]
-- @param column [String column name]
-- @param _type [String abstract column type; unused]
function ActiveRecord.Model:generate_helpers(model, column, _type)
  model['find_by_'..column] = |obj, value, callback| -> obj:find_by(column, value, callback)
end

--- Hands the schema of its table to a model and generates the find_by_<column> helpers for
-- its columns. A model whose table is not in the schema is left as it is: it has no
-- find_by_<column> shortcut, calling one is an error about a nil method, and
-- ActiveRecord::Base#find_by and ActiveRecord::Base#where work as with any table. A shortcut of a
-- column that has been removed or renamed stays until the class is defined again.
-- @param model [ActiveRecord::Base model class]
-- @return [ActiveRecord::Model(self)]
function ActiveRecord.Model:populate_model(model)
  local schema = ActiveRecord.schema[model.table_name]

  if schema then
    for column, data in pairs(schema) do
      if !isstring(column) or !istable(data) then continue end

      self:generate_helpers(model, column, data.type)
    end

    model.schema = schema
  end

  return self
end

--- Hands the restored schema to every registered model and generates the find_by_<column>
-- helpers for its columns (see #populate_model).
-- @return [ActiveRecord::Model(self)]
function ActiveRecord.Model:populate()
  for _, model in pairs(self.models) do
    self:populate_model(model)
  end

  return self
end
