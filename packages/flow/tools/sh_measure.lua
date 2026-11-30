--- Measure tool for the tool gun. Left click and right click set two points, reload clears
-- them, and the distance between the points is drawn on the HUD in the measurement system
-- chosen in the tool's settings (imperial, metric or game units).

TOOL.Category               = 'Flux'
TOOL.Name                   = 'Measure Tool'
TOOL.ConfigName             = ''
TOOL.ClientConVar['system'] = 'imperial'

const line_thickness = 2
const dot_radius = 4
const near_distance = 4
const line_options = { radius = line_thickness * 0.5, glow = { size = 8, intensity = 0.5 } }
const view_offset = Vector()
const clipped_point = Vector()

--- Sets the first measurement point to the position the player is aiming at.
-- @param trace [Map trace result of the player's aim]
-- @return [Boolean always true]
function TOOL:LeftClick(trace)
  if SERVER then return true end

  self.first = trace.HitPos

  return true
end

--- Sets the second measurement point to the position the player is aiming at.
-- @param trace [Map trace result of the player's aim]
-- @return [Boolean always true]
function TOOL:RightClick(trace)
  if SERVER then return true end

  self.second = trace.HitPos

  return true
end

--- Clears both measurement points.
-- @param _trace [Map trace result of the player's aim; unused]
-- @return [Boolean always true]
function TOOL:Reload(_trace)
  if SERVER then return true end

  self.first = nil
  self.second = nil

  return true
end

--- Returns how far a point lies in front of the view, along the direction of the view.
-- @param point [Vector]
-- @param eye [Vector position of the view]
-- @param forward [Vector direction of the view]
-- @return [Number negative behind the view]
local function view_depth(point, eye, forward)
  view_offset:Set(point)
  view_offset:Sub(eye)

  return view_offset:Dot(forward)
end

--- Moves a point that lies behind the view along the segment to another point until it lies
-- just in front of the view, so that its projection on the screen is on the side of the
-- segment.
-- @param behind [Vector the point behind the view]
-- @param other [Vector the point in front of the view]
-- @param behind_depth [Number view depth of the point behind]
-- @param other_depth [Number view depth of the other point]
-- @return [Vector the moved point, a vector reused by every call]
local function clip_to_view(behind, other, behind_depth, other_depth)
  clipped_point:Set(other)
  clipped_point:Sub(behind)
  clipped_point:Mul((near_distance - behind_depth) / (other_depth - behind_depth))
  clipped_point:Add(behind)

  return clipped_point
end

--- Draws the line between two points of the world on the screen, with a glow and a dot on
-- each point that is in front of the view. A segment that reaches behind the view is cut at
-- the view first, and nothing is drawn when both points are behind it.
-- @param first [Vector]
-- @param second [Vector]
local function draw_measure_line(first, second)
  local eye, forward = EyePos(), EyeVector()
  local first_depth, second_depth = view_depth(first, eye, forward), view_depth(second, eye, forward)
  local first_visible, second_visible = first_depth >= near_distance, second_depth >= near_distance

  if !first_visible and !second_visible then return end

  local start = first_visible ? first : clip_to_view(first, second, first_depth, second_depth)
  local finish = second_visible ? second : clip_to_view(second, first, second_depth, first_depth)
  local start_pos, finish_pos = start:ToScreen(), finish:ToScreen()

  Shadow.line(start_pos.x, start_pos.y, finish_pos.x, finish_pos.y, color_white, line_thickness, line_options)

  if first_visible then
    Shadow.draw_circle(start_pos.x, start_pos.y, dot_radius, color_white)
  end

  if second_visible then
    Shadow.draw_circle(finish_pos.x, finish_pos.y, dot_radius, color_white)
  end
end

--- Draws a line between the two measurement points and the distance between them in the
-- selected measurement system.
function TOOL:DrawHUD()
  local first, second = self.first, self.second

  if !first or !second then return end

  draw_measure_line(first, second)

  local text = Unit:format(first:Distance(second), self:GetClientInfo('system'))
  local font = Theme.get_font('tooltip_normal')
  local text_w, text_h = util.text_size(text, font)
  local x, y = ScrC()

  draw.SimpleTextOutlined(text, font, x - text_w * 0.5, y + text_h * 2, color_white, nil, nil, 1, color_black)
end

local units = {
  'imperial',
  'metric',
  'units'
}

--- Builds the settings panel of the tool, with a drop-down for the measurement system.
-- @param CPanel [Panel the control panel of the tool]
function TOOL.BuildCPanel(CPanel)
  local options = {}

  for _, unit_name in ipairs(units) do
    options[t('ui.unit.title.'..unit_name)] = { ['measure_system'] = unit_name }
  end

  CPanel:AddControl('Header', { Description = t'tool.measure.system_header' })

  CPanel:AddControl('ComboBox', { MenuButton = 1, Folder = 'units', Options = options, CVars = { 'measure_system' } })
end
