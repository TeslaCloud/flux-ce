--- A camera point of the map scenes of a map, a row of the `map_scene_points` table: the map it
-- belongs to (`map`), the position of the camera (`pos_x`, `pos_y`, `pos_z`) and its angles
-- (`pitch`, `yaw`, `roll`). The id of the row is the `id` of the point in `MapScenes.points`,
-- by which clients address it.

class 'MapScenePoint' extends 'ActiveRecord::Base'
