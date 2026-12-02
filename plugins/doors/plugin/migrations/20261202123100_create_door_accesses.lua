--- Migration that creates the `door_accesses` table: the access level that the owner of a door
-- has given another character, one row per door and character. Deleting the door or the
-- character deletes the row.

local CreateDoorAccesses = ActiveRecord.Migration.new()

--- Creates the door_accesses table.
function CreateDoorAccesses:change()
  create_table('door_accesses', function(t)
    t:references('door', { null = false, index = false, foreign_key = { on_delete = 'cascade' } })
    t:references('character', { null = false, foreign_key = { on_delete = 'cascade' } })
    t:integer { 'level', null = false }
    t:timestamps()
  end)

  add_index('door_accesses', { 'door_id', 'character_id' }, { unique = true })
end

return CreateDoorAccesses
