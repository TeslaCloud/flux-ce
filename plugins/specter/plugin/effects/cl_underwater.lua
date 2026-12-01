--- The underwater picture: while the view of the local player is under water, the picture turns
-- murky and green-blue, loses saturation and contrast toward the color of the water, wobbles,
-- blurs softly and shows faint caustics. Its pass ('specter/underwater',
-- `shaders/underwater_ps20b.hlsl`) is drawn at order 200, before the bloom and the grade so that
-- both apply to it. The `update` of the effect looks the water level up on the lazy tick and sets
-- the 'underwater' layer ('underwater', 'refraction' and 'blur'), which fades in and out at
-- `submerge_speed`, so that it starts to fade at most an eighth of a second after the view enters
-- or leaves the water.
--
-- The effect is allowed by the 'specter_underwater' config and turned on and scaled (up to 200
-- percent) by the 'underwater_effect' and 'underwater_effect_strength' settings. Its parameters:
--
-- * 'underwater' ('max', 0, 0 to 1, scaled): how far the view is submerged: the light the water
--   absorbs, the loss of saturation and contrast toward the water color and the caustics.
-- * 'underwater_tint' ('mix', Color(40, 90, 85), passive): the color of the water: the picture
--   turns toward it, and the light the water passes follows the square root of the ratios of its
--   channels in linear light, so that its strongest channel passes whole (red passes 41 percent
--   at the default).
-- * 'refraction' ('max', 0, 0 to 1, free): how far the picture wobbles, 0.05 of the screen height
--   per unit.
-- * 'blur' ('max', 0, 0 to 10, free): how far the picture is blurred, two pixels of a 1080p picture
--   per unit.
--
-- 'refraction' and 'blur' are free: the gate and the strength of the effect leave them alone, and
-- the layer of the effect scales them by the player's strength itself. Another plugin may set them
-- without the submersion for a wobble and a blur that keep the colors (a drug, a concussion), and
-- they are drawn whatever the gate: while the player has the underwater effect turned off, the
-- server's config is off or a handler of ShouldApplyScreenEffect vetoes it, the pass still draws
-- while either differs from 0, with 'underwater' neutral, so that the picture wobbles and blurs
-- without the tint of the water. Only the 'specter_enabled' config stops it.
--
-- The picture is scaled toward its center by the reach of the wobble and of the blur, so that no
-- read leaves it: vertically by 1 - 2 * (0.05 * refraction + 0.0013 * blur + half a texel),
-- horizontally by the same with the wobble and the blur taken over the aspect ratio. That
-- magnifies it by 1.8 percent vertically at 1080p for the underwater layer at full strength (3.5
-- at 200 percent), as water does, and by up to 14.5 percent for a 'refraction' of 1 with a 'blur'
-- of 10. The wobble and the caustics move with the time, the only constant sent on every frame,
-- and only while either is drawn.
--
-- Its numbers in `Specter.defaults`: `submerge_speed`, how much of the effect fades in or out in
-- a second, and `refraction` and `blur`, the distortion and the blur under water at full strength.

const RealTime = RealTime
const ScrW = ScrW
const ScrH = ScrH
const GetViewEntity = GetViewEntity
const math_max = math.max
const math_sqrt = math.sqrt
const linear_color = Shadow.linear_color
const set_constants = Shadow.set_constants
const reference_height = 1080
const wobble_scale = 0.05
const blur_scale = 2
const motion_period = 60

local defaults = Specter.defaults
local packed = {}
local tint_memo = {}
local layer_values = { underwater = 1, refraction = 0, blur = 0 }
local layer_options = { fade = 0 }

for i = 1, 16 do
  packed[i] = 0
end

EFFECT.config = 'specter_underwater'
EFFECT.setting = 'underwater_effect'
EFFECT.strength = 'underwater_effect_strength'
EFFECT.max_strength = 200
EFFECT.settings_order = 700
EFFECT.parameters = {
  underwater = { default = 0, min = 0, max = 1, combine = 'max', scaled = true },
  underwater_tint = { default = Color(40, 90, 85), combine = 'mix', passive = true },
  refraction = { default = 0, min = 0, max = 1, combine = 'max', free = true },
  blur = { default = 0, min = 0, max = 10, combine = 'max', free = true }
}
EFFECT.defaults = {
  submerge_speed = 4,
  refraction = 0.1,
  blur = 2.5
}
EFFECT.order = 200
EFFECT.shader = 'specter/underwater'

--- Checks whether the view of the local player is under water.
-- @return [Boolean]
local function is_submerged()
  local client = PLAYER

  return client:WaterLevel() >= 3 and GetViewEntity() == client
end

--- Sets the 'underwater' layer while the view of the local player is under water, and fades it
-- out when it is not.
function EFFECT:update()
  local fade = 1 / math_max(defaults.submerge_speed, 0.01)

  if !Specter:is_effect_enabled('underwater') or !Specter:effects_active() or !is_submerged() then
    Specter:remove_layer('underwater', fade)

    return
  end

  local strength = Specter:get_effect_strength('underwater')

  layer_values.refraction = defaults.refraction * strength
  layer_values.blur = defaults.blur * strength
  layer_options.fade = fade

  Specter:set_layer('underwater', layer_values, layer_options)
end

--- Takes the 'underwater' layer away at once when an error stops the effect.
function EFFECT:stop()
  Specter:remove_layer('underwater')
end

--- Computes the constants from the final values and the screen size (c11 to c14 in order): the
-- submersion, the phase, the shift of the wobble in u and v; the scale of the picture about its
-- center and the reach of the blur in u and v; the light the water passes per channel and the
-- aspect ratio; the water color in perceptual space.
-- @param values [Map final values]
function EFFECT:prepare(values)
  local w, h = ScrW(), ScrH()
  local shift = values.refraction * wobble_scale
  local shift_x, shift_y = shift * h / w, shift
  local radius = values.blur * blur_scale * h / reference_height
  local reach_x, reach_y = radius / w, radius / h
  local margin_x, margin_y = shift_x + reach_x * 0.7, shift_y + reach_y * 0.7
  local r, g, b = linear_color(tint_memo, values.underwater_tint)
  local pr, pg, pb = math_sqrt(r), math_sqrt(g), math_sqrt(b)
  local strongest = math_max(pr, pg, pb)
  local c = packed

  if margin_x > 0 or margin_y > 0 then
    margin_x += 0.5 / w
    margin_y += 0.5 / h
  end

  c[1] = values.underwater
  c[3], c[4] = shift_x, shift_y
  c[5], c[6] = 1 - 2 * margin_x, 1 - 2 * margin_y
  c[7], c[8] = reach_x, reach_y
  c[9], c[10], c[11] = pr / strongest, pg / strongest, pb / strongest
  c[12] = w / h
  c[13], c[14], c[15] = pr, pg, pb
end

--- Sends the constants, with the phase of the motion while the picture wobbles or shows
-- caustics.
-- @param material [IMaterial]
function EFFECT:constants(material)
  local c = packed

  if c[1] > 0 or c[3] > 0 then
    c[2] = RealTime() % motion_period / motion_period
  end

  set_constants(material, c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], c[10], c[11], c[12], c[13],
    c[14], c[15], c[16])
end
