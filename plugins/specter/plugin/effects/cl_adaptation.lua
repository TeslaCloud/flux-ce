--- The adaptation to light: the picture follows how bright the player's view is, as an eye does.
-- In a really dark place, a cave or a sewer, it brightens over several seconds until the place
-- reads clearly, and daylight seen from there is blinding; after a view full of bright light,
-- everything darker is very dark, and comes back only slowly. Between the two the picture is
-- left alone: a shack that stands in the sun and gets its light through the door is neither
-- dark enough to brighten nor is the sun at its door any brighter than outside.
--
-- **The meter.** The effect has one pass, at order 190, before every other pass of Specter, so
-- that it meters the picture of the world as the map and the passes of other plugins left it
-- and never the result of the grade: the screen copy drawn into the 'meter' target, a sixtieth
-- of the screen per side ('shadow/copy'), and read back from there. That is done eight times a
-- second at most, when the `update` of the effect has asked for a reading on the lazy tick. A
-- reading is how bright the view is to the eye, 0 for black and 1 for white: the average, over
-- the texels of the target (at most about a thousand of them, each one pixel of the screen), of
-- the luminance of the 8-bit levels, the middle of the picture counting twice as much as the
-- middle of an edge and the corners not at all. It is the level of the view as a whole: a patch
-- of sun on the floor of a cave hardly raises it, so the cave is brightened all the same and
-- the patch burns out, while a third of the view in the sun reads 0.3 or more however dark the
-- rest is, so that a roof over the player's head on a sunny square changes nothing.
--
-- **The stops.** A reading above 'adaptation_bright' calls for a darker picture at once, by 2.2
-- times the binary logarithm of the reading over it, in stops. A brighter picture is called for
-- by the darkness that lasts: the effect follows the readings at once when they rise and over
-- about a second and a half when they fall, and what it follows has to be below
-- 'adaptation_dark', by the same measure, so that a glance into a dark corner is not yet
-- darkness. In between nothing is called for. The picture moves at `light_adaptation_speed`
-- stops a second toward darker and at `dark_adaptation_speed` toward brighter, since an eye
-- takes longer to adapt to the dark, and at most 'adaptation_darken' stops down and
-- 'adaptation_brighten' stops up, both scaled by 'adaptation'.
--
-- **On a map with HDR lighting** the stops are the exposure of the engine itself: 2 to their
-- power is the goal of its tone mapping scale (`render.SetGoalToneMappingScale`), which the
-- pass sets on every frame while the effect is active and which the engine glides to within a
-- second. 0 stops is the lighting as the map stores it, and the engine's own automatic
-- exposure, which stays between half and twice that, rests meanwhile. The light of such a map
-- has a range far beyond white, so the exposure is real: a darker picture brings back what was
-- burnt out, and in a brighter one the sun on a cave floor goes far beyond white while a fire
-- next to it, which the map never lit brighter than white, does not. The meter then reads the
-- picture the exposure made, so the stops called for are added to the stops the engine shows,
-- and the exposure stops moving once the reading is between the two parameters again.
--
-- **On a map without it** the picture Specter reads has 8 bits per channel and nothing beyond
-- white, and the stops move the 'adaptation' layer instead, counted from the picture as it is:
--
-- * Stops above 0 are the 'exposure' of the grade, and its 'shoulder' as well (1 from a stop on):
--   the picture brightens, and what was bright already rolls off toward white and glows instead
--   of clipping to a flat white shape. Up to one stop nothing clips.
-- * Stops below 0 pull the 'midtones' of the grade down, half of their range per stop (so two
--   stops are the most), and leave the exposure alone: white stays white instead of turning
--   gray, the middle tones lose about a stop per stop and the shadows more than two. They are
--   also the 'bloom_exposure' of the bloom, so that less of the picture glows.
--
-- The layer is left alone while the stops it should show are within 0.04 of the ones it is
-- moving to, so that a still view computes nothing, and fades out over a second when the effect
-- stops. Either way the effect stops when its gate closes, 'adaptation' returns to 0 or the
-- local player leaves the game for the menu; the exposure of the engine is then the engine's
-- again.
--
-- The effect is allowed by the 'specter_adaptation' config and turned on and scaled by the
-- 'adaptation_effect' and 'adaptation_effect_strength' settings. Its parameters:
--
-- * 'adaptation' ('max', 0, 0 to 1, scaled): how far the picture follows the light: the part of
--   the two limits it may go.
-- * 'adaptation_dark' ('mix', 0.2, 0.02 to 0.95, passive): the reading below which the picture
--   brightens; lower leaves all but the darkest places alone.
-- * 'adaptation_bright' ('mix', 0.55, 0.05 to 1, passive): the reading above which the picture
--   darkens; 1 never darkens it.
-- * 'adaptation_brighten' ('mix', 1, 0 to 4, passive): the most stops the picture brightens.
-- * 'adaptation_darken' ('mix', 1, 0 to 4, passive): the most stops it darkens.
--
-- Its numbers in `Specter.defaults`: `light_adaptation_speed` and `dark_adaptation_speed`, the
-- stops the picture moves in a second toward darker and toward brighter.

const RealTime = RealTime
const math_abs = math.abs
const math_floor = math.floor
const math_log = math.log
const math_max = math.max
const math_min = math.min
const math_sqrt = math.sqrt
const capture_pixels = render.CapturePixels
const read_pixel = render.ReadPixel
const is_hdr_enabled = render.GetHDREnabled
const get_tone_mapping_scale = render.GetToneMappingScaleLinear
const set_goal_tone_mapping_scale = render.SetGoalToneMappingScale
const draw_pass = Shadow.draw_pass
const layer_id = 'adaptation'
const stops_per_log = 2.2 / math.log(2)
const inverse_log_2 = 1 / math.log(2)
const most_samples = 1024
const weight_falloff = 0.5
const midtones_per_stop = 0.5
const darkest_reading = 0.02
const fall = 0.08
const dead_band = 0.04
const release_time = 1
const longest_frame = 0.1
const inverse_255 = 1 / 255

local defaults = Specter.defaults
local values = Specter.values
local layer_values = { exposure = 0, shoulder = 0, midtones = 0, bloom_exposure = 0 }
local layer_options = { fade = 0 }

EFFECT.config = 'specter_adaptation'
EFFECT.setting = 'adaptation_effect'
EFFECT.strength = 'adaptation_effect_strength'
EFFECT.settings_order = 425
EFFECT.parameters = {
  adaptation = { default = 0, min = 0, max = 1, combine = 'max', scaled = true },
  adaptation_dark = { default = 0.2, min = 0.02, max = 0.95, combine = 'mix', passive = true },
  adaptation_bright = { default = 0.55, min = 0.05, max = 1, combine = 'mix', passive = true },
  adaptation_brighten = { default = 1, min = 0, max = 4, combine = 'mix', passive = true },
  adaptation_darken = { default = 1, min = 0, max = 4, combine = 'mix', passive = true }
}
EFFECT.defaults = {
  light_adaptation_speed = 2,
  dark_adaptation_speed = 0.5
}
EFFECT.order = 190
EFFECT.targets = { meter = 1 / 60 }
EFFECT.target = 'meter'
EFFECT.shader = 'shadow/copy'

--- Returns how bright the render target that is pushed is to the eye: the average of the
-- luminance of its 8-bit levels over a grid of at most about `most_samples` texels, weighted
-- toward the middle of the picture.
-- @param w [Number width of the target]
-- @param h [Number height of the target]
-- @return [Number 0 for black to 1 for white]
local function read_brightness(w, h)
  local step = math_max(math_floor(math_sqrt(w * h / most_samples) + 0.5), 1)
  local first = math_floor(step * 0.5)
  local sum, total = 0, 0

  capture_pixels()

  for y = first, h - 1, step do
    local from_middle_y = (y + 0.5) / h * 2 - 1

    for x = first, w - 1, step do
      local from_middle_x = (x + 0.5) / w * 2 - 1
      local weight = 1 - weight_falloff * (from_middle_x * from_middle_x + from_middle_y * from_middle_y)

      if weight > 0 then
        local r, g, b = read_pixel(x, y)

        sum += (0.2126 * r + 0.7152 * g + 0.0722 * b) * weight
        total += weight
      end
    end
  end

  return total > 0 ? sum / total * inverse_255 : 0
end

--- Draws the pass. On a map with HDR lighting, moves the exposure of the engine toward the
-- stops the last update called for, at the two speeds, and sets it as the goal of the tone
-- mapping scale, which lasts for one frame. When a reading was asked for, draws the screen copy
-- into the meter target, which is pushed, and reads the brightness back from it into
-- `self.reading`.
-- @param _values [Map final values]
-- @param material [IMaterial the material of the copy shader]
-- @param target [ITexture the meter target]
function EFFECT:draw(_values, material, target)
  local goal = self.goal

  if goal then
    local now = RealTime()
    local elapsed = math_min(now - (self.goal_time or now), longest_frame)
    local wanted = self.goal_to

    if goal < wanted then
      goal = math_min(goal + defaults.dark_adaptation_speed * elapsed, wanted)
    elseif goal > wanted then
      goal = math_max(goal - defaults.light_adaptation_speed * elapsed, wanted)
    end

    self.goal = goal
    self.goal_time = now

    set_goal_tone_mapping_scale(2 ^ goal)
  end

  if !self.metering then return end

  self.metering = false

  draw_pass(material)

  self.reading = read_brightness(target:Width(), target:Height())
end

--- Returns the stops the layer shows at a time.
-- @param effect [Map the effect]
-- @param now [Number RealTime of the moment]
-- @return [Number]
local function shown_stops(effect, now)
  local to = effect.stops_to or 0
  local length = effect.move_length or 0

  if length <= 0 then
    return to
  end

  local progress = math_min((now - effect.move_start) / length, 1)

  return effect.stops_from + (to - effect.stops_from) * progress
end

--- Stops the adaptation and forgets the readings, so that the next one starts from the picture
-- as it is: the layer fades out, if there is one, and the pass stops setting the exposure of the
-- engine.
-- @param effect [Map the effect]
local function release(effect)
  effect.metering = false
  effect.reading = nil
  effect.followed = nil
  effect.goal = nil
  effect.goal_to = nil
  effect.goal_time = nil
  effect.stops_to = nil
  effect.move_length = nil

  Specter:remove_layer(layer_id, release_time)
end

--- Returns the stops the readings call for: below 0 for a reading above the bright one, above 0
-- for a followed reading below the dark one, 0 otherwise.
-- @param reading [Number the last reading]
-- @param followed [Number the reading the effect follows, which falls slowly]
-- @return [Number]
local function called_stops(reading, followed)
  local dark, bright = values.adaptation_dark, values.adaptation_bright

  if reading > bright then
    return math_log(bright / reading) * stops_per_log
  elseif followed < dark then
    return math_log(dark / math_max(followed, darkest_reading)) * stops_per_log
  end

  return 0
end

--- Moves the exposure of the engine: the stops called for, added to the stops its tone mapping
-- scale shows, within the two limits, are where the pass takes its goal. The first call takes
-- the exposure over where the engine has it.
-- @param effect [Map the effect]
-- @param called [Number stops called for]
-- @param brighten [Number the most stops up]
-- @param darken [Number the most stops down]
local function move_engine(effect, called, brighten, darken)
  local shown = math_log(math_max(get_tone_mapping_scale().x, 0.001)) * inverse_log_2

  if !effect.goal then
    effect.goal = shown
    effect.goal_to = shown
  end

  if math_abs(called) >= dead_band then
    effect.goal_to = shown + called
  end

  effect.goal_to = math_max(math_min(effect.goal_to, brighten), -darken)
end

--- Moves the 'adaptation' layer to the stops called for, within the two limits: the exposure and
-- the shoulder above 0, the midtones and the exposure the bloom sees below.
-- @param effect [Map the effect]
-- @param called [Number stops called for]
-- @param brighten [Number the most stops up]
-- @param darken [Number the most stops down]
local function move_layer(effect, called, brighten, darken)
  local stops = math_max(math_min(called, brighten), -darken)

  if math_abs(stops - (effect.stops_to or 0)) < dead_band then return end

  local now = RealTime()
  local shown = shown_stops(effect, now)
  local speed = stops < shown ? defaults.light_adaptation_speed : defaults.dark_adaptation_speed
  local length = math_abs(stops - shown) / math_max(speed, 0.01)

  effect.stops_from = shown
  effect.stops_to = stops
  effect.move_start = now
  effect.move_length = length

  layer_values.exposure = math_max(stops, 0)
  layer_values.shoulder = math_min(math_max(stops, 0), 1)
  layer_values.midtones = math_max(math_min(stops, 0) * midtones_per_stop, -1)
  layer_values.bloom_exposure = math_min(stops, 0)
  layer_options.fade = length

  Specter:set_layer(layer_id, layer_values, layer_options)
end

--- Follows the light: takes the reading of the pass since the last tick, asks for the next one,
-- and moves the exposure of the engine, on a map with HDR lighting, or the 'adaptation' layer
-- by the stops the readings call for. Stops the adaptation while the passes of the effect are
-- not drawn or effects are not active, and starts it anew when the lighting of the map changes
-- its kind.
function EFFECT:update()
  local strength = values.adaptation or 0
  local engine = is_hdr_enabled()

  if !self.active or strength <= 0 or !Specter:effects_active() or engine != self.engine then
    release(self)

    self.engine = engine

    return
  end

  local reading = self.reading

  self.reading = nil
  self.metering = true

  if !reading then return end

  local followed = self.followed

  if followed and reading < followed then
    followed += (reading - followed) * fall
  else
    followed = reading
  end

  self.followed = followed

  local called = called_stops(reading, followed)
  local brighten, darken = values.adaptation_brighten * strength, values.adaptation_darken * strength

  if engine then
    move_engine(self, called, brighten, darken)
  else
    move_layer(self, called, brighten, darken)
  end
end
