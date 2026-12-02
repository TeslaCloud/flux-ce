--- The lens distortion: the picture redrawn as a very wide lens draws it. Straight lines that do not
-- pass through the center bow outward from it, the edges are squeezed and the middle magnified,
-- the center itself staying in place to the pixel; the corners lose the light such a lens loses,
-- and an image circle smaller than the picture darkens and rounds them. One full-screen pass at
-- order 220 ('specter/lens_distortion', `shaders/lens_distortion_ps20b.hlsl`), which reads the
-- screen copy once: after the antialiasing (195), which has to find the edges of the picture before
-- they are resampled, and the underwater picture (200), the water being in front of the lens;
-- before the bloom (250), the grade (300) with its grain, sharpening, color fringes and vignette,
-- and every pass after it, which belong to the sensor, to what the camera does with the picture, to
-- what is done with the recording or to the glass in front of it and so treat the distorted
-- picture. It belongs to the look of the picture and is drawn in every view, not only through the
-- eyes of the local player. The geometry, the scale and what the middle loses to it, and the
-- function that moves labels with the distortion (`Specter:distort_screen_position`) are in
-- `lib/cl_lens_distortion.lua`.
--
-- The effect is allowed by the 'specter_lens_distortion' config and turned on and scaled by the
-- 'lens_distortion_effect' and 'lens_distortion_effect_strength' settings. Its parameters:
--
-- * 'lens_distortion' ('max', 0, 0 to 1, scaled): how wide the lens is, the only parameter that
--   draws the pass; the corners lie at the field angle of its square root in radians. 0.25 bows
--   a line a quarter of the way down the screen by 19 pixels of a 1080p picture between its middle
--   and the sides, with the middle magnified 1.09 times; 0.5 by 41 pixels, 1.21 times, a clear wide
--   angle; 0.75 by 69 pixels, 1.36 times, a small camera worn on the body; 1 by 104 pixels, 1.56
--   times, close to a fisheye at the edges.
-- * 'lens_falloff' ('max', 0, 0 to 1, passive): how much of the natural falloff of such a lens
--   the picture shows: the light of a pixel times the fourth power of the cosine of the field
--   angle it shows, mixed in by the value, in linear light. It follows the amount: at 1 the corners
--   keep 0.59 of their light at an amount of 0.25, 0.33 at 0.5, 0.18 at 0.75 and 0.085 at 1, while
--   the middle keeps all of it; 0.5 at an amount of 0.75 is a clear darkening of the corners. It is
--   separate from the 'vignette' of the grade, which darkens on top of it.
-- * 'lens_circle' ('max', 0, 0 to 1, passive, scaled): how far the dark rim of the image circle
--   reaches in, round at every aspect ratio and whatever the amount. At 0 there is none; above it
--   the corners darken and round off, their tips black from 0.44 at 16:9 (0.33 at 4:3); at 1 the
--   circle is black from the middle of the left and right sides, a round view cut by the top and
--   bottom of the screen. The rim darkens smoothly over a tenth of the half diagonal, 110 pixels
--   of a 1080p picture.
--
-- The numbers of the constants are computed in `prepare`, when the final values are computed, and
-- the frame only sends them. Each frame the constants are sent, the frame is noted in
-- `Specter.lens_distortion`, from which `Specter:distort_screen_position` knows that the
-- distortion is drawn; `stop` forgets it when an error stops the effect.
--
-- Costs (counts as `scripts/build.py` of Shadow prints them): one full-screen pass of 33
-- instructions with one texture read, 14 constant registers, and one more copy of the frame buffer,
-- since the pass draws over the screen and the next shader pass has to read what it drew. By the
-- rule that a full-screen pass of about 100 instructions costs 2 to 3 ms at 1080p on a weak
-- integrated GPU, the pass and its copy come to about 1 to 1.5 ms there; the screen is read and
-- written once more whatever the instructions. Nothing of it runs while the amount is 0.

const ScrW = ScrW
const ScrH = ScrH
const FrameNumber = FrameNumber
const set_constants = Shadow.set_constants
const circle_edge = 0.1

local distortion = Specter.lens_distortion
local packed = {}

for i = 1, 10 do
  packed[i] = 0
end

EFFECT.config = 'specter_lens_distortion'
EFFECT.setting = 'lens_distortion_effect'
EFFECT.strength = 'lens_distortion_effect_strength'
EFFECT.settings_order = 325
EFFECT.parameters = {
  lens_distortion = { default = 0, min = 0, max = 1, combine = 'max', scaled = true },
  lens_falloff = { default = 0, min = 0, max = 1, combine = 'max', passive = true },
  lens_circle = { default = 0, min = 0, max = 1, combine = 'max', passive = true, scaled = true }
}
EFFECT.order = 220
EFFECT.shader = 'specter/lens_distortion'

--- Computes the squared radius of the image circle where it is black and 1 over the squared radii
-- between which it darkens, over the half diagonal: at 0 the numbers that light every pixel fully,
-- 2 and 1; above it the black radius moves from `circle_edge` past the corners to the middle of the
-- left and right sides at 1, and the picture darkens over `circle_edge` inside it.
-- @param circle [Number the 'lens_circle' value]
-- @param w [Number screen width]
-- @return [Number, Number]
local function circle_constants(circle, w)
  if circle <= 0 then
    return 2, 1
  end

  local side = 0.5 * w * distortion.inverse_radius
  local black = (1 + circle_edge) * (1 - circle) + side * circle
  local lit = black - circle_edge

  return black * black, 1 / (black * black - lit * lit)
end

--- Computes the constants from the final values and the screen size (c11 to c13 in order): the
-- size of the screen over its half diagonal, the coefficients a0, a1 and b1 of the sampling and
-- the radial offset (`Specter:shape_lens`), the squared tangent of the field angle of the corners,
-- the falloff, and the image circle.
-- @param values [Map final values]
function EFFECT:prepare(values)
  local w, h = ScrW(), ScrH()
  local c = packed

  Specter:shape_lens(values.lens_distortion, w, h)

  local inverse_radius = distortion.inverse_radius
  local tangent = distortion.tangent

  c[1], c[2] = w * inverse_radius, h * inverse_radius
  c[3], c[4] = distortion.a0, distortion.a1
  c[5], c[6] = distortion.b1, distortion.offset
  c[7] = tangent * tangent
  c[8] = values.lens_falloff
  c[9], c[10] = circle_constants(values.lens_circle, w)
end

--- Sends the constants and notes the frame in `Specter.lens_distortion`.
-- @param material [IMaterial]
function EFFECT:constants(material)
  local c = packed

  set_constants(material, c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], c[10])

  distortion.drawn = FrameNumber()
end

--- Forgets the frame noted when an error stops the effect, so that
-- `Specter:distort_screen_position` returns its arguments from then on, in this frame too.
function EFFECT:stop()
  distortion.drawn = nil
end
