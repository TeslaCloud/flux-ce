--- Migration that creates the `map_areas` table, which holds the areas of every map: one row per
-- area, found by its map and its id, with its type, its height, its floor and ceiling, its
-- polygons and every other field of the area as JSON. See `Areas.load` and `Areas.write`.

local CreateMapAreas = ActiveRecord.Migration.new()

--- Creates the map_areas table.
function CreateMapAreas:change()
  create_table('map_areas', function(t)
    t:string { 'map', null = false }
    t:string { 'area_id', null = false }
    t:string { 'kind', null = false }
    t:float  'height'
    t:float  'min_height'
    t:float  'max_height'
    t:json   { 'polys', null = false }
    t:json   'data'
    t:timestamps()
  end)

  add_index('map_areas', { 'map', 'area_id' }, { unique = true })
end

return CreateMapAreas
