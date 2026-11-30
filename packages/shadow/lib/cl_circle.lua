--- Circles, rings and sectors of Shadow, drawn by one shader in a square quad around the circle.
-- A partial shape starts at `start_angle` degrees clockwise from the top and covers
-- `percentage` percent of the circle clockwise, with radial ends. A full circle with `border`,
-- `shadow`, `inset_shadow`, `glow` or `blur` is drawn by the box pipeline as a box of twice the
-- radius with the radius as its corner radius; rings and sectors draw their `shadow` and `glow`
-- with a variant of the circle shader and take no `border`, `inset_shadow` or `blur`. Without
-- the shaders the shapes are drawn as polygons, without effects.
-- ```
-- Shadow.draw_circle_outline_partial(progress * 100, x, y, 24, 4, accent_color, ring_glow)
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
const defaults = Shadow.defaults
const surface_get_draw_color = surface.GetDrawColor
const filled_inner = -10_000
const triangle = { {}, {}, {} }
const quad = { {}, {}, {}, {} }
const shape_parameters = { ['$vertexshader'] = 'shape' }
const textured_parameters = { ['$vertexshader'] = 'shape', ['$texture1'] = 'color/white' }

local circle_material, circle_u0, circle_v0, circle_u1, circle_v1
local textured_circle_material, soft_circle_material
local sector_weight, sector_x, sector_y, sector_cos, sector_sin = 0, 0, 0, 0, 0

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
  circle_material, circle_u0, circle_v0, circle_u1, circle_v1 = Shadow.create_material('circle', shape_parameters)

  return circle_material
end

--- Sets the sector of the shape being drawn: its weight (0 for a full circle), the direction of
-- its center and the cosine and sine of its half angle.
-- @param percentage [Number part of the circle, above 0]
-- @param start_angle [Number degrees clockwise from the top where the sector starts]
local function set_sector(percentage, start_angle)
  if percentage >= 100 then
    sector_weight, sector_x, sector_y, sector_cos, sector_sin = 0, 0, 0, 0, 0
    return
  end

  local half_angle = percentage * pi * 0.01
  local center = math_rad(start_angle) + half_angle

  sector_weight, sector_x, sector_y = 1, math_sin(center), -math_cos(center)
  sector_cos, sector_sin = math_cos(half_angle), math_sin(half_angle)
end

--- Draws the drop shadow or the glow of the ring or sector set by `set_sector`.
-- @param x [Number x of the center]
-- @param y [Number y of the center]
-- @param radius [Number outer radius]
-- @param inner [Number inner radius, `filled_inner` for a filled shape]
-- @param offset_x [Number offset of the shadow along the screen x axis]
-- @param offset_y [Number offset of the shadow along the screen y axis]
-- @param blur [Number width of the falloff on either side of the edge of the shadow shape]
-- @param spread [Number how far the shadow shape is grown]
-- @param color [Color, nil for the current surface draw color]
-- @param intensity [Number multiplier of the alpha]
local function draw_soft(x, y, radius, inner, offset_x, offset_y, blur, spread, color, intensity)
  local half = radius + spread + blur + 1

  soft_circle_material = soft_circle_material or Shadow.create_material('circle_shadow', shape_parameters)

  if !soft_circle_material or half <= 0 then return end

  set_constants(soft_circle_material, radius, inner, sector_weight, 0, sector_x, sector_y, sector_cos, sector_sin,
    offset_x, offset_y, spread, blur, half * 2, -half, intensity)

  if color then surface_set_draw_color(color) end

  surface_set_material(soft_circle_material)
  surface_draw_textured_rect_uv(x + offset_x - half, y + offset_y - half, half * 2, half * 2, circle_u0, circle_v0,
    circle_u1, circle_v1)
end

--- Draws a circle, ring, sector or ring sector with the options a ring or sector takes:
-- `shadow` and `glow` first, then the shape with `fill`, `texture` and `scanlines`. Draws
-- nothing when the inner radius is not below the outer one, which a ring with a thickness of
-- 0 or less gives. A nil color with a fill or a glow and a shadow or a glow reads the draw
-- color back first, which allocates a color.
-- @param x [Number x of the center]
-- @param y [Number y of the center]
-- @param radius [Number outer radius]
-- @param inner [Number inner radius, 0 or less for a filled shape]
-- @param percentage [Number part of the circle to draw, 0 to 100]
-- @param start_angle [Number degrees clockwise from the top where the shape starts]
-- @param color [Color, nil for the current surface draw color]
-- @param options [Map the options, or nil]
local function draw_shape(x, y, radius, inner, percentage, start_angle, color, options)
  if radius <= 0 or percentage <= 0 or inner >= radius then return end

  local fill, scanlines, texture, shadow, glow = true, nil, nil, nil, nil

  if options then
    fill, scanlines, texture = options.fill != false, options.scanlines, options.texture
    shadow, glow = options.shadow, options.glow
  end

  if !circle_material and !load_circle_material() then
    if !fill then return end

    if color then surface_set_draw_color(color) end

    local start = math_rad(start_angle)

    draw_fallback_arc(x, y, radius, inner, start, start + math_min(percentage, 100) * pi * 0.02)

    return
  end

  if inner <= 0 then inner = filled_inner end

  set_sector(percentage, start_angle)

  if shadow or glow then
    if !color and (fill or glow) then
      color = surface_get_draw_color()
    end

    if shadow then
      draw_soft(x, y, radius, inner, shadow.x or defaults.shadow_x, shadow.y or defaults.shadow_y,
        shadow.blur or defaults.shadow_blur, shadow.spread or defaults.shadow_spread,
        shadow.color or defaults.shadow_color, 1)
    end

    if glow then
      draw_soft(x, y, radius, inner, 0, 0, glow.size or defaults.glow_size, 0, glow.color or color,
        glow.intensity or defaults.glow_intensity)
    end
  end

  if !fill then return end

  local material = circle_material

  if texture then
    textured_circle_material = textured_circle_material or Shadow.create_material('circle_tex', textured_parameters)

    if textured_circle_material and set_texture(textured_circle_material, texture) then
      material = textured_circle_material
    end
  end

  if color then surface_set_draw_color(color) end

  set_constants(material, radius, inner, sector_weight, 0, sector_x, sector_y, sector_cos, sector_sin,
    radius * 2 + 2, -radius - 1)

  if scanlines or effects_sent[material] then
    set_scanlines(material, scanlines, y, 0, 1)
  end

  surface_set_material(material)
  surface_draw_textured_rect_uv(x - radius - 1, y - radius - 1, radius * 2 + 2, radius * 2 + 2, circle_u0, circle_v0,
    circle_u1, circle_v1)
end

--- Draws a full circle with `border`, `shadow`, `inset_shadow`, `glow` or `blur` through the box
-- pipeline, and every other shape with `draw_shape`.
-- @param x [Number x of the center]
-- @param y [Number y of the center]
-- @param radius [Number outer radius]
-- @param inner [Number inner radius, 0 or less for a filled shape]
-- @param percentage [Number part of the circle to draw, 0 to 100]
-- @param start_angle [Number degrees clockwise from the top where the shape starts]
-- @param color [Color, nil for the current surface draw color]
-- @param options [Map the options, or nil]
local function draw_circle(x, y, radius, inner, percentage, start_angle, color, options)
  if options and inner <= 0 and percentage >= 100
    and (options.border or options.shadow or options.inset_shadow or options.glow or options.blur) then
    Shadow.rounded_box(x - radius, y - radius, radius * 2, radius * 2, color, radius, options)
    return
  end

  draw_shape(x, y, radius, inner, percentage, start_angle, color, options)
end

--- Draws a circle, ring, sector or ring sector from a table of its fields and options.
-- A full circle with `border`, `shadow`, `inset_shadow`, `glow` or `blur` is drawn by the box
-- pipeline as a box of twice the radius with the radius as its corner radius; a ring or sector
-- takes `fill`, `texture`, `scanlines`, `shadow` and `glow` but no `border`, `inset_shadow` or
-- `blur`. A ring with a thickness of 0 or less draws nothing.
-- ```
-- local progress_ring = { x = 0, y = 0, radius = 24, thickness = 4, percentage = 0,
--   color = Color(80, 160, 255), glow = { size = 8 } }
--
-- function PANEL:Paint(w, h)
--   progress_ring.x, progress_ring.y, progress_ring.percentage = w * 0.5, h * 0.5, self.progress * 100
--   Shadow.circle(progress_ring)
-- end
-- ```
-- @param data [Map with x and y of the center and radius (Number), thickness (Number width of a
--   ring, measured inwards from the radius; nil for a filled circle), percentage (Number 0 to 100,
--   default 100), start_angle (Number degrees clockwise from the top, default 0), color (Color, nil
--   for the current surface draw color) and the options:
--   fill (Boolean, default true; false draws no fill, only the effects and, on a full circle, the
--     border),
--   texture (ITexture, or IMaterial standing for its `$basetexture`; stretched over the bounds of
--     the shape, multiplies the fill color and alpha),
--   scanlines (true, or Map spacing = 3, intensity = 0.35, speed = 20, color = black; lines
--     scrolling down over the fill and, on a full circle, the border),
--   shadow (Map x = 0, y = 0, blur = 8, spread = 0, color = Color(0, 0, 0, 128); outside the shape:
--     the shape grown by spread and moved by x and y, fading out over blur on either side of its
--     edge),
--   glow (Map size = 8, color = the fill color, intensity = 1; a halo reaching size beyond the edge
--     of the shape, its alpha multiplied by intensity),
--   border (Number width of a border inside the edge, default 0) and border_color (Color, required
--     with border), full circles only,
--   inset_shadow (Map, the fields and defaults of shadow; inside the shape: what lies outside of
--     the shape shrunk by spread and moved by x and y is shaded), full circles only,
--   blur (Number size, or Map size = 8, live = false, fps = nil; the screen behind the shape,
--     blurred by size screen pixels, stronger up to about 20 and costing more passes per refresh
--     the larger it is; fully opaque under a fill or without a color, as opaque as the alpha of
--     color with fill = false and a color), full circles only;
--   see the reference in README.md]
function Shadow.circle(data)
  local radius, thickness = data.radius, data.thickness
  local inner = -1

  if thickness then
    inner = radius - thickness
  end

  draw_circle(data.x, data.y, radius, inner, data.percentage or 100, data.start_angle or 0, data.color, data)
end

--- Draws a filled circle. Without options this is one draw.
-- ```
-- local dot = { glow = { size = 6 } }
--
-- Shadow.draw_circle(x, y, 6, accent_color, dot)
-- ```
-- @param x [Number x of the center]
-- @param y [Number y of the center]
-- @param radius [Number]
-- @param color=nil [Color, nil for the current surface draw color]
-- @param opts=nil [Map the options, nil for none, read as `Shadow.circle` reads them; the shape
--   fields (thickness, percentage, start_angle) are parameters and not read from it:
--   fill (Boolean, default true; false draws no fill, only the effects and, on a full circle, the
--     border),
--   texture (ITexture, or IMaterial standing for its `$basetexture`; stretched over the bounds of
--     the shape, multiplies the fill color and alpha),
--   scanlines (true, or Map spacing = 3, intensity = 0.35, speed = 20, color = black; lines
--     scrolling down over the fill and, on a full circle, the border),
--   shadow (Map x = 0, y = 0, blur = 8, spread = 0, color = Color(0, 0, 0, 128); outside the shape:
--     the shape grown by spread and moved by x and y, fading out over blur on either side of its
--     edge),
--   glow (Map size = 8, color = the fill color, intensity = 1; a halo reaching size beyond the edge
--     of the shape, its alpha multiplied by intensity),
--   border (Number width of a border inside the edge, default 0) and border_color (Color, required
--     with border), full circles only,
--   inset_shadow (Map, the fields and defaults of shadow; inside the shape: what lies outside of
--     the shape shrunk by spread and moved by x and y is shaded), full circles only,
--   blur (Number size, or Map size = 8, live = false, fps = nil; the screen behind the shape,
--     blurred by size screen pixels, stronger up to about 20 and costing more passes per refresh
--     the larger it is; fully opaque under a fill or without a color, as opaque as the alpha of
--     color with fill = false and a color), full circles only;
--   see the reference in README.md]
function Shadow.draw_circle(x, y, radius, color, opts)
  draw_circle(x, y, radius, -1, 100, 0, color, opts)
end

--- Draws a filled sector of a circle, starting at the top and going clockwise. Without options
-- this is one draw.
-- @param percentage [Number part of the circle to draw, 0 to 100]
-- @param x [Number x of the center]
-- @param y [Number y of the center]
-- @param radius [Number]
-- @param color=nil [Color, nil for the current surface draw color]
-- @param opts=nil [Map the options, nil for none, read as `Shadow.circle` reads them; the shape
--   fields (thickness, percentage, start_angle) are parameters and not read from it:
--   fill (Boolean, default true; false draws no fill, only the effects and, on a full circle, the
--     border),
--   texture (ITexture, or IMaterial standing for its `$basetexture`; stretched over the bounds of
--     the shape, multiplies the fill color and alpha),
--   scanlines (true, or Map spacing = 3, intensity = 0.35, speed = 20, color = black; lines
--     scrolling down over the fill and, on a full circle, the border),
--   shadow (Map x = 0, y = 0, blur = 8, spread = 0, color = Color(0, 0, 0, 128); outside the shape:
--     the shape grown by spread and moved by x and y, fading out over blur on either side of its
--     edge),
--   glow (Map size = 8, color = the fill color, intensity = 1; a halo reaching size beyond the edge
--     of the shape, its alpha multiplied by intensity),
--   border (Number width of a border inside the edge, default 0) and border_color (Color, required
--     with border), full circles only,
--   inset_shadow (Map, the fields and defaults of shadow; inside the shape: what lies outside of
--     the shape shrunk by spread and moved by x and y is shaded), full circles only,
--   blur (Number size, or Map size = 8, live = false, fps = nil; the screen behind the shape,
--     blurred by size screen pixels, stronger up to about 20 and costing more passes per refresh
--     the larger it is; fully opaque under a fill or without a color, as opaque as the alpha of
--     color with fill = false and a color), full circles only;
--   see the reference in README.md]
function Shadow.draw_circle_partial(percentage, x, y, radius, color, opts)
  draw_circle(x, y, radius, -1, percentage, 0, color, opts)
end

--- Draws a ring; a thickness of 0 or less draws nothing. Without options this is one draw.
-- @param x [Number x of the center]
-- @param y [Number y of the center]
-- @param radius [Number outer radius]
-- @param thickness=1 [Number width of the ring, measured inwards from the radius]
-- @param color=nil [Color, nil for the current surface draw color]
-- @param opts=nil [Map the options, nil for none, read as `Shadow.circle` reads them; the shape
--   fields (thickness, percentage, start_angle) are parameters and not read from it:
--   fill (Boolean, default true; false draws no fill, only the effects and, on a full circle, the
--     border),
--   texture (ITexture, or IMaterial standing for its `$basetexture`; stretched over the bounds of
--     the shape, multiplies the fill color and alpha),
--   scanlines (true, or Map spacing = 3, intensity = 0.35, speed = 20, color = black; lines
--     scrolling down over the fill and, on a full circle, the border),
--   shadow (Map x = 0, y = 0, blur = 8, spread = 0, color = Color(0, 0, 0, 128); outside the shape:
--     the shape grown by spread and moved by x and y, fading out over blur on either side of its
--     edge),
--   glow (Map size = 8, color = the fill color, intensity = 1; a halo reaching size beyond the edge
--     of the shape, its alpha multiplied by intensity),
--   border (Number width of a border inside the edge, default 0) and border_color (Color, required
--     with border), full circles only,
--   inset_shadow (Map, the fields and defaults of shadow; inside the shape: what lies outside of
--     the shape shrunk by spread and moved by x and y is shaded), full circles only,
--   blur (Number size, or Map size = 8, live = false, fps = nil; the screen behind the shape,
--     blurred by size screen pixels, stronger up to about 20 and costing more passes per refresh
--     the larger it is; fully opaque under a fill or without a color, as opaque as the alpha of
--     color with fill = false and a color), full circles only;
--   see the reference in README.md]
function Shadow.draw_circle_outline(x, y, radius, thickness, color, opts)
  draw_circle(x, y, radius, radius - (thickness or 1), 100, 0, color, opts)
end

--- Draws a part of a ring, starting at the top and going clockwise; a thickness of 0 or less
-- draws nothing. Without options this is one draw.
-- @param percentage [Number part of the ring to draw, 0 to 100]
-- @param x [Number x of the center]
-- @param y [Number y of the center]
-- @param radius [Number outer radius]
-- @param thickness=1 [Number width of the ring, measured inwards from the radius]
-- @param color=nil [Color, nil for the current surface draw color]
-- @param opts=nil [Map the options, nil for none, read as `Shadow.circle` reads them; the shape
--   fields (thickness, percentage, start_angle) are parameters and not read from it:
--   fill (Boolean, default true; false draws no fill, only the effects and, on a full circle, the
--     border),
--   texture (ITexture, or IMaterial standing for its `$basetexture`; stretched over the bounds of
--     the shape, multiplies the fill color and alpha),
--   scanlines (true, or Map spacing = 3, intensity = 0.35, speed = 20, color = black; lines
--     scrolling down over the fill and, on a full circle, the border),
--   shadow (Map x = 0, y = 0, blur = 8, spread = 0, color = Color(0, 0, 0, 128); outside the shape:
--     the shape grown by spread and moved by x and y, fading out over blur on either side of its
--     edge),
--   glow (Map size = 8, color = the fill color, intensity = 1; a halo reaching size beyond the edge
--     of the shape, its alpha multiplied by intensity),
--   border (Number width of a border inside the edge, default 0) and border_color (Color, required
--     with border), full circles only,
--   inset_shadow (Map, the fields and defaults of shadow; inside the shape: what lies outside of
--     the shape shrunk by spread and moved by x and y is shaded), full circles only,
--   blur (Number size, or Map size = 8, live = false, fps = nil; the screen behind the shape,
--     blurred by size screen pixels, stronger up to about 20 and costing more passes per refresh
--     the larger it is; fully opaque under a fill or without a color, as opaque as the alpha of
--     color with fill = false and a color), full circles only;
--   see the reference in README.md]
function Shadow.draw_circle_outline_partial(percentage, x, y, radius, thickness, color, opts)
  draw_circle(x, y, radius, radius - (thickness or 1), percentage, 0, color, opts)
end
