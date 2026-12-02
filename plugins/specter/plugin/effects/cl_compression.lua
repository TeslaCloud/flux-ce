--- The picture of a small, cheap digital camera that records at a low bit rate: its color noise in
-- the dark, the halos of its sharpening and the blocks and banding of its encoder in dark flat
-- areas, in the order of its sensor, its processing and its encoder. Three passes at order 450,
-- after the grade and the motion blur, so that the camera records the graded picture, its grain and
-- smear included, and before the tape (470), the passes on the recorded picture and the lenses:
--
-- 1. Field ('specter/compression_field', `shaders/compression_field_ps20b.hlsl`) into the 'noise'
--    target, half the screen per side: the field of color noise, two numbers per lattice point,
--    three pixels of a 1080p picture apart, stored as they are. It draws while there is color noise,
--    and only when the phase of the noise changes, 30 times a second, the frame rate of a video
--    camera, or the target was made again; between those frames the target keeps the field.
-- 2. Means ('specter/compression_means') into the 'blocks' target, 3/16 of the screen per side: per
--    block of 8 pixels of a 1080p picture, its mean color with the mean of the noise over it. It
--    draws while there is compression.
-- 3. Screen ('specter/compression' and its variants): the noise, the halos and the blocks onto the
--    screen, with the variant of the shader that holds the features whose parameters are set
--    ('specter/compression_noise', '_halo', '_blocks', '_noise_halo', '_noise_blocks' and
--    '_halo_blocks', each a file that leaves the rest out of `shaders/compression_ps20b.hlsl`), so
--    that a feature that is off costs nothing.
--
-- The first two passes draw into targets and leave the screen copy as it is, so the effect costs one
-- copy of the screen. The targets are made when the effect first draws, whatever is on. The screen
-- pass of a variant that holds a feature whose parameter is 0 leaves it out exactly by its
-- constants, so a target its pass has not drawn changes nothing. Shadow keeps one material per
-- shader id; each shader here is drawn by this effect alone, with the material parameters given
-- here.
--
-- **The geometry** follows the height of the screen, as the grain of the grade does, so that the
-- picture reads the same at every resolution: a block is 1/135 of the height (8 pixels at 1080p,
-- 16 at 2160p, 5.7 at 768 lines) on a grid that starts at the top left corner, a lattice point of
-- the noise 1/360 of it, and the reads of the halos 1.5 pixels of a 1080p picture away. Where the
-- width is not a whole number of blocks (1366 by 768 has 240.1), the column at the right edge is a
-- part of a block whose reads past the edge return the edge pixels, as an encoder repeats the edge
-- of a picture to fill its last blocks. A target holds the blocks or the lattice from its top left
-- texel and has more texels than they need from 720 lines up; below 720 lines the blocks and the
-- lattice grow, so that they fill the target, 3/16 and 1/2 of the screen per side.
--
-- The effect is allowed by the 'specter_compression' config and turned on by the
-- 'compression_effect' setting, and that gate governs everything it draws: with it closed, the
-- halos and the color noise of a look are not drawn either. Its own parameter is 'compression',
-- scaled by the 'compression_effect_strength' setting. The other two belong to the parts of the
-- camera they come from and are declared there, so that the gates of those effects govern them as
-- well and their strengths scale them: 'sharpen_halo' by 'sharpen' (`effects/cl_sharpen.lua`) and
-- 'color_noise' by 'grain' (`effects/cl_grain.lua`); the effect lists both in `reads`. So the halos
-- draw while both the sharpening and this effect are allowed and on, the color noise while both
-- the grain and this effect are. Each of the three draws the passes on its own; with all three at
-- 0 nothing of the effect draws:
--
-- * 'compression' ('max', 0, 0 to 1, scaled): how low the bit rate is. The luma of the mean of a
--   block falls on the steps of a quantizer, uniform in L * (L + 0.2), L the perceptual luma, which
--   makes them 11 times coarser in black than in white; the difference of a pixel from the mean
--   loses a dead zone of one step at the luma of the block. So a flat block becomes one level and a
--   dark gradient a staircase of blocks and bands, while detail that spans more than a step keeps
--   all but the dead zone: dark areas, whose detail spans few code values, turn into blocks long
--   before bright ones. At 1 a step is 0.08 of the perceptual range in black, 0.013 at mid gray
--   and 0.007 in white. 0.1 barely shows, 0.25 is a slight blockiness and banding in the dark flat
--   areas, 0.5 clear blocks there, 1 smears every dark area into blocks.
-- * 'color_noise' (of 'grain', 'max', 0, 0 to 1, scaled): blotches of chroma noise about three
--   pixels of a 1080p picture across, changing 30 times a second, strongest in black and gone from
--   a perceptual luminance of 0.6 up, of a mean of 0 in perceptual space, never clipped and never
--   changing the luminance. At 1 red and blue spread by 0.023 of the perceptual range (a standard
--   deviation) at a perceptual luminance of 0.1, 0.009 at 0.3; 0.35 is the noise of a small sensor
--   in a dark room. A block that the compression flattens keeps the mean of the noise over it, so
--   that the noise of dark flat areas turns into blocks of color that change with every frame of
--   the noise.
-- * 'sharpen_halo' (of 'sharpen', 'max', 0, 0 to 2, scaled): the halos of an oversharpened picture:
--   along strong edges a bright fringe on the bright side and a dark one on the dark side, two
--   pixels of a 1080p picture wide, at the edge half the step of the edge less 0.02, times the
--   strength, clipped at black and white; differences of less than 0.02 of the perceptual range
--   are left alone, so that the grain and fine texture are hardly raised. 0.5 is the picture of a
--   cheap camera, 1.5 a very cheap one.
--
-- The steps, and why each happens in its space, are in the header of the screen shader: the color
-- noise is added in perceptual space, close to the code values the camera records; the halos come
-- from the perceptual luminance, where the sharpening of a camera works and where they are as bright
-- on one side of an edge as they are dark on the other; the blocks are quantized and flattened in
-- perceptual space, the space of the code values the encoder quantizes. The mean of a block is taken
-- in linear light by bilinear reads and turned into perceptual space after.
--
-- Costs (instruction counts as `scripts/build.py` of Shadow prints them): the screen pass with all
-- three features, 102 instructions and seven texture reads per pixel; with one, 39 (the noise, two
-- reads), 44 (the halos, five) or 41 (the blocks, two); with two, 69 to 74. The means pass, while
-- there is compression, 105 instructions and twenty reads per texel of its target, 1/28 of the
-- pixels of the screen. The field pass, while there is color noise, 19 instructions without a read
-- per texel of its target, a quarter of the pixels of the screen, 30 times a second. And one copy of
-- the screen. Per frame, up to five calls that send constants, which cost no engine call while the
-- constants do not change, and one call to `RealTime` while there is color noise.

const RealTime = RealTime
const ScrW = ScrW
const ScrH = ScrH
const math_floor = math.floor
const math_ceil = math.ceil
const math_min = math.min
const draw_pass = Shadow.draw_pass
const set_constants = Shadow.set_constants
const set_effect_constants = Shadow.set_effect_constants
const reference_height = 1080
const block_rows = 135
const lattice_rows = 360
const blocks_scale = 0.1875
const noise_scale = 0.5
const halo_reach = 1.5
const noise_amplitude = 0.06
const noise_rate = 30
const noise_step = 38.1966
const noise_cycle = 512
const step_floor = 0.1
const step_at_black = 0.08
const dead_zone = 1
const field_parameters = { ['$linearwrite'] = 1 }
const means_parameters = { ['$linearread_texture1'] = 1 }
const screen_parameters = { ['$linearread_texture2'] = 1 }
const full_shader = 'specter/compression'
const variants = {
  'specter/compression_noise',
  'specter/compression_halo',
  'specter/compression_noise_halo',
  'specter/compression_blocks',
  'specter/compression_noise_blocks',
  'specter/compression_halo_blocks',
  full_shader
}

local screen = {}
local means = {}
local field = { 0, 0, 0 }
local variant = full_shader
local field_drawn, field_target_drawn

for i = 1, 19 do
  screen[i] = 0
end

for i = 1, 17 do
  means[i] = 0
end

EFFECT.config = 'specter_compression'
EFFECT.setting = 'compression_effect'
EFFECT.strength = 'compression_effect_strength'
EFFECT.settings_order = 350
EFFECT.order = 450
EFFECT.parameters = {
  compression = { default = 0, min = 0, max = 1, combine = 'max', scaled = true }
}
EFFECT.reads = { 'color_noise', 'sharpen_halo' }
EFFECT.targets = { noise = noise_scale, blocks = blocks_scale }

--- Computes the numbers of the quantizer from the strength of the compression: its inverse step and
-- the offset that rounds to the nearest step (15 and 16), its step (17), the dead zone in perceptual
-- luma times the luma of the block plus `step_floor` (18), and 1, which lets the quantized mean in
-- (19). All of them are 0 but the offset, 1/2, when the strength is 0, which leaves the blocks out.
-- @param compression [Number the strength, 0 to 1]
local function pack_quantizer(compression)
  local step = compression * step_at_black * 2 * step_floor
  local c = screen

  if step <= 0 then
    c[15], c[16], c[17], c[18], c[19] = 0, 0.5, 0, 0, 0

    return
  end

  c[15] = 1 / step
  c[16] = 0.5 - step_floor * step_floor / step
  c[17] = step
  c[18] = dead_zone * step * 0.5
  c[19] = 1
end

--- Computes the constants of the three passes from the final values and the screen size: the fit of
-- the noise lattice and of the blocks to their targets, the reads of the halos and of the means
-- pass, and the strengths.
-- @param values [Map final values]
function EFFECT:prepare(values)
  local w, h = ScrW(), ScrH()
  local aspect = w / h
  local lattice_v = math_min(lattice_rows, h * noise_scale)
  local lattice_u = lattice_v * aspect
  local blocks_v = math_min(block_rows, h * blocks_scale)
  local blocks_u = blocks_v * aspect
  local noise = values.color_noise * noise_amplitude
  local s, b = screen, means

  field[1], field[2] = math_ceil(w * noise_scale), math_ceil(h * noise_scale)

  s[1], s[2], s[3], s[4] = lattice_u / field[1], lattice_v / field[2], lattice_u, lattice_v
  s[5], s[6] = blocks_u, blocks_v
  s[7], s[8] = 1 / math_ceil(w * blocks_scale), 1 / math_ceil(h * blocks_scale)
  s[9], s[10] = halo_reach / (reference_height * aspect), halo_reach / reference_height
  s[11], s[12] = s[9], -s[10]
  s[13], s[14] = values.sharpen_halo, noise
  pack_quantizer(values.compression)

  b[1], b[2], b[3], b[4] = 1 / (s[7] * blocks_u), 1 / (s[8] * blocks_v), s[1], s[2]
  b[5], b[6], b[7], b[8] = -0.375 / blocks_u, -0.375 / blocks_v, 0.25 / blocks_u, 0
  b[9], b[10], b[11], b[12] = -0.75 / blocks_u, 0.25 / blocks_v, 0, 0
  b[13], b[14] = 0.25 * s[1] / blocks_u, 0.25 * s[2] / blocks_v
  b[15], b[16] = b[13], -b[14]
  b[17] = noise
  variant = variants[(noise > 0 ? 1 : 0) | (values.sharpen_halo > 0 ? 2 : 0) | (values.compression > 0 ? 4 : 0)]
    or full_shader
end

--- Returns the variant of the screen pass that draws the features whose parameters are set, which
-- `prepare` chose right before.
-- @param _values [Map final values]
-- @return [String]
function EFFECT:screen_shader(_values)
  return variant
end

--- Sends the size of the noise target and the phase of the noise, which changes 30 times a second,
-- while there is color noise.
-- @param material [IMaterial]
function EFFECT:field_constants(material)
  if screen[14] <= 0 then return end

  field[3] = math_floor(RealTime() * noise_rate) * noise_step % noise_cycle

  set_constants(material, field[1], field[2], field[3])
end

--- Draws the field of noise of the phase into its target while there is color noise, when the
-- phase changed or the target was made again since the last field.
-- @param _values [Map final values]
-- @param material [IMaterial]
-- @param target [ITexture the noise target, pushed]
function EFFECT:draw_field(_values, material, target)
  if screen[14] <= 0 or (field[3] == field_drawn and target == field_target_drawn) then return end

  draw_pass(material)
  field_drawn, field_target_drawn = field[3], target
end

--- Sends the constants of the means pass while there is compression.
-- @param material [IMaterial]
function EFFECT:means_constants(material)
  if screen[19] <= 0 then return end

  local c = means

  set_constants(material, c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], c[10], c[11], c[12], c[13],
    c[14], c[15], c[16])
  set_effect_constants(material, c[17])
end

--- Draws the means of the blocks into their target while there is compression.
-- @param _values [Map final values]
-- @param material [IMaterial]
function EFFECT:draw_means(_values, material)
  if screen[19] <= 0 then return end

  draw_pass(material)
end

--- Sends the constants of the screen pass.
-- @param material [IMaterial]
function EFFECT:screen_constants(material)
  local c = screen

  set_constants(material, c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], c[10], c[11], c[12], c[13],
    c[14], c[15], c[16])
  set_effect_constants(material, c[17], c[18], c[19])
end

EFFECT.passes = {
  {
    shader = 'specter/compression_field',
    target = 'noise',
    material_parameters = field_parameters,
    constants = EFFECT.field_constants,
    draw = EFFECT.draw_field
  },
  {
    shader = 'specter/compression_means',
    target = 'blocks',
    material_parameters = means_parameters,
    samplers = { 'noise' },
    constants = EFFECT.means_constants,
    draw = EFFECT.draw_means
  },
  {
    shader = EFFECT.screen_shader,
    material_parameters = screen_parameters,
    samplers = { 'blocks', 'noise' },
    constants = EFFECT.screen_constants
  }
}
