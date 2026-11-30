--- The bloom: lamps, windows, muzzle flashes and the sun glow, so that they read as light against
-- a darker scene. Two passes at order 250, before the grade: the bright pass ('specter/bright',
-- `shaders/bright_ps20b.hlsl`) draws the bright parts of the screen copy into the 'glow' target, a
-- quarter of the screen per side, and the blur step blurs that target with `Shadow.blur_target`;
-- the grade reads the target ('bloom.glow') and adds it in linear light before exposure and the
-- shoulder. Both passes work on the target and leave the screen and its copy as they are, so the
-- grade after them reads the same copy: bloom and grade cost one frame buffer copy together. The
-- target is made the first time the bloom is drawn and again after the screen size changes, and
-- nothing is drawn while the grade, which adds the bloom, is turned off.
--
-- The effect is allowed by the 'specter_bloom' config and turned on and scaled by the
-- 'bloom_effect' and 'bloom_effect_strength' settings. Its parameters:
--
-- * 'bloom' ('max', 0, 0 to 2, scaled): how much of the blurred bright parts is added.
-- * 'bloom_threshold' ('mix', 0.85, 0 to 1, passive): the brightness, as in the 8-bit picture, of
--   the brightest channel above which a pixel blooms.
-- * 'bloom_knee' ('mix', 0.1, 0 to 0.5, passive): how far below and above the threshold the
--   bloom fades in, softly, instead of starting at the threshold.
-- * 'bloom_radius' ('mix', 16, 1 to 64, passive): how far the glow reaches, in pixels of a 1080p
--   picture; the same at every resolution up to the reach where the blur stops (below).
--
-- The bright part of a pixel is the part of its brightness above the threshold, in perceptual
-- space, faded in over the knee; four reads per pixel of the target cover the 16 screen texels it
-- stands for. The blur reaches the radius times the screen height over 1080, over 4, in texels of
-- the target; `Shadow.blur_target` asks the engine's blur for the square of the reach over 3,
-- rounded up, in passes, at least 2 and at most 24, so that no pass spreads more than 3 texels.
-- The default radius of 16 reaches 4 texels at 1080p (2 passes asked) and 8 at 2160p (8 passes
-- asked). At 1080p a radius of 16 or less asks for 2 passes, 24 or less for at most 4 and 32 or
-- less for at most 8; 24 passes reach 3 times the square root of 24, about 14.7 texels, and a
-- radius above 58 at 1080p, or above 29 at 2160p, blurs no further than that.

const ScrW = ScrW
const ScrH = ScrH
const math_max = math.max
const blur_target = Shadow.blur_target
const set_constants = Shadow.set_constants
const bright_shader = 'specter/bright'
const reference_height = 1080

local packed = { 0, 0, 0, 0, 0 }

EFFECT.config = 'specter_bloom'
EFFECT.setting = 'bloom_effect'
EFFECT.strength = 'bloom_effect_strength'
EFFECT.settings_order = 400
EFFECT.parameters = {
  bloom = { default = 0, min = 0, max = 2, combine = 'max', scaled = true },
  bloom_threshold = { default = 0.85, min = 0, max = 1, combine = 'mix', passive = true },
  bloom_knee = { default = 0.1, min = 0, max = 0.5, combine = 'mix', passive = true },
  bloom_radius = { default = 16, min = 1, max = 64, combine = 'mix', passive = true }
}
EFFECT.order = 250
EFFECT.targets = { glow = 0.25 }

--- Computes the constants of the bright pass and the reach of the blur from the final values and
-- the screen size: the size of a screen texel (1 and 2), the threshold and the half width of the
-- knee in perceptual brightness (3 and 4) and the reach of the blur in texels of the target (5).
-- @param values [Map final values]
function EFFECT:prepare(values)
  local w, h = ScrW(), ScrH()
  local threshold, knee = values.bloom_threshold, values.bloom_knee
  local low = math_max(threshold - knee, 0) ^ 1.1
  local high = (threshold + knee) ^ 1.1
  local c = packed

  c[1] = 1 / w
  c[2] = 1 / h
  c[3] = (low + high) * 0.5
  c[4] = (high - low) * 0.5
  c[5] = values.bloom_radius * h / reference_height * 0.25
end

--- Returns the shader of the bright pass, or nil while the grade, which adds the bloom, is turned
-- off.
-- @return [String/Nil]
function EFFECT:bright_shader()
  return Specter:is_effect_enabled('grade') ? bright_shader : nil
end

--- Sends the constants of the bright pass.
-- @param material [IMaterial]
function EFFECT:bright_constants(material)
  local c = packed

  set_constants(material, c[1], c[2], c[3], c[4])
end

--- Blurs the glow target, which is pushed.
-- @param _values [Map final values]
-- @param _material [Nil]
-- @param target [ITexture the glow target]
function EFFECT:blur(_values, _material, target)
  blur_target(target, packed[5])
end

EFFECT.passes = {
  { shader = EFFECT.bright_shader, target = 'glow', constants = EFFECT.bright_constants },
  { target = 'glow', draw = EFFECT.blur }
}
