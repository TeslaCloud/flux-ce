--- The Static Add/Remove tool: left click makes the entity the user is looking at static,
-- right click removes its static status and reload turns the overlay of the removed static
-- entities on and off. While the overlay is on, left click restores the removed entity the user
-- aims at in it and right click deletes that one for good, which takes the
-- 'manage_static_entities' permission.
-- The tool is tied to the 'static_tool' permission.

TOOL.Category = 'Flux'
TOOL.Name = 'Static Add/Remove'
TOOL.Command = nil
TOOL.ConfigName = ''
TOOL.permission = 'static_tool'

--- Makes the entity the owner is looking at static, or restores the removed entity they aim at
-- in the overlay.
-- @param _trace [Map trace result of the tool owner's aim]
-- @return [Boolean always true]
function TOOL:LeftClick(_trace)
  if CLIENT then return true end

  local owner = self:GetOwner()

  if StaticEnts:is_viewing_removed(owner) then
    StaticEnts:request_restore(owner)
  else
    Plugin.call('PlayerSetEntityStatic', owner, true)
  end

  return true
end

--- Removes the static status of the entity the owner is looking at, or deletes the removed
-- entity they aim at in the overlay for good.
-- @param _trace [Map trace result of the tool owner's aim]
-- @return [Boolean always true]
function TOOL:RightClick(_trace)
  if CLIENT then return true end

  local owner = self:GetOwner()

  if StaticEnts:is_viewing_removed(owner) then
    StaticEnts:request_delete(owner)
  else
    Plugin.call('PlayerSetEntityStatic', owner, false)
  end

  return true
end

--- Turns the overlay of the removed static entities on or off for the owner.
-- @param _trace [Map trace result of the tool owner's aim]
-- @return [Boolean always true]
function TOOL:Reload(_trace)
  if CLIENT then return true end

  StaticEnts:request_toggle_removed(self:GetOwner())

  return true
end
