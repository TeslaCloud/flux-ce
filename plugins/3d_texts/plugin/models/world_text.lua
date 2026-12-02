--- A 3D text placed on a surface of a map, a row of the `world_texts` table: the map it belongs
-- to (`map`), the text (`text`), its style (`style`), scale (`scale`), fade offset
-- (`fade_offset`) and colors (`color`, `extra_color`, `RRGGBBAA`), its position (`pos_x`,
-- `pos_y`, `pos_z`), the normal of the surface (`normal_x`, `normal_y`, `normal_z`) and its
-- angles (`pitch`, `yaw`, `roll`). The id of the row is the `id` of the text in
-- `SurfaceText.texts`, by which clients address it.

class 'WorldText' extends 'ActiveRecord::Base'
