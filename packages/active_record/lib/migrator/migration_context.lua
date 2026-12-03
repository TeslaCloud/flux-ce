--- Finds the migration files and decides which of them to run. A context looks for files
-- named `<version>_<name>.lua` in its migration folders (the `db/migrate/` folder of the
-- active project by default), wraps each one in an `ActiveRecord::MigrationProxy` and
-- offers the operations behind the `flux db:*` tasks: `migrate`, `up`, `down`, `run`,
-- `rollback`, `forward` and `migrations_status`. The migrations themselves are run by an
-- `ActiveRecord::Migrator` that the context creates.
--
-- It also installs the migrations that packages and plugins ship in their `migrations`
-- folder: those files are registered through the 'migrations' pipeline, and
-- `install_migrations` copies them into the project's folder when the server starts. An
-- installed copy keeps the version of its source, and the version is recorded in the
-- `ar_metadata` table, so deleting the copy and starting the server again recreates it
-- under the version the database has already run.
-- @module [ActiveRecord.MigrationContext]

--- A stand-in for a migration file that has not been loaded yet. It carries the version,
-- the name and the scope found in the file name, and includes the file only when the
-- migration itself is needed.
class 'ActiveRecord::MigrationProxy'

--- Creates a stand-in for a migration file, which loads the file only when the
-- migration is needed.
-- @param name [String underscored name of the migration, as found in the file name]
-- @param version [Number]
-- @param filename [String path of the file, relative to the Lua search path]
-- @param scope=nil [String scope suffix of the file name, e.g. the plugin a migration
--   was installed from]
-- @return [ActiveRecord::MigrationProxy(self)]
function ActiveRecord.MigrationProxy:init(name, version, filename, scope)
  self.name = name
  self.version = version
  self.filename = filename
  self.scope = scope
  return self
end

--- Returns the name in CamelCase, as used in the console output.
-- @return [String]
function ActiveRecord.MigrationProxy:camel_name()
  return self.name:camel_case()
end

--- Returns the name of the file without its folder.
-- @return [String]
function ActiveRecord.MigrationProxy:basename()
  return File.name(self.filename)
end

--- Loads the migration file and returns the migration it defines, with the version and
-- the name of the file set on it.
-- @return [ActiveRecord::Migration]
function ActiveRecord.MigrationProxy:load()
  if self.migration then return self.migration end

  local migration = include(self.filename)

  if istable(migration) and migration.static_class and isfunction(migration.new) then
    migration = migration.new()
  end

  if !istable(migration) or !isfunction(migration.migrate) then
    error(
      'ActiveRecord - the migration file '..self.filename..' has to return a migration!\n'..
      'Define one with `local Migration = ActiveRecord.Migration.new()` and end the file with `return Migration`.',
      0
    )
  end

  migration.version = self.version
  migration.name = self:camel_name()
  migration.filename = self.filename

  self.migration = migration

  return migration
end

--- Runs the migration in the given direction.
-- @param direction [String 'up' or 'down']
function ActiveRecord.MigrationProxy:migrate(direction)
  self:load():migrate(direction)
end

--- Checks whether the migration asks to be run outside of a transaction.
-- @return [Boolean]
function ActiveRecord.MigrationProxy:disable_ddl_transaction()
  return self:load().disable_ddl_transaction == true
end

class 'ActiveRecord::MigrationContext'

--- Migration files of packages and plugins, registered through the 'migrations' pipeline.
local sources = {}
local source_list = {}

--- Returns the folder the migrations of the active project live in, relative to the Lua
-- search path.
-- @return [String e.g. 'reborn/db/migrate/']
function ActiveRecord.MigrationContext.default_migrations_path()
  return Flux.get_project_folder()..'/db/migrate/'
end

--- Registers a migration file of a package or plugin. Registered files are installed
-- into the project's migrations folder by #install_migrations.
-- @param path [String path of the file, relative to the Lua search path]
function ActiveRecord.MigrationContext.add_source(path)
  path = (path:gsub('^gamemodes/', ''))

  if sources[path] then return end

  sources[path] = true
  table.insert(source_list, path)
end

--- Returns the registered package and plugin migration files, in the order they were
-- registered in.
-- @return [List<String>]
function ActiveRecord.MigrationContext.sources()
  return source_list
end

--- Splits a migration file name into its parts.
-- @param file_name [String file name or path, e.g. '20190309120000_create_users.admin.lua']
-- @return [Number version, String name, String scope; nil if the name does not match]
function ActiveRecord.MigrationContext.parse_migration_filename(file_name)
  local version, name, scope = File.name(file_name):match('^(%d+)_([_%w]*)%.?([_%w]*)%.lua$')

  if !version then return end

  return tonumber(version), name, scope
end

--- Returns the scope a registered migration file is installed under: the name of the
-- package, plugin or project folder it comes from.
-- @param path [String path of the file]
-- @return [String]
function ActiveRecord.MigrationContext.scope_of(path)
  local parts = path:split('/')

  table.remove(parts)
  table.remove(parts)

  if parts[#parts] == 'plugin' then
    table.remove(parts)
  end

  return ((parts[#parts] or 'flux'):lower():gsub('[^%w_]', '_'))
end

--- Creates a context, which provides the migrations of one or more folders.
-- @param migrations_paths=nil [List<String> folders to look for migrations in, relative
--   to the Lua search path; the project's 'db/migrate/' folder by default]
-- @return [ActiveRecord::MigrationContext(self)]
function ActiveRecord.MigrationContext:init(migrations_paths)
  if isstring(migrations_paths) then
    migrations_paths = { migrations_paths }
  end

  self.migrations_paths = migrations_paths or { ActiveRecord.MigrationContext.default_migrations_path() }

  for index, path in ipairs(self.migrations_paths) do
    self.migrations_paths[index] = path:ensure_end('/')
  end

  return self
end

--- Returns the paths of every migration file in the migration folders.
-- @return [List<String>]
function ActiveRecord.MigrationContext:migration_files()
  local files = {}

  for _, path in ipairs(self.migrations_paths) do
    local found = file.Find(path..'*.lua', 'LUA')

    for _, file_name in ipairs(found or {}) do
      table.insert(files, path..file_name)
    end
  end

  return files
end

--- Returns the migrations found in the migration folders, sorted by version. Files whose
-- name is not '<version>_<name>.lua' are ignored. Two migrations with the same version
-- or the same name are an error.
-- @return [List<ActiveRecord::MigrationProxy>]
function ActiveRecord.MigrationContext:migrations()
  local migrations = {}
  local by_version = {}
  local by_name = {}

  for _, file_name in ipairs(self:migration_files()) do
    local version, name, scope = ActiveRecord.MigrationContext.parse_migration_filename(file_name)

    if version then
      if by_version[version] then
        error(
          'ActiveRecord - multiple migrations have the version number '..version..':\n'..
          by_version[version]..'\n'..file_name,
          0
        )
      end

      if by_name[name] then
        error(
          'ActiveRecord - multiple migrations have the name \''..name..'\':\n'..
          by_name[name]..'\n'..file_name..'\n'..
          'Migration names have to be unique. Keep the copy whose version the database has '..
          'run (`flux db:migrate:status` lists them) and delete the other.',
          0
        )
      end

      by_version[version] = file_name
      by_name[name] = file_name

      table.insert(migrations, ActiveRecord.MigrationProxy.new(name, version, file_name, scope))
    end
  end

  table.sort(migrations, |a, b| -> a.version < b.version)

  return migrations
end

--- Returns the migration with the newest version.
-- @return [ActiveRecord::MigrationProxy or nil if there are no migrations]
function ActiveRecord.MigrationContext:last_migration()
  local migrations = self:migrations()
  return migrations[#migrations]
end

--- Returns the versions of the migrations that have been run.
-- @return [List<Number> sorted, oldest first]
function ActiveRecord.MigrationContext:get_all_versions()
  return ActiveRecord.SchemaMigration:integer_versions()
end

--- Returns the newest version that has been run.
-- @return [Number 0 if no migration has been run]
function ActiveRecord.MigrationContext:current_version()
  local versions = self:get_all_versions()
  return versions[#versions] or 0
end

--- Returns the versions of the migrations that have not been run yet.
-- @return [List<Number>]
function ActiveRecord.MigrationContext:pending_migration_versions()
  local ran = {}

  for _, version in ipairs(self:get_all_versions()) do
    ran[version] = true
  end

  local pending = {}

  for _, migration in ipairs(self:migrations()) do
    if !ran[migration.version] then
      table.insert(pending, migration.version)
    end
  end

  return pending
end

--- Checks whether there are migrations that have not been run yet, or that could not be
-- installed (see ActiveRecord.Tasks.install). The versions that have been run are read from the
-- database, so the adapter has to be in sync mode.
-- @return [Boolean]
function ActiveRecord.MigrationContext:needs_migration()
  return self.install_failed == true or #self:pending_migration_versions() > 0
end

--- Creates a migrator for the migrations of the context without running anything.
-- @param direction='up' [String]
-- @param target_version=nil [Number]
-- @return [ActiveRecord::Migrator]
function ActiveRecord.MigrationContext:open(direction, target_version)
  return ActiveRecord.Migrator.new(direction or 'up', self:migrations(), target_version)
end

--- Runs the migrations that have not been run yet. Given a target version, migrates
-- up or down to it instead.
-- @param target_version=nil [Number/String]
-- @return [List<ActiveRecord::MigrationProxy> migrations that were run]
function ActiveRecord.MigrationContext:migrate(target_version)
  target_version = tonumber(target_version)

  if target_version == nil then
    return self:up()
  end

  local current = self:current_version()

  if current < target_version then
    return self:up(target_version)
  elseif current > target_version then
    return self:down(target_version)
  end

  return {}
end

--- Runs the pending migrations up to and including the target version.
-- @param target_version=nil [Number all pending migrations if none is given]
-- @return [List<ActiveRecord::MigrationProxy> migrations that were run]
function ActiveRecord.MigrationContext:up(target_version)
  return self:open('up', target_version):migrate()
end

--- Reverts the migrations that have been run, newest first, down to (but not including)
-- the target version.
-- @param target_version=nil [Number every migration if none is given]
-- @return [List<ActiveRecord::MigrationProxy> migrations that were reverted]
function ActiveRecord.MigrationContext:down(target_version)
  return self:open('down', target_version):migrate()
end

--- Runs or reverts a single migration.
-- @param direction [String 'up' or 'down']
-- @param target_version [Number/String version of the migration]
-- @return [List<ActiveRecord::MigrationProxy> the migration, if it was run]
function ActiveRecord.MigrationContext:run(direction, target_version)
  return self:open(direction, tonumber(target_version)):run()
end

--- Moves a number of migrations up or down from the current version.
-- @param direction [String 'up' or 'down']
-- @param steps=1 [Number]
-- @return [List<ActiveRecord::MigrationProxy> migrations that were run]
function ActiveRecord.MigrationContext:move(direction, steps)
  steps = tonumber(steps) or 1

  local migrator = self:open(direction)
  local current_version = migrator:current_version()
  local current = migrator:current_migration()

  if current_version != 0 and !current then
    error('ActiveRecord - no migration with version number '..current_version..' found!', 0)
  end

  local migrations = migrator.migrations
  local start_index = 0

  if current then
    start_index = table.KeyFromValue(migrations, current)
  end

  local finish = migrations[start_index + steps]
  local version = finish and finish.version or 0

  if direction == 'down' then
    return self:down(version)
  end

  return self:up(version)
end

--- Reverts the newest migrations.
-- @param steps=1 [Number amount of migrations to revert]
-- @return [List<ActiveRecord::MigrationProxy> migrations that were reverted]
function ActiveRecord.MigrationContext:rollback(steps)
  return self:move('down', steps)
end

--- Runs the next pending migrations.
-- @param steps=1 [Number amount of migrations to run]
-- @return [List<ActiveRecord::MigrationProxy> migrations that were run]
function ActiveRecord.MigrationContext:forward(steps)
  return self:move('up', steps)
end

--- Returns the versions that have been run but have no migration file anymore.
-- @return [List<Number> sorted, oldest first]
function ActiveRecord.MigrationContext:versions_without_file()
  local present = {}

  for _, migration in ipairs(self:migrations()) do
    present[migration.version] = true
  end

  local missing = {}

  for _, version in ipairs(self:get_all_versions()) do
    if !present[version] then
      missing[#missing + 1] = version
    end
  end

  return missing
end

--- Returns the status of every migration: the ones found in the migration folders and
-- the versions that have been run but have no file anymore.
-- @return [List<Map> entries with status ('up' or 'down'), version (String) and name,
--   sorted by version]
function ActiveRecord.MigrationContext:migrations_status()
  local ran = {}

  for _, version in ipairs(self:get_all_versions()) do
    ran[version] = true
  end

  local status = {}

  for _, migration in ipairs(self:migrations()) do
    local name = migration.name:gsub('_', ' '):capitalize()

    if migration.scope and migration.scope != '' then
      name ..= ' ('..migration.scope..')'
    end

    table.insert(status, {
      status = ran[migration.version] ? 'up' : 'down',
      version = ActiveRecord.SchemaMigration:normalize_migration_number(migration.version),
      name = name
    })

    ran[migration.version] = nil
  end

  for version in pairs(ran) do
    table.insert(status, {
      status = 'up',
      version = ActiveRecord.SchemaMigration:normalize_migration_number(version),
      name = '********** NO FILE **********'
    })
  end

  table.sort(status, |a, b| -> tonumber(a.version) < tonumber(b.version))

  return status
end

--- Returns the key under which the schema file lists a migration that has run: its name and
-- the scope it was installed under, which stay the same on every server, unlike the version
-- that installing it may have changed.
-- @param migration [ActiveRecord::MigrationProxy]
-- @return [String e.g. 'create_static_texts.rp_commands']
function ActiveRecord.MigrationContext.migrated_key(migration)
  local scope = migration.scope

  return (scope and scope != '') ? migration.name..'.'..scope : migration.name
end

--- Returns the keys of the migrations that have run and have a file, for the schema file (see
-- .migrated_key), in the order of their versions.
-- @return [List<String>]
function ActiveRecord.MigrationContext:migrated_keys()
  local ran = {}
  local keys = {}

  for _, version in ipairs(self:get_all_versions()) do
    ran[version] = true
  end

  for _, migration in ipairs(self:migrations()) do
    if ran[migration.version] then
      keys[#keys + 1] = ActiveRecord.MigrationContext.migrated_key(migration)
    end
  end

  return keys
end

--- Records the migrations that a schema file lists as run, without running anything: each one
-- is found by its name and scope (see .migrated_key) and recorded under the version that its
-- file has here, and those that have no file are left out. Used after such a schema file has
-- been loaded, which brings the database to the state those migrations describe; every other
-- migration, older or newer, stays pending.
-- @param keys [List<String>]
function ActiveRecord.MigrationContext:assume_migrated(keys)
  local ran = {}
  local listed = {}

  for _, version in ipairs(self:get_all_versions()) do
    ran[version] = true
  end

  for _, key in ipairs(keys) do
    listed[key] = true
  end

  for _, migration in ipairs(self:migrations()) do
    local version = migration.version

    if listed[ActiveRecord.MigrationContext.migrated_key(migration)] and !ran[version] then
      ran[version] = true

      ActiveRecord.SchemaMigration:create_version(version)
    end
  end
end

--- Returns the version a new migration in the project's migrations folder gets.
-- @return [String 14-digit version]
function ActiveRecord.MigrationContext:next_migration_number()
  local last = self:last_migration()
  return ActiveRecord.Migration.next_migration_number(last and last.version or 0)
end

local function wrap_unversioned_migration(contents, source)
  return
    '-- This migration comes from '..source..'\n'..
    '-- Its file name has no version, so its statements are wrapped into #change.\n'..
    'local Migration = ActiveRecord.Migration.new()\n\n'..
    'function Migration:change()\n'..
    string.set_indent(string.Trim(contents), '  ')..'\n'..
    'end\n\n'..
    'return Migration\n'
end

local installed_version_prefix = 'installed_migration:'

--- Returns the versions that installed migrations were given, by migration name, as
-- recorded in the 'ar_metadata' table. Has to be called while the adapter is in sync mode.
-- @return [Map<String, Number>]
local function recorded_installed_versions()
  local query = ActiveRecord.Database:select('ar_metadata')
    query:callback(function(result)
      local versions = {}

      if !istable(result) then return versions end

      for _, row in ipairs(result) do
        local key = tostring(row.key)

        if key:start_with(installed_version_prefix) then
          versions[key:sub(#installed_version_prefix + 1)] = tonumber(row.value)
        end
      end

      return versions
    end)
  return query:execute() or {}
end

--- Returns the text of an installed copy of a registered migration file: a comment that names
-- the source, and the original version when the copy has another one, before the contents of
-- the source, which are wrapped into a migration's #change for a file without a version.
-- @param contents [String contents of the source file]
-- @param source [String path of the source file]
-- @param source_version=nil [Number version in the name of the source file]
-- @param version [Number version of the copy]
-- @return [String]
local function installed_contents(contents, source, source_version, version)
  if !source_version then
    return wrap_unversioned_migration(contents, source)
  elseif version == source_version then
    return '-- This migration comes from '..source..'\n'..contents
  end

  return '-- This migration comes from '..source..' (originally '..source_version..')\n'..contents
end

--- Installs the migration files registered with .add_source into the project's
-- migrations folder (the first of the migration paths): each one is copied under the
-- scope it came from, e.g. '20190309120000_create_admin_tables.admin.lua'. A migration
-- whose name is already present under another scope is skipped. One whose copy from the same
-- scope is present keeps the version of that copy, and the copy is written again when the
-- source has been edited since. A database that has run that version does not run the
-- edited migration: its tables stay as the earlier text made them until the database is
-- rebuilt, from the schema file or by running the migrations from scratch.
--
-- The version of a copy is the one recorded in the 'ar_metadata' table for its name, so
-- a deleted copy comes back under the version the database has run; otherwise it is the
-- version of the source file, or a new version for a source file without one. A version
-- already taken by another file is increased until it is free. Files whose name has no
-- version (e.g. 'CreateFoo.lua') hold bare schema statements, which are wrapped into a
-- migration's #change.
-- @return [List<String> paths of the installed and the updated files]
function ActiveRecord.MigrationContext:install_migrations()
  local destination = self.migrations_paths[1]
  local existing = {}
  local existing_files = {}
  local used_versions = {}
  local last_version = 0

  for _, file_name in ipairs(self:migration_files()) do
    local version, name, scope = ActiveRecord.MigrationContext.parse_migration_filename(file_name)

    if version then
      existing[name] = version
      existing_files[name] = { path = file_name, scope = scope }
      used_versions[version] = true
      last_version = math.max(last_version, version)
    end
  end

  local recorded = recorded_installed_versions()

  local function record_version(name, version)
    if recorded[name] == version then return end

    recorded[name] = version
    local version_string = ActiveRecord.SchemaMigration:normalize_migration_number(version)

    ActiveRecord.set_meta_key(installed_version_prefix..name, version_string)
  end

  local installed = {}

  local ordered = {}

  for index, source in ipairs(source_list) do
    local version = ActiveRecord.MigrationContext.parse_migration_filename(source)
    table.insert(ordered, { source = source, version = version or math.huge, index = index })
  end

  table.sort(ordered, function(a, b)
    if a.version != b.version then return a.version < b.version end

    return a.index < b.index
  end)

  for _, entry in ipairs(ordered) do
    local source = entry.source
    local version, name = ActiveRecord.MigrationContext.parse_migration_filename(source)
    local unversioned = version == nil

    if unversioned then
      name = File.name(source):gsub('%.lua$', ''):underscore()
    end

    local scope = ActiveRecord.MigrationContext.scope_of(source)

    if existing[name] then
      local copy = existing_files[name]
      local contents = copy.scope == scope and File.read('gamemodes/'..source)

      if contents then
        contents = installed_contents(contents, source, version, existing[name])

        if File.read('gamemodes/'..copy.path) != contents then
          File.write('gamemodes/'..copy.path, contents)

          print('Updated migration '..copy.path..' (from '..source..')')

          table.insert(installed, copy.path)
        end
      end

      record_version(name, existing[name])
    else
      local contents = File.read('gamemodes/'..source)

      if contents then
        local new_version = recorded[name] or version
          or tonumber(ActiveRecord.Migration.next_migration_number(last_version))

        while used_versions[new_version] do
          new_version += 1
        end

        contents = installed_contents(contents, source, version, new_version)

        local version_string = ActiveRecord.SchemaMigration:normalize_migration_number(new_version)
        local file_name = destination..version_string..'_'..name..'.'..scope..'.lua'

        File.write('gamemodes/'..file_name, contents)
        record_version(name, new_version)

        print('Installed migration '..file_name..' (from '..source..')')

        existing[name] = new_version
        used_versions[new_version] = true
        last_version = math.max(last_version, new_version)

        table.insert(installed, file_name)
      end
    end
  end

  return installed
end
