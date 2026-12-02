--- A static entity of a map, a row of the `static_entities` table: the map (`map`), the class
-- (`entity_class`), the model (`model`), the position (`pos_x`, `pos_y`, `pos_z`), the angles
-- (`pitch`, `yaw`, `roll`) and the rest of the duplicator copy of the entity (`data`). A removed
-- entity keeps its row with the time it was removed (`deleted_at`) and the SteamID of the player
-- who removed it (`deleted_by`). The rows of the map are loaded once into `StaticEnts.records`.
-- @module [StaticEnts]

class 'StaticEntity' extends 'ActiveRecord::Base'
