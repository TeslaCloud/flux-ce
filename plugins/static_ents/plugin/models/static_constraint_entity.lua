--- A static entity that a static constraint holds, a row of the `static_constraint_entities`
-- table: the constraint (`static_constraint_id`) and the entity (`static_entity_id`).
-- @module [StaticEnts]

class 'StaticConstraintEntity' extends 'ActiveRecord::Base'

StaticConstraintEntity:belongs_to 'StaticConstraint'
