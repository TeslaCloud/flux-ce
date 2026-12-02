--- Migration that creates the `static_constraints` table, which holds the constraints between the
-- static entities of every map, such as welds and ropes: one row per constraint, with its type,
-- its table as JSON, in which the entities are the ids of their rows, and the fingerprint that
-- the constraint is known by.

local CreateStaticConstraints = ActiveRecord.Migration.new()

--- Creates the static_constraints table.
function CreateStaticConstraints:change()
  create_table('static_constraints', function(t)
    t:string { 'map', null = false }
    t:string { 'constraint_type', null = false }
    t:json   { 'data', null = false }
    t:string { 'fingerprint', null = false }
    t:timestamps()
  end)

  add_index('static_constraints', 'map')
end

return CreateStaticConstraints
