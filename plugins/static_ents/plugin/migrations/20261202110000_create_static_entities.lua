--- Migration that creates the `static_entities` table, which holds the static entities of every
-- map: one row per entity, with its class, model, position and angles in columns and the rest of
-- its duplicator copy as JSON. A removed entity keeps its row, marked with the time it was removed
-- and who removed it, until it is deleted for good. See `StaticEnts:save_entity`.

local CreateStaticEntities = ActiveRecord.Migration.new()

--- Creates the static_entities table.
function CreateStaticEntities:change()
  create_table('static_entities', function(t)
    t:string   { 'map', null = false }
    t:string   { 'entity_class', null = false }
    t:string   'model'
    t:float    { 'pos_x', null = false }
    t:float    { 'pos_y', null = false }
    t:float    { 'pos_z', null = false }
    t:float    { 'pitch', null = false }
    t:float    { 'yaw', null = false }
    t:float    { 'roll', null = false }
    t:datetime 'deleted_at'
    t:string   'deleted_by'
    t:json     { 'data', null = false }
    t:timestamps()
  end)

  add_index('static_entities', 'map')
end

return CreateStaticEntities
