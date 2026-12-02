--- Migration that creates the `data_entries` table, the store of the server side of `Data`: one
-- row per key and map, with the saved table as JSON. Entries that belong to no map have an
-- empty `map`, which keeps the pair of columns unique.

local CreateDataEntries = ActiveRecord.Migration.new()

--- Creates the data_entries table.
function CreateDataEntries:change()
  create_table('data_entries', function(t)
    t:string { 'map', null = false, default = '\'\'' }
    t:string { 'data_key', null = false }
    t:json   { 'value', null = false }
    t:timestamps()
  end)

  add_index('data_entries', { 'map', 'data_key' }, { unique = true })
end

return CreateDataEntries
