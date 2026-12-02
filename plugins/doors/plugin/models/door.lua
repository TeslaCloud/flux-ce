--- A door that a map has created, a row of the `doors` table: the map (`map`) and the map
-- creation ID of the door (`map_creation_id`), the values of its properties (a column for each
-- built-in property, the others in `properties`), its conditions (`conditions`), the main door
-- of the group it is linked into (`parent_map_creation_id`) and, for a main door, its owner
-- (`character_id`), what was paid for it (`paid`, `currency_id`) and the text of the owner
-- (`text`). The characters that the owner has given access are rows of `door_accesses`. The
-- doors of the map are kept in `Doors.records`, by map creation ID.
-- @module [Doors]

class 'Door' extends 'ActiveRecord::Base'

Door:belongs_to 'Character'
