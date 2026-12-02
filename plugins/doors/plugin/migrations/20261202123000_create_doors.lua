--- Migration that creates the `doors` table, which holds the doors that maps have created: one
-- row per door, found by the map and the map creation ID of the door, with the values of its
-- properties, its conditions, the main door it is linked to and its ownership. Deleting the
-- character that owns a door clears the owner of the row.

local CreateDoors = ActiveRecord.Migration.new()

--- Creates the doors table.
function CreateDoors:change()
  create_table('doors', function(t)
    t:string     { 'map', null = false }
    t:integer    { 'map_creation_id', null = false }
    t:string     'name'
    t:string     'title_type'
    t:integer    'skin'
    t:json       'bodygroups'
    t:boolean    { 'locked', default = false }
    t:boolean    { 'ownable', default = false }
    t:bigint     'price'
    t:json       'properties'
    t:integer    'parent_map_creation_id'
    t:references('character', { foreign_key = { on_delete = 'nullify' } })
    t:bigint     { 'paid', default = 0 }
    t:string     'currency_id'
    t:string     'text'
    t:json       'conditions'
    t:timestamps()
  end)

  add_index('doors', { 'map', 'map_creation_id' }, { unique = true })
end

return CreateDoors
