--- The antialiasing: SMAA 1x smooths the jagged edges of the picture of the world, those of
-- geometry and also those the game's multisample antialiasing (MSAA) leaves alone: alpha-tested
-- fences, grates and foliage, and hard edges of shading and highlights. Four passes at order 195,
-- after the light meter of the adaptation and before the underwater picture, so that the
-- underwater picture, the bloom, the grade with its grain and sharpening, and the lenses all
-- apply to the smoothed picture and their own detail is never taken for an edge:
--
-- 1. Edges ('specter/smaa_edges', `shaders/smaa_edges_ps20b.hlsl`) into the 'edges' target: a
--    pixel is on an edge where the luma of the gamma-encoded picture differs from the pixel to its
--    left or above it by the threshold or more. Every pixel is written.
-- 2. Mark ('specter/smaa_mark') into the 'weights' target, after its color and stencil are
--    cleared: the pixels on an edge, with the stencil test set to write 1 where it draws.
-- 3. Weights ('specter/smaa_weights') into the 'weights' target, with the stencil test passing
--    where the mark wrote 1: from the edges and two lookup textures, how much of each neighbor
--    across an edge mixes into the pixel. Only the edge pixels are computed, 4 to 8 percent of a
--    typical frame, which is what makes this pass of 478 instructions affordable; the others keep
--    the clear color, which reads as no weight.
-- 4. Blend ('specter/smaa_blend') onto the screen: every pixel mixed with its neighbors by the
--    weights, in linear light. A pixel without weights on any side comes out as it was.
--
-- A pass is written nowhere its output alpha is 0, stencil included, so every pass here outputs an
-- alpha that is never 0: the edges pass 1, the mark 1, the blend the blended alpha of the screen
-- copy, at least 1/255. A pass writes its output alpha into its target only with `$writealpha` set
-- to 1; without it the target keeps the alpha it had. The weights pass alone sets it: it keeps one
-- of its four weights in alpha as 1 minus the weight, at least 128/255 since no weight of the area
-- texture is above 127/255 (the script that makes it fails otherwise), and the blend reads it back
-- as 1 minus the stored alpha; the weights target is therefore cleared to 0, 0, 0 and 255, which
-- reads as four weights of 0. The material of the weights pass is made by this effect alone, with
-- these parameters; code that makes it first passes `$writealpha` too, or the fourth weight reads
-- 0.
--
-- Both targets are the size of the screen, with a depth and stencil buffer of their own, so the
-- mask works next to MSAA, whose multisampled depth buffer is never touched. The technique needs a
-- texel of the targets per pixel; the pipeline stops the effect before any of its passes draws when
-- the engine could not make a target or made it at another size than asked for, so a frame shows
-- the picture as it is, and the effect stays stopped until its file is registered again.
--
-- **The lookup textures** come from the generated `lib/cl_smaa_textures.lua` (`Specter.smaa_textures`):
-- PNG files as base64, the area texture (80 by 80) and the search texture (64 by 16). The first
-- time the passes draw in a session, each is decoded and compared with the file
-- `data/specter/smaa_<name>_<hash>.png`. A file that holds those bytes, from an earlier session, is
-- left as it is; a missing file, or one that holds other bytes, is written and read back. Each is
-- then loaded as a material with bilinear filtering, clamp addressing and no mipmaps; the weights
-- pass binds them as its samplers 2 and 3 and reads them as stored. A texture that does not
-- decode, a file that still holds other bytes after the write, and a texture that does not load or
-- loads at another size stop the effect with an error that says so.
--
-- A failure of a lookup texture stops the effect before anything is drawn onto the screen: the
-- blend, the only pass that draws there, comes last, so that frame shows the picture as it is
-- without the effect.
--
-- **The color spaces.** The edges pass reads the screen copy as stored, gamma encoded as luma edge
-- detection expects, and writes the edges as data; the mark and weights passes read the edges and
-- the lookup textures as stored and the weights pass writes the weights as data, alpha included;
-- the blend reads the weights as stored and the screen copy through the sRGB conversion, so that it
-- blends in linear light, and writes through the conversion like every pass of Specter. Each of the
-- four shaders is drawn by this effect alone, so each material keeps the parameters given here.
--
-- **The threshold** is `antialiasing_threshold` of `Specter.defaults` (0.15 of the 8-bit range in
-- luma, which leaves the noise of the game's textures alone). The edges pass sees the picture
-- before the grade. On a map with HDR lighting the exposure of the engine (its tone mapping scale,
-- which the adaptation moves there) is in it already. Of what the grade does after this effect,
-- only its 'exposure' is taken into account: the grade multiplies a gamma-encoded level by 2 to the
-- power of 'exposure' over 2.2, and the threshold sent is divided by that factor, as the bloom does
-- with its own, so that the exposure of the grade, with which the adaptation brightens the picture
-- on a map without HDR lighting, does not change which edges are found. The 'midtones' of the
-- grade, with which the adaptation darkens the picture on such a map, its contrast and its
-- shoulder are not compensated: under them the threshold applies to the levels before the grade.
--
-- The effect is allowed by the 'specter_antialiasing' config and switched by the
-- 'antialiasing_effect' setting, which is on until the player turns it off. It has no parameter,
-- no strength and no fallback: without the shaders nothing is drawn. With the setting off, the
-- config off or Specter off it costs nothing: no target, no file, no material and no pass. With it
-- on, the targets and the lookup textures are made when the passes first draw, not when the file
-- loads, and a frame costs one copy of the screen more than without it (the blend draws over the
-- screen), two full-screen passes of 48 and 45 instructions, one of 5, the weights on the edge
-- pixels, a clear and about thirty engine calls for the stencil state.
--
-- Right after the switch, whatever the configs and the switches, the read-only row
-- 'game_antialiasing' of `EFFECT.extra_settings` shows the level of the game's own multisample
-- antialiasing (`mat_antialias`), which the game lets only the player change, in its video
-- settings or in the console.

const ScrW = ScrW
const ScrH = ScrH
const Material = Material
const draw_pass = Shadow.draw_pass
const set_constants = Shadow.set_constants
const clear = render.Clear
const set_stencil_enable = render.SetStencilEnable
const set_stencil_write_mask = render.SetStencilWriteMask
const set_stencil_test_mask = render.SetStencilTestMask
const set_stencil_reference_value = render.SetStencilReferenceValue
const set_stencil_compare_function = render.SetStencilCompareFunction
const set_stencil_pass_operation = render.SetStencilPassOperation
const set_stencil_fail_operation = render.SetStencilFailOperation
const set_stencil_z_fail_operation = render.SetStencilZFailOperation
const stencil_always = STENCIL_ALWAYS
const stencil_equal = STENCIL_EQUAL
const stencil_replace = STENCIL_REPLACE
const stencil_keep = STENCIL_KEEP
const inverse_gamma = 1 / 2.2
const data_folder = 'specter'
const png_parameters = 'smooth'
const edges_parameters = { ['$linearread_basetexture'] = 1, ['$linearwrite'] = 1 }
const mark_parameters = { ['$linearread_texture1'] = 1 }
const weights_parameters = {
  ['$linearwrite'] = 1,
  ['$writealpha'] = 1,
  ['$linearread_texture1'] = 1,
  ['$linearread_texture2'] = 1,
  ['$linearread_texture3'] = 1
}
const blend_parameters = { ['$linearread_texture1'] = 1 }
const msaa_convar = GetConVar('mat_antialias')

local defaults = Specter.defaults
local packed = { 0, 0, 0, 0, 0 }
local area_texture, search_texture, lookup_material

EFFECT.config = 'specter_antialiasing'
EFFECT.setting = 'antialiasing_effect'
EFFECT.always = true
EFFECT.settings_order = 475
EFFECT.order = 195
EFFECT.defaults = {
  antialiasing_threshold = 0.15
}
EFFECT.targets = { edges = 1, weights = 1 }

EFFECT.extra_settings = {
  {
    id = 'game_antialiasing',
    type = 'info',
    name = 'settings.specter.game_antialiasing.name',
    description = 'settings.specter.game_antialiasing.desc',
    text = function(_setting)
      local level = msaa_convar:GetInt()

      return level > 1 ? level..'x' : t'settings.specter.game_antialiasing.off'
    end
  }
}

--- Writes a lookup texture of `Specter.smaa_textures` to the data folder, unless the file there
-- holds its bytes already, and loads it with bilinear filtering, clamp addressing and no mipmaps.
-- Raises an error when it does not decode, when the file holds other bytes after the write, and
-- when it does not load or loads at another size.
-- @param name [String 'area' or 'search']
-- @return [ITexture]
local function load_lookup(name)
  local entry = Specter.smaa_textures[name]
  local path = data_folder..'/smaa_'..name..'_'..entry.hash..'.png'
  local bytes = util.Base64Decode((entry.png:gsub('%s', '')))

  if !bytes or bytes == '' then
    error("the lookup texture '"..name.."' does not decode", 0)
  end

  if file.Read(path, 'DATA') != bytes then
    file.CreateDir(data_folder)
    file.Write(path, bytes)

    if file.Read(path, 'DATA') != bytes then
      error("the lookup texture file 'data/"..path.."' could not be written", 0)
    end
  end

  local material = Material('../data/'..path, png_parameters)
  local texture = !material:IsError() and material:GetTexture('$basetexture')

  if !texture or texture:IsError() then
    error("the lookup texture 'data/"..path.."' does not load", 0)
  end

  local w, h = texture:Width(), texture:Height()

  if w != entry.width or h != entry.height then
    error("the lookup texture 'data/"..path.."' loads at "..w..' by '..h..' texels and not '..entry.width..' by '
      ..entry.height, 0)
  end

  return texture
end

--- Binds the lookup textures to the material of the weights pass as its samplers 2 and 3, loading
-- them the first time; once per material.
-- @param material [IMaterial]
local function bind_lookup(material)
  if material == lookup_material then return end

  if !area_texture then
    area_texture = load_lookup('area')
    search_texture = load_lookup('search')
  end

  material:SetTexture('$texture2', area_texture)
  material:SetTexture('$texture3', search_texture)
  lookup_material = material
end

--- Turns the stencil test on, against the value 1 in the lowest bit.
-- @param compare [Number STENCIL_ALWAYS to mark, STENCIL_EQUAL to draw where marked]
-- @param operation [Number STENCIL_REPLACE to mark, STENCIL_KEEP to draw where marked]
local function begin_stencil(compare, operation)
  set_stencil_write_mask(1)
  set_stencil_test_mask(1)
  set_stencil_reference_value(1)
  set_stencil_compare_function(compare)
  set_stencil_pass_operation(operation)
  set_stencil_fail_operation(stencil_keep)
  set_stencil_z_fail_operation(operation)
  set_stencil_enable(true)
end

--- Computes the constants of the passes from the final values and the screen size: the size of a
-- pixel in u and v and the size of the screen (1 to 4), and the threshold of the edges, divided
-- by what the 'exposure' of the grade multiplies a gamma-encoded level by (5).
-- @param values [Map final values]
function EFFECT:prepare(values)
  local w, h = ScrW(), ScrH()
  local c = packed

  c[1] = 1 / w
  c[2] = 1 / h
  c[3] = w
  c[4] = h
  c[5] = defaults.antialiasing_threshold * 2 ^ (-(values.exposure or 0) * inverse_gamma)
end

--- Sends the constants of the edges, weights and blend passes.
-- @param material [IMaterial]
function EFFECT:send_constants(material)
  local c = packed

  set_constants(material, c[1], c[2], c[3], c[4], c[5])
end

--- Clears the color of the weights target, which is pushed, to four weights of 0 (alpha 255, see
-- the top of the file) and every bit of its stencil, and marks the edge pixels in its stencil.
-- Leaves the stencil test off.
-- @param _values [Map final values]
-- @param material [IMaterial]
function EFFECT:draw_mark(_values, material)
  set_stencil_write_mask(255)
  clear(0, 0, 0, 255, false, true)
  begin_stencil(stencil_always, stencil_replace)
  draw_pass(material)
  Specter:reset_stencil()
end

--- Draws the weights of the marked pixels into the weights target, which is pushed, binding the
-- lookup textures first. Leaves the stencil test off.
-- @param _values [Map final values]
-- @param material [IMaterial]
function EFFECT:draw_weights(_values, material)
  bind_lookup(material)
  begin_stencil(stencil_equal, stencil_keep)
  draw_pass(material)
  Specter:reset_stencil()
end

EFFECT.passes = {
  {
    shader = 'specter/smaa_edges',
    target = 'edges',
    material_parameters = edges_parameters,
    constants = EFFECT.send_constants
  },
  {
    shader = 'specter/smaa_mark',
    target = 'weights',
    material_parameters = mark_parameters,
    samplers = { 'edges' },
    draw = EFFECT.draw_mark
  },
  {
    shader = 'specter/smaa_weights',
    target = 'weights',
    material_parameters = weights_parameters,
    samplers = { 'edges' },
    constants = EFFECT.send_constants,
    draw = EFFECT.draw_weights
  },
  {
    shader = 'specter/smaa_blend',
    material_parameters = blend_parameters,
    samplers = { 'weights' },
    constants = EFFECT.send_constants
  }
}
