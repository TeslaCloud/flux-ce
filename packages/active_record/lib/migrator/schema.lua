--- The schema definition that the schema file is written in. The generated
-- `db/schema.lua` calls `ActiveRecord.Schema:define` with the version of the schema, the
-- migrations that had run on the database it was dumped from, by name and scope, and a function
-- whose schema statements create every table, index and foreign key. Loading the file, with
-- `flux db:schema:load` or when the server starts with an empty database, builds the whole
-- database at once and records those migrations as run under the versions that their files
-- have on this server, so that every other migration, whatever its version, runs afterward as
-- a pending one. A schema file without that list cannot be loaded.

class 'ActiveRecord::Schema'

--- Defines the schema of the database. Used by the generated 'db/schema.lua' file,
-- which is loaded with `flux db:schema:load` or when a fresh database is set up.
-- The statements of the callback are run right away, after which the migrations listed under
-- `migrated` that have a file are recorded as run (see
-- ActiveRecord::MigrationContext#assume_migrated). A definition without the list, or with
-- anything but names in it, raises an error before anything is run.
-- ```
-- ActiveRecord.Schema:define({ version = 20190309120000, migrated = { 'create_users.admin' } }, function()
--   create_table('users', { force = true }, function(t)
--     t:string { 'steam_id', null = false }
--     t:timestamps()
--   end)
--
--   add_index('users', { 'steam_id' }, { name = 'users_steam_id_index' })
-- end)
-- ```
-- @param info [Map the version and the List<String> of the migrated migrations]
-- @param callback [Function makes the schema statements]
function ActiveRecord.Schema:define(info, callback)
  ActiveRecord.Schema.load(info, callback)
end

--- Runs the statements of a schema definition and records its migrated migrations as run.
-- Raises an error without running anything when the definition lists no migrated migrations
-- by name.
-- @warning [Internal]
-- @param info [Map version and migrated]
-- @param callback [Function]
function ActiveRecord.Schema.load(info, callback)
  if !ActiveRecord.ready then
    error('ActiveRecord - the schema can only be loaded once ActiveRecord is ready!', 0)
  end

  local listed = istable(info) and istable(info.migrated)

  for _, key in ipairs(listed and info.migrated or {}) do
    listed = listed and isstring(key)
  end

  if !listed then
    error(
      'ActiveRecord - the schema file does not list the migrated migrations by name and cannot be loaded. '..
      'Delete it and run the migrations to regenerate it.',
      0
    )
  end

  local adapter = ActiveRecord.adapter

  adapter.last_error = nil
  adapter:raise_errors(true)

  local foreign_keys = adapter:disable_foreign_keys()
  local violations = foreign_keys and adapter:foreign_key_violations()
  local success, exception = pcall(function()
    callback()

    if foreign_keys then
      adapter:check_foreign_keys(nil, violations)
    end
  end)

  if foreign_keys then
    adapter:enable_foreign_keys()
  end

  adapter:raise_errors(false)

  if !success then
    error(exception, 0)
  end

  ActiveRecord.SchemaMigration:create_table()

  local context = ActiveRecord.migration_context or ActiveRecord.MigrationContext.new()

  context:assume_migrated(info.migrated)

  ActiveRecord.Model:populate()
end
