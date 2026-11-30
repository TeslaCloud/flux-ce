--- Extensions of the `Panel` metatable: removal that hides the panel first, positions and
-- sizes that scale with the screen resolution, and a way to make a panel undraggable.
-- @module [Panel]

local panel_meta = FindMetaTable('Panel')
local scale = math.scale

--- Makes the panel no longer draggable.
function panel_meta:undraggable()
  self.m_DragSlot = nil
end

--- Hides the panel and then removes it.
function panel_meta:safe_remove()
  self:SetVisible(false)
  self:Remove()
end

--- Sets the position of the panel, scaling the coordinates to the screen resolution.
-- @param x [Number x coordinate at 1080p]
-- @param y [Number y coordinate at 1080p]
function panel_meta:set_pos_ex(x, y)
  self:SetPos(scale(x), scale(y))
end

--- Sets the size of the panel, scaling it to the screen resolution.
-- @param w [Number width at 1080p]
-- @param h [Number height at 1080p]
function panel_meta:set_size_ex(w, h)
  self:SetSize(scale(w), scale(h))
end
