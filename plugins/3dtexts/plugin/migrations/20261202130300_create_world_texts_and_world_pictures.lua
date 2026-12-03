--- Migration that creates the `world_texts` and `world_pictures` tables, which hold the 3D texts
-- and pictures placed on the surfaces of every map: one row per text or picture, with its
-- position, the normal of the surface, its angles and how it is drawn. Colors are eight hex
-- digits, `RRGGBBAA`.

local CreateWorldTextsAndWorldPictures = ActiveRecord.Migration.new()

--- Adds the columns of a position, the normal of a surface and angles to a table.
-- @param t [ActiveRecord::Query the create_table statement]
local function placement_columns(t)
  t:float { 'pos_x', null = false }
  t:float { 'pos_y', null = false }
  t:float { 'pos_z', null = false }
  t:float { 'normal_x', null = false }
  t:float { 'normal_y', null = false }
  t:float { 'normal_z', null = false }
  t:float { 'pitch', null = false }
  t:float { 'yaw', null = false }
  t:float { 'roll', null = false }
end

--- Creates the world_texts and world_pictures tables.
function CreateWorldTextsAndWorldPictures:change()
  create_table('world_texts', function(t)
    t:string  { 'map', null = false }
    t:text    { 'text', null = false }
    t:integer 'style'
    t:float   'scale'
    t:float   'fade_offset'
    t:string  'color'
    t:string  'extra_color'
    placement_columns(t)
    t:timestamps()
  end)

  add_index('world_texts', 'map')

  create_table('world_pictures', function(t)
    t:string { 'map', null = false }
    t:text   { 'url', null = false }
    t:float  'width'
    t:float  'height'
    t:float  'fade_offset'
    placement_columns(t)
    t:timestamps()
  end)

  add_index('world_pictures', 'map')
end

return CreateWorldTextsAndWorldPictures
