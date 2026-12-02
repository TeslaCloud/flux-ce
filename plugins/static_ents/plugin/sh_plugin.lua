--- Static Entities lets staff make entities persistent, so that they are saved with the map
-- and spawned again when it loads and after every map cleanup.
-- Entities are made static or unstatic with the `static add` and `static remove` commands or
-- with the Static Add/Remove tool, which all go through the `PlayerSetEntityStatic` hook, and
-- from code with `StaticEnts:save_entity` and `StaticEnts:remove`; an entity that code makes
-- persistent is made static by the next save. Only whitelisted classes can be made static:
-- props, ragdolls, lights and lamps by default, and whatever plugins add with
-- `StaticEnts:whitelist_ent`. The plugin turns Sandbox's own persistence off and loads and
-- writes through the `PersistenceLoad` and `PersistenceSave` hooks instead.
--
-- Every static entity is a row of the `static_entities` table, and every constraint between
-- static entities, such as a weld or a rope, a row of `static_constraints`. A row is written
-- when the entity is made static and when it has changed; `AdjustStaticEntityCopy` lets plugins
-- keep fields of their own out of the copy that is written, and `StaticEntitiesLoaded` hands
-- them the entities that have been spawned from their rows.
--
-- Removing a static entity, with the commands, the tool or by removing the entity, keeps its
-- row, marked as removed. Staff who may make entities static see the removed entities of the
-- map in an overlay, which `static removed` or the reload key of the tool turns on, and bring
-- one back with `static restore` or the left button of the tool. Deleting a removed entity for
-- good, with `static delete`, the right button of the tool or `static purge` for all of them,
-- takes the 'manage_static_entities' permission and runs `StaticEntityDeleted`.
-- @module [StaticEnts]

PLUGIN:set_global('StaticEnts')

require_relative 'cl_hooks'
require_relative 'sv_hooks'

--- Registers the 'static_tool' and 'manage_static_entities' permissions.
function StaticEnts:RegisterPermissions()
  Bolt:register_permission('static_tool', nil, nil, 'permission.categories.level_design')
  Bolt:register_permission('manage_static_entities', nil, nil, 'permission.categories.level_design')
end
