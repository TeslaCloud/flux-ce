--- The access that the owner of a door has given another character, a row of the
-- `door_accesses` table: the main door (`door_id`), the character (`character_id`) and the
-- level of its access (`level`, `DOOR_ACCESS_USE` or `DOOR_ACCESS_MANAGE`).
-- @module [Doors]

class 'DoorAccess' extends 'ActiveRecord::Base'

DoorAccess:belongs_to 'Door'
DoorAccess:belongs_to 'Character'
