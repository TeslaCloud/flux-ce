--- A constraint between static entities of a map, a row of the `static_constraints` table: the map
-- (`map`), the type of the constraint (`constraint_type`, such as `Weld` or `Rope`), its table
-- from `constraint.GetTable` with the entities given as the ids of their rows (`data`) and the
-- fingerprint that the constraint is known by (`fingerprint`). The entities it holds together are
-- rows of `static_constraint_entities`. The rows of the map are loaded once into
-- `StaticEnts.constraints`.
-- @module [StaticEnts]

class 'StaticConstraint' extends 'ActiveRecord::Base'
