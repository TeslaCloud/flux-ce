--- Migration that creates the `config_entries` table, which holds the configs changed in game:
-- one row per config that has been changed or has a value pending until the next start, with
-- the value as JSON. See `Config.load` and `Config.change`.

local CreateConfigEntries = ActiveRecord.Migration.new()

--- Creates the config_entries table.
function CreateConfigEntries:change()
  create_table('config_entries', function(t)
    t:string  { 'config_key', null = false }
    t:json    'value'
    t:boolean { 'pending', default = false }
    t:json    'pending_value'
    t:timestamps()
  end)

  add_index('config_entries', 'config_key', { unique = true })
end

return CreateConfigEntries
