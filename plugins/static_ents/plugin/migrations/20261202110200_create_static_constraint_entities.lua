--- Migration that creates the `static_constraint_entities` table, which names the static entities
-- that every static constraint holds together, so that the database deletes the membership of an
-- entity whose row is deleted.

local CreateStaticConstraintEntities = ActiveRecord.Migration.new()

--- Creates the static_constraint_entities table.
function CreateStaticConstraintEntities:change()
  create_table('static_constraint_entities', function(t)
    t:references('static_constraint', { null = false, index = false, foreign_key = { on_delete = 'cascade' } })
    t:references('static_entity', { null = false, foreign_key = { on_delete = 'cascade' } })
    t:timestamps()
  end)

  add_index('static_constraint_entities', { 'static_constraint_id', 'static_entity_id' },
    { unique = true, name = 'static_constraint_entities_pair_index' })
end

return CreateStaticConstraintEntities
