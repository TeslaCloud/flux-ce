--- Extensions of the `Panel` metatable: removal that hides the panel first, positions and
-- sizes that scale with the screen resolution, a tooltip text that wraps to a readable width,
-- and a way to make a panel undraggable.
-- @module [Panel]

local panel_meta = FindMetaTable('Panel')
local scale = math.scale

const tooltip_font = 'Default'
const tooltip_width = 400
const tooltip_screen_margin = 48

--- Wraps every line of a text to the width of a tooltip, measured with the font of the stock
-- tooltip. The width is 400 units scaled like that font, and never wider than the screen
-- minus a margin. Empty lines are kept.
-- @param text [String text to wrap]
-- @return [String the wrapped text, its lines separated by line breaks]
local function wrap_tooltip_text(text)
  local width = math.min(DermaScale.scale(tooltip_width), ScrW() - DermaScale.scale(tooltip_screen_margin))
  local lines = {}

  for _, paragraph in ipairs(text:split('\n')) do
    if paragraph == '' then
      lines[#lines + 1] = ''
    else
      table.Add(lines, util.wrap_text(paragraph, tooltip_font, width))
    end
  end

  return table.concat(lines, '\n')
end

--- Makes the panel no longer draggable.
function panel_meta:undraggable()
  self.m_DragSlot = nil
end

--- Hides the panel and then removes it.
function panel_meta:safe_remove()
  self:SetVisible(false)
  self:Remove()
end

--- Sets the tooltip text of the panel, wrapped to a readable width so that a long text takes
-- several lines instead of running off the screen. A short text stays one line. The text is
-- measured once, here, so call it when the panel is built rather than while it is drawn.
-- @param text [String/Nil text of the tooltip; nil or an empty string removes the tooltip]
function panel_meta:set_wrapped_tooltip(text)
  local wrapped = (text and text != '') ? wrap_tooltip_text(text) : nil

  self:SetTooltip(wrapped)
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
