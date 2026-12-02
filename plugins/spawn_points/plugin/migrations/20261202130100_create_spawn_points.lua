--- Migration that creates the `spawn_points` table, which holds the spawn points of every map:
-- one row per point, with the group it is for, the position of the feet of a player who spawns
-- there and the yaw they face.

local CreateSpawnPoints = ActiveRecord.Migration.new()

--- Creates the spawn_points table.
function CreateSpawnPoints:change()
  create_table('spawn_points', function(t)
    t:string { 'map', null = false }
    t:string { 'spawn_group', null = false, default = '\'default\'' }
    t:float  { 'pos_x', null = false }
    t:float  { 'pos_y', null = false }
    t:float  { 'pos_z', null = false }
    t:float  { 'yaw', null = false }
    t:timestamps()
  end)

  add_index('spawn_points', 'map')
end

return CreateSpawnPoints
