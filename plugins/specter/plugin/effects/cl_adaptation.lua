--- The adaptation to light: the picture follows how bright the player's view is, as an eye does.
-- In a really dark place, a cave or a sewer, it brightens over several seconds until the place
-- reads clearly, and daylight seen from there is blinding; after a view full of bright light,
-- everything darker is very dark, and comes back only slowly. Between the two the picture is
-- left alone: a shack that stands in the sun and gets its light through the door is neither
-- dark enough to brighten nor is the sun at its door any brighter than outside. A look may make
-- it behave as the automatic exposure of a camera instead (see "The camera" below), and may add
-- a slow automatic white balance.
--
-- **The meter.** The effect has one pass, at order 190, before every other pass of Specter, so
-- that it meters the picture of the world as the map and the passes of other plugins left it
-- and never the result of the grade: the screen copy drawn into the 'meter' target, a sixtieth
-- of the screen per side ('shadow/copy'). That is done eight times a second at most, when the
-- `update` of the effect has asked for a reading on the lazy tick, and the copy is read back at
-- the start of the next frame, before anything of that frame is drawn (`EFFECT:read_back`), so
-- that a reading arrives one frame after the frame it meters. On one machine a read-back right
-- after the copy, in the frame that drew it, made that frame 11 to 30 ms longer, and a read-back
-- of the same copy at the start of the next frame, which held the same texels, about 2 ms longer:
-- as far as the measurements show, a read-back makes the processor wait until the graphics card
-- has finished everything queued so far, which at the start of a frame is only the frame just
-- finished, which the engine waits for anyway, and later in a frame also the world of that frame.
-- A copy that is not read in the frame right after it is never read (the effect released or
-- stopped in between, its target made again at another screen size, frames that went by undrawn).
-- A reading is how bright the view is to the eye, 0 for black and 1 for white: the average, over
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
-- darkness. In between nothing is called for. The stops move at `light_adaptation_speed`
-- stops a second toward darker and at `dark_adaptation_speed` toward brighter, since an eye
-- takes longer to adapt to the dark, and at most 'adaptation_darken' stops down and
-- 'adaptation_brighten' stops up, both scaled by 'adaptation'. 'adaptation_speed' multiplies the
-- two speeds and how fast the followed reading falls.
--
-- **On a map with HDR lighting** the stops are the exposure of the engine itself: 2 to their
-- power is the goal of its tone mapping scale (`render.SetGoalToneMappingScale`), which the
-- pass sets on every frame while the effect is active and which lasts for that frame. The engine
-- follows its goal over seconds, so the exposure of the eye follows the stops seconds behind. On
-- one map, at the default speeds with the limits of a stop up and half a stop down, a turn from a
-- dark place to a sky far brighter than the limits covered 1.3 of the 1.6 stops to the goal in six
-- seconds, and the turn back, a step of 1.25 stops, came within a tenth of the step of its goal
-- after about eight and a half seconds and within a hundredth of a stop after about fourteen and a
-- half. A higher 'adaptation_speed' takes off no more than the time the goal itself takes. 0 stops
-- is the lighting as the map stores it, and the engine's own automatic exposure, which stays
-- between half and twice that, rests meanwhile; once the pass sets nothing, it takes the goal back
-- and the scale glides on from where the effect left it. The light of such a map has a range far
-- beyond white, so the exposure is real: a darker picture brings back what was burnt out, and in a
-- brighter one the sun on a cave floor goes far beyond white while a fire next to it, which the
-- map never lit brighter than white, does not. The meter then reads the picture the exposure made,
-- so the stops called for are added to the stops the engine shows, and the exposure stops moving
-- once the reading is between the two parameters again (the camera below reads the scene instead).
--
-- **On a map without it** the picture Specter reads has 8 bits per channel and nothing beyond
-- white, and the stops move the 'adaptation' layer instead, counted from the picture as it is:
--
-- * Stops above 0 are the 'exposure' of the grade, and its 'shoulder' as well (1 from a stop on,
--   times 'adaptation_shoulder'): the picture brightens, and what was bright already rolls off
--   toward white and glows instead of clipping to a flat white shape. Up to one stop nothing
--   clips. With 'adaptation_shoulder' at 0 the brightened picture clips at white.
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
-- **The camera.** With 'adaptation_overshoot' above 0 the exposure moves the way a camera's
-- automatic exposure does: it passes its goal by that fraction of the step it takes and comes back,
-- once, at the speed of that direction but in a second at most, and rests. A move that goes on in
-- the same direction while the goal keeps moving (the darkness that lasts deepens) is one step,
-- counted from where it started, and its far end holds until the goal stops moving on. The
-- overshoot stays within the two limits. Otherwise the exposure moves again only when the goal is
-- `overshoot_tolerance` stops away from the one it aims at, so that a view whose readings jitter by
-- a few percent stays still and the exposure rests within that much of the goal. On a map with HDR
-- lighting the camera follows the scene and not the picture: each reading is taken back to the
-- scene by the stops of the scale the metered frame was drawn with, read before the pass resets or
-- sets anything, before it is followed (where the picture clips at white the scene reads darker
-- than it is), and the stops are called for by the picture that the goal the exposure aims at makes
-- of that scene. The goal then depends on the scene and on the goal before it, and not on what the
-- exposure shows on the way, so that the readings of the picture the overshoot makes start no other
-- move. The engine's glide would swallow such a move, so on every frame the pass draws the camera
-- resets the scale the engine goes on from to the exposure it computed
-- (`render.ResetToneMappingScale`) and then sets the goal to the same scale. The world of the frame
-- it does so in is drawn already and keeps its scale; the engine draws the next frame with exactly
-- the scale reset, so the player sees the move as it is computed, one frame late, and the way back
-- starts once the engine shows the far end of the overshoot (or a second after the exposure got
-- there). Each frame moves the exposure by the time since the frame before, a tenth of a second at
-- most, so below ten frames a second it moves slower than its pace. On a frame in which the pass
-- does not draw (the menu, a failed effect, its gate closed) it resets and sets nothing, and the
-- engine glides from the last scale it was given toward its own goal. On the first frame the pass
-- draws, and on the first frame it draws after any frame in which it did not draw (frames are
-- counted, not timed), the camera takes the scale that frame was drawn with, resets the scale to it
-- as it is and moves on from there with the next frame, so the picture goes on from where the
-- engine left it. Once it resets the scale no more (the effect stops, or 'adaptation_overshoot'
-- returns to 0 and the eye goes on from where the camera left the exposure), the engine goes on
-- from the scale it was reset to last: the next frame is drawn with that scale, and from there the
-- scale glides toward the engine's own goal, or the eye's, by a share of what is left on each
-- frame, as it glides to any goal, so nothing jumps. 'adaptation_dark' and 'adaptation_bright' set
-- to the same reading make the exposure steer every view to that one level.
--
-- **The white balance.** With 'adaptation_white_balance' above 0 the meter also reads the
-- average color of the same texels, in linear light, and the effect takes that share of the
-- cast it shows away, as if the view were gray on average: each channel below the brightest is
-- raised by its 'multiply_color' in the 'adaptation_white_balance' layer, which the effect owns
-- as it owns the 'adaptation' layer, the whole correction scaled down so that no channel is
-- raised by more than `white_balance_limit` stops (a strong cast is taken away in part, along the
-- same direction), and the 'exposure' of the layer takes the luminance of that gain back, so
-- that a gray keeps its brightness. The meter reads the picture before the grade,
-- so the exposure never sees the correction. The layer fades to each correction it is given
-- over `white_balance_time` seconds, so that a cast drifts away over seconds after the light
-- changes; a correction that differs by less than 0.02 stops from the last one it was given, and a
-- view that reads below 0.02, change nothing. 'multiply_color' combines by 'add', so the gain adds
-- to a 'multiply_color' of the look or of another layer instead of multiplying it, and the sum
-- stops at 255: at the default limit a channel raised under a 'multiply_color' of 40 comes out
-- about 4 percent darker than the product would make it, under 150 about 11 percent, and under
-- 255, where the gain is lost, 29 percent.
--
-- The effect is allowed by the 'specter_adaptation' config and turned on and scaled by the
-- 'adaptation_effect' and 'adaptation_effect_strength' settings. Its parameters:
--
-- * 'adaptation' ('max', 0, 0 to 1, scaled): how far the picture follows the light: the part of
--   the two limits it may go, and of the white balance.
-- * 'adaptation_dark' ('mix', 0.2, 0.02 to 0.95, passive): the reading below which the picture
--   brightens; lower leaves all but the darkest places alone.
-- * 'adaptation_bright' ('mix', 0.55, 0.05 to 1, passive): the reading above which the picture
--   darkens; 1 never darkens it.
-- * 'adaptation_brighten' ('mix', 1, 0 to 4, passive): the most stops the picture brightens.
-- * 'adaptation_darken' ('mix', 1, 0 to 4, passive): the most stops it darkens.
-- * 'adaptation_speed' ('mix', 1, 0.25 to 8, passive): how many times faster than the two
--   speeds the picture moves, both ways, and how many times faster the darkness that lasts is
--   believed; 3 brings a step of a stop and a half into the light in about half a second and one
--   into the dark in about a second and a half, except for the eye's exposure on a map with HDR
--   lighting, which follows the engine's glide and takes seconds longer (see above).
-- * 'adaptation_overshoot' ('mix', 0, 0 to 0.5, passive): the fraction of its step by which the
--   exposure passes its goal before it settles; 0 stops at the goal, 0.2 is the visible swing of
--   a camera. Where 'adaptation_dark' and 'adaptation_bright' leave no band between them, the goal
--   can move a little while the exposure is on its way, and the exposure then passes the goal it
--   rests at by more than the fraction (measured once: 0.3 of the step for 0.2).
-- * 'adaptation_shoulder' ('mix', 1, 0 to 1, passive): how much of the shoulder the brightening
--   brings on a map without HDR lighting; 0 lets the brightened highlights clip at white.
-- * 'adaptation_white_balance' ('mix', 0, 0 to 1, passive): the share of the color cast of the
--   view the white balance takes away; 0 reads and sets nothing, 0.5 halves a cast.
--
-- Its numbers in `Specter.defaults`: `light_adaptation_speed` and `dark_adaptation_speed`, the
-- stops the picture moves in a second toward darker and toward brighter (2 and 0.5; times
-- 'adaptation_speed', 0.01 at least); `overshoot_tolerance`, the stops the goal of an exposure
-- with an overshoot moves before the exposure moves again (0.2; 0.04 at least, the band within
-- which a goal changes nothing); `white_balance_time`, the seconds a change of the white balance
-- takes (4; below 0 counts as 0); and `white_balance_limit`, the most stops a channel is raised by
-- it (0.5; held to 0 to 1, since below 0 the correction would strengthen the cast and above a
-- stop the 'multiply_color' channel stops at 255 while the exposure that keeps a gray goes on).

const RealTime = RealTime
const FrameNumber = FrameNumber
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
const reset_tone_mapping_scale = render.ResetToneMappingScale
const draw_pass = Shadow.draw_pass
const layer_id = 'adaptation'
const balance_layer_id = 'adaptation_white_balance'
const stops_per_log = 2.2 / math_log(2)
const inverse_log_2 = 1 / math_log(2)
const inverse_gamma = 1 / 2.2
const most_samples = 1024
const weight_falloff = 0.5
const midtones_per_stop = 0.5
const darkest_reading = 0.02
const fall = 0.08
const dead_band = 0.04
const creep = 0.01
const balance_band = 0.02
const release_time = 1
const longest_return = 1
const slowest_pace = 0.01
const longest_frame = 0.1
const inverse_255 = 1 / 255
const linear_levels = {}

for level = 0, 255 do
  linear_levels[level] = (level * inverse_255) ^ 2.2
end

local defaults = Specter.defaults
local values = Specter.values
local layers = Specter.layers
local layer_values = { exposure = 0, shoulder = 0, midtones = 0, bloom_exposure = 0 }
local layer_options = { fade = 0 }
local balance_color = { r = 0, g = 0, b = 0 }
local balance_values = { multiply_color = balance_color, exposure = 0 }
local balance_options = { fade = 0 }

EFFECT.config = 'specter_adaptation'
EFFECT.setting = 'adaptation_effect'
EFFECT.strength = 'adaptation_effect_strength'
EFFECT.settings_order = 425
EFFECT.parameters = {
  adaptation = { default = 0, min = 0, max = 1, combine = 'max', scaled = true },
  adaptation_dark = { default = 0.2, min = 0.02, max = 0.95, combine = 'mix', passive = true },
  adaptation_bright = { default = 0.55, min = 0.05, max = 1, combine = 'mix', passive = true },
  adaptation_brighten = { default = 1, min = 0, max = 4, combine = 'mix', passive = true },
  adaptation_darken = { default = 1, min = 0, max = 4, combine = 'mix', passive = true },
  adaptation_speed = { default = 1, min = 0.25, max = 8, combine = 'mix', passive = true },
  adaptation_overshoot = { default = 0, min = 0, max = 0.5, combine = 'mix', passive = true },
  adaptation_shoulder = { default = 1, min = 0, max = 1, combine = 'mix', passive = true },
  adaptation_white_balance = { default = 0, min = 0, max = 1, combine = 'mix', passive = true }
}
EFFECT.defaults = {
  light_adaptation_speed = 2,
  dark_adaptation_speed = 0.5,
  overshoot_tolerance = 0.2,
  white_balance_time = 4,
  white_balance_limit = 0.5
}
EFFECT.order = 190
EFFECT.targets = { meter = 1 / 60 }
EFFECT.target = 'meter'
EFFECT.shader = 'shadow/copy'

--- Returns the stops the tone mapping scale of the engine shows.
-- @return [Number]
local function engine_stops()
  return math_log(math_max(get_tone_mapping_scale().x, 0.001)) * inverse_log_2
end

--- Makes the engine draw the next frame with a tone mapping scale. The reset sets the scale the
-- engine goes on from; the world of the frame, drawn already, keeps the scale it was drawn with.
-- The goal, which lasts for the frame and which the engine glides to from the start of the next
-- one, is set after it to the same scale, so that the next frame is drawn with exactly that scale.
-- @param scale [Number]
local function drive_scale(scale)
  reset_tone_mapping_scale(scale)
  set_goal_tone_mapping_scale(scale)
end

--- Reads the render target that is pushed into the reading of an effect: how bright it is to the
-- eye, the average of the luminance of its 8-bit levels over a grid of at most about
-- `most_samples` texels, weighted toward the middle of the picture, from 0 for black to 1 for
-- white. While the effect balances the white, also the average of each channel over the same
-- texels with the same weights, in linear light, into `red`, `green` and `blue`.
-- @param effect [Map the effect]
-- @param w [Number width of the target]
-- @param h [Number height of the target]
local function read_meter(effect, w, h)
  local step = math_max(math_floor(math_sqrt(w * h / most_samples) + 0.5), 1)
  local first = math_floor(step * 0.5)
  local balancing = effect.balancing
  local sum, total = 0, 0
  local red, green, blue = 0, 0, 0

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

        if balancing then
          red += linear_levels[r] * weight
          green += linear_levels[g] * weight
          blue += linear_levels[b] * weight
        end
      end
    end
  end

  effect.reading = total > 0 ? sum / total * inverse_255 : 0

  if balancing and total > 0 then
    effect.red, effect.green, effect.blue = red / total, green / total, blue / total
  end
end

--- Draws the pass. On a map with HDR lighting, moves the exposure toward the stops the last update
-- called for, at the speeds the update gave, by the time since the last frame it drew (a tenth of
-- a second at most), and sets it as the goal of the engine's tone mapping scale, which lasts for
-- one frame. While the update drives the scale (`self.driving`, an exposure that overshoots), resets
-- the scale the engine goes on from to it before that goal (`drive_scale`), so that the engine
-- draws the next frame with exactly that exposure; on the first frame it does so, and on a frame
-- whose number does not follow the last one it drew in (`self.drawn_frame`), the exposure is the
-- scale the engine shows and does not move in that frame. When a reading was asked for, draws the
-- screen copy into the meter target, which is pushed, and asks for it to be read back at the start
-- of the next frame (`EFFECT:read_back`); on such a map, while 'adaptation_overshoot' is above 0,
-- first keeps the stops of the scale the frame was drawn with, before anything is reset or set, in
-- `self.copy_stops`, whether the exposure has a goal yet or not, and otherwise keeps none there.
-- @param _values [Map final values]
-- @param material [IMaterial the material of the copy shader]
-- @param _target [ITexture the meter target]
function EFFECT:draw(_values, material, _target)
  if self.metering then
    self.copy_stops = self.engine and values.adaptation_overshoot > 0 ? engine_stops() : nil
  end

  local goal = self.goal

  if goal then
    local now = RealTime()
    local last = self.goal_time or now
    local driving = self.driving

    if driving then
      local frame = FrameNumber()
      local drawn = self.drawn_frame

      if !drawn or frame > drawn + 1 then
        goal = engine_stops()
        last = now
      end

      self.drawn_frame = frame
    end

    local elapsed = math_min(now - last, longest_frame)
    local wanted = self.goal_to

    if goal < wanted then
      goal = math_min(goal + self.rise_speed * elapsed, wanted)
    elseif goal > wanted then
      goal = math_max(goal - self.fall_speed * elapsed, wanted)
    end

    self.goal = goal
    self.goal_time = now

    local scale = 2 ^ goal

    if driving then
      drive_scale(scale)
    else
      set_goal_tone_mapping_scale(scale)
    end
  end

  if !self.metering then return end

  self.metering = false

  draw_pass(material)
  Specter:request_read_back(self, 'meter')
end

--- Reads the copy the pass drew into the meter target in the frame before, at the start of this
-- frame, with the target pushed: into `self.reading` and, while the effect balances the white, the
-- three color averages, as `read_meter` does, and together with it, into `self.reading_stops`, the
-- stops the pass kept for that copy (nil when it kept none).
-- @param target [ITexture the meter target]
function EFFECT:read_back(target)
  read_meter(self, target:Width(), target:Height())

  self.reading_stops, self.copy_stops = self.copy_stops, nil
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

--- Forgets the move of an exposure that overshoots.
-- @param effect [Map the effect]
local function forget_hunt(effect)
  effect.rest = nil
  effect.peak = nil
  effect.origin = nil
  effect.phase = nil
  effect.reached = nil
  effect.aimed = nil
  effect.creeping = false
end

--- Forgets the white balance and fades the 'adaptation_white_balance' layer out, also one that an
-- earlier load of this file set.
-- @param effect [Map the effect]
local function drop_balance(effect)
  effect.balanced = false
  effect.balance_red, effect.balance_green, effect.balance_blue = nil, nil, nil

  if layers[balance_layer_id] then
    Specter:remove_layer(balance_layer_id, release_time)
  end
end

--- Stops the adaptation and forgets the readings, so that the next one starts from the picture
-- as it is: a copy that waits to be read back is not read, so that no reading arrives after it; the
-- layer and the white balance fade out, if there are any, and the pass stops resetting and setting
-- the exposure of the engine, which goes on from the scale it was last given (after the camera, the
-- next frame is drawn with the scale it reset last) and glides from there toward its own goal
-- without a jump.
-- @param effect [Map the effect]
local function release(effect)
  effect.metering = false
  effect.reading = nil
  effect.followed = nil
  effect.goal = nil
  effect.goal_to = nil
  effect.goal_time = nil
  effect.reading_stops = nil
  effect.copy_stops = nil
  effect.driving = false
  effect.drawn_frame = nil
  effect.stops_to = nil
  effect.move_length = nil

  forget_hunt(effect)

  Specter:cancel_read_back(effect)
  Specter:remove_layer(layer_id, release_time)

  effect.balancing = false
  effect.red = nil

  drop_balance(effect)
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

--- Aims an exposure that overshoots at a goal: starts a move from where it shows, or, while it
-- moves on to the far end of a move in the same direction, takes the move further from where it
-- started. The far end is the goal plus the overshoot of the whole step, within the limits. A
-- goal closer than `overshoot_tolerance` stops (the dead band at least) to the one it rests at,
-- or closer than the dead band to the one it moves on to, changes nothing. Notes in `creeping`
-- whether the goal still moves on in the direction of the step, by 0.01 stops or more since the
-- last call, so that the far end holds until it stops.
-- @param effect [Map the effect]
-- @param rest [Number stops of the goal, within the limits]
-- @param shown [Number stops shown]
-- @param brighten [Number the most stops up]
-- @param darken [Number the most stops down]
-- @return [Boolean whether the move changed]
local function aim(effect, rest, shown, brighten, darken)
  local current = effect.rest

  if current == nil then
    current = shown
    effect.rest = shown
  end

  local origin = effect.origin
  local onward = effect.phase == 1 and (rest - origin) * (current - origin) > 0
  local band = onward ? dead_band : math_max(defaults.overshoot_tolerance, dead_band)
  local last = effect.aimed or rest

  effect.aimed = rest
  effect.creeping = onward and (rest - last) * (current - origin) > 0 and math_abs(rest - last) >= creep

  if math_abs(rest - current) < band then
    return false
  end

  if !onward then
    origin = shown
    effect.origin = shown
  end

  effect.rest = rest
  effect.peak = math_max(math_min(rest + (rest - origin) * values.adaptation_overshoot, brighten), -darken)
  effect.phase = 1
  effect.reached = nil

  return true
end

--- Returns the stops a second the exposure moves at toward darker or toward brighter.
-- @param darker [Boolean whether it moves toward darker]
-- @param speed [Number how many times faster than the defaults it moves]
-- @return [Number 0.01 or more]
local function pace_toward(darker, speed)
  local pace = darker ? defaults.light_adaptation_speed : defaults.dark_adaptation_speed

  pace *= speed

  return math_max(pace, slowest_pace)
end

--- Returns the stops a second an exposure that overshoots goes back at, from the far end of its
-- move to its goal: the speed of that direction, or faster, so that it takes a second at most.
-- @param rest [Number stops of the goal]
-- @param peak [Number stops of the far end]
-- @param speed [Number how many times faster than the defaults it moves]
-- @return [Number]
local function return_pace(rest, peak, speed)
  return math_max(pace_toward(rest < peak, speed), math_abs(peak - rest) / longest_return)
end

--- Moves the exposure of the engine: the stops called for, added to the stops its tone mapping
-- scale shows, within the two limits, are where the pass takes its goal. The first call takes
-- the exposure over where the engine has it.
-- @param effect [Map the effect]
-- @param called [Number stops called for]
-- @param brighten [Number the most stops up]
-- @param darken [Number the most stops down]
-- @param shown [Number stops the engine shows]
local function follow_engine(effect, called, brighten, darken, shown)
  if math_abs(called) >= dead_band then
    effect.goal_to = shown + called
  end

  effect.goal_to = math_max(math_min(effect.goal_to, brighten), -darken)
end

--- Moves the exposure of the engine as a camera's: aims it at the stops called for by the picture
-- that the goal it aims at (or, before the first move, the stops the engine shows) makes of the
-- scene, and once the engine shows the far end of the move (or a second after the exposure got
-- there), sends it back at the pace `return_pace` gives. The pass resets the scale along the way.
-- @param effect [Map the effect]
-- @param reading [Number the last reading, taken back to the scene]
-- @param followed [Number the reading the effect follows, taken back to the scene]
-- @param brighten [Number the most stops up]
-- @param darken [Number the most stops down]
-- @param shown [Number stops the engine shows]
-- @param speed [Number how many times faster than the defaults it moves]
local function hunt_engine(effect, reading, followed, brighten, darken, shown, speed)
  local base = effect.rest ?? shown
  local level = 2 ^ (base * inverse_gamma)
  local rest = math_max(math_min(base + called_stops(reading * level, followed * level), brighten), -darken)

  if aim(effect, rest, shown, brighten, darken) then
    effect.goal_to = effect.peak
    effect.rise_speed = pace_toward(false, speed)
    effect.fall_speed = pace_toward(true, speed)

    return
  end

  local phase = effect.phase

  if !phase or effect.creeping or effect.goal != effect.goal_to then return end

  local now = RealTime()
  local reached = effect.reached or now

  effect.reached = reached

  local far = phase == 1 ? effect.peak : effect.rest

  if math_abs(shown - far) >= dead_band and now - reached < release_time then return end

  if phase == 2 then
    effect.phase = nil

    return
  end

  local pace = return_pace(effect.rest, effect.peak, speed)

  effect.phase = 2
  effect.goal_to = effect.rest
  effect.rise_speed = pace
  effect.fall_speed = pace
  effect.reached = nil
end

--- Moves the exposure of the engine, on a map with HDR lighting, by the stops the readings call
-- for: as an eye, which sets the goal of the scale and leaves the engine to glide to it, or as a
-- camera's while 'adaptation_overshoot' is above 0, when the readings are those of the scene and
-- the pass resets the scale itself on every frame, taking it over from the engine on the first
-- frame. The first call takes the exposure over where the engine has it.
-- @param effect [Map the effect]
-- @param reading [Number the last reading]
-- @param followed [Number the reading the effect follows]
-- @param brighten [Number the most stops up]
-- @param darken [Number the most stops down]
-- @param speed [Number how many times faster than the defaults it moves]
local function move_engine(effect, reading, followed, brighten, darken, speed)
  local shown = engine_stops()
  local driving = values.adaptation_overshoot > 0

  if !effect.goal then
    effect.goal = shown
    effect.goal_to = shown
    effect.rise_speed = pace_toward(false, speed)
    effect.fall_speed = pace_toward(true, speed)
  end

  if driving and !effect.driving then
    effect.goal_to = shown
  end

  effect.driving = driving

  if driving then
    hunt_engine(effect, reading, followed, brighten, darken, shown, speed)

    return
  end

  if effect.rest then
    effect.goal_to = effect.rest

    forget_hunt(effect)
  end

  effect.rise_speed = pace_toward(false, speed)
  effect.fall_speed = pace_toward(true, speed)

  follow_engine(effect, called_stops(reading, followed), brighten, darken, shown)
end

--- Fades the 'adaptation' layer from the stops it shows to others: the exposure and the shoulder
-- above 0, the midtones and the exposure the bloom sees below.
-- @param effect [Map the effect]
-- @param stops [Number stops to show]
-- @param shown [Number stops shown]
-- @param length [Number seconds of the fade]
-- @param now [Number RealTime of the moment]
local function fade_layer(effect, stops, shown, length, now)
  effect.stops_from = shown
  effect.stops_to = stops
  effect.move_start = now
  effect.move_length = length

  layer_values.exposure = math_max(stops, 0)
  layer_values.shoulder = math_min(math_max(stops, 0), 1) * values.adaptation_shoulder
  layer_values.midtones = math_max(math_min(stops, 0) * midtones_per_stop, -1)
  layer_values.bloom_exposure = math_min(stops, 0)
  layer_options.fade = length

  Specter:set_layer(layer_id, layer_values, layer_options)
end

--- Returns the seconds the layer takes from the stops it shows to others, at the speed of the
-- direction.
-- @param stops [Number stops to show]
-- @param shown [Number stops shown]
-- @param speed [Number how many times faster than the defaults it moves]
-- @return [Number]
local function fade_length(stops, shown, speed)
  return math_abs(stops - shown) / pace_toward(stops < shown, speed)
end

--- Moves the 'adaptation' layer as a camera's exposure: aims it at the stops called for, and once
-- its fade to the far end of the move is over, fades it back to the goal at the pace
-- `return_pace` gives.
-- @param effect [Map the effect]
-- @param stops [Number stops called for, within the limits]
-- @param brighten [Number the most stops up]
-- @param darken [Number the most stops down]
-- @param speed [Number how many times faster than the defaults it moves]
local function hunt_layer(effect, stops, brighten, darken, speed)
  local now = RealTime()
  local shown = shown_stops(effect, now)

  if aim(effect, stops, shown, brighten, darken) then
    local peak = effect.peak

    fade_layer(effect, peak, shown, fade_length(peak, shown, speed), now)

    return
  end

  local phase = effect.phase

  if !phase or effect.creeping or now < effect.move_start + effect.move_length then return end

  if phase == 2 then
    effect.phase = nil

    return
  end

  effect.phase = 2

  local rest = effect.rest

  fade_layer(effect, rest, shown, math_abs(rest - shown) / return_pace(rest, shown, speed), now)
end

--- Moves the 'adaptation' layer to the stops called for, within the two limits: as an eye, or as
-- a camera's exposure while 'adaptation_overshoot' is above 0.
-- @param effect [Map the effect]
-- @param called [Number stops called for]
-- @param brighten [Number the most stops up]
-- @param darken [Number the most stops down]
-- @param speed [Number how many times faster than the defaults it moves]
local function move_layer(effect, called, brighten, darken, speed)
  local stops = math_max(math_min(called, brighten), -darken)

  if values.adaptation_overshoot > 0 then
    hunt_layer(effect, stops, brighten, darken, speed)

    return
  end

  forget_hunt(effect)

  if math_abs(stops - (effect.stops_to or 0)) < dead_band then return end

  local now = RealTime()
  local shown = shown_stops(effect, now)

  fade_layer(effect, stops, shown, fade_length(stops, shown, speed), now)
end

--- Returns the stops a channel is raised by to take a share of the cast of the view away.
-- @param channel [Number the average of the channel in linear light]
-- @param brightest [Number the average of the brightest channel]
-- @param share [Number 0 to 1]
-- @return [Number 0 or more]
local function raise_stops(channel, brightest, share)
  return math_log(brightest / math_max(channel, 0.0001)) * inverse_log_2 * share
end

--- Balances the white from the colors of the last reading: fades the 'adaptation_white_balance'
-- layer to the correction they call for when it differs from the one shown, or takes it away while
-- the share is 0.
-- @param effect [Map the effect]
-- @param share [Number the share of the cast to take away]
-- @param reading [Number the last reading]
local function balance_white(effect, share, reading)
  effect.balancing = share > 0

  if !effect.balancing then
    drop_balance(effect)

    return
  end

  local red, green, blue = effect.red, effect.green, effect.blue

  effect.red = nil

  if !red or reading < darkest_reading then return end

  local brightest = math_max(red, green, blue)
  local raise_red = raise_stops(red, brightest, share)
  local raise_green = raise_stops(green, brightest, share)
  local raise_blue = raise_stops(blue, brightest, share)
  local limit = math_min(math_max(defaults.white_balance_limit, 0), 1)
  local cap = limit / math_max(raise_red, raise_green, raise_blue, limit, 0.0001)

  raise_red *= cap
  raise_green *= cap
  raise_blue *= cap

  if effect.balanced and math_abs(raise_red - effect.balance_red) < balance_band
  and math_abs(raise_green - effect.balance_green) < balance_band
  and math_abs(raise_blue - effect.balance_blue) < balance_band then
    return
  end

  local gain_red, gain_green, gain_blue = 2 ^ raise_red, 2 ^ raise_green, 2 ^ raise_blue

  effect.balanced = true
  effect.balance_red, effect.balance_green, effect.balance_blue = raise_red, raise_green, raise_blue
  balance_color.r = (gain_red - 1) * 255
  balance_color.g = (gain_green - 1) * 255
  balance_color.b = (gain_blue - 1) * 255
  balance_values.exposure = -math_log(0.2126 * gain_red + 0.7152 * gain_green + 0.0722 * gain_blue) * inverse_log_2
  balance_options.fade = math_max(defaults.white_balance_time, 0)

  Specter:set_layer(balance_layer_id, balance_values, balance_options)
end

--- Follows the light: takes the reading that arrived since the last tick, with the stops kept for
-- its copy, asks for the next one, and moves the exposure of the engine, on a map with HDR
-- lighting, or the 'adaptation' layer by the stops the readings call for, and balances the white.
-- An update that runs while a copy waits to be read back, after the pass that drew it and before
-- the next frame starts, as at eight frames a second or fewer, finds no reading of it, leaves the
-- copy and its stops alone and asks for the next reading all the same: the waiting copy is read at
-- the start of the next frame, before the pass draws the next one, and the update after takes its
-- reading together with the stops kept for its copy. On a map with HDR lighting, while
-- 'adaptation_overshoot' is above 0, the reading is taken back to the scene by the stops of the
-- scale its frame was drawn with before it is followed, and a reading of a frame drawn while it
-- was 0, which kept no stops, is left out. Stops the adaptation while the passes of the effect are
-- not drawn or effects are not active, and starts it again when the lighting of the map changes its
-- kind.
function EFFECT:update()
  local strength = values.adaptation or 0
  local hdr = is_hdr_enabled()

  if !self.active or strength <= 0 or !Specter:effects_active() or hdr != self.engine then
    release(self)

    self.engine = hdr

    return
  end

  local reading = self.reading
  local measured = self.reading_stops

  self.reading = nil
  self.reading_stops = nil
  self.metering = true

  if !reading then return end

  local follows_scene = hdr and values.adaptation_overshoot > 0

  if follows_scene and !measured then return end

  local speed = values.adaptation_speed
  local metered = reading
  local followed = self.followed

  if follows_scene then
    reading *= 2 ^ (-measured * inverse_gamma)
  end

  if follows_scene != self.follows_scene then
    followed = nil
  end

  if followed and reading < followed then
    followed += (reading - followed) * math_min(fall * speed, 1)
  else
    followed = reading
  end

  self.followed = followed
  self.follows_scene = follows_scene

  local brighten, darken = values.adaptation_brighten * strength, values.adaptation_darken * strength

  if hdr then
    move_engine(self, reading, followed, brighten, darken, speed)
  else
    move_layer(self, called_stops(reading, followed), brighten, darken, speed)
  end

  balance_white(self, values.adaptation_white_balance * strength, metered)
end

--- Takes the layers of the effect away when an error stops it and forgets the exposure it set; the
-- pass is not drawn again, so the exposure of the engine is the engine's: it goes on from the last
-- scale the pass gave it and glides from there toward its own goal without a jump.
function EFFECT:stop()
  release(self)
end
