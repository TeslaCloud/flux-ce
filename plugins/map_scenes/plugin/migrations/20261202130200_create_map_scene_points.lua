--- Migration that creates the `map_scene_points` table, which holds the camera points of the map
-- scenes of every map: one row per point, with the position and the angles of the camera.

local CreateMapScenePoints = ActiveRecord.Migration.new()

--- Creates the map_scene_points table.
function CreateMapScenePoints:change()
  create_table('map_scene_points', function(t)
    t:string { 'map', null = false }
    t:float  { 'pos_x', null = false }
    t:float  { 'pos_y', null = false }
    t:float  { 'pos_z', null = false }
    t:float  { 'pitch', null = false }
    t:float  { 'yaw', null = false }
    t:float  { 'roll', null = false }
    t:timestamps()
  end)

  add_index('map_scene_points', 'map')
end

return CreateMapScenePoints
