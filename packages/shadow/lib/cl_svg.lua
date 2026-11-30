--- SVG images for the interface. A document is filled into a render target once per size
-- bucket, parsed (`cl_svg_parser.lua`) each time one of its rasters or blurred copies is
-- filled, and then drawn every frame as one textured quad through the `svg` shader, which adds
-- the drop shadow, the glow and the scanlines. Every raster has its own materials with its
-- textures bound once, one plain and one per blurred copy, so a draw only picks a material.
--
-- The size bucket of a draw is the smallest of 64, 128, 256, 512 and 1024 texels whose middle
-- half covers twice the larger side of the image: the image is supersampled two times and
-- shown with bilinear filtering, and the transparent margin around it leaves room for the
-- glow and the shadow. A document drawn at a larger size later gets a raster of the larger
-- bucket, so an icon drawn both small and large has one raster for each.
--
-- Filling uses the stencil buffer instead of triangulation: the triangle fan of every polygon
-- of a shape inverts the stencil, which leaves the inside marked by the even-odd rule, and a
-- quad over the bounds of the shape then fills where the stencil is set and clears it. A
-- stroke marks a quad per segment and a disc at every point, so joins and caps are always
-- round. The glow and the shadow read a blurred copy of the coverage of the raster, filled the
-- same way in white and blurred with `render.BlurRenderTarget`, made once per raster and blur
-- radius.
--
-- Colors follow stock draws: the fills of a raster go through a stock material, which turns
-- their colors linear with the power of 2.2, blends them premultiplied in linear space and
-- writes them through the sRGB conversion. The materials read rasters back through the sRGB
-- conversion, so they get premultiplied linear colors, filtered in linear space, and the
-- shader writes linear colors through the sRGB conversion of the frame buffer, as stock draws
-- do: a shape of a color shows as a rectangle of that color drawn with `surface.DrawRect`.
--
-- Rasterizing does not depend on where `Shadow.svg` is called from: an image that is not
-- rasterized yet is queued and drawn from the next frame on, and the queue is worked off in
-- `PreRender`, which runs every frame before anything is drawn, also while the HUD is hidden,
-- a few entries per frame. While the shaders are unavailable, the raster is drawn with a
-- stock material with a premultiplied blend, without effects; there `color` multiplies the
-- colors of the document instead of replacing them.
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
const huge = math.huge
const bucket_sizes = { 64, 128, 256, 512, 1024 }
const max_rasters = 64
const max_blurs = 4
const jobs_per_frame = 2
const raster_tolerance = 0.25
const blur_passes = 2
const max_batch_vertices = 3072

--- Texture flags of the render targets: clamp S (4) and clamp T (8). The game defines no
-- globals for texture flags.
const target_flags = 4 | 8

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

Shadow.Svg.entries = entries
Shadow.Svg.rasters = rasters
Shadow.Svg.queue = queue
Shadow.Svg.files = files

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
local red, green, blue, alpha = 255, 255, 255, 255
local scale, offset_x, offset_y = 1, 0, 0
local disc_x, disc_y = {}, {}

--- Finds or creates a render target of the package: square, RGBA8888, clamped.
-- @param name [String]
-- @param size [Number width and height in texels]
-- @return [ITexture]
local function render_target(name, size)
  return GetRenderTargetEx(name, size, size, RT_SIZE_LITERAL, MATERIAL_RT_DEPTH_SEPARATE, target_flags, 0,
    IMAGE_FORMAT_RGBA8888)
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
  local segments = math.Clamp(math.ceil(2 * math.pi / step), 8, 64)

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

--- Fills a document into a render target, the image in the middle half of it. With a blur
-- radius, the target receives the coverage of the image in its color channels, white on
-- black, blurred by that radius.
-- @param raster [Map the raster to fill]
-- @param texture [ITexture the render target]
-- @param blur_texels=nil [Number blur radius in texels]
local function rasterize(raster, texture, blur_texels)
  local bucket = raster.bucket
  local mask = blur_texels != nil
  local view_scale = raster.inner_w / raster.entry.view_w
  local document = Shadow.Svg.parse(raster.entry.source, raster_tolerance / view_scale)

  scale = view_scale
  offset_x = (bucket - raster.inner_w) * 0.5 - document.view_x * view_scale
  offset_y = (bucket - raster.inner_h) * 0.5 - document.view_y * view_scale

  render.PushRenderTarget(texture)
  render.Clear(0, 0, 0, 0, true, true)
  cam.Start2D()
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

  if mask then
    render.BlurRenderTarget(texture, blur_texels, blur_texels, blur_passes)
  end

  render.PopRenderTarget()
end

--- Names a render target or material after the document that first fills it, its bucket, the
-- raster slot and the session token of the shaders.
-- @param raster [Map]
-- @param suffix [String]
-- @return [String]
local function target_name(raster, suffix)
  return 'shadow_svg_'..(Shadow.token or '0')..'_'..raster.entry.crc..'_'..raster.bucket..'_'..raster.index..suffix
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
        job.texture = job.texture or render_target(job.target.name..'_blur'..job.index, raster.bucket)
        rasterize(raster, job.texture, job.texels)
        job.ready = true
      end
    elseif job.entry and !job.ready then
      local target = job.target

      if !target.texture then
        target.name = target_name(job, '')
        target.texture = render_target(target.name, job.bucket)
      end

      rasterize(job, target.texture)
      job.ready = true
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

--- Picks the bucket of an image.
-- @param side [Number the larger side of the image]
-- @return [Number]
local function bucket_for(side)
  local needed = side * 4

  for k = 1, #bucket_sizes - 1 do
    if bucket_sizes[k] >= needed then
      return bucket_sizes[k]
    end
  end

  return bucket_sizes[#bucket_sizes]
end

--- Gives a document a raster of a bucket: one more while there are fewer than the maximum,
-- else the one drawn least recently, taken from its document, preferring one of the same
-- bucket. A raster slot keeps a target per bucket it has held: its render target, the
-- materials bound to it and its blurred copies, which the next document of that bucket in
-- the slot fills again and draws through without binding anything.
-- @param entry [Map the document]
-- @param bucket [Number]
local function assign_raster(entry, bucket)
  local raster

  if #rasters < max_rasters then
    raster = { index = #rasters + 1, targets = {} }
    rasters[raster.index] = raster
  else
    local oldest, oldest_same

    for k = 1, #rasters do
      local candidate = rasters[k]

      if !oldest or candidate.last_drawn < oldest.last_drawn then
        oldest = candidate
      end

      if candidate.bucket == bucket and (!oldest_same or candidate.last_drawn < oldest_same.last_drawn) then
        oldest_same = candidate
      end
    end

    raster = oldest_same or oldest
    raster.entry.rasters[raster.bucket] = nil
  end

  local target = raster.targets[bucket]

  if !target then
    target = { blurs = {} }
    raster.targets[bucket] = target
  end

  local half = bucket * 0.5
  local aspect = entry.aspect

  raster.entry = entry
  raster.bucket = bucket
  raster.target = target
  raster.inner_w = aspect >= 1 ? half : half * aspect
  raster.inner_h = aspect >= 1 ? half / aspect : half
  raster.ready = false
  raster.last_drawn = FrameNumber()

  for _, blur in ipairs(target.blurs) do
    blur.radius = nil
    blur.ready = false
    blur.last_used = 0
  end

  entry.rasters[bucket] = raster
  enqueue(raster)
end

--- Finds the blurred copy of a raster for a blur radius and queues it when it is missing or
-- not ready. A target keeps a few of them; beyond that, the one used least recently is redone.
-- @param raster [Map]
-- @param radius [Number blur radius in units of the draw]
-- @param w [Number width of the image in units of the draw]
-- @param frame [Number the current frame number]
-- @return [Map/Nil the blurred copy, nil while it is not ready]
local function find_blur(raster, radius, w, frame)
  local blurs = raster.target.blurs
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
    blur = { raster = raster, target = raster.target, index = #blurs + 1 }
    blurs[blur.index] = blur
  end

  blur.radius = radius
  blur.texels = radius * raster.inner_w / w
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
-- @return [IMaterial/Boolean false when the build has no `svg` shader]
local function create_svg_material(name, base, second)
  if !Shadow.build.shaders.svg_ps20b then return false end

  local material = CreateMaterial(name, 'screenspace_general', {
    ['$pixshader']       = 'shadow_svg_'..Shadow.token..'_ps20b',
    ['$vertexshader']    = 'shadow_shape_'..Shadow.token..'_vs20',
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

--- Draws a part of a raster through a material, with the texture coordinates corrected for
-- the half texel that `surface.DrawTexturedRectUV` adds.
-- @param x [Number]
-- @param y [Number]
-- @param w [Number]
-- @param h [Number]
-- @param du [Number half a texel of the material horizontally]
-- @param dv [Number vertically]
-- @param u_margin [Number part of the raster left out on the left and on the right]
-- @param v_margin [Number part left out on the top and at the bottom]
local function draw_quad(x, y, w, h, du, dv, u_margin, v_margin)
  local u_scale, v_scale = 1 / (1 - 2 * du), 1 / (1 - 2 * dv)

  surface_draw_textured_rect_uv(x, y, w, h, (u_margin - du) * u_scale, (v_margin - dv) * v_scale,
    (1 - u_margin - du) * u_scale, (1 - v_margin - dv) * v_scale)
end

--- Draws a raster with a stock material of its own, without effects. The raster holds
-- premultiplied colors, so the blend adds them as they are; the vertex color, which the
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
  local bucket = raster.bucket

  surface_set_draw_color(tint.r * fade, tint.g * fade, tint.b * fade, tint.a)
  surface_set_material(material)
  render_override_blend(true, BLEND_ONE, BLEND_ONE_MINUS_SRC_ALPHA, BLENDFUNC_ADD)
  draw_quad(x, y, w, h, target.plain_du, target.plain_dv, (1 - raster.inner_w / bucket) * 0.5,
    (1 - raster.inner_h / bucket) * 0.5)
  render_override_blend(false)
end

--- Draws a raster through the `svg` shader with its effects, through the material of its
-- target, or of the blurred copy when the glow or the shadow has one ready. Without a ready
-- blurred copy the quad covers the image only and the glow and the shadow are left out.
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

  local bucket = raster.bucket
  local full_w, full_h = w * bucket / raster.inner_w, h * bucket / raster.inner_h
  local sr, sg, sb, sa, su, sv = 0, 0, 0, 0, 0, 0
  local gr, gg, gb, ga = 0, 0, 0, 0

  if blur and drop then
    local shadow_color = drop.color or defaults.shadow_color

    sr, sg, sb = linear_color(shadow_memo, shadow_color)
    sa = shadow_color.a * inverse_255
    su, sv = (drop.x or defaults.shadow_x) / full_w, (drop.y or defaults.shadow_y) / full_h
  end

  if blur and glow then
    local glow_color = glow.color or color or white

    gr, gg, gb = linear_color(glow_memo, glow_color)
    ga = glow_color.a * inverse_255 * (glow.intensity or defaults.glow_intensity)
  end

  set_constants(material, sr, sg, sb, sa, gr, gg, gb, ga, su, sv, color ? 1 : 0, full_h)

  if scanlines or effects_sent[material] then
    set_scanlines(material, scanlines, y - (full_h - h) * 0.5, 0, 1)
  end

  surface_set_draw_color(color or white)
  surface_set_material(material)

  if blur then
    draw_quad(x - (full_w - w) * 0.5, y - (full_h - h) * 0.5, full_w, full_h, du, dv, 0, 0)
  else
    draw_quad(x, y, w, h, du, dv, (1 - raster.inner_w / bucket) * 0.5, (1 - raster.inner_h / bucket) * 0.5)
  end
end

--- Reads the view box of a document drawn for the first time and stores its entry, with the
-- checksum of its text that names its render targets and materials.
-- @param source [String]
-- @return [Map]
local function add_entry(source)
  local _, _, view_w, view_h = Shadow.Svg.read_view_box(source)
  local entry = { source = source, crc = util.CRC(source), view_w = view_w, aspect = view_w / view_h, rasters = {} }

  entries[source] = entry

  return entry
end

--- Draws an SVG document. The document is cached by its source text and rasterized once per
-- size bucket, parsed each time one of its rasters or blurred copies is filled, so passing the
-- same string every frame is cheap; the first draw at a size only queues the rasterization and
-- draws nothing, the image appears from the next frame on. Every raster has materials of its
-- own with its textures bound once, so documents drawn in turn cost no more than one drawn
-- again and again. Documents and their rasters are kept for the rest of the session (at most
-- 64 rasters exist; beyond that, the one drawn least recently is reused, with its materials):
-- pass static assets, not text generated per frame. The image is stretched to the box when
-- `w` and `h` do not match the aspect ratio of the view box. Joins and caps of strokes are
-- always round, fills always follow the even-odd rule, and the glow and the shadow share one
-- blurred copy of the coverage of the image, whose radius is the larger of `glow.size` and
-- `shadow.blur`; the falloff of that copy is a blur of the image's outline rather than the
-- distance falloff of the other shapes. Effects reach no further than half of the image beyond
-- its edge (with the default blur of 8, a 16 unit image is at that limit). The alpha of `color`
-- fades the shadow and the glow with the image, and they show through translucent parts of it.
-- The options `fill`, `border`, `border_color`, `radius`, `tl`, `tr`, `br`, `bl`,
-- `inset_shadow`, `texture`, `blur` and the `spread` of a shadow do not apply to an image and
-- are ignored.
-- While the shaders are unavailable the image is drawn with a stock material and without
-- effects: the material multiplies the colors of the document by `color` instead of replacing
-- them, and translucent parts and edges come out darker.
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

  if w <= 0 or h <= 0 then return end

  local side = w > h ? w : h
  local bucket = bucket_for(side)
  local raster = entry.rasters[bucket]

  if !raster then
    assign_raster(entry, bucket)

    return
  end

  local frame = FrameNumber()

  raster.last_drawn = frame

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
