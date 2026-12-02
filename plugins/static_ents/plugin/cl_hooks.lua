--- Client hooks of the Static Entities plugin: draw the overlay of the removed static entities,
-- each one where it stood with a label that says what it is, who removed it and when. The one
-- the local player aims at is drawn in another color.

local IsValid = IsValid
local draw_text_outlined = draw.SimpleTextOutlined
local set_blend = render.SetBlend
local set_color_modulation = render.SetColorModulation
local draw_wireframe_box = render.DrawWireframeBox

local ghost_color = Color(255, 90, 90)
local aimed_color = Color(255, 220, 90)
local outline_color = Color(0, 0, 0)
const ghost_alpha = 0.35
const ghost_distance_sqr = 4096 * 4096
const label_distance_sqr = 1536 * 1536
const label_interval = 10

--- Draws the removed static entities within 4096 units of the view as see-through models, or as
-- boxes if they have no model, and a box around the one the local player aims at.
-- @param draw_depth [Boolean whether the depth pass is being drawn]
-- @param draw_skybox [Boolean whether the skybox is being drawn]
function StaticEnts:PostDrawTranslucentRenderables(draw_depth, draw_skybox)
  if draw_depth or draw_skybox then return end

  local removed = self.removed
  local count = #removed

  if count == 0 then return end

  local aimed_id = self.aimed_id
  local eye_pos = EyePos()

  set_blend(ghost_alpha)

  for i = 1, count do
    local entry = removed[i]
    local ghost = entry.ghost
    local aimed = entry.id == aimed_id

    if !aimed and entry.pos:DistToSqr(eye_pos) > ghost_distance_sqr then continue end

    if IsValid(ghost) then
      if aimed then
        set_color_modulation(1, 0.86, 0.35)
      else
        set_color_modulation(1, 0.35, 0.35)
      end

      ghost:DrawModel()
    end

    if aimed or !IsValid(ghost) then
      local color = aimed ? aimed_color : ghost_color

      draw_wireframe_box(entry.pos, entry.ang, entry.mins, entry.maxs, color, true)
    end
  end

  set_color_modulation(1, 1, 1)
  set_blend(1)
end

--- Draws the labels of the removed static entities near the local player, writing a label
-- again once it is ten seconds old, so that the time it gives stays right.
function StaticEnts:HUDPaint()
  local removed = self.removed
  local count = #removed

  if count == 0 then return end

  local eye_pos = EyePos()
  local font = Theme.get_font('text_small')
  local aimed_id = self.aimed_id
  local now = CurTime()

  for i = 1, count do
    local entry = removed[i]
    local pos = entry.pos

    if pos:DistToSqr(eye_pos) < label_distance_sqr then
      local screen_pos = pos:ToScreen()

      if entry.label_until <= now then
        entry.label = self:make_removed_label(entry)
        entry.label_until = now + label_interval
      end

      if screen_pos.visible then
        local x, y = screen_pos.x, screen_pos.y
        local color = entry.id == aimed_id ? aimed_color : ghost_color

        if Specter then
          x, y = Specter:distort_screen_position(x, y)
        end

        draw_text_outlined(entry.label, font, x, y, color, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER, 1, outline_color)
      end
    end
  end
end
