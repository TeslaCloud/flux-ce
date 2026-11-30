--- SVG images for the interface. A document is filled into a render target at 4 texels per
-- unit of the size it is drawn at, parsed (`cl_svg_parser.lua`) each time one of its rasters
-- or blurred copies is filled, and then drawn every frame as one textured quad through the
-- `svg` shader, which averages the raster over each pixel and adds the drop shadow, the glow
-- and the scanlines. Every raster has its own materials with its textures bound once, one
-- plain and one per blurred copy, so a draw only picks a material.
--
-- A raster holds the image from the top left corner of its target, without a margin; the
-- shader reads every sample outside of the target as transparent. A draw uses a raster of its
-- document that holds 2 to 4 texels per unit along the larger side, and asks for one at 4 when
-- none does or when the image keeps its size for 15 frames; the shader takes four bilinear
-- samples a quarter of the pixel apart, which at 4 texels per unit average the 4 by 4 texels
-- under the pixel and at 2 still cover it. The blurred copies that the glow and the shadow read
-- have half the side of the raster's target, at least 16 texels, and hold the image at half
-- that side in its middle, with a margin of half the image for the blur.
--
-- Nothing is reclaimed while there are fewer rasters than `Shadow.defaults.svg_rasters` (256):
-- every raster is a slot with a target of its own. From there a raster takes the slot of one
-- that has not been drawn for two frames, preferring a slot that holds a target of its size; a
-- slot keeps every target it has held. A raster's target costs 4 bytes per texel and each of
-- its blurred copies, up to 4, a quarter of that; the engine never releases render targets, so
-- this memory only grows during a session.
--
-- An image that finds no raster because all of them are on the screen is drawn through the
-- overflow path: it is filled into a shared overflow target of its size right before its quad
-- is drawn, every frame, from a parse of the document kept on its entry, and draws as it would
-- from a raster, only slower. It leaves the overflow path as soon as a raster can be had,
-- tried every 4 frames.
--
-- Documents are filled in a scratch target per size, the only targets with a depth and stencil
-- buffer, and copied into their own targets. Filling uses the stencil buffer instead of
-- triangulation: the triangle fan of every polygon of a shape inverts the stencil, which leaves
-- the inside marked by the even-odd rule, and a quad over the bounds of the shape then fills
-- where the stencil is set and clears it. A stroke marks a quad per segment and a disc at every
-- point, so joins and caps are always round. The glow and the shadow read a blurred copy of the
-- coverage of the raster, filled the same way in white and blurred with
-- `Shadow.blur_target`, made once per raster and blur radius.
--
-- Colors follow stock draws: the fills of a raster go through a stock material, which turns
-- their colors linear with the power of 2.2, blends them premultiplied in linear space and
-- writes them through the sRGB conversion. The materials read rasters back through the sRGB
-- conversion, so they get premultiplied linear colors, filtered in linear space, and the
-- shader writes linear colors through the sRGB conversion of the frame buffer, as stock draws
-- do: a shape of a color shows as a rectangle of that color drawn with `surface.DrawRect`.
--
-- Rasterizing a cached raster does not depend on where `Shadow.svg` is called from: an image
-- that is not rasterized yet is queued and drawn from the next frame on, and the queue is
-- worked off in `PreRender`, which runs every frame before anything is drawn, also while the
-- HUD is hidden, a few entries per frame. While the shaders are unavailable, the raster is
-- drawn with a stock material with a premultiplied blend, without effects; there `color`
-- multiplies the colors of the document instead of replacing them.
-- @module [Shadow]

const FrameNumber = FrameNumber
const set_constants = Shadow.set_constants
const set_scanlines = Shadow.set_scanlines
const effects_sent = Shadow.effects_sent
const defaults = Shadow.defaults
const linear_color = Shadow.linear_color
const shadow_memo = {}
const glow_memo = {}
const surface_set_draw_color = surface.SetDrawColor
const surface_set_material = surface.SetMaterial
const surface_draw_textured_rect_uv = surface.DrawTexturedRectUV
const surface_get_alpha_multiplier = surface.GetAlphaMultiplier
const render_override_blend = render.OverrideBlend
const blur_target = Shadow.blur_target
const disable_clipping = DisableClipping
const huge = math.huge
const math_min = math.min
const math_ceil = math.ceil
const math_floor = math.floor
const max_blurs = 4
const jobs_per_frame = 2
const settle_frames = 15
const retry_frames = 4
const raster_tolerance = 0.25
const sqrt2 = math.sqrt(2)
const max_batch_vertices = 3072

--- Texture flags of the render targets: clamp S (4) and clamp T (8). The game defines no
-- globals for texture flags.
const target_flags = 4 | 8

--- Smallest and largest side of a raster target.
const min_target = 16
const max_target = 2048

const white = Color(255, 255, 255)
const inverse_255 = 1 / 255
const inverse_gamma = 1 / 2.2
const position = Vector()
const zero_matrix = Matrix()

zero_matrix:SetUnpacked(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

local entries = Shadow.Svg.entries or {}
local rasters = Shadow.Svg.rasters or {}
local queue = Shadow.Svg.queue or {}
local files = Shadow.Svg.files or {}
local scratch_targets = Shadow.Svg.scratch_targets or {}
local overflow_targets = Shadow.Svg.overflow_targets or {}
local overflow = { ready = true }

Shadow.Svg.entries = entries
Shadow.Svg.rasters = rasters
Shadow.Svg.queue = queue
Shadow.Svg.files = files
Shadow.Svg.scratch_targets = scratch_targets
Shadow.Svg.overflow_targets = overflow_targets

--- How many SVG rasters exist before stale ones are reused (256). Read whenever a raster is
-- made, so a change takes effect for the next one.
defaults.svg_rasters = 256

local fill_material = CreateMaterial('shadow_svg_fill', 'UnlitGeneric', {
  ['$basetexture'] = 'vgui/white',
  ['$vertexcolor'] = 1,
  ['$vertexalpha'] = 1,
  ['$translucent'] = 1,
  ['$ignorez']     = 1,
  ['$nocull']      = 1
})

local vertices = {}
local vertex_count = 0
local open_targets, open_camera = 0, false
local red, green, blue, alpha = 255, 255, 255, 255
local scale, offset_x, offset_y = 1, 0, 0
local disc_x, disc_y = {}, {}

--- Finds or creates a render target of the package: square, RGBA8888, clamped.
-- @param name [String]
-- @param size [Number width and height in texels]
-- @param depth [Number MATERIAL_RT_DEPTH_SEPARATE for a target that is drawn into with the
--   stencil buffer, MATERIAL_RT_DEPTH_NONE for one that only receives copies]
-- @return [ITexture]
local function render_target(name, size, depth)
  return GetRenderTargetEx(name, size, size, RT_SIZE_LITERAL, depth, target_flags, 0, IMAGE_FORMAT_RGBA8888)
end

--- Finds or creates the scratch target of a size, the only targets with a depth and stencil
-- buffer: documents are filled there and copied into their own targets, which have none.
-- @param size [Number width and height in texels]
-- @return [ITexture]
local function scratch_target(size)
  local texture = scratch_targets[size]

  if !texture then
    texture = render_target('shadow_svg_scratch_'..size, size, MATERIAL_RT_DEPTH_SEPARATE)
    scratch_targets[size] = texture
  end

  return texture
end

--- Draws the triangles collected so far in the current color.
local function flush()
  if vertex_count == 0 then return end

  mesh.Begin(MATERIAL_TRIANGLES, vertex_count / 3)

  for k = 1, vertex_count * 2, 2 do
    position:SetUnpacked(vertices[k], vertices[k + 1], 0)
    mesh.Position(position)
    mesh.Color(red, green, blue, alpha)
    mesh.AdvanceVertex()
  end

  mesh.End()

  vertex_count = 0
end

--- Collects a triangle, in texels.
-- @param ax [Number]
-- @param ay [Number]
-- @param bx [Number]
-- @param by [Number]
-- @param cx [Number]
-- @param cy [Number]
local function triangle(ax, ay, bx, by, cx, cy)
  if vertex_count >= max_batch_vertices then
    flush()
  end

  local k = vertex_count * 2

  vertices[k + 1], vertices[k + 2], vertices[k + 3] = ax, ay, bx
  vertices[k + 4], vertices[k + 5], vertices[k + 6] = by, cx, cy
  vertex_count += 3
end

--- Starts marking the stencil with a blend that keeps the target as it is, since the marks
-- must not change any color or alpha.
-- @param operation [Number STENCIL_INVERT for fills, STENCIL_REPLACE for strokes]
local function begin_marks(operation)
  render.SetStencilReferenceValue(1)
  render.SetStencilCompareFunction(STENCIL_ALWAYS)
  render.SetStencilPassOperation(operation)
  render_override_blend(true, BLEND_ZERO, BLEND_ONE, BLENDFUNC_ADD)
end

--- Fills the marked part of a rectangle and clears the marks. The blend adds a premultiplied
-- color over what is there (source ONE, destination ONE_MINUS_SRC_ALPHA, for color and alpha
-- alike), and the vertex color carries the color times the opacity to the power 1 / 2.2: the
-- material turns it linear with the power of 2.2, which leaves the linear color times the
-- opacity, and the alpha is the opacity, so overlapping translucent shapes compose as they do
-- in stock draws.
-- @param x0 [Number left, in texels]
-- @param y0 [Number top]
-- @param x1 [Number right]
-- @param y1 [Number bottom]
-- @param color [Color]
-- @param mask [Boolean whether to fill white with the alpha of the color]
local function cover(x0, y0, x1, y1, color, mask)
  flush()

  render_override_blend(true, BLEND_ONE, BLEND_ONE_MINUS_SRC_ALPHA, BLENDFUNC_ADD)
  render.SetStencilReferenceValue(0)
  render.SetStencilCompareFunction(STENCIL_NOTEQUAL)
  render.SetStencilPassOperation(STENCIL_ZERO)

  local fade = (color.a * inverse_255) ^ inverse_gamma

  if mask then
    red, green, blue = 255 * fade, 255 * fade, 255 * fade
  else
    red, green, blue = color.r * fade, color.g * fade, color.b * fade
  end

  alpha = color.a

  triangle(x0, y0, x1, y0, x1, y1)
  triangle(x0, y0, x1, y1, x0, y1)
  flush()
end

--- Finds the bounds of the polygons of a shape, in texels.
-- @param polygons [List<List<Number>>]
-- @return [Number left, Number top, Number right, Number bottom]
local function bounds(polygons)
  local x0, y0, x1, y1 = huge, huge, -huge, -huge

  for _, poly in ipairs(polygons) do
    for k = 1, #poly - 1, 2 do
      local x, y = poly[k], poly[k + 1]

      x0 = x < x0 ? x : x0
      x1 = x > x1 ? x : x1
      y0 = y < y0 ? y : y0
      y1 = y > y1 ? y : y1
    end
  end

  return x0 * scale + offset_x, y0 * scale + offset_y, x1 * scale + offset_x, y1 * scale + offset_y
end

--- Fills a shape by the even-odd rule.
-- @param shape [Map]
-- @param mask [Boolean]
local function fill_shape(shape, mask)
  begin_marks(STENCIL_INVERT)

  for _, poly in ipairs(shape.polygons) do
    local count = #poly

    if count >= 6 then
      local px, py = poly[1] * scale + offset_x, poly[2] * scale + offset_y
      local last_x, last_y = poly[3] * scale + offset_x, poly[4] * scale + offset_y

      for k = 5, count - 1, 2 do
        local x, y = poly[k] * scale + offset_x, poly[k + 1] * scale + offset_y

        triangle(px, py, last_x, last_y, x, y)
        last_x, last_y = x, y
      end
    end
  end

  local x0, y0, x1, y1 = bounds(shape.polygons)

  cover(x0, y0, x1, y1, shape.fill, mask)
end

--- Strokes a shape with round joins and caps.
-- @param shape [Map]
-- @param mask [Boolean]
local function stroke_shape(shape, mask)
  local half = math.max(shape.stroke_width * scale * 0.5, 0.5)
  local step = half > raster_tolerance ? 2 * math.acos(1 - raster_tolerance / half) : math.pi
  local segments = math.Clamp(math_ceil(2 * math.pi / step), 8, 64)

  for k = 0, segments do
    local angle = 2 * math.pi * k / segments

    disc_x[k], disc_y[k] = half * math.cos(angle), half * math.sin(angle)
  end

  begin_marks(STENCIL_REPLACE)

  for _, poly in ipairs(shape.polygons) do
    local count = #poly
    local last_x, last_y = poly[count - 1] * scale + offset_x, poly[count] * scale + offset_y

    for k = 1, count - 1, 2 do
      local x, y = poly[k] * scale + offset_x, poly[k + 1] * scale + offset_y

      for d = 1, segments do
        triangle(x, y, x + disc_x[d - 1], y + disc_y[d - 1], x + disc_x[d], y + disc_y[d])
      end

      local dx, dy = x - last_x, y - last_y
      local length = math.sqrt(dx * dx + dy * dy)

      if length > 0 and (k > 1 or poly.closed) then
        local nx, ny = -dy / length * half, dx / length * half

        triangle(last_x + nx, last_y + ny, x + nx, y + ny, x - nx, y - ny)
        triangle(last_x + nx, last_y + ny, x - nx, y - ny, last_x - nx, last_y - ny)
      end

      last_x, last_y = x, y
    end
  end

  local x0, y0, x1, y1 = bounds(shape.polygons)

  cover(x0 - half, y0 - half, x1 + half, y1 + half, shape.stroke, mask)
end

--- Fills a document into a render target, its view box in a square of the given size whose
-- top left corner lies at `origin` texels on both axes. The document is filled in the scratch
-- target of the size, with its stencil buffer, and copied into the render target. A scissor
-- rectangle keeps the fill to the texels whose centers lie in the view box, so content outside
-- of the view box never reaches the target. With a blur radius, the target receives the
-- coverage of the image in its color channels, white on black, blurred by that radius.
-- @param raster [Map the raster whose document to fill]
-- @param texture [ITexture the render target]
-- @param size [Number side of the render target in texels]
-- @param origin [Number texels left free above and to the left of the image]
-- @param major [Number texels along the larger side of the view box]
-- @param blur_texels=nil [Number blur radius in texels]
-- @param document=nil [Map the document as `Shadow.Svg.parse` returns it for the tolerance of the
--   raster's target size, parsed here when nil]
local function rasterize(raster, texture, size, origin, major, blur_texels, document)
  local entry = raster.entry
  local mask = blur_texels != nil
  local view_scale = major / entry.view_major

  document = document or Shadow.Svg.parse(entry.source, raster_tolerance * entry.view_major / raster.size)

  local extent = major / raster.major

  scale = view_scale
  offset_x = origin - document.view_x * view_scale
  offset_y = origin - document.view_y * view_scale

  render.PushRenderTarget(scratch_target(size))
  open_targets += 1
  render.Clear(0, 0, 0, 0, true, true)
  render.SetScissorRect(math_floor(origin + 0.5), math_floor(origin + 0.5),
    math_floor(origin + raster.inner_w * extent + 0.5), math_floor(origin + raster.inner_h * extent + 0.5), true)
  cam.Start2D()
  open_camera = true
  render.SetMaterial(fill_material)
  render.SetStencilEnable(true)
  render.SetStencilWriteMask(1)
  render.SetStencilTestMask(1)
  render.SetStencilFailOperation(STENCIL_KEEP)
  render.SetStencilZFailOperation(STENCIL_KEEP)

  for _, shape in ipairs(document.shapes) do
    if shape.fill then
      fill_shape(shape, mask)
    end

    if shape.stroke then
      stroke_shape(shape, mask)
    end
  end

  render_override_blend(false)
  render.SetStencilEnable(false)
  cam.End2D()
  open_camera = false
  render.SetScissorRect(0, 0, 0, 0, false)
  render.CopyRenderTargetToTexture(texture)
  render.PopRenderTarget()
  open_targets -= 1

  if mask then
    render.PushRenderTarget(texture)
    open_targets += 1
    blur_target(texture, blur_texels * sqrt2)
    render.PopRenderTarget()
    open_targets -= 1
  end
end

--- Closes what a fill that raised an error left open: the camera, the render targets it pushed,
-- the stencil test, the scissor rectangle, the blend override and the triangles collected.
local function recover_fill()
  if open_camera then
    cam.End2D()
    open_camera = false
  end

  for _ = 1, open_targets do
    render.PopRenderTarget()
  end

  open_targets = 0
  vertex_count = 0
  render.SetStencilEnable(false)
  render.SetScissorRect(0, 0, 0, 0, false)
  render_override_blend(false)
end

--- Fills a document as `rasterize` does, inside `pcall`, and closes what the fill left open
-- when it raises an error, which is reported once per document.
-- @param raster [Map]
-- @param texture [ITexture]
-- @param size [Number]
-- @param origin [Number]
-- @param major [Number]
-- @param blur_texels=nil [Number]
-- @param document=nil [Map]
-- @return [Boolean whether the fill worked]
local function try_rasterize(raster, texture, size, origin, major, blur_texels, document)
  local ok, err = pcall(rasterize, raster, texture, size, origin, major, blur_texels, document)

  if ok then return true end

  recover_fill()

  local entry = raster.entry

  if !entry.fill_failed then
    entry.fill_failed = true
    ErrorNoHalt('[Shadow] Filling an SVG document failed: '..tostring(err)..'\n')
  end

  return false
end

--- Names a render target or material after the document that first fills it, the size of the
-- target, the raster slot and the session token of the shaders.
-- @param raster [Map]
-- @param suffix [String]
-- @return [String]
local function target_name(raster, suffix)
  return Shadow.session_name('svg', raster.entry.crc..'_'..raster.size..'_'..raster.index..suffix)
end

--- Runs a few jobs of the queue: rasters first filled, then their blurred copies.
local function run_jobs()
  for _ = 1, jobs_per_frame do
    local job = table.remove(queue, 1)

    if !job then return end

    job.queued = false

    local raster = job.raster

    if raster then
      if job.radius and raster.ready and raster.target == job.target and !job.ready then
        local blur_size = job.target.blur_size
        local name = job.target.name..'_blur'..job.index

        job.texture = job.texture or render_target(name, blur_size, MATERIAL_RT_DEPTH_NONE)
        job.ready = try_rasterize(raster, job.texture, blur_size, raster.blur_origin, raster.major * raster.blur_scale,
          job.texels)
      end
    elseif job.entry and !job.ready then
      local target = job.target

      if !target.texture then
        target.name = target_name(job, '')
        target.texture = render_target(target.name, job.size, MATERIAL_RT_DEPTH_NONE)
      end

      job.ready = try_rasterize(job, target.texture, job.size, 0, job.major)
    end
  end
end

--- Adds a raster or a blurred copy to the queue, once.
-- @param job [Map]
local function enqueue(job)
  if job.queued then return end

  job.queued = true
  queue[#queue + 1] = job
end

--- Whether a raster can draw an image of a size: it holds at least 2 texels per unit along the
-- larger side and no more than a raster made for that size, or it is as large as a raster gets
-- and the image needs more.
-- @param raster [Map]
-- @param side [Number the larger side of the image in units]
-- @return [Boolean]
local function fits(raster, side)
  local major = raster.major

  return major >= 2 * side and major <= math_ceil(4 * side) or major == max_target and major < 2 * side
end

--- The texels along the larger side of a raster made for an image size: 4 per unit, rounded
-- up, as many as the largest target holds.
-- @param side [Number the larger side of the image in units]
-- @return [Number]
local function target_major(side)
  return math_min(math_ceil(4 * side), max_target)
end

--- Removes a raster from the list of its document.
-- @param entry [Map]
-- @param raster [Map]
local function detach_raster(entry, raster)
  local list = entry.rasters

  for k = #list, 1, -1 do
    if list[k] == raster then
      table.remove(list, k)
    end
  end

  if entry.last == raster then
    entry.last = nil
  end
end

--- The side of the smallest square power-of-two target that holds a raster.
-- @param major [Number texels along the larger side of the image]
-- @return [Number]
local function target_size(major)
  local size = min_target

  while size < max_target and size < major do
    size *= 2
  end

  return size
end

--- Gives a document a raster for an image size: 4 texels per unit along the larger side, rounded
-- up to whole texels, from the top left corner of the smallest square power-of-two target that
-- holds it. Targets reach 2048 texels, so an image larger than 512 units gets fewer than 4
-- texels per unit. While there are fewer rasters than `Shadow.defaults.svg_rasters`, the raster
-- is a slot of its own. From there it takes the slot of a raster drawn neither in this frame
-- nor in the one before, never `keep`: one that holds a target of the size if there is one,
-- else the least recently drawn. When every slot was drawn in this frame or the one before, the
-- document gets no raster. A slot keeps a target per size it has held, for the session: its
-- render target, the materials bound to it and its blurred copies, which the next document of
-- that size in the slot fills again and draws through without binding anything.
-- @param entry [Map the document]
-- @param side [Number the larger side of the image in units]
-- @param keep=nil [Map a raster that is being drawn and must stay]
-- @return [Boolean whether the document got a raster]
local function assign_raster(entry, side, keep)
  local major = target_major(side)
  local size = target_size(major)
  local raster

  if #rasters < (defaults.svg_rasters or 256) then
    raster = { index = #rasters + 1, targets = {} }
    rasters[raster.index] = raster
  else
    local recent = FrameNumber() - 1
    local holds = false

    for k = 1, #rasters do
      local candidate = rasters[k]

      if candidate != keep and candidate.last_drawn < recent then
        local candidate_holds = candidate.targets[size] != nil

        if !raster or candidate_holds and !holds
          or candidate_holds == holds and candidate.last_drawn < raster.last_drawn then
          raster, holds = candidate, candidate_holds
        end
      end
    end

    if !raster then return false end

    detach_raster(raster.entry, raster)
  end

  local target = raster.targets[size]

  if !target then
    target = { blurs = {}, blur_size = math.max(size * 0.5, min_target) }
    raster.targets[size] = target
  end

  local aspect = entry.aspect
  local blur_scale = target.blur_size * 0.5 / major

  raster.entry = entry
  raster.size = size
  raster.major = major
  raster.target = target
  raster.inner_w = aspect >= 1 ? major : major * aspect
  raster.inner_h = aspect >= 1 ? major / aspect : major
  raster.blur_scale = blur_scale
  raster.blur_origin = (target.blur_size - major * blur_scale) * 0.5
  raster.ready = false
  raster.last_drawn = FrameNumber()
  raster.settle_side = nil
  raster.settle_frame = 0
  raster.settle_seen = 0

  for _, blur in ipairs(target.blurs) do
    blur.radius = nil
    blur.ready = false
    blur.last_used = 0
  end

  entry.rasters[#entry.rasters + 1] = raster
  enqueue(raster)

  return true
end

--- Finds the blurred copy of a raster for a blur radius and queues it when it is missing or
-- not ready. A target keeps up to 4 of them; beyond that, the one used least recently is redone.
-- @param raster [Map]
-- @param radius [Number blur radius in units of the draw]
-- @param w [Number width of the image in units of the draw]
-- @param frame [Number the current frame number]
-- @return [Map/Nil the blurred copy, nil while it is not ready]
local function find_blur(raster, radius, w, frame)
  local target = raster.target
  local blurs = target.blurs
  local oldest

  for k = 1, #blurs do
    local blur = blurs[k]

    if blur.radius == radius then
      blur.last_used = frame

      if blur.ready then
        return blur
      end

      enqueue(blur)

      return
    end

    if !oldest or blur.last_used < oldest.last_used then
      oldest = blur
    end
  end

  local blur = oldest

  if #blurs < max_blurs then
    blur = { raster = raster, target = target, index = #blurs + 1 }
    blurs[blur.index] = blur
  end

  blur.radius = radius
  blur.texels = radius * raster.inner_w * raster.blur_scale / w
  blur.ready = false
  blur.last_used = frame
  enqueue(blur)
end

--- The half texel by which `surface.DrawTexturedRectUV` moves the texture coordinates of a
-- material whose `$basetexture` is a raster, taken as half a texel of the size the material
-- reports. Read once per material, which keeps its raster bound for good; the one place
-- that decides it.
-- @param material [IMaterial]
-- @return [Number horizontally, Number vertically, in texture coordinates]
local function half_texel(material)
  return 0.5 / material:Width(), 0.5 / material:Height()
end

--- Creates a material of the `svg` shader with a raster and a second texture bound for good,
-- with the settings every Shadow material has, the vertex shader of the shapes (which turns the
-- vertex color linear) and no scanlines. Both textures are read through the sRGB conversion and
-- the output is written through it.
-- @param name [String]
-- @param base [ITexture the raster]
-- @param second [ITexture its blurred copy, or the raster itself]
-- @return [IMaterial/Boolean false while Shadow's own build is not mounted or its mounted build
--   lacks the `svg` or the `shape` shader]
local function create_svg_material(name, base, second)
  local pixel_shader, vertex_shader = Shadow.shader_name('svg', 'ps20b'), Shadow.shader_name('shape', 'vs20')

  if !pixel_shader or !vertex_shader then return false end

  local material = CreateMaterial(name, 'screenspace_general', {
    ['$pixshader']       = pixel_shader,
    ['$vertexshader']    = vertex_shader,
    ['$basetexture']     = base:GetName(),
    ['$texture1']        = second:GetName(),
    ['$vertextransform'] = 1,
    ['$vertexcolor']     = 1,
    ['$ignorez']         = 1,
    ['$alpha_blend']     = 1
  })

  material:SetMatrix('$invviewprojmat', zero_matrix)

  return material
end

--- Draws a quad through a material with the texture coordinates of the raster at its corners,
-- corrected for the half texel that `surface.DrawTexturedRectUV` adds.
-- @param x [Number]
-- @param y [Number]
-- @param w [Number]
-- @param h [Number]
-- @param du [Number half a texel of the material horizontally]
-- @param dv [Number vertically]
-- @param u0 [Number texture coordinates of the top left corner]
-- @param v0 [Number]
-- @param u1 [Number texture coordinates of the bottom right corner]
-- @param v1 [Number]
local function draw_quad(x, y, w, h, du, dv, u0, v0, u1, v1)
  local u_scale, v_scale = 1 / (1 - 2 * du), 1 / (1 - 2 * dv)

  surface_draw_textured_rect_uv(x, y, w, h, (u0 - du) * u_scale, (v0 - dv) * v_scale, (u1 - du) * u_scale,
    (v1 - dv) * v_scale)
end

--- Draws a raster with a stock material of its own, without effects and with one bilinear
-- sample per pixel, which shows its 2 to 4 texels per unit with stepped edges. The raster
-- holds premultiplied colors, so the blend adds them as they are; the vertex color, which the
-- material turns linear with the power of 2.2, carries the fading of the color and of the
-- surface alpha multiplier into them.
-- @param raster [Map]
-- @param x [Number]
-- @param y [Number]
-- @param w [Number]
-- @param h [Number]
-- @param color [Color/Nil tint]
local function draw_plain(raster, x, y, w, h, color)
  local target = raster.target
  local material = target.plain

  if !material then
    material = CreateMaterial(target.name..'_plain', 'UnlitGeneric', {
      ['$basetexture'] = target.texture:GetName(),
      ['$vertexcolor'] = 1,
      ['$vertexalpha'] = 1,
      ['$translucent'] = 1
    })
    target.plain = material
    target.plain_du, target.plain_dv = half_texel(material)
  end

  local tint = color or white
  local fade = (tint.a * inverse_255 * surface_get_alpha_multiplier()) ^ inverse_gamma
  local inverse_size = 1 / raster.size

  surface_set_draw_color(tint.r * fade, tint.g * fade, tint.b * fade, tint.a)
  surface_set_material(material)
  render_override_blend(true, BLEND_ONE, BLEND_ONE_MINUS_SRC_ALPHA, BLENDFUNC_ADD)
  draw_quad(x, y, w, h, target.plain_du, target.plain_dv, 0, 0, raster.inner_w * inverse_size,
    raster.inner_h * inverse_size)
  render_override_blend(false)
end

--- Draws a raster through the `svg` shader with its effects, through the material of its
-- target, or of the blurred copy when the glow or the shadow has one ready. The quad covers
-- the image, and with a ready blurred copy also its margin, where the raster reads as
-- transparent; its texture coordinates address the raster, and the shader reaches the blurred
-- copy by a scale and an offset. Without a ready blurred copy the glow and the shadow are left
-- out.
-- @param raster [Map]
-- @param x [Number]
-- @param y [Number]
-- @param w [Number]
-- @param h [Number]
-- @param opts [Map the options of Shadow.svg]
-- @param frame [Number the current frame number]
local function draw_effects(raster, x, y, w, h, opts, frame)
  local color, glow, drop, scanlines = opts.color, opts.glow, opts.shadow, opts.scanlines
  local target = raster.target
  local material, du, dv = target.material, target.du, target.dv
  local blur

  if glow or drop then
    local radius = glow ? (glow.size or defaults.glow_size) : 0
    local drop_blur = drop ? (drop.blur or defaults.shadow_blur) : 0

    if drop_blur > radius then
      radius = drop_blur
    end

    blur = find_blur(raster, radius, w, frame)
  end

  if blur then
    if blur.material == nil then
      blur.material = create_svg_material(target.name..'_blur'..blur.index..'_svg', target.texture, blur.texture)
      blur.du, blur.dv = half_texel(blur.material)
    end

    material, du, dv = blur.material, blur.du, blur.dv
  end

  local size = raster.size
  local inverse_size = 1 / size
  local texels_x, texels_y = raster.inner_w / w, raster.inner_h / h
  local u0, v0 = 0, 0
  local u1, v1 = raster.inner_w * inverse_size, raster.inner_h * inverse_size
  local sr, sg, sb, sa, su, sv = 0, 0, 0, 0, 0, 0
  local gr, gg, gb, ga = 0, 0, 0, 0
  local blur_scale, blur_offset = 0, 0

  if blur then
    local blur_size = target.blur_size
    local reach = raster.blur_origin / raster.blur_scale * inverse_size
    local margin_x, margin_y = reach * size / texels_x, reach * size / texels_y

    blur_scale = size * raster.blur_scale / blur_size
    blur_offset = raster.blur_origin / blur_size
    u0 -= reach
    v0 -= reach
    u1 += reach
    v1 += reach
    x -= margin_x
    y -= margin_y
    w += 2 * margin_x
    h += 2 * margin_y

    if drop then
      local shadow_color = drop.color or defaults.shadow_color
      local units_to_blur = raster.blur_scale / blur_size

      sr, sg, sb = linear_color(shadow_memo, shadow_color)
      sa = shadow_color.a * inverse_255
      su = (drop.x or defaults.shadow_x) * texels_x * units_to_blur
      sv = (drop.y or defaults.shadow_y) * texels_y * units_to_blur
    end

    if glow then
      local glow_color = glow.color or color or white

      gr, gg, gb = linear_color(glow_memo, glow_color)
      ga = glow_color.a * inverse_255 * (glow.intensity or defaults.glow_intensity)
    end
  end

  set_constants(material, sr, sg, sb, sa, gr, gg, gb, ga, su, sv, color ? 1 : 0, size / texels_y,
    texels_x * inverse_size * 0.25, texels_y * inverse_size * 0.25, blur_scale, blur_offset)

  if scanlines or effects_sent[material] then
    set_scanlines(material, scanlines, y - v0 * size / texels_y, 0, 1)
  end

  surface_set_draw_color(color or white)
  surface_set_material(material)
  draw_quad(x, y, w, h, du, dv, u0, v0, u1, v1)
end

--- Finds or creates the shared overflow target of a size, with one blurred copy, which images
-- that find no raster are filled into right before they are drawn.
-- @param size [Number side of the target in texels]
-- @return [Map the target, as a raster's target is]
local function overflow_target(size)
  local target = overflow_targets[size]

  if !target then
    local name = Shadow.session_name('svg', 'overflow_'..size)
    local blur_size = math.max(size * 0.5, min_target)

    target = {
      name = name,
      texture = render_target(name, size, MATERIAL_RT_DEPTH_NONE),
      blur_size = blur_size,
      blurs = {}
    }
    target.blurs[1] = {
      raster = overflow,
      target = target,
      index = 1,
      texture = render_target(name..'_blur1', blur_size, MATERIAL_RT_DEPTH_NONE)
    }
    overflow_targets[size] = target
  end

  return target
end

--- The document as parsed for the overflow path, kept on its entry per target size (at most 8)
-- at the tolerance of a raster as large as the target, which holds for every raster of that
-- size, so that an image on the overflow path is parsed once per target size. The parses are
-- dropped once the document draws from a raster of its own.
-- @param entry [Map]
-- @param size [Number side of the target in texels]
-- @return [Map]
local function overflow_document(entry, size)
  local documents = entry.overflow_documents

  if !documents then
    documents = {}
    entry.overflow_documents = documents
  end

  local document = documents[size]

  if !document then
    document = Shadow.Svg.parse(entry.source, raster_tolerance * entry.view_major / size)
    documents[size] = document
  end

  return document
end

--- Draws an image that has no raster to draw with: fills it into the shared overflow target of
-- its size, and its blurred copy for a glow or a shadow, inside the draw call, and draws it from
-- there with the same quad, shader and constants as a raster. Filling pushes and pops the
-- render targets, turns the clipping of the surface library off and back to what it was, and
-- leaves the stencil test, the scissor rectangle and the blend override off and the stencil
-- settings changed. A fill that raises an error leaves the same state and draws nothing.
-- @param entry [Map the document]
-- @param side [Number the larger side of the image in units]
-- @param x [Number]
-- @param y [Number]
-- @param w [Number]
-- @param h [Number]
-- @param opts [Map the options of Shadow.svg]
-- @param frame [Number the current frame number]
local function draw_overflow(entry, side, x, y, w, h, opts, frame)
  local major = target_major(side)
  local size = target_size(major)
  local target = overflow_target(size)
  local document = overflow_document(entry, size)
  local aspect = entry.aspect
  local raster = overflow

  raster.entry = entry
  raster.size = size
  raster.major = major
  raster.target = target
  raster.inner_w = aspect >= 1 ? major : major * aspect
  raster.inner_h = aspect >= 1 ? major / aspect : major
  raster.blur_scale = target.blur_size * 0.5 / major
  raster.blur_origin = target.blur_size * 0.25
  raster.last_drawn = frame

  local glow, drop = opts.glow, opts.shadow
  local available = Shadow.available
  local clipping = disable_clipping(true)

  local filled = try_rasterize(raster, target.texture, size, 0, major, nil, document)

  if filled and available and (glow or drop) then
    local blur = target.blurs[1]
    local radius = glow ? (glow.size or defaults.glow_size) : 0
    local drop_blur = drop ? (drop.blur or defaults.shadow_blur) : 0

    if drop_blur > radius then
      radius = drop_blur
    end

    blur.radius = radius
    blur.texels = radius * raster.inner_w * raster.blur_scale / w
    blur.last_used = frame
    blur.ready = true
    filled = try_rasterize(raster, blur.texture, target.blur_size, raster.blur_origin, major * raster.blur_scale,
      blur.texels, document)
  end

  disable_clipping(clipping)
  entry.overflowing = true

  if !filled then return end

  if target.material == nil and available then
    target.material = create_svg_material(target.name..'_svg', target.texture, target.texture)

    if target.material then
      target.du, target.dv = half_texel(target.material)
    end
  end

  if available and target.material then
    draw_effects(raster, x, y, w, h, opts, frame)
  else
    draw_plain(raster, x, y, w, h, opts.color)
  end
end

--- Moves a document that keeps its size onto a raster of 4 texels per unit. A raster drawn with
-- fewer texels per unit than a raster made for the size counts the frames for which one size is
-- drawn with it in every frame; after `settle_frames` of them the draw queues a raster of 4
-- texels per unit and draws with it once it is filled. The raster follows one size at a time
-- and takes up another one only when the size it follows was drawn neither in this frame nor in
-- the one before, so sizes that share it settle one after the other, and an image whose size
-- changes from frame to frame keeps its raster. When every raster is taken and drawn, the count
-- starts again instead of taking a raster another image needs.
-- @param entry [Map the document]
-- @param raster [Map the raster the draw found]
-- @param side [Number the larger side of the image in units]
-- @param frame [Number the current frame number]
-- @return [Map the raster to draw with]
local function settle(entry, raster, side, frame)
  local major = target_major(side)

  if raster.major >= major then return raster end

  if raster.settle_side != side then
    if (raster.settle_seen or 0) >= frame - 1 then return raster end

    raster.settle_side = side
    raster.settle_frame = frame
    raster.settle_seen = frame

    return raster
  end

  raster.settle_seen = frame

  if frame - raster.settle_frame < settle_frames then return raster end

  local list = entry.rasters

  for k = 1, #list do
    local candidate = list[k]

    if candidate.major == major then
      if !candidate.ready then return raster end

      candidate.last_drawn = frame
      entry.last = candidate

      return candidate
    end
  end

  if !assign_raster(entry, side, raster) then
    raster.settle_frame = frame
  end

  return raster
end

--- Reads the view box of a document drawn for the first time and stores its entry, with the
-- checksum of its text that names its render targets and materials.
-- @param source [String]
-- @return [Map]
local function add_entry(source)
  local _, _, view_w, view_h = Shadow.Svg.read_view_box(source)
  local entry = {
    source = source,
    crc = util.CRC(source),
    view_major = math.max(view_w, view_h),
    aspect = view_w / view_h,
    rasters = {}
  }

  entries[source] = entry

  return entry
end

--- Draws an SVG document. The document is cached by its source text and rasterized at 4 texels
-- per unit of its drawn size, parsed each time one of its rasters or blurred copies is filled,
-- so passing the same string every frame is cheap. A draw uses a raster of the document that
-- holds 2 to 4 texels per unit, so an image whose size changes is rasterized again only when it
-- leaves that range, and one that keeps a size for 15 frames (a quarter of a second at 60
-- frames per second) gets a raster of 4 texels per unit for it; the first draw that needs a
-- raster only queues it and draws nothing, the image appears from the next frame on. The shader
-- averages the raster over each pixel with four bilinear samples, which gives edges 16 levels
-- of coverage. Sizes are taken as pixels: inside a scaled context (3D2D, a model matrix) the
-- raster holds 4 texels per unit, whatever a unit covers on the screen. Images larger than 512
-- units get fewer texels per unit, down to 2 at 1024 units, and softer edges above that. Every
-- raster has materials of its own with its textures bound once, so documents drawn in turn cost
-- no more than one drawn again and again. Documents and their rasters are kept for the rest of
-- the session: nothing is reclaimed below `Shadow.defaults.svg_rasters` rasters (256); from
-- there a raster not drawn for two frames is reused, with its materials, and with all of them
-- on the screen further images are filled into a shared overflow target every frame they are
-- drawn, slower but identical, until a raster can be had. The engine never releases render
-- targets, so their memory only grows: pass static assets, not text generated per frame. An
-- image drawn through the overflow path leaves the stencil test, the scissor rectangle and the
-- blend override off, whatever they were, and changes the stencil settings (reference value,
-- compare function, operations and masks): a caller that masks with the stencil sets its state
-- again after `Shadow.svg`. Content outside of the view box is not drawn. The image is
-- stretched to the box when `w` and `h` do not match the aspect ratio of the view box. Joins
-- and caps of strokes are always round, fills always follow the even-odd rule, and the glow and
-- the shadow share one blurred copy of the coverage of the image, whose radius is the larger of
-- `glow.size` and `shadow.blur` and blurs no further than about 5 to 10 units (10 for an image
-- whose side is a power of two in units, 5 for one just above, more for images above 512
-- units); the falloff of that copy is a blur of the image's outline rather than the distance
-- falloff of the other shapes. Effects reach no further than half of the image beyond its edge
-- (with the default blur of 8, a 16 unit image is at that limit). The alpha of `color` fades
-- the shadow and the glow with the image, and they show through translucent parts of it. The
-- options `fill`, `border`, `border_color`, `radius`, `tl`, `tr`, `br`, `bl`, `inset_shadow`,
-- `texture`, `blur` and the `spread` of a shadow do not apply to an image and are ignored.
-- While the shaders are unavailable the image is drawn with a stock material and without
-- effects, with one sample per pixel and so with stepped edges: the material multiplies the
-- colors of the document by `color` instead of replacing them.
-- ```
-- local icon = { x = 8, y = 8, w = 24, color = Color(255, 200, 80),
--   glow = { color = Color(255, 160, 40), size = 6, intensity = 1.5 }, scanlines = true }
--
-- function PANEL:Paint(w, h)
--   Shadow.svg(icon_source, icon)
-- end
-- ```
-- @param source [String SVG source text]
-- @param opts [Map with x and y (Number, default 0), w (Number), h (Number, from the aspect
--   ratio when missing; w is then optional), color (Color that replaces every color of the
--   document, nil keeps them) and the options:
--   shadow (Map x = 0, y = 0 offset, blur = 8 radius of the blur of the outline, color =
--     Color(0, 0, 0, 128); spread is ignored),
--   glow (Map size = 8 radius of the blur of the outline, color = `color` or white,
--     intensity = 1 multiplier of its alpha),
--   scanlines (true, or Map spacing = 3, intensity = 0.35, speed = 20, color = black; over the
--     image, not over the glow or the shadow); see the reference in README.md]
function Shadow.svg(source, opts)
  local entry = entries[source] or add_entry(source)
  local w, h = opts.w, opts.h

  if !w then
    if !h then return end

    w = h * entry.aspect
  elseif !h then
    h = w / entry.aspect
  end

  if !(w > 0 and h > 0) then return end

  local side = w > h ? w : h
  local raster = entry.last

  if !raster or !fits(raster, side) then
    local list = entry.rasters

    raster = nil

    for k = 1, #list do
      if fits(list[k], side) then
        raster = list[k]

        break
      end
    end

    if !raster then
      local frame = FrameNumber()

      if !entry.wait_frame or frame - entry.wait_frame >= retry_frames then
        if assign_raster(entry, side) then
          entry.wait_frame = nil

          if !entry.overflowing then return end
        else
          entry.wait_frame = frame
        end
      end

      draw_overflow(entry, side, opts.x or 0, opts.y or 0, w, h, opts, frame)

      return
    end

    entry.last = raster
  end

  local frame = FrameNumber()

  raster.last_drawn = frame

  if !raster.ready then
    if entry.overflowing then
      draw_overflow(entry, side, opts.x or 0, opts.y or 0, w, h, opts, frame)
    end

    return
  end

  if entry.overflowing then
    entry.overflowing = nil
    entry.overflow_documents = nil
  end

  raster = settle(entry, raster, side, frame)

  if !raster.ready then return end

  local target = raster.target
  local x, y = opts.x or 0, opts.y or 0

  if target.material == nil and (Shadow.available or Shadow.mount()) then
    target.material = create_svg_material(target.name..'_svg', target.texture, target.texture)

    if target.material then
      target.du, target.dv = half_texel(target.material)
    end
  end

  if Shadow.available and target.material then
    draw_effects(raster, x, y, w, h, opts, frame)
  else
    draw_plain(raster, x, y, w, h, opts.color)
  end
end

--- Draws an SVG file with `Shadow.svg`. The file is read once; a file that cannot be read is
-- remembered as missing and draws nothing. Files with the same contents share one entry,
-- since the entry is found by the text.
-- @param path [String path in the GAME file system]
-- @param opts [Map with x, y, w, h, color and the options shadow (Map x = 0, y = 0, blur = 8,
--   color = Color(0, 0, 0, 128)), glow (Map size = 8, color = `color` or white, intensity = 1)
--   and scanlines (true, or Map spacing = 3, intensity = 0.35, speed = 20, color = black), as for
--   `Shadow.svg`]
function Shadow.svg_from_file(path, opts)
  local source = files[path]

  if source == nil then
    source = file.Read(path, 'GAME') or false
    files[path] = source
  end

  if source then
    Shadow.svg(source, opts)
  end
end

hook.Add('PreRender', 'ShadowSvg', function()
  if queue[1] then
    run_jobs()
  end
end)

hook.Add('OnScreenSizeChanged', 'ShadowSvg', function()
  for _, raster in ipairs(rasters) do
    if raster.entry then
      raster.ready = false
      enqueue(raster)

      for _, blur in ipairs(raster.target.blurs) do
        blur.ready = false

        if blur.radius then
          enqueue(blur)
        end
      end
    end
  end
end)
