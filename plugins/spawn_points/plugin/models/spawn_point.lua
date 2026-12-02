--- A spawn point of a map, a row of the `spawn_points` table: the map it belongs to (`map`), the
-- group it is for (`spawn_group`), the position of the feet of a player who spawns there
-- (`pos_x`, `pos_y`, `pos_z`) and the yaw they face (`yaw`). The points of the map are loaded
-- by `SpawnPoints:load`, and the id of the row is the `id` of the point in memory.

class 'SpawnPoint' extends 'ActiveRecord::Base'
