--- The blur of Shadow: a blurred copy of the screen at a quarter of its size, shown inside the
-- shape of a box. The shared blur is one copy of the world and of whatever was drawn before the
-- HUD, refreshed in `RenderScreenspaceEffects` only after a box asked for it, at most
-- `Shadow.set_blur_fps` times per second, with the strongest size asked for since the last
-- refresh. A run of the handler that finds a request serves it and records its frame; a run
-- that finds none marks the copy stale when no request was served in its frame or the one
-- before, so a box that comes back after a pause never shows an old copy. A stale copy is
-- refreshed on the next run that finds a request, whatever the rate. The live blur captures the
-- frame buffer as it is when its box is drawn, interface included, into a render target of its
-- own, as often as the `fps` of its option table allows. The blur material reads the copy
-- through the sRGB conversion and writes through it, so an opaque blur shows the copy unchanged
-- and a faded one blends like a stock translucent draw.
-- @module [Shadow]

const RealTime = RealTime
const FrameNumber = FrameNumber
const ScrW = ScrW
const ScrH = ScrH
const istable = istable
const math_max = math.max
const math_ceil = math.ceil
const surface_set_draw_color = surface.SetDrawColor
const surface_set_material = surface.SetMaterial
const surface_draw_textured_rect_uv = surface.DrawTexturedRectUV
const set_constants = Shadow.set_constants
const max_live_targets = 16
const blur_passes = 2

local blur_material, blur_u0, blur_v0, blur_u1, blur_v1
local bound_texture
local shared_target
local shared_ready = false
local requested_size = 0
local last_refresh = -math.huge
local served_frame = -math.huge
local live_targets = {}
local next_live_target = 1

--- The generation of the live render targets: a live blur option table whose
-- `shadow_generation` differs takes a target from the pool again. Kept on `Shadow` and advanced
-- whenever this file loads or the resolution changes, since the pool starts empty then.
local generation = (Shadow.blur_generation or 0) + 1

Shadow.blur_generation = generation
Shadow.blur_fps = Shadow.blur_fps or 24

--- Sets how often the shared blur is refreshed at most.
-- @param fps=24 [Number refreshes per second, 0 for every frame]
function Shadow.set_blur_fps(fps)
  Shadow.blur_fps = math_max(fps or 24, 0)
end

--- Finds or creates a render target at a quarter of the screen size.
-- @param name [String name of the target without the size]
-- @return [ITexture]
local function quarter_target(name)
  local w, h = math_ceil(ScrW() * 0.25), math_ceil(ScrH() * 0.25)

  return GetRenderTarget(name..'_'..w..'x'..h, w, h)
end

--- Copies the frame buffer as it is now, draws it into a target and blurs it there.
-- @param target [ITexture a target made by `quarter_target`]
-- @param size [Number blur size in texels of the target]
local function refresh(target, size)
  render.UpdateScreenEffectTexture()
  render.PushRenderTarget(target)
    render.DrawTextureToScreen(render.GetScreenEffectTexture())
    render.BlurRenderTarget(target, size, size, blur_passes)
  render.PopRenderTarget()
end

--- Refreshes a target while a panel or the HUD is being painted, leaving the clipping of the
-- surface library as it was.
-- @param target [ITexture]
-- @param size [Number blur size in texels of the target]
local function refresh_live(target, size)
  local clipping = DisableClipping(true)

  refresh(target, size)
  DisableClipping(clipping)
end

local function load_blur_material()
  shared_target = shared_target or quarter_target('shadow_blur')
  bound_texture = nil
  blur_material, blur_u0, blur_v0, blur_u1, blur_v1 = Shadow.create_material('blur', {
    ['$vertexshader'] = 'blur',
    ['$texture1']     = shared_target:GetName()
  })

  return blur_material
end

--- Asks for the shared blur in the next refresh.
-- @param size [Number blur size]
-- @return [ITexture the shared target, nil while its copy is stale]
local function request_shared(size)
  requested_size = math_max(requested_size, size)

  if shared_ready then
    return shared_target
  end
end

--- Finds the target of a live blur option table, taking one from the pool when the table has
-- none, and refreshes it when it is due.
-- @param options [Map the blur option table]
-- @param size [Number blur size]
-- @return [ITexture]
local function refresh_live_target(options, size)
  local target = options.shadow_target

  if !target or options.shadow_generation != generation then
    target = live_targets[next_live_target]

    if !target then
      target = quarter_target('shadow_live_'..next_live_target)
      live_targets[next_live_target] = target
    end

    next_live_target = next_live_target % max_live_targets + 1
    options.shadow_target = target
    options.shadow_generation = generation
    options.shadow_next_refresh = 0
  end

  local now = RealTime()

  if now >= options.shadow_next_refresh then
    local fps = options.fps

    refresh_live(target, size)
    options.shadow_next_refresh = (fps and fps > 0) ? now + 1 / fps : 0
  end

  return target
end

--- Draws the blur behind a rounded box, inside its shape. A number or a table without `live`
-- shows the shared blur, which appears from the frame after the first request on. A table with
-- `live = true` captures what is behind the box now; Shadow keeps its render target and the
-- time of its next refresh in the `shadow_target`, `shadow_generation` and
-- `shadow_next_refresh` fields of the table, so the table has to live as long as the box (a
-- file-level table or a field of the panel). Live render targets come from a pool of 16 that
-- is reused in turn once it is exhausted. `alpha` is the opacity of the blur: the alpha of the
-- color of a box with `fill = false` and a color, 255 for every other box.
-- @warning [Internal]
-- @param x [Number]
-- @param y [Number]
-- @param w [Number width]
-- @param h [Number height]
-- @param tl [Number radius of the top left corner]
-- @param tr [Number radius of the top right corner]
-- @param br [Number radius of the bottom right corner]
-- @param bl [Number radius of the bottom left corner]
-- @param blur [Number/Map blur size in texels of the quarter-size copy, about four pixels each,
--   or a Map with size = 8, live = false and fps = nil (refresh on every draw)]
-- @param alpha [Number opacity of the blur, 0 to 255]
function Shadow.draw_blur(x, y, w, h, tl, tr, br, bl, blur, alpha)
  if !blur_material and !load_blur_material() then return end

  local target

  if !istable(blur) then
    target = request_shared(blur)
  elseif blur.live then
    target = refresh_live_target(blur, blur.size or 8)
  else
    target = request_shared(blur.size or 8)
  end

  if !target then return end

  if target != bound_texture then
    blur_material:SetTexture('$texture1', target)
    bound_texture = target
  end

  set_constants(blur_material, w * 0.5, h * 0.5, 0, 0, tl, tr, br, bl)
  surface_set_draw_color(255, 255, 255, alpha)
  surface_set_material(blur_material)
  surface_draw_textured_rect_uv(x - 1, y - 1, w + 2, h + 2, blur_u0, blur_v0, blur_u1, blur_v1)
end

--- Serves the requests boxes made since the previous run: records the frame and refreshes the
-- shared blur when the copy is stale, the rate is 0 or the refresh interval has passed. A run
-- with no request marks the copy stale when no request was served in its frame or the one
-- before, so that a box drawn after a pause never shows an old copy, while a frame with several
-- runs (views rendered with post-processing) keeps the copy whichever run the boxes precede.
hook.Add('RenderScreenspaceEffects', 'ShadowBlur', function()
  local frame = FrameNumber()

  if requested_size <= 0 then
    if frame - served_frame > 1 then
      shared_ready = false
    end

    return
  end

  served_frame = frame

  local fps = Shadow.blur_fps
  local now = RealTime()

  if !shared_ready or fps == 0 or now - last_refresh >= 1 / fps then
    refresh(shared_target, requested_size)
    last_refresh = now
    shared_ready = true
  end

  requested_size = 0
end)

--- Moves the blur to render targets of the size of the changed resolution.
hook.Add('OnScreenSizeChanged', 'ShadowBlur', function()
  generation += 1
  Shadow.blur_generation = generation
  live_targets = {}
  next_live_target = 1
  shared_ready = false

  if shared_target then
    shared_target = quarter_target('shadow_blur')
  end
end)
