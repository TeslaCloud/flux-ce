--- The color grade: the colors and the tone of the picture, as the look and the layers set them,
-- with the camera effects that the 'grain', 'chromatic_aberration', 'sharpen', 'bloom' and
-- 'vignette' effects allow and the edge tint, drawn in one full-screen pass at order 300 with the
-- 'specter/grade' shader of `shaders/grade_ps20b.hlsl`. The grade has no gate of its own; it reads
-- the bloom's 'glow' target. It draws with one of three variants of the shader: the edge variant,
-- 'specter/grade_edge', while the 'edge_tint' is above 0 or the 'chromatic_aberration' is set
-- with a 'chromatic_aberration_radius' above 0 (the low health picture); otherwise the full
-- variant, 'specter/grade', while a camera effect is set; otherwise the lean variant,
-- 'specter/grade_lean', which reads the screen once. The edge variant adds its work to the full
-- one only while it draws; the full and lean variants carry none of it, so a look that leaves the
-- edge tint and the start radius of the aberration at neutral never pays for it. The variant is
-- chosen and the constants are computed when the final values are computed, which happens on a
-- frame only while something changes or fades.
--
-- The shader works in two spaces: linear light, which the screen copy is read in and written
-- back in, and a perceptual space, the square root of linear light (a gamma of 2, close to the
-- 8-bit encoding of the picture above its darkest tones). Its order of operations, and why:
--
-- 1. Sample: green at the pixel, red and blue at positions scaled toward and away from the
--    center (chromatic aberration), and the four neighbors, whose difference from the pixel in
--    perceptual luminance is the sharpening detail; the neighbors are one pixel of a 1080p
--    picture away (two texels at 2160p, never less than one). Both happen where a lens and a
--    sensor put them, before anything is graded.
-- 2. Add the bloom (linear): it is light, so it is added before exposure scales and the shoulder
--    rolls it off.
-- 3. Multiply by the gain (linear): exposure and 'multiply_color'.
-- 4. Tint the shadows and the highlights (linear), weighted by the perceptual luminance.
-- 5. Darken toward the corners with the vignette (linear): the light the lens loses.
-- 6. Roll the highlights off with the shoulder (linear): what exposure and bloom push past white
--    compresses instead of clipping.
-- 7. In perceptual space: add the sharpening detail, then the black point and contrast, the
--    midtones, the saturation, and the added color and brightness, which therefore keep their
--    size whatever the contrast and saturation are.
-- 8. Add the grain (perceptual), last, so that nothing scales it and it lies on the final tones.
--
-- The edge variant changes three steps (the header of the shader has the formulas). In step 1 the
-- split of red and blue is 0 inside the start radius, measured on an ellipse of the shape of the
-- screen, and grows to the full split at the corners. The fringes, what the red and blue samples
-- change in perceptual levels, are shared between the graded picture and an addition after the
-- edge tint by a weight that is six times the edge tint, at most 1. At an edge tint of 0 the red
-- and blue samples are graded as in the full variant, so the edge variant draws the picture of
-- the full one and the switch between them shows no step; from an edge tint of 1/6 the pixel
-- itself is graded and the fringes are added after the edge tint, so that a drained or tinted
-- picture keeps them in color. Between an edge tint of 0 and 1/6 (the low health picture from its
-- threshold down to about a third of the health, at its defaults) the share of the fringes that
-- keeps its color follows the edge tint, so their color strength moves a little with each swell;
-- below that health they hold still. In step 5 the vignette is the same, from
-- other numbers. At the end of step 7 the edges are mixed toward the edge tint color, which keeps
-- the light and dark of the picture under it (a third of the color in black, all of it in white),
-- by an amount that is 0 inside an ellipse half the way to the middle of every side and grows to
-- 1 - 2 ^ (-2 * strength) from the middle of every side outward: 0.75 at a strength of 1, 0.98 at
-- 3. It comes after the saturation, so that it keeps its color in a gray picture.
--
-- The parameters, with their combine mode, neutral value and range (see the module overview for
-- what each looks like):
--
-- * 'exposure' ('add', 0, -4 to 4): stops; the linear picture is multiplied by 2 to its power.
-- * 'multiply_color' ('add', black): each channel of the linear picture is multiplied by 1 plus
--   the channel over 255, so black leaves it alone and white doubles it.
-- * 'shadow_tint' and 'highlight_tint' ('multiply', white): a color the shadows or the highlights
--   are filtered through, scaled to keep their luminance, so that only the hue changes; the
--   shadows are weighted by the square of one minus the perceptual luminance, the highlights by
--   its square.
-- * 'shoulder' ('max', 0, 0 to 1) and 'shoulder_start' ('mix', 0.6, 0.3 to 0.95, passive): the
--   tone curve. Below the start, given in the brightness of the 8-bit picture, the picture is
--   left alone; above it, linear light x loses s * d * d / ((1 - start) * (2 - start) + d), with d
--   how far x is above the start (in linear light) and s the strength. At strength 1 the slope is
--   continuous at the start and light twice as bright as white comes out white, so exposure up to
--   one stop never clips; white itself comes out at 224/255 at the default start (236 at 0.8). At
--   0 it is the identity; it is monotonic at every strength.
-- * 'black_point' ('add', 0, -0.25 to 0.25): perceptual level y becomes (y - b) / (1 - b), white
--   staying white. Above 0, levels at or below b turn black and the rest is stretched back to
--   white; below 0, black lifts to -b / (1 - b) (0.091 at -0.1, 0.2 at -0.25) and every level
--   moves toward white in proportion, so the picture flattens from the bottom.
-- * 'contrast' ('multiply', 1, 0 to 4): perceptual levels are spread from the middle, 0.5.
-- * 'midtones' ('add', 0, -1 to 1): perceptual level y becomes y + m * y * (1 - y): above 0 the
--   midtones brighten, below 0 they darken; black and white stay.
-- * 'saturation' ('multiply', 1, 0 to 4): 0 is gray, of the same perceptual luminance.
-- * 'add_color' ('add', black) and 'brightness' ('add', 0, -1 to 1): added to every perceptual
--   level, the color over 255 per channel, the brightness to all three.
-- * 'edge_tint' ('max', 0, 0 to 3) and 'edge_tint_color' ('mix', Color(150, 0, 0), passive): how
--   far the edges are mixed toward the color, and the color; 0.3 is a clear tint at the edges, 1
--   three quarters of the way, above it the full color reaches further in. The middle third of the
--   screen is never touched.
--
-- The constants, register by register: c11 the gain (xyz) and the saturation; c12 the shadow tint
-- minus 1 and the contrast scale; c13 the highlight tint minus 1 and the contrast offset (the
-- black point is folded into both); c14 the added color and the midtones; c15 the shoulder
-- strength, the shoulder start in linear light, the chromatic aberration scale and the bloom
-- strength; c16 the grain amplitude, phase and cells per unit of u and v; c17 the sharpening
-- strength, how far the neighbors are in u and v and 0, which the shader reads as the offset of 0
-- along the other axis; c18 the vignette strength, offset and scale. The lean variant reads c11
-- to c14 and the first two numbers of c15. c17 and c18 are the registers least known to arrive,
-- so they hold the two least important features, sharpening and the vignette, in numbers that
-- leave them out when they are 0. The edge variant takes the numbers of c11 to c16.z the same
-- way, but for the chromatic aberration scale in c15.z, which it gets over 1 - s / sqrt(2) (s the
-- start radius), and fits the rest into 32 numbers by taking the screen from the grain cells: c16.w
-- what the start radius takes from the aberration (the scale times s / 2), the cells per unit of v
-- being 1080; c17 the sharpening strength, how far the neighbors are in grain cells, the vignette
-- strength and its spread per squared grain cell (the offset following from it); c18 the edge tint
-- color in perceptual levels over 1.5 and six times its strength.
--
-- The grain is procedural: a hash of the cell coordinates and a phase (see the header of the
-- shader for how it is built), three values per cell whose mean is the grain of the luminance and
-- whose spread is the chroma, zero in mean, of one pixel of a 1080p picture at every resolution
-- (two pixels per side at 2160p), stronger in the shadows (a third of it at white), fading out
-- within an eighth of black and of white so that clipping never moves its mean. The phase changes
-- 24 times a second, the rate of film, so a new pattern is sent 24 times a second whatever the
-- frame rate.
--
-- Without the shaders (no shaders below DirectX 9, or before they are mounted) the grade falls
-- back to the engine's `DrawColorModify`, which copies the screen itself, with the nearest
-- parameters it has, and leaves the rest out. The mapping takes the engine's contrast to multiply
-- the 8-bit level about 0 and its brightness to be added after it, which only a client can
-- confirm; it reproduces the exposure gain on the 8-bit level (2 to the power of exposure over
-- 2.2) and then the black point and the contrast about mid gray of the shader:
--
-- * 'saturation' goes to `$pp_colour_colour`.
-- * `contrast * 2 ^ (exposure / 2.2) / (1 - black_point)` goes to `$pp_colour_contrast`.
-- * `brightness + 0.5 * (1 - contrast) - contrast * black_point / (1 - black_point)` goes to
--   `$pp_colour_brightness`.
-- * 'add_color' and 'multiply_color' go to the `$pp_colour_add*` and `$pp_colour_mul*` channels,
--   over 255.
-- * The tints, the midtones, the shoulder, the camera effects (grain, chromatic aberration,
--   sharpening, bloom, vignette) and the edge tint are not drawn.
--
-- Costs (instruction counts as `scripts/build.py` of Shadow prints them):
--
-- * A look of colors and tone: one full-screen pass of the lean variant, 48 instructions, one
--   texture read, one frame buffer copy. With nothing changing a frame costs the copy and the
--   draw (three engine calls); the constants are sent only when they change.
-- * The handheld look: the full variant, 130 instructions, eight texture reads (the pixel, red,
--   blue, four neighbors and the bloom), and the bloom: the bright pass into a target a quarter
--   of the screen per side (90 instructions, four reads) and the blur of that target (2 passes of
--   the engine's blur asked for at 1080p; see `effects/cl_bloom.lua`). The bright pass leaves the
--   screen copy as it is, so the frame costs one copy, one full-screen draw (the grade), one
--   quarter-size draw (the bright pass) and the blur. With grain, one call to `RealTime` per frame
--   and a new grain phase sent 24 times a second, two engine calls each time: cheaper than a
--   texture of noise, and the same grain at any frame rate.
-- * The underwater picture on top: one more full-screen pass before them (111 instructions,
--   nine reads) and one more copy, and its phase sent on every frame (two engine calls).
-- * The low health picture: the edge variant in place of the others, 182 instructions, the same
--   eight reads; the same copy and draw. Its constants are computed again on every frame of a fade
--   of its layers, with the other final values (see `lib/cl_low_health.lua`).

const RealTime = RealTime
const ScrW = ScrW
const ScrH = ScrH
const math_floor = math.floor
const math_sqrt = math.sqrt
const math_max = math.max
const linear_color = Shadow.linear_color
const set_constants = Shadow.set_constants
const set_effect_constants = Shadow.set_effect_constants
const inverse_255 = 1 / 255
const inverse_gamma = 1 / 2.2
const full_shader = 'specter/grade'
const lean_shader = 'specter/grade_lean'
const edge_shader = 'specter/grade_edge'
const reference_height = 1080
const grain_amplitude = 0.25
const grain_rate = 24
const grain_step = 61.8034
const grain_cycle = 512
const sqrt_half = math_sqrt(0.5)
const inverse_tint_scale = 1 / 1.5

const color_modify = {
  ['$pp_colour_addr'] = 0,
  ['$pp_colour_addg'] = 0,
  ['$pp_colour_addb'] = 0,
  ['$pp_colour_brightness'] = 0,
  ['$pp_colour_contrast'] = 1,
  ['$pp_colour_colour'] = 1,
  ['$pp_colour_mulr'] = 0,
  ['$pp_colour_mulg'] = 0,
  ['$pp_colour_mulb'] = 0
}

local packed = {}
local shadow_memo = {}
local highlight_memo = {}
local edge_memo = {}
local variant = lean_shader

for i = 1, 32 do
  packed[i] = 0
end

EFFECT.order = 300
EFFECT.parameters = {
  exposure = { default = 0, min = -4, max = 4, combine = 'add' },
  multiply_color = { default = Color(0, 0, 0), combine = 'add' },
  shadow_tint = { default = Color(255, 255, 255), combine = 'multiply' },
  highlight_tint = { default = Color(255, 255, 255), combine = 'multiply' },
  shoulder = { default = 0, min = 0, max = 1, combine = 'max' },
  shoulder_start = { default = 0.6, min = 0.3, max = 0.95, combine = 'mix', passive = true },
  black_point = { default = 0, min = -0.25, max = 0.25, combine = 'add' },
  contrast = { default = 1, min = 0, max = 4, combine = 'multiply' },
  midtones = { default = 0, min = -1, max = 1, combine = 'add' },
  saturation = { default = 1, min = 0, max = 4, combine = 'multiply' },
  brightness = { default = 0, min = -1, max = 1, combine = 'add' },
  add_color = { default = Color(0, 0, 0), combine = 'add' },
  edge_tint = { default = 0, min = 0, max = 3, combine = 'max' },
  edge_tint_color = { default = Color(150, 0, 0), combine = 'mix', passive = true }
}
EFFECT.reads = { 'grain', 'chromatic_aberration', 'sharpen', 'bloom', 'vignette' }
EFFECT.samplers = { 'bloom.glow' }

--- Checks whether the final values need the full variant of the grade: a parameter of the grain,
-- the chromatic aberration, the sharpening, the bloom or the vignette is set. A parameter whose
-- effect is not registered reads 0.
-- @param values [Map final values]
-- @return [Boolean]
local function needs_full(values)
  return (values.grain or 0) > 0 or (values.chromatic_aberration or 0) > 0 or (values.sharpen or 0) > 0
    or (values.bloom or 0) > 0 or (values.vignette or 0) > 0
end

--- Checks whether the final values need the edge variant of the grade: the edge tint is set, or
-- the chromatic aberration is set with a start radius above 0.
-- @param values [Map final values]
-- @return [Boolean]
local function needs_edge(values)
  return values.edge_tint > 0
    or ((values.chromatic_aberration or 0) > 0 and (values.chromatic_aberration_radius or 0) > 0)
end

--- Turns a tint into the factors the shader multiplies by, minus 1: the tint in linear light,
-- scaled to a luminance of 1.
-- @param memo [Map the memo of `Shadow.linear_color` for the tint]
-- @param color [Color]
-- @return [Number red, Number green, Number blue]
local function tint_offsets(memo, color)
  local r, g, b = linear_color(memo, color)
  local luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b

  return r / luminance - 1, g / luminance - 1, b / luminance - 1
end

--- Computes the numbers of c15.z, c16.w, c17.yzw and c18 in the layout of the full variant: the
-- chromatic aberration scale, the grain cells per unit of v, the neighbor step in u and v, 0, and
-- the vignette.
-- @param values [Map final values]
-- @param w [Number screen width]
-- @param h [Number screen height]
-- @param half_diagonal [Number half the diagonal of the screen in pixels]
local function pack_camera(values, w, h, half_diagonal)
  local radius = values.vignette_radius or 0
  local spread = 1 / (1 - radius * radius)
  local reach = math_sqrt(spread) / half_diagonal
  local step = math_max(h / reference_height, 1)
  local c = packed

  c[19] = (values.chromatic_aberration or 0) * h / reference_height / half_diagonal
  c[24] = reference_height
  c[26] = step / w
  c[27] = step / h
  c[28] = 0
  c[29] = values.vignette or 0
  c[30] = -radius * radius * spread
  c[31] = w * reach
  c[32] = h * reach
end

--- Computes the numbers of c15.z, c16.w, c17.yzw and c18 in the layout of the edge variant: the
-- chromatic aberration scale over what its start radius leaves of it at the corners, the part of it
-- that the start radius takes away, the neighbor step in grain cells, the vignette strength and its
-- spread per squared pixel of a 1080p picture, and the edge tint in perceptual levels over 1.5
-- with six times its strength.
-- @param values [Map final values]
-- @param w [Number screen width]
-- @param h [Number screen height]
-- @param half_diagonal [Number half the diagonal of the screen in pixels]
local function pack_edge(values, w, h, half_diagonal)
  local cells = reference_height * w / h
  local corner = 0.25 * (cells * cells + reference_height * reference_height)
  local start = values.chromatic_aberration_radius or 0
  local inner = (values.chromatic_aberration or 0) * h / reference_height / half_diagonal / (1 - start * sqrt_half)
  local radius = values.vignette_radius or 0
  local r, g, b = linear_color(edge_memo, values.edge_tint_color)
  local c = packed

  c[19] = inner
  c[24] = inner * start * 0.5
  c[26] = math_max(reference_height / h, 1)
  c[27] = values.vignette or 0
  c[28] = 1 / ((1 - radius * radius) * corner)
  c[29], c[30], c[31] = math_sqrt(r) * inverse_tint_scale, math_sqrt(g) * inverse_tint_scale,
    math_sqrt(b) * inverse_tint_scale
  c[32] = values.edge_tint * 6
end

--- Chooses the variant of the grade and computes the 32 numbers of c11 to c18 from the final
-- values and the screen size, in the layout of that variant. The parameters of the camera
-- effects, which other effect files declare, read 0 while their effect is not registered, which
-- leaves their feature out.
-- @param values [Map final values]
function EFFECT:prepare(values)
  local w, h = ScrW(), ScrH()
  local half_diagonal = 0.5 * math_sqrt(w * w + h * h)
  local gain = 2 ^ values.exposure
  local multiply, add = values.multiply_color, values.add_color
  local brightness, contrast, black = values.brightness, values.contrast, values.black_point
  local scale = contrast / (1 - black)
  local c = packed

  if needs_edge(values) then
    variant = edge_shader
  elseif needs_full(values) then
    variant = full_shader
  else
    variant = lean_shader
  end

  c[1] = gain * (1 + multiply.r * inverse_255)
  c[2] = gain * (1 + multiply.g * inverse_255)
  c[3] = gain * (1 + multiply.b * inverse_255)
  c[4] = values.saturation
  c[5], c[6], c[7] = tint_offsets(shadow_memo, values.shadow_tint)
  c[8] = scale
  c[9], c[10], c[11] = tint_offsets(highlight_memo, values.highlight_tint)
  c[12] = 0.5 - 0.5 * contrast - black * scale
  c[13] = add.r * inverse_255 + brightness
  c[14] = add.g * inverse_255 + brightness
  c[15] = add.b * inverse_255 + brightness
  c[16] = values.midtones
  c[17] = values.shoulder
  c[18] = values.shoulder_start ^ 2.2
  c[20] = values.bloom or 0
  c[21] = (values.grain or 0) * grain_amplitude
  c[23] = reference_height * w / h
  c[25] = values.sharpen or 0

  if variant == edge_shader then
    pack_edge(values, w, h, half_diagonal)
  else
    pack_camera(values, w, h, half_diagonal)
  end
end

--- Returns the variant of the grade that `prepare` chose, which runs right before.
-- @param _values [Map final values]
-- @return [String 'specter/grade_edge', 'specter/grade' or 'specter/grade_lean']
function EFFECT:shader(_values)
  return variant
end

--- Sends the constants to the material of the variant drawn, with a new grain phase 24 times a
-- second while there is grain.
-- @param material [IMaterial]
function EFFECT:constants(material)
  local c = packed

  set_constants(material, c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], c[10], c[11], c[12], c[13],
    c[14], c[15], c[16])

  if variant == lean_shader then
    set_effect_constants(material, c[17], c[18])

    return
  end

  if c[21] > 0 then
    c[22] = math_floor(RealTime() * grain_rate) * grain_step % grain_cycle
  end

  set_effect_constants(material, c[17], c[18], c[19], c[20], c[21], c[22], c[23], c[24], c[25], c[26], c[27],
    c[28], c[29], c[30], c[31], c[32])
end

--- Draws the nearest the engine's `DrawColorModify` has of the color parameters.
-- @param values [Map final values]
function EFFECT:fallback(values)
  local add, multiply = values.add_color, values.multiply_color
  local contrast, black = values.contrast, values.black_point
  local stretch = contrast / (1 - black)

  color_modify['$pp_colour_colour'] = values.saturation
  color_modify['$pp_colour_contrast'] = stretch * 2 ^ (values.exposure * inverse_gamma)
  color_modify['$pp_colour_brightness'] = values.brightness + 0.5 * (1 - contrast) - black * stretch
  color_modify['$pp_colour_addr'] = add.r * inverse_255
  color_modify['$pp_colour_addg'] = add.g * inverse_255
  color_modify['$pp_colour_addb'] = add.b * inverse_255
  color_modify['$pp_colour_mulr'] = multiply.r * inverse_255
  color_modify['$pp_colour_mulg'] = multiply.g * inverse_255
  color_modify['$pp_colour_mulb'] = multiply.b * inverse_255

  DrawColorModify(color_modify)
end
