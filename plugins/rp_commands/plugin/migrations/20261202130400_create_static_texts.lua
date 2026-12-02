--- Migration that creates the `static_texts` table, which holds the static texts that players
-- have placed on every map with the `its` command: one row per text, with its author and its
-- position. `created_at` is when it was placed.

local CreateStaticTexts = ActiveRecord.Migration.new()

--- Creates the static_texts table.
function CreateStaticTexts:change()
  create_table('static_texts', function(t)
    t:string { 'map', null = false }
    t:text   { 'text', null = false }
    t:string 'author_name'
    t:string 'author_steam_id'
    t:float  { 'pos_x', null = false }
    t:float  { 'pos_y', null = false }
    t:float  { 'pos_z', null = false }
    t:timestamps()
  end)

  add_index('static_texts', 'map')
end

return CreateStaticTexts
