--- Migration that creates the `containers` table: one row per container prop, whose id is the
-- number that the prop keeps in its `container_id` field and that the items in it are saved
-- under, with the static entity of the prop, its name, its message and the hash and the salt of
-- its password. Deleting the static entity deletes the container.

local CreateContainers = ActiveRecord.Migration.new()

--- Creates the containers table.
function CreateContainers:change()
  create_table('containers', function(t)
    t:references('static_entity', { null = false, index = false, foreign_key = { on_delete = 'cascade' } })
    t:string 'name'
    t:text   'message'
    t:string 'password_hash'
    t:string 'password_salt'
    t:timestamps()
  end)

  add_index('containers', 'static_entity_id', { unique = true })
end

return CreateContainers
