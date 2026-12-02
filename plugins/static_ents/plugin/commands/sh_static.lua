--- The `static` staff command. `/static add` makes the entity the caller is looking at static and
-- `/static remove` removes its static status. `/static removed` turns the overlay of the removed
-- static entities on and off, `/static restore` brings back the removed entity the caller aims at
-- in it and `/static delete` deletes that one for good, while `/static purge` deletes every
-- removed entity of the map for good once the caller has confirmed it. Deleting takes the
-- 'manage_static_entities' permission.

CMD.name = 'Static'
CMD.description = 'command.static.description'
CMD.category = 'permission.categories.level_design'
CMD.no_console = true

local add = CMD:subcommand('add')
add.description = 'command.static.add.description'

--- Makes the entity the caller is looking at static.
-- @param actor [Player the caller]
function add:on_run(actor)
  --- Makes the entity a player is looking at static, or removes its static status.
  -- Called on the server by the `static add` and `static remove` commands and by the Static
  -- Add/Remove tool. The plugin's own handler checks the player's permission and the class of
  -- the entity, applies the change and notifies the player; a handler that runs before it
  -- and returns a value takes the request over. Gamemode (`GM`) handlers are not called.
  -- @param actor [Player The player who makes the request]
  -- @param is_static [Boolean True to make the entity static and false to make it unstatic]
  Plugin.call('PlayerSetEntityStatic', actor, true)
end

local remove = CMD:subcommand('remove')
remove.description = 'command.static.remove.description'

--- Removes the static status of the entity the caller is looking at.
-- @param actor [Player the caller]
function remove:on_run(actor)
  Plugin.call('PlayerSetEntityStatic', actor, false)
end

local removed = CMD:subcommand('removed')
removed.description = 'command.static.removed.description'

--- Turns the overlay of the removed static entities on or off for the caller.
-- @param actor [Player the caller]
function removed:on_run(actor)
  StaticEnts:request_toggle_removed(actor)
end

local restore = CMD:subcommand('restore')
restore.description = 'command.static.restore.description'

--- Restores the removed static entity the caller aims at in the overlay.
-- @param actor [Player the caller]
function restore:on_run(actor)
  StaticEnts:request_restore(actor)
end

local delete = CMD:subcommand('delete')
delete.description = 'command.static.delete.description'

--- Deletes the removed static entity the caller aims at in the overlay for good.
-- @param actor [Player the caller]
function delete:on_run(actor)
  StaticEnts:request_delete(actor)
end

local purge = CMD:subcommand('purge')
purge.description = 'command.static.purge.description'

--- Deletes every removed static entity of the map for good, once the caller has confirmed it.
-- @param actor [Player the caller]
function purge:on_run(actor)
  StaticEnts:request_purge(actor)
end
