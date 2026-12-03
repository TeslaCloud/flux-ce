--- A 3D picture placed on a surface of a map, a row of the `world_pictures` table: the map it
-- belongs to (`map`), the URL of the image (`url`), its size (`width`, `height`) and fade offset
-- (`fade_offset`), its position (`pos_x`, `pos_y`, `pos_z`), the normal of the surface
-- (`normal_x`, `normal_y`, `normal_z`) and its angles (`pitch`, `yaw`, `roll`). The id of the
-- row is the `id` of the picture in `SurfaceText.pictures`, by which clients address it.

class 'WorldPicture' extends 'ActiveRecord::Base'
