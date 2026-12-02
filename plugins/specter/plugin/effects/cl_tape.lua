--- The tape: the picture as a home video camera of the analog age recorded it on tape and a set
-- played it back. The brightness loses most of its horizontal detail and the color far more, so
-- that colors bleed sideways past the edges of things and sit a little to one side of them; bright
-- parts trail to their right; the picture is made of lines, about 480 of them, in two interleaved
-- fields; fine streaks of noise crawl along the lines, short bright or dark dashes flash where the
-- tape lost its signal, a band of torn lines sits at the bottom, and at random moments a band of
-- lines is torn sideways and rolls through the picture; the sides may be black, around a 4:3
-- picture.
--
-- Three passes at order 470: after the grade (300) and the motion blur (400), since the tape
-- records the picture as the camera's sensor and processing made it, its grain and color included,
-- and the frames the motion blur mixes are those before the tape, whose lines and noise belong to
-- the playback and must not smear; in Specter's own range, before the passes on the recorded
-- picture (500 to 599) and the lenses (600 and up), which are seen on top of the playback.
--
-- 1. Average ('specter/tape_average', `shaders/tape_average_ps20b.hlsl`) into the 'average'
--    target, half the screen per side, on screens of more than 1080 lines; on screens of 1080
--    lines or fewer it draws nothing. Each texel is the screen copy averaged along its two rows
--    over the width of a step of the signal's reads, two pixels of a 1080p picture: 2.67 screen
--    pixels at 1440p, 4 at 2160p, and 4 above, where that covers only part of a step.
-- 2. Signal (`shaders/tape_signal_ps20b.hlsl`) into the 'signal' target, half the screen per side:
--    forty reads along the line, two pixels of a 1080p picture apart, give the brightness of the
--    narrow middle of them, the color of all of them weighted by a wide kernel centered beside the
--    pixel, and the trail of what is bright to the left. Up to 1080 lines the reads are no further
--    apart than two screen pixels and take the screen copy ('specter/tape_signal'), where each one
--    mixes the two pixels it falls between; above, they are further apart and take the average
--    ('specter/tape_signal_average', the same shader reading sampler 1). Every pixel of a line
--    weighs in up to 2160 lines: a pattern of four screen pixels at 2160p, two pixels of a 1080p
--    picture, keeps 1 percent of its contrast in the signal, as a pattern of two does at 1080p.
--    Above 2160 lines the average covers only part of each step, so that the pixels of a line do
--    not weigh alike and fine detail can come through the signal.
-- 3. Playback ('specter/tape_playback', `shaders/tape_playback_ps20b.hlsl`) onto the screen: every
--    line read once from the signal at its middle, shifted by its jitter and by the bands, with the
--    noise, the dropouts, the scan lines and the black sides, mixed over the screen copy.
--
-- The passes read and write the picture as it is stored, gamma encoded
-- (`$linearread_basetexture`, `$linearread_texture1`, `$linearwrite`): that is the space a video
-- signal carries, so the brightness and color are split, filtered and put back together where a
-- camera and a tape do it, and the noise and the scan lines are sized in levels the eye sees
-- alike from dark to light. Brightness is the luma of 0.299 red, 0.587 green and 0.114 blue of the
-- encoded picture, the color what is left of each channel.
--
-- **The color.** Every hue goes through the same kernel, (1 - t * t) ^ 2 of the distance over its
-- reach, whose standard deviation is 'tape_bleed' and whose center sits 'tape_color_shift' to the
-- left, so that colors show that far to the right of their outlines. Only the color difference
-- bleeds; the brightness keeps its edge where it was. How far a color shows on its neighbor
-- follows the size of its color difference, measured as the largest change of any channel of a
-- gray of 128, in levels of 255, at the tenth pixel past the last pixel of a patch of a pure color
-- 320 pixels wide on that gray and at the tenth pixel before its first, at 1080p, with the
-- softness, the bleed and the shift at their defaults and every other part at 0: red changes the
-- gray by 50 on the side the color is shifted to, its right, and by 21 on its left, green by 42
-- and 18, blue by 64 and 27; without a shift, by 35, 29 and 43 on both sides. No hue is given more
-- bleed than another. The color is never boosted; how saturated the picture is stays the business
-- of the grade.
--
-- **Lines and fields.** The picture has a whole number of screen rows per line, the screen height
-- over 480 rounded to the nearest whole number, a half rounded up, and at least two: 360 lines at
-- 720p, 540 at 1080p, 480 at 1440p and 432 at 2160p, so that every line covers the same rows and
-- the lines cannot beat against the pixels. Every row of a line shows the middle of the line in the
-- signal, and the last half of every line is darker and the first half brighter, so that the line
-- keeps its light (see the header of the playback shader): the mean linear light of a picture moves
-- by less than one percent, a dark gray of 13 of 255 loses four percent of it to the rounding of
-- its darker row. The even and the odd lines are the two fields. Lua counts the fields 60 times a
-- second and gives each field its own seed; the lines of a field take the seed of its last field,
-- so that on every field the noise, the jitter, the dropouts and the tearing of its lines change
-- while those of the other field hold. With one frame of the world there is no earlier moment for
-- the other field: both fields show the same instant, so a moving edge has no combing, and the two
-- fields differ only in what the tape adds to them.
--
-- **Disturbances.** A tracking disturbance comes once in every 'tape_tracking_interval' seconds on
-- average: the time is cut into periods of that length, and from the index of a period a hash of
-- plain arithmetic decides when in it the disturbance starts (between a tenth and seven tenths of
-- the way in), how long it lasts (0.6 to 1.6 seconds, at most 0.3 of the period), whether it rolls
-- up or down, how tall its band is, how far and to which side it tears. It is worked out once per
-- field, from the time; between disturbances the picture is steady.
--
-- The effect is allowed by the 'specter_tape' config and turned on and scaled by the 'tape_effect'
-- and 'tape_effect_strength' settings. Its parameters; 'tape' alone makes the passes draw, and
-- every other part is its passive parameter times 'tape', so that 'tape' at 1 with nothing else
-- set is the whole picture of a tape, and a look tunes the parts from there:
--
-- * 'tape' ('max', 0, 0 to 1, scaled): how far the picture is that of a tape. Every part below
--   grows with it, and up to 0.25 the output is also mixed over the picture as it was, so that a
--   fade in or out has no step.
-- * 'tape_softness' ('max', 1.5, 0 to 3, passive): how far the brightness spreads to the sides, the
--   standard deviation in pixels of a 1080p picture, on top of the half resolution of the signal;
--   at 1.5 a pattern of eight pixels keeps a third of its contrast and one of sixteen four fifths,
--   where the lines keep 85 and 96 percent of the same pattern from top to bottom.
-- * 'tape_bleed' ('max', 10, 0 to 12, passive): how far the color spreads to the sides, the
--   standard deviation in pixels of a 1080p picture; at 10 a tenth of a color reaches 13 pixels
--   past its edges without a shift, and at the default shift of 3 16 or 17 pixels to its right and
--   10 or 11 to its left; the kernel reaches at least 2.5 pixels.
-- * 'tape_color_shift' ('mix', 3, -6 to 6, passive): how far the color sits to the right of the
--   brightness, in pixels of a 1080p picture; below 0 to the left.
-- * 'tape_smear' ('max', 1, 0 to 3, passive): how strongly what is brighter than 0.75 in the signal
--   trails into what is darker to its right, fading over about twelve pixels of a 1080p picture;
--   at 1 a white bar on a dark gray leaves 31 of 255 levels two pixels past its edge and 13 twelve
--   pixels past it, a soft streak behind lamps and windows; the inside of a bright area is left as
--   it is.
-- * 'tape_lines' ('max', 0.5, 0 to 1, passive): how deep the scan lines are: the darker half of a
--   line is the depth times one minus the level darker, the brighter half brighter by what keeps
--   the light; at 0.5 the two rows of a mid gray line of 128 come out at 153 and 96, plain at
--   1080p, and black and white keep their level.
-- * 'tape_noise' ('max', 1, 0 to 3, passive): the noise of the tape: streaks along the lines of a
--   standard deviation of 5.7 of 255 levels in brightness and 4 in color, six pixels of a 1080p
--   picture per cell joined smoothly (neighbors four pixels apart along a line correlate by 0.47,
--   eight apart not at all), and a jitter of the lines of up to 0.3 pixels of a 1080p picture to
--   either side; 1 is a clean tape, 3 a worn one.
-- * 'tape_dropouts' ('max', 1.5, 0 to 10, passive): how many dashes a field has on average, seven
--   in ten bright and the rest dark, 6 to 20 pixels of a 1080p picture long; each holds for the two
--   fields until its line changes.
-- * 'tape_head_switching' ('max', 1, 0 to 3, passive): the band at the bottom: 1 is seven lines,
--   torn to the right more the lower they are, by up to 24 pixels of a 1080p picture, of which the
--   lowest line takes 13 fourteenths, each line by half to one and a half times its share, so that
--   the lowest moves by 11 to 33 pixels; noisier toward the bottom, black where a line leaves the
--   picture by more than the span of the jitter.
-- * 'tape_tracking' ('max', 1, 0 to 3, passive): how big a tracking disturbance is: at 1 a band of
--   3 to 7 percent of the height either side of its middle, torn sideways at its middle by 18 to
--   42 pixels of a 1080p picture halfway through its roll, less toward the edges of the band, each
--   line by half to one and a half times that, full of noise and bright specks, growing and fading
--   over its roll; 0 has none.
-- * 'tape_tracking_interval' ('mix', 20, 2 to 300, passive): the average seconds from one
--   disturbance to the next.
-- * 'tape_frame' ('max', 0, 0 to 1, passive): the black sides: 1 shows a 4:3 picture on a wider
--   screen, cut from the middle of the picture, which keeps its scale, so that the middle of the
--   screen, the aim and everything drawn after Specter stay where they are; between 0 and 1 the
--   sides close in part; nothing on a screen of 4:3 or narrower. The sides are opaque black and
--   their edges straight on every line: the jitter moves the picture within them and never their
--   edge, and only the lines that the head switching band or a tracking disturbance moves further
--   than the span of the jitter leave black inside the edge they move away from, as at the sides of
--   the screen without the frame.
--
-- Nothing is kept outside the passes, so the effect has no `stop`, and no fallback: without the
-- shaders the picture is left as it is.
--
-- Costs (as `scripts/build.py` of Shadow prints them): the signal pass 223 instructions, 40 texture
-- reads and 16 constant registers in either shader, on a quarter of the pixels of the screen; the
-- playback pass 131 instructions, 2 texture reads and 30 constant registers, on every pixel; above
-- 1080 lines the average pass 8 instructions, 2 texture reads and 12 constant registers, on a
-- quarter of the pixels. The average and the signal draw into their targets, so the playback reads
-- the same screen copy: the effect costs one copy of the screen. Its two targets, half the screen
-- per side each, are made at any screen size; the 'average' one stays unused up to 1080 lines.
-- The constants of the average and the signal follow the values and the screen size and are
-- computed when they change; the playback adds one call to `RealTime` a frame, and the seeds and
-- the state of the tracking band of each field, 60 times a second, sent by two engine calls each
-- time.

const RealTime = RealTime
const ScrW = ScrW
const ScrH = ScrH
const math_floor = math.floor
const math_max = math.max
const math_min = math.min
const math_exp = math.exp
const math_sin = math.sin
const math_pi = math.pi
const set_constants = Shadow.set_constants
const set_effect_constants = Shadow.set_effect_constants
const draw_pass = Shadow.draw_pass
const reference_height = 1080
const target_lines = 480
const standard_aspect = 4 / 3
const tap_pixels = 2
const first_tap = -20
const last_tap = 19
const reach_per_deviation = math.sqrt(7)
const smallest_reach = 2.5
const trail_length = 12
const trail_threshold = 0.75
const trail_strength = 0.5
const noise_amplitude = 0.09
const jitter_pixels = 0.6
const cell_pixels = 6
const dropout_pixels = 10
const dropout_edge_pixels = 2
const bright_share = 0.7
const head_lines = 7
const head_pixels = 24
const head_noise = 0.15
const tracking_height = 0.05
const tracking_pixels = 30
const tracking_noise = 0.15
const field_rate = 60
const seed_step = 389
const seed_cycle = 512
const stored_parameters = { ['$linearread_basetexture'] = 1, ['$linearread_texture1'] = 1, ['$linearwrite'] = 1 }

local signal_packed = {}
local playback_packed = {}
local field
local tracking_size = 0
local tracking_interval = 20
local pixel = 0
local averaging = false
local average_reach = 0

for i = 1, 18 do
  signal_packed[i] = 0
end

for i = 1, 24 do
  playback_packed[i] = 0
end

EFFECT.config = 'specter_tape'
EFFECT.setting = 'tape_effect'
EFFECT.strength = 'tape_effect_strength'
EFFECT.settings_order = 375
EFFECT.order = 470
EFFECT.parameters = {
  tape = { default = 0, min = 0, max = 1, combine = 'max', scaled = true },
  tape_softness = { default = 1.5, min = 0, max = 3, combine = 'max', passive = true },
  tape_bleed = { default = 10, min = 0, max = 12, combine = 'max', passive = true },
  tape_color_shift = { default = 3, min = -6, max = 6, combine = 'mix', passive = true },
  tape_smear = { default = 1, min = 0, max = 3, combine = 'max', passive = true },
  tape_lines = { default = 0.5, min = 0, max = 1, combine = 'max', passive = true },
  tape_noise = { default = 1, min = 0, max = 3, combine = 'max', passive = true },
  tape_dropouts = { default = 1.5, min = 0, max = 10, combine = 'max', passive = true },
  tape_head_switching = { default = 1, min = 0, max = 3, combine = 'max', passive = true },
  tape_tracking = { default = 1, min = 0, max = 3, combine = 'max', passive = true },
  tape_tracking_interval = { default = 20, min = 2, max = 300, combine = 'mix', passive = true },
  tape_frame = { default = 0, min = 0, max = 1, combine = 'max', passive = true }
}
EFFECT.targets = { average = 0.5, signal = 0.5 }

--- A random number from 0 to 1 for a period of the tracking disturbances, the same every time it
-- is asked for the same period and salt.
-- @param period [Number the index of the period]
-- @param salt [Number which of the numbers of the period]
-- @return [Number]
local function period_random(period, salt)
  local x = math_sin(period * 3.7931 + salt * 1.9173) * 6173.218

  return x - math_floor(x)
end

--- Computes the constants of the signal pass (c11 to c15): the step between taps, 0, the
-- threshold of the trail and its growth from four taps to the next; the positions of the first
-- four taps in the color's kernel; their step, one over the sum of the color's weights, the
-- strength of the trail and the weight of the brightness at the pixel; the trail's weights of the
-- first four taps, of a series whose sum is 1; the weights of the brightness one and two taps away.
-- @param values [Map final values]
-- @param amount [Number the final 'tape']
local function pack_signal(values, amount)
  local c = signal_packed
  local center = -values.tape_color_shift * amount
  local reach = math_max(values.tape_bleed * amount * reach_per_deviation, smallest_reach)
  local sum = 0

  for k = first_tap, last_tap do
    local t = (k * tap_pixels - center) / reach
    local weight = math_max(1 - t * t, 0)

    sum += weight * weight
  end

  local deviation = values.tape_softness * amount
  local near, far = 0, 0

  if deviation > 0 then
    local spread = 0.5 / (deviation * deviation)

    near = math_exp(-tap_pixels * tap_pixels * spread)
    far = math_exp(-4 * tap_pixels * tap_pixels * spread)
  end

  local total = 1 + 2 * (near + far)
  local ratio = math_exp(-tap_pixels / trail_length)
  local strength = trail_strength * values.tape_smear * amount
  local trail_sum = ratio * (1 - ratio ^ -first_tap) / (1 - ratio)

  c[1], c[2], c[3], c[4] = tap_pixels * pixel, 0, trail_threshold, ratio ^ -4

  for lane = 1, 4 do
    local k = first_tap + lane - 1

    c[4 + lane] = (k * tap_pixels - center) / reach
    c[12 + lane] = ratio ^ -k / trail_sum
  end

  c[9], c[10], c[11], c[12] = 4 * tap_pixels / reach, 1 / sum, strength, 1 / total
  c[17], c[18] = near / total, far / total
end

--- Computes the constants of the playback pass that follow the values and the screen size (c11,
-- c12, c13.zw, c14 and c15): the lines, the rows per line, the offset of the darkening and one over
-- the lines; half the width of the picture, the depth of the lines, the mix and the soft end of a
-- dropout; the noise and its cells; the jitter and the dropouts; the head switching band and its
-- noise.
-- @param values [Map final values]
-- @param amount [Number the final 'tape']
-- @param w [Number screen width]
-- @param h [Number screen height]
local function pack_playback(values, amount, w, h)
  local c = playback_packed
  local rows = math_max(math_floor(h / target_lines + 0.5), 2)
  local count = h / rows
  local aspect = w / h
  local half_width = 0.5
  local noise = values.tape_noise * amount
  local chance = values.tape_dropouts * amount * 2 / count
  local head = values.tape_head_switching * amount
  local head_height = math_max(head_lines * head / count, 0.0001)

  if aspect > standard_aspect then
    half_width = 0.5 * (1 + (standard_aspect / aspect - 1) * values.tape_frame)
  end

  c[1], c[2], c[3], c[4] = count, rows, 0.5 - 0.5 * rows, 1 / count
  c[5], c[6], c[7], c[8] = half_width, values.tape_lines * amount, math_min(amount * 4, 1),
    1 / (dropout_edge_pixels * pixel)
  c[11], c[12] = noise_amplitude * noise, aspect * reference_height / cell_pixels
  c[13], c[14], c[15], c[16] = jitter_pixels * noise * pixel, chance, dropout_pixels * pixel, chance * bright_share
  c[17], c[18], c[19], c[20] = 1 - head_height, 1 / head_height, head_pixels * head * pixel, head_noise * head
end

--- Computes the constants of the passes from the final values and the screen size, decides from
-- the screen height whether the average is drawn, and makes the next frame work out the seeds and
-- the tracking band again.
-- @param values [Map final values]
function EFFECT:prepare(values)
  local w, h = ScrW(), ScrH()
  local amount = values.tape

  pixel = h / reference_height / w
  averaging = h > reference_height
  average_reach = (1.5 - 1 / math_min(h / reference_height, 2)) / w
  tracking_size = values.tape_tracking * amount
  tracking_interval = values.tape_tracking_interval
  field = nil

  pack_signal(values, amount)
  pack_playback(values, amount, w, h)
end

--- Works out the tracking band at a time (c16 of the playback pass): its middle, one over its half
-- height, its shear and its noise, or a band below the picture that touches nothing while no
-- disturbance runs.
-- @param time [Number seconds]
local function place_tracking(time)
  local c = playback_packed

  c[21], c[22], c[23], c[24] = -1, 1, 0, 0

  if tracking_size <= 0 then return end

  local period = math_floor(time / tracking_interval)
  local start = (period + 0.1 + 0.6 * period_random(period, 1)) * tracking_interval
  local duration = math_min(0.6 + period_random(period, 2), 0.3 * tracking_interval)
  local progress = (time - start) / duration

  if progress < 0 or progress >= 1 then return end

  local reach = tracking_height * tracking_size * (0.6 + 0.8 * period_random(period, 3))
  local middle = (1 + 2 * reach) * progress - reach
  local swell = math_sin(progress * math_pi) * (0.6 + 0.8 * period_random(period, 6))
  local side = period_random(period, 4) < 0.5 ? -1 : 1

  if period_random(period, 5) < 0.5 then
    middle = 1 - middle
  end

  c[21], c[22] = middle, 1 / reach
  c[23], c[24] = tracking_pixels * tracking_size * swell * pixel * side, tracking_noise * tracking_size * swell
end

--- Gives the fields their seeds for a field index (c13.xy of the playback pass) and works out the
-- tracking band: the even lines take the seed of the last even field, the odd lines that of the
-- last odd one.
-- @param index [Number the field index, the time times 60, rounded down]
-- @param time [Number seconds]
local function advance(index, time)
  local c = playback_packed
  local even = index - index % 2
  local odd = index - (index + 1) % 2
  local even_seed = even * seed_step % seed_cycle

  c[9], c[10] = even_seed, 2 * (odd * seed_step % seed_cycle - even_seed)

  place_tracking(time)
end

--- Sends the constant of the average pass, how far its two reads lie to either side of a texel,
-- on screens of more than 1080 lines, where the pass draws; on screens of 1080 lines or fewer it
-- sends nothing.
-- @param material [IMaterial]
function EFFECT:send_average(material)
  if !averaging then return end

  set_constants(material, average_reach, 0)
end

--- Draws the average pass on screens of more than 1080 lines; on screens of 1080 lines or fewer it
-- draws nothing.
-- @param _values [Map final values]
-- @param material [IMaterial]
function EFFECT:draw_average(_values, material)
  if averaging then
    draw_pass(material)
  end
end

--- Returns the shader of the signal pass: the one that reads the average on screens of more than
-- 1080 lines, the one that reads the screen copy on screens of 1080 lines or fewer.
-- @param _values [Map final values]
-- @return [String shader id]
function EFFECT:signal_shader(_values)
  return averaging ? 'specter/tape_signal_average' : 'specter/tape_signal'
end

--- Sends the constants of the signal pass.
-- @param material [IMaterial]
function EFFECT:send_signal(material)
  local c = signal_packed

  set_constants(material, c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], c[10], c[11], c[12], c[13],
    c[14], c[15], c[16])
  set_effect_constants(material, c[17], c[18])
end

--- Sends the constants of the playback pass, with the seeds and the state of the tracking band of
-- the field worked out again when the field changed since the last frame.
-- @param material [IMaterial]
function EFFECT:send_playback(material)
  local time = RealTime()
  local index = math_floor(time * field_rate)
  local c = playback_packed

  if index != field then
    field = index
    advance(index, time)
  end

  set_constants(material, c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], c[10], c[11], c[12], c[13],
    c[14], c[15], c[16])
  set_effect_constants(material, c[17], c[18], c[19], c[20], c[21], c[22], c[23], c[24])
end

EFFECT.passes = {
  {
    shader = 'specter/tape_average',
    target = 'average',
    material_parameters = stored_parameters,
    constants = EFFECT.send_average,
    draw = EFFECT.draw_average
  },
  {
    shader = EFFECT.signal_shader,
    target = 'signal',
    samplers = { 'average' },
    material_parameters = stored_parameters,
    constants = EFFECT.send_signal
  },
  {
    shader = 'specter/tape_playback',
    samplers = { 'signal' },
    material_parameters = stored_parameters,
    constants = EFFECT.send_playback
  }
}
