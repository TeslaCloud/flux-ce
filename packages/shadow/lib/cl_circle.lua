--- Circles, rings and sectors of Shadow, drawn by one shader in a square quad around the circle.
-- A partial shape starts at `start_angle` degrees clockwise from the top and covers
-- `percentage` percent of the circle clockwise, with radial ends. Without the shaders the
-- shapes are drawn as polygons.
-- ```
-- Shadow.draw_circle_outline_partial(progress * 100, x, y, 24, 4, accent_color)
-- Shadow.circle({ x = x, y = y, radius = 32, color = color_white, shadow = { blur = 8 } })
-- ```
-- @module [Shadow]

const math_sin = math.sin
const math_cos = math.cos
const math_rad = math.rad
const math_min = math.min
const math_max = math.max
const math_ceil = math.ceil
const pi = math.pi
const surface_set_draw_color = surface.SetDrawColor
const surface_set_material = surface.SetMaterial
const surface_draw_textured_rect_uv = surface.DrawTexturedRectUV
const surface_draw_poly = surface.DrawPoly
const draw_no_texture = draw.NoTexture
const set_constants = Shadow.set_constants
const set_scanlines = Shadow.set_scanlines
const set_texture = Shadow.set_texture
const effects_sent = Shadow.effects_sent
const triangle = { {}, {}, {} }
const quad = { {}, {}, {}, {} }
const textured_parameters = { ['$texture1'] = 'color/white', ['$linearread_texture1'] = 1 }

local circle_material, circle_u0, circle_v0, circle_u1, circle_v1
local textured_circle_material

--- Puts the point of a circle at an angle into a vertex.
-- @param vertex [Map]
-- @param x [Number x of the center]
-- @param y [Number y of the center]
-- @param radius [Number]
-- @param angle [Number radians clockwise from the top]
local function set_arc_point(vertex, x, y, radius, angle)
  vertex.x, vertex.y = x + math_sin(angle) * radius, y - math_cos(angle) * radius
end

--- Draws the part of a ring between two radii and two angles as polygons, for when the shaders
-- are unavailable. An inner radius of 0 or less fills the sector.
-- @param x [Number x of the center]
-- @param y [Number y of the center]
-- @param radius [Number outer radius]
-- @param inner [Number inner radius]
-- @param start [Number radians clockwise from the top]
-- @param finish [Number radians clockwise from the top, larger than start]
local function draw_fallback_arc(x, y, radius, inner, start, finish)
  local segments = math_max(math_ceil(math_min(math_max(radius, 16), 64) * (finish - start) / (pi * 2)), 1)
  local step = (finish - start) / segments

  draw_no_texture()

  for i = 0, segments - 1 do
    local from, to = start + step * i, start + step * (i + 1)

    if inner > 0 then
      set_arc_point(quad[1], x, y, radius, from)
      set_arc_point(quad[2], x, y, radius, to)
      set_arc_point(quad[3], x, y, inner, to)
      set_arc_point(quad[4], x, y, inner, from)
      surface_draw_poly(quad)
    else
      triangle[1].x, triangle[1].y = x, y
      set_arc_point(triangle[2], x, y, radius, from)
      set_arc_point(triangle[3], x, y, radius, to)
      surface_draw_poly(triangle)
    end
  end
end

local function load_circle_material()
  circle_material, circle_u0, circle_v0, circle_u1, circle_v1 = Shadow.create_material('circle')

  return circle_material
end

--- Draws a circle, ring, sector or ring sector. Draws nothing when the inner radius is not
-- below the outer one, which a ring with a thickness of 0 or less gives.
-- @param x [Number x of the center]
-- @param y [Number y of the center]
-- @param radius [Number outer radius]
-- @param inner [Number inner radius, 0 or less for a filled shape]
-- @param percentage [Number part of the circle to draw, 0 to 100]
-- @param start_angle [Number degrees clockwise from the top where the shape starts]
-- @param color [Color, nil for the current surface draw color]
-- @param scanlines [Boolean/Map the scanlines, see `Shadow.set_scanlines`; nil for none]
-- @param texture [ITexture/IMaterial texture stretched over the square around the circle that
--   multiplies the color, nil for none]
local function draw_shape(x, y, radius, inner, percentage, start_angle, color, scanlines, texture)
  if radius <= 0 or percentage <= 0 or inner >= radius then return end

  local half_angle = math_min(percentage, 100) * pi * 0.01

  if color then surface_set_draw_color(color) end

  if !circle_material and !load_circle_material() then
    local start = math_rad(start_angle)

    draw_fallback_arc(x, y, radius, inner, start, start + half_angle * 2)

    return
  end

  local material = circle_material

  if texture then
    textured_circle_material = textured_circle_material or Shadow.create_material('circle_tex', textured_parameters)

    if textured_circle_material and set_texture(textured_circle_material, texture) then
      material = textured_circle_material
    end
  end

  if inner <= 0 then inner = -1 end

  if percentage < 100 then
    local center = math_rad(start_angle) + half_angle

    set_constants(material, radius, inner, 1, 0,
      math_sin(center), -math_cos(center), math_cos(half_angle), math_sin(half_angle))
  else
    set_constants(material, radius, inner, 0, 0, 0, 0, 0, 0)
  end

  if scanlines or effects_sent[material] then
    set_scanlines(material, scanlines, y, 0, 1)
  end

  surface_set_material(material)
  surface_draw_textured_rect_uv(x - radius - 1, y - radius - 1, radius * 2 + 2, radius * 2 + 2, circle_u0, circle_v0,
    circle_u1, circle_v1)
end

--- Draws a circle from a table of its fields. With `border`, `shadow`, `inset_shadow`, `glow` or
-- `blur` the circle is drawn by `Shadow.box` as a box of twice the radius with the radius as
-- its corner radius, which takes those options, `fill`, `scanlines` and `texture`, but neither
-- `thickness` nor `percentage`. `fill` works only then. A ring with a thickness of 0 or less
-- draws nothing.
-- @param data [Map with x and y of the center, radius, color (nil for the current surface draw
--   color), thickness (Number width of a ring, measured inwards from the radius; nil for a
--   filled circle), percentage (Number 0 to 100, default 100), start_angle (Number degrees
--   clockwise from the top, default 0), scanlines (see `Shadow.set_scanlines`), texture
--   (ITexture, or IMaterial standing for its `$basetexture`, stretched over the square around
--   the circle and multiplying the color and alpha), the box options border, border_color,
--   shadow, inset_shadow, glow and blur, and fill (false to draw only the border and the
--   effects; read only when one of those box options draws the circle through `Shadow.box`)]
function Shadow.circle(data)
  local radius, thickness = data.radius, data.thickness

  if data.border or data.shadow or data.inset_shadow or data.glow or data.blur then
    Shadow.rounded_box(data.x - radius, data.y - radius, radius * 2, radius * 2, data.color, radius, data)
    return
  end

  draw_shape(data.x, data.y, radius, thickness ? radius - thickness : -1, data.percentage or 100, data.start_angle or 0,
    data.color, data.scanlines, data.texture)
end

--- Draws a filled circle.
-- @param x [Number x of the center]
-- @param y [Number y of the center]
-- @param radius [Number]
-- @param color=nil [Color, nil for the current surface draw color]
function Shadow.draw_circle(x, y, radius, color)
  draw_shape(x, y, radius, -1, 100, 0, color)
end

--- Draws a filled sector of a circle, starting at the top and going clockwise.
-- @param percentage [Number part of the circle to draw, 0 to 100]
-- @param x [Number x of the center]
-- @param y [Number y of the center]
-- @param radius [Number]
-- @param color=nil [Color, nil for the current surface draw color]
function Shadow.draw_circle_partial(percentage, x, y, radius, color)
  draw_shape(x, y, radius, -1, percentage, 0, color)
end

--- Draws a ring; a thickness of 0 or less draws nothing.
-- @param x [Number x of the center]
-- @param y [Number y of the center]
-- @param radius [Number outer radius]
-- @param thickness=1 [Number width of the ring, measured inwards from the radius]
-- @param color=nil [Color, nil for the current surface draw color]
function Shadow.draw_circle_outline(x, y, radius, thickness, color)
  draw_shape(x, y, radius, radius - (thickness or 1), 100, 0, color)
end

--- Draws a part of a ring, starting at the top and going clockwise; a thickness of 0 or less
-- draws nothing.
-- @param percentage [Number part of the ring to draw, 0 to 100]
-- @param x [Number x of the center]
-- @param y [Number y of the center]
-- @param radius [Number outer radius]
-- @param thickness=1 [Number width of the ring, measured inwards from the radius]
-- @param color=nil [Color, nil for the current surface draw color]
function Shadow.draw_circle_outline_partial(percentage, x, y, radius, thickness, color)
  draw_shape(x, y, radius, radius - (thickness or 1), percentage, 0, color)
end
