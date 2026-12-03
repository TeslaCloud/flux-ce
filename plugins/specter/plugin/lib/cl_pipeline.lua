--- The pipeline of Specter: the passes of the effects, drawn in order over the picture of the
-- world from `RenderScreenspaceEffects`, and the render targets they draw into.
--
-- **Passes.** A pass is one draw of an effect. An effect with a single pass writes the fields of
-- that pass on itself (`EFFECT.shader`, `EFFECT:constants`); an effect with several writes a
-- list of tables with the same fields in `passes`, drawn in that order. The fields of a pass:
--
-- * `shader`: the id of a Shadow shader (`'specter/grade'`, `'<namespace>/<name>'` of a plugin
--   or a project), or a function `(effect, values)` that returns the id, or nil for no shader at
--   the moment. The function is called when the final values are computed, which happens on a
--   frame only while something changes or fades, so that a pass switches between variants of
--   its shader. A pass with a shader is drawn with
--   `Shadow.create_pass_material(shader, material_parameters)`, whose sampler 0 is the screen
--   copy. Shadow makes one material per shader id: two passes of one effect, or of two effects,
--   that draw with the same shader share it, with the `material_parameters` of the first one
--   drawn, and their samplers and constants are sent again for each.
-- * `material_parameters`: a Map of extra material parameters, read once, when the material of
--   the shader is created; keep it at file level. Passes that draw with the same shader declare
--   the same parameters: registering an effect reports each pass whose shader id another pass,
--   of the effect or of another registered effect, declares with other parameters, naming both
--   effects, and Shadow reports the conflict when the second one draws, which also covers a
--   `shader` function.
-- * `target`: the name of a render target of the effect (see `targets` below) that the pass
--   draws into, pushed around it; the screen and its copy are left as they are. Without it the
--   pass draws over the screen.
-- * `samplers`: a List of what samplers 1 to 3 read (`$texture1` to `$texture3`), each a String,
--   an ITexture or an IMaterial with a base texture; anything else refuses the effect. A String
--   names a render target, of the effect itself (`'edges'`) or of another effect as
--   `'<effect id>.<target>'` (`'bloom.glow'`), which is the one way an effect reads the target of
--   another; a texture or a material (whose `$basetexture` is read) is given by the file, for a
--   lookup texture. Specter binds each sampler when the pass is first drawn and again whenever
--   what it names changes: a target made again, or the target of another effect made for the
--   first time. A target of another effect that does not exist yet (that effect has not drawn
--   since the screen size last changed) reads black: the 16 by 16 texture `color/black` that
--   ships with the game, near-black (no texel above 2 of 255, which is below 0.001 in linear
--   light), loaded once through a material made with `CreateMaterial` the first time it is
--   needed. If the engine has no such texture, that is reported once and the sampler is left
--   unbound: the pass draws with what its material holds for it, the engine's default for a
--   sampler that was never bound. Every sampler is read through the sRGB conversion of Shadow's
--   pass material, like the screen copy, unless `material_parameters` sets `$linearread_texture1`
--   to `$linearread_texture3` to 1 for samplers 1 to 3: such a sampler reads what its texture
--   stores as it is, while the screen copy and the output of the pass stay converted. That is the
--   setting for a lookup texture that holds data rather than colors.
-- * `constants`: a function `(effect, material, values)` that sends the constants of the shader
--   with `Shadow.set_constants` and `Shadow.set_effect_constants` before the pass is drawn.
-- * `draw`: a function `(effect, values, material, target)` that draws the pass in place of
--   the plain draw of the material over the whole screen or target; the target, if the pass
--   has one, is pushed already. A pass with `draw` and no `shader` is a step of its own, given
--   nil for the material: a draw over the screen (the motion blur), or work on a target of the
--   effect (the blur of the bloom target).
--
-- **Targets.** `targets` maps the names of the render targets of an effect to their size relative
-- to the screen per side (1, 0.5, 0.25...), rounded up to whole texels. They are made when the
-- effect is first drawn, never before, and made again the first time it is drawn after the screen
-- size changed, at the size of the screen then (`Specter:reset_targets`). Their names are
-- 'specter_<effect id>_<target>_<width>x<height>'. They are made with `GetRenderTargetEx` in the
-- BGRA8888 format, at the size asked for (`RT_SIZE_LITERAL`), each with a depth and stencil buffer
-- of its own (`MATERIAL_RT_DEPTH_SEPARATE`), which the stencil test uses while the target is
-- pushed, sampled bilinearly without mipmaps and with clamp addressing: a read past a border
-- returns the border texel instead of the other side of the picture. The engine keeps a render
-- target by its name for the whole session and returns the one made first, with the flags it was
-- made with, whatever a later call asks for. A target the engine could not make, or made at another
-- size than asked for, stops the effect with an error that names the target and both sizes, before
-- any of its passes draws, so that frame shows the picture without the effect. An effect that needs
-- another kind of texture (a lookup texture) makes it itself. A pass may clear its target in its
-- `draw` function (`render.Clear`, its depth and stencil included); the screen's are never cleared.
--
-- **When a pass is drawn.** The passes of an effect are active while the gate of the effect is
-- open and a parameter it declares or `reads` (and that is not passive) differs from neutral in
-- the final values, or while the gate is open whatever the parameters are if the effect has
-- `always`, or, whatever the gate, while a free parameter it declares that is not passive differs
-- from neutral (a passive parameter never activates the passes, free or not); never while the
-- 'specter_enabled' config is off. This, the `prepare` method of the effect and the
-- `shader` functions of its passes are worked out when the final values are computed, which
-- happens on a frame only while something changes or fades. An inactive effect is not drawn and
-- costs nothing, and with no effect active and nothing fading a frame returns after one check.
-- While any pass of an active effect has no material (no shader at the moment, or its shaders
-- are not mounted yet), none of its passes is drawn: its `fallback` method draws instead if it
-- has one, and the passes are tried again on the next frame.
--
-- **The frame.** A frame advances the fades that run, computes the final values if something
-- changed, and draws the active effects by rising `order`, the passes of each in their order. A
-- pass with a shader reads the screen copy, which is refreshed right before it only if something
-- was drawn over the screen since the last refresh: before the first shader pass of the frame,
-- and after any pass without a target, `draw` steps and fallbacks included. Passes in a row that
-- draw into the same target share one push of it.
--
-- **Read-back.** A `draw` function that drew into a target of its effect may ask for that target
-- to be read back with `render.CapturePixels` at the start of the next frame, from `PreRender`,
-- before anything of that frame is drawn (`Specter:request_read_back`): the `read_back` method of
-- the effect is then called with the target pushed, and the pipeline pops it afterward. The
-- pipeline holds one request at a time; a later one replaces it. The request is dropped and nothing
-- is read when the frame is not the one right after the frame of the request by `FrameNumber` (so a
-- target drawn before frames the engine counted without drawing them, as in a loading screen, is
-- not read), when the effect is not the one registered under its id, is not active or has failed,
-- or when its targets were made again since (`Specter:reset_targets`). Whether it is active is
-- decided on the final values, which the read-back computes first when something changed what they
-- are made of since they were last computed, in place of the frame, which then computes them only
-- if they are marked again (a fade that runs): an effect that stopped applying after its pass drew,
-- its look taken away or its gate closed, is not read, while after `Specter:invalidate()` alone an
-- effect that applies is read. So the target read is the texture the effect drew into, and
-- nothing else drew into it in between: the targets of an effect are its own, pushed only around
-- its passes and its read-back. `Specter:cancel_read_back` drops the request of an effect that stops
-- reading. A read-back makes the processor wait until the graphics card has finished what is
-- queued, whatever the size of the target, so the frame that reads is presented late and the one
-- after it follows sooner. On one machine with integrated graphics at 1080p the frame that read was
-- about 25 ms longer than a frame without a read (41 ms against 16) when it read in the pass after
-- the world of the frame, and about 17 ms longer (33 ms against 16) when it read at the start of the
-- next frame, a short frame following either way; that is why the read is at the start of the next
-- frame, where the texels are the ones the target held when it was drawn.
--
-- **Errors.** The steps of an effect in a frame (its fallback, the constants and draw functions of
-- its passes), its `prepare` method and its `shader` functions run inside `pcall`, and so does its
-- `read_back` method at the start of the next frame. When one raises an error, every render target
-- the pipeline pushed for it is popped, the blend override and the scissor rectangle that its draw
-- may have left on are turned off, the stencil test is turned off and its state put back
-- (`Specter:reset_stencil`), the error is reported once with the id of the effect, and the effect
-- is neither drawn nor updated again until it is registered again (`Specter:fail_effect`); the
-- other effects of the frame are drawn as if nothing happened. A pass
-- that does not fail is trusted to leave that state as it found it: a `draw` function that uses
-- the stencil ends with `Specter:reset_stencil()`. The check of the render targets runs in the
-- same call, before the first pass, and stops an effect this way too.
--
-- The module overview (`sh_plugin.lua`) has a worked example of an effect of two passes with a
-- target and a lookup texture. A pass in a list holds its functions themselves, read when the
-- effect is registered, so a method it takes (`EFFECT.send_texel` there) is defined above the list.
-- `effects/cl_antialiasing.lua` has four passes into two targets, clears one of them, masks a pass
-- with the stencil and binds lookup textures that it makes the first time it draws.

if !Specter then
  PLUGIN:set_global('Specter')
end

const RealTime = RealTime
const FrameNumber = FrameNumber
const ScrW = ScrW
const ScrH = ScrH
const isstring = isstring
const isfunction = isfunction
const istable = istable
const pcall = pcall
const TypeID = TypeID
const TYPE_TEXTURE = TYPE_TEXTURE
const TYPE_MATERIAL = TYPE_MATERIAL
const math_ceil = math.ceil
const update_screen_effect_texture = render.UpdateScreenEffectTexture
const push_render_target = render.PushRenderTarget
const pop_render_target = render.PopRenderTarget
const set_stencil_write_mask = render.SetStencilWriteMask
const set_stencil_test_mask = render.SetStencilTestMask
const set_stencil_reference_value = render.SetStencilReferenceValue
const set_stencil_compare_function = render.SetStencilCompareFunction
const set_stencil_pass_operation = render.SetStencilPassOperation
const set_stencil_fail_operation = render.SetStencilFailOperation
const set_stencil_z_fail_operation = render.SetStencilZFailOperation
const set_stencil_enable = render.SetStencilEnable
const stencil_always = STENCIL_ALWAYS
const stencil_keep = STENCIL_KEEP
const create_pass_material = Shadow.create_pass_material
const draw_pass = Shadow.draw_pass
const table_sort = table.sort
const max_samplers = 3
const sampler_keys = { '$texture1', '$texture2', '$texture3' }
const black_parameters = { ['$basetexture'] = 'color/black' }

--- Texture flags of the render targets of effects: trilinear filtering (2), which filters
-- bilinearly on a texture without mipmaps (256), and clamp addressing in u (4) and v (8). The
-- game defines no globals for texture flags.
const target_flags = 2 | 4 | 8 | 256

local effects = Specter.effects or {}
local gates = Specter.gates or {}
local parameters = Specter.parameters or {}
local values = Specter.values or {}
local state = Specter.state or {}
local pass_list = Specter.pass_list or {}
local bound = Specter.bound_textures or setmetatable({}, { __mode = 'k' })
local black_texture
local open_targets = 0

Specter.effects = effects
Specter.gates = gates
Specter.parameters = parameters
Specter.values = values
Specter.state = state
Specter.pass_list = pass_list
Specter.bound_textures = bound

const function compare_passes(a, b)
  if a.order != b.order then
    return a.order < b.order
  end

  return a.id < b.id
end

--- Reads what one sampler of a pass reads into its step: a target by name, or a texture.
-- @param id [String effect id]
-- @param source [Any the entry of `samplers`]
-- @param slot [Number 1 to 3]
-- @param targets [Map the targets the effect declares]
-- @param step [Map the step being made]
-- @return [Boolean true if it fits, nil if it is refused]
local function read_sampler(id, source, slot, targets, step)
  if isstring(source) then
    local owner, name = source:match('^([^.]+)%.(.+)$')

    if !owner then
      owner, name = id, source

      if !targets[name] then
        return Specter:refuse_effect(id, "A pass reads the target '"..name.."', which it does not declare!")
      end
    end

    step.sampler_effects[slot] = owner
    step.sampler_names[slot] = name

    return true
  end

  local kind = TypeID(source)
  local texture

  if kind == TYPE_TEXTURE then
    texture = source
  elseif kind == TYPE_MATERIAL then
    texture = source:GetTexture('$basetexture')
  end

  if !texture then
    return Specter:refuse_effect(id, 'Sampler '..slot..' of a pass is '..type(source)..', not a target name, a texture '
      ..'or a material with a base texture!')
  end

  step.sampler_textures[slot] = texture

  return true
end

--- Reads what the samplers of a pass read into its step.
-- @param id [String effect id]
-- @param samplers [List what samplers 1 to 3 read]
-- @param targets [Map the targets the effect declares]
-- @param step [Map the step being made]
-- @return [Boolean true if they fit, nil if they are refused]
local function read_samplers(id, samplers, targets, step)
  if #samplers > max_samplers then
    return Specter:refuse_effect(id, 'A pass reads more than three samplers!')
  end

  for slot = 1, #samplers do
    if !read_sampler(id, samplers[slot], slot, targets, step) then return end
  end

  step.sampler_count = #samplers

  return true
end

--- Reads one pass of an effect into the step the frame draws.
-- @param id [String effect id]
-- @param pass [Map the pass: the effect itself, or an entry of its `passes`]
-- @param targets [Map the targets the effect declares]
-- @return [Map the step, nil if the pass is refused]
local function read_pass(id, pass, targets)
  local shader, constants, draw_step, target = pass.shader, pass.constants, pass.draw, pass.target

  if shader != nil and !isstring(shader) and !isfunction(shader) then
    return Specter:refuse_effect(id, 'The shader of a pass is not a string or a function!')
  end

  if (constants != nil and !isfunction(constants)) or (draw_step != nil and !isfunction(draw_step)) then
    return Specter:refuse_effect(id, 'The constants or the draw of a pass is not a function!')
  end

  if shader == nil and draw_step == nil then
    return Specter:refuse_effect(id, 'A pass has neither a shader nor a draw function!')
  end

  if target != nil and !targets[target] then
    return Specter:refuse_effect(id, "A pass draws into the target '"..tostring(target).."', which it does not "
      ..'declare!')
  end

  local samplers = pass.samplers

  if (samplers != nil and !istable(samplers))
  or (pass.material_parameters != nil and !istable(pass.material_parameters)) then
    return Specter:refuse_effect(id, 'The samplers or the material parameters of a pass are not a table!')
  end

  local step = {
    shader = shader,
    shader_id = isstring(shader) and shader or nil,
    material_parameters = pass.material_parameters,
    constants = constants,
    draw = draw_step,
    target = target,
    sampler_count = 0,
    sampler_effects = {},
    sampler_names = {},
    sampler_textures = {}
  }

  if samplers and !read_samplers(id, samplers, targets, step) then return end

  return step
end

--- Checks the targets an effect declares.
-- @param id [String effect id]
-- @param targets [Any the `targets` of the definition]
-- @return [Boolean true if they fit, nil if they are refused]
local function check_targets(id, targets)
  if !istable(targets) then
    return Specter:refuse_effect(id, "Its 'targets' is not a table!")
  end

  for name, scale in pairs(targets) do
    if !isstring(name) or name:find('.', 1, true) or !math.is_finite(scale) or scale <= 0 then
      return Specter:refuse_effect(id, "The target '"..tostring(name).."' is not a name without a dot with a size "
        ..'above 0!')
    end
  end

  return true
end

--- Compares a pass with the first `last` steps of an effect and reports each that draws with the
-- same shader id under other material parameters, naming both effects.
-- @param other_id [String id of the effect the steps belong to]
-- @param other_steps [List<Map> its steps]
-- @param last [Number how many of them to compare]
-- @param id [String id of the effect of the pass]
-- @param step [Map the step of the pass]
local function compare_shared_shader(other_id, other_steps, last, id, step)
  local shader_id = step.shader_id

  for i = 1, last do
    local other = other_steps[i]
    local differences = other.shader_id == shader_id
      and Shadow.differing_parameters(other.material_parameters, step.material_parameters)

    if differences then
      local effects_named = other_id == id ? "two passes of the effect '"..id.."'"
        : "the effects '"..other_id.."' and '"..id.."'"

      ErrorNoHalt('Specter: '..effects_named.." draw with the shader '"..shader_id.."' under different material "
        ..'parameters, but Shadow makes one material per shader, with the parameters of the one drawn first ('
        ..other_id..' / '..id..'): '..differences..'\n')
    end
  end
end

--- Reports every pass of an effect that draws with the same shader id as an earlier pass of the
-- effect, or as a pass of another registered effect, under material parameters that differ by
-- `Shadow.differing_parameters`: Shadow makes one pass material per shader id with the parameters
-- of the first call, so one of the two passes would draw with the parameters of the other. The
-- effect is registered all the same. A pass whose shader is a function is left to the report of
-- Shadow when it draws.
-- @param id [String effect id]
-- @param steps [List<Map> the steps of the effect]
local function report_shared_shaders(id, steps)
  for i = 1, #steps do
    local step = steps[i]

    if step.shader_id then
      compare_shared_shader(id, steps, i - 1, id, step)

      for other_id, effect in pairs(effects) do
        if other_id != id then
          compare_shared_shader(other_id, effect.steps, #effect.steps, id, step)
        end
      end
    end
  end
end

--- Reads the passes of an effect definition into the steps the frame draws: the list in
-- `passes`, or the effect itself as its one pass when it has a `shader` or a `draw`, or none.
-- Refuses the definition (`Specter:refuse_effect`) when a field of a pass or of `targets` does
-- not fit, and reports a pass that shares its shader id with another pass, of the effect or of
-- another registered effect, under other material parameters (`report_shared_shaders`). Called by
-- `Specter:register_effect`.
-- @warning [Internal]
-- @param id [String effect id]
-- @param definition [Map effect definition]
-- @return [List<Map> the steps, nil if the definition is refused]
function Specter:read_passes(id, definition)
  local targets = definition.targets

  if targets == nil then
    targets = {}
  elseif !check_targets(id, targets) then
    return
  end

  local passes = definition.passes
  local steps = {}

  if passes == nil then
    if definition.shader == nil and definition.draw == nil then
      return steps
    end

    passes = { definition }
  elseif !istable(passes) or #passes == 0 then
    return self:refuse_effect(id, "Its 'passes' is not a list of passes!")
  elseif definition.shader != nil or definition.draw != nil then
    return self:refuse_effect(id, "It has 'passes' and a shader or a draw of its own!")
  end

  for i = 1, #passes do
    local pass = passes[i]
    local step = istable(pass) and read_pass(id, pass, targets)

    if !step then
      return !istable(pass) and self:refuse_effect(id, 'A pass is not a table!')
    end

    steps[i] = step
  end

  report_shared_shaders(id, steps)

  return steps
end

--- Checks whether one of a list of parameters differs from neutral in the final values,
-- ignoring the passive ones.
-- @param ids [List<String> parameter ids]
-- @return [Boolean]
local function any_changed(ids)
  for i = 1, #ids do
    local definition = parameters[ids[i]]

    if definition and !definition.passive then
      local result, neutral = definition.result, definition.neutral

      for channel = 1, definition.channels do
        if result[channel] != neutral[channel] then
          return true
        end
      end
    end
  end

  return false
end

--- Rebuilds the ordered list of the effects that draw passes. Called when an effect is
-- registered.
function Specter:update_pass_list()
  for i = #pass_list, 1, -1 do
    pass_list[i] = nil
  end

  for _, effect in pairs(effects) do
    if #effect.steps > 0 then
      pass_list[#pass_list + 1] = effect
    end
  end

  table_sort(pass_list, compare_passes)
end

--- Checks whether the passes of an effect are active in the final values.
-- @param effect [Map effect definition]
-- @return [Boolean]
local function is_active(effect)
  if effect.failed then
    return false
  end

  if any_changed(effect.free_parameters) then
    return true
  end

  local gate = gates[effect.id]

  if gate and !gate.open then
    return false
  end

  return effect.always or any_changed(effect.owned) or any_changed(effect.reads)
end

--- Runs the `prepare` method of an active effect and asks the passes whose `shader` is a function
-- which shader they draw with, each inside `pcall`.
-- @param effect [Map effect definition]
-- @return [Boolean false if one of them raised an error, which stops the effect]
local function prepare_effect(effect)
  local prepare = effect.prepare

  if prepare then
    local ran, message = pcall(prepare, effect, values)

    if !ran then
      return Specter:fail_effect(effect, 'prepare', message)
    end
  end

  local steps = effect.steps

  for i = 1, #steps do
    local step = steps[i]
    local shader = step.shader

    if shader and !isstring(shader) then
      local ran, shader_id = pcall(shader, effect, values)

      if !ran then
        return Specter:fail_effect(effect, 'shader', shader_id)
      end

      step.shader_id = isstring(shader_id) ? shader_id : nil
    end
  end

  return true
end

--- Decides which effects draw their passes from the final values and the gates, runs the
-- `prepare` method of every active effect that has one, and asks the passes whose `shader` is a
-- function which shader they draw with. Called after the values are computed.
function Specter:update_passes()
  local allowed = Config.get('specter_enabled', true) != false
  local any = false

  for i = 1, #pass_list do
    local effect = pass_list[i]
    local active = allowed and is_active(effect) and prepare_effect(effect)

    effect.active = active

    if active then
      any = true
      state.awake = true
    end
  end

  state.active = any
end

--- Forgets the render targets of every effect, which are made again at the size of the screen
-- when their effect is next drawn. Called when the screen size changes.
function Specter:reset_targets()
  for _, effect in pairs(effects) do
    effect.targets_made = false
  end
end

--- Raises the error that stops an effect when the engine could not make one of its render
-- targets, or made it at another size than asked for.
-- @param name [String the name of the target in the effect]
-- @param target [ITexture/Nil what the engine returned]
-- @param w [Number the width asked for]
-- @param h [Number the height asked for]
local function check_made_target(name, target, w, h)
  if !target then
    error("its render target '"..name.."' could not be made", 0)
  end

  local target_w, target_h = target:Width(), target:Height()

  if target_w != w or target_h != h then
    error("its render target '"..name.."' is "..target_w..' by '..target_h..' texels and not the '..w..' by '..h
      ..' texels asked for', 0)
  end
end

--- Makes the render targets an effect declares at their size relative to the screen, rounded up,
-- clamped, each with a depth and stencil buffer of its own, and raises an error when one could not
-- be made or came out at another size.
-- @param effect [Map effect definition]
local function make_targets(effect)
  local w, h = ScrW(), ScrH()
  local made = effect.render_targets
  local prefix = 'specter_'..effect.id..'_'

  for name, scale in pairs(effect.targets) do
    local target_w, target_h = math_ceil(w * scale), math_ceil(h * scale)
    local target = GetRenderTargetEx(prefix..name..'_'..target_w..'x'..target_h, target_w, target_h,
      RT_SIZE_LITERAL, MATERIAL_RT_DEPTH_SEPARATE, target_flags, 0, IMAGE_FORMAT_BGRA8888)

    check_made_target(name, target, target_w, target_h)
    made[name] = target
  end

  effect.targets_made = true
end

--- Finds the materials of the shader passes of an effect for this frame.
-- @param steps [List<Map> the steps of the effect]
-- @return [Boolean false if a shader pass has no material]
local function find_materials(steps)
  for i = 1, #steps do
    local step = steps[i]

    if step.shader then
      local shader_id = step.shader_id
      local material = shader_id and create_pass_material(shader_id, step.material_parameters)

      if !material then
        return false
      end

      step.material = material
    end
  end

  return true
end

--- Returns the black texture that a sampler naming a target that does not exist yet reads,
-- loading it the first time. When the engine gives none, that is reported once and remembered:
-- the texture is not looked up again and such a sampler is left unbound.
-- @return [ITexture/Boolean the texture, false if the engine has none]
local function get_black_texture()
  if black_texture == nil then
    local material = CreateMaterial('specter_black', 'UnlitGeneric', black_parameters)

    black_texture = material:GetTexture('$basetexture') or false

    if !black_texture then
      ErrorNoHalt("Specter: the texture 'color/black' is missing! A sampler that names a target that does not exist "
        ..'yet keeps what its material holds.\n')
    end
  end

  return black_texture
end

--- Binds what the samplers of a pass read to its material, where it changed since the last
-- time. A sampler that reads black while the engine has no black texture is left as it is.
-- @param step [Map]
-- @param material [IMaterial]
local function bind_samplers(step, material)
  local count = step.sampler_count

  if count == 0 then return end

  local slots = bound[material]

  if !slots then
    slots = {}
    bound[material] = slots
  end

  for slot = 1, count do
    local texture = step.sampler_textures[slot]

    if !texture then
      local owner = effects[step.sampler_effects[slot]]

      texture = owner and owner.targets_made and owner.render_targets[step.sampler_names[slot]]

      if !texture then
        texture = get_black_texture()
      end
    end

    if texture and slots[slot] != texture then
      material:SetTexture(sampler_keys[slot], texture)
      slots[slot] = texture
    end
  end
end

--- Pushes a render target and counts it, so that a pass that raises an error leaves none pushed.
-- @param target [ITexture]
local function push_target(target)
  push_render_target(target)
  open_targets += 1
end

--- Pops the render target pushed last.
local function pop_target()
  pop_render_target()
  open_targets -= 1
end

--- Draws the passes of an effect whose materials were found.
-- @param effect [Map effect definition]
-- @param copied [Boolean whether the screen copy holds the screen as it is]
-- @return [Boolean whether the screen copy holds the screen as it is afterward]
local function draw_steps(effect, copied)
  local steps = effect.steps
  local made = effect.render_targets
  local pushed

  for i = 1, #steps do
    local step = steps[i]
    local material = step.shader and step.material
    local target_name = step.target
    local target = target_name and made[target_name]

    if material and !copied then
      if pushed then
        pop_target()
        pushed = nil
      end

      update_screen_effect_texture()
      copied = true
    end

    if target != pushed then
      if pushed then
        pop_target()
      end

      if target then
        push_target(target)
      end

      pushed = target
    end

    if material then
      bind_samplers(step, material)

      local constants = step.constants

      if constants then
        constants(effect, material, values)
      end
    end

    local draw_step = step.draw

    if draw_step then
      draw_step(effect, values, material, target)
    else
      draw_pass(material)
    end

    if !target then
      copied = false
    end
  end

  if pushed then
    pop_target()
  end

  return copied
end

--- Draws an active effect: its passes when their materials are found, making its targets first if
-- they are not made, or its fallback.
-- @param effect [Map effect definition]
-- @param copied [Boolean whether the screen copy holds the screen as it is]
-- @return [Boolean whether the screen copy holds the screen as it is afterward]
local function draw_effect(effect, copied)
  if !find_materials(effect.steps) then
    local fallback = effect.fallback

    if !fallback then
      return copied
    end

    fallback(effect, values)

    return false
  end

  if effect.targets and !effect.targets_made then
    make_targets(effect)
  end

  return draw_steps(effect, copied)
end

--- Turns the stencil test off and puts its state back to what the engine starts with: write and
-- test masks 255, reference value 0, the comparison that always passes and every operation
-- keeping the stencil. A `draw` function of a pass that uses the stencil ends with it, and the
-- pipeline calls it after a pass that raised an error.
function Specter:reset_stencil()
  set_stencil_write_mask(255)
  set_stencil_test_mask(255)
  set_stencil_reference_value(0)
  set_stencil_compare_function(stencil_always)
  set_stencil_pass_operation(stencil_keep)
  set_stencil_fail_operation(stencil_keep)
  set_stencil_z_fail_operation(stencil_keep)
  set_stencil_enable(false)
end

--- Pops the render targets the pipeline pushed, turns off the blend override and the scissor
-- rectangle, and turns off the stencil test and puts its state back, which a pass that raised an
-- error may have left on.
-- @warning [Internal]
function Specter:reset_render_state()
  for _ = 1, open_targets do
    pop_render_target()
  end

  open_targets = 0

  render.OverrideBlend(false)
  render.SetScissorRect(0, 0, 0, 0, false)
  self:reset_stencil()
end

--- Asks for a render target of an effect to be read back at the start of the next frame, in
-- place of any request before it: the `read_back` method of the effect is called from `PreRender`
-- with the target pushed (see the module overview). Called from the `draw` function of a pass of
-- the effect after it drew into the target; an effect without a `read_back` method or without
-- the target raises an error there, which stops it as any error of a pass does.
-- @param effect [Map effect definition]
-- @param name [String the name of the target in the effect]
function Specter:request_read_back(effect, name)
  if !isfunction(effect.read_back) or !effect.render_targets[name] then
    error("it asks for a read-back of the render target '"..tostring(name).."' without a read_back method or "
      ..'without that target', 0)
  end

  state.read_effect = effect
  state.read_name = name
  state.read_frame = FrameNumber()
end

--- Drops the read-back an effect asked for, if it has not run yet.
-- @param effect [Map effect definition]
function Specter:cancel_read_back(effect)
  if state.read_effect == effect then
    state.read_effect = nil
  end
end

--- Runs the read-back asked for in the frame before: calls the `read_back` method of the effect
-- inside `pcall` with its target pushed, and pops it. Drops the request instead when this frame
-- does not follow the frame of the request by `FrameNumber`, when the effect is not the one
-- registered under its id, is not active or has failed, or when its targets were made again since.
-- Before it tests the effect, computes the final values when they are marked for computing
-- (`Specter:invalidate`), which clears the mark, so that an effect that stopped applying after its
-- pass drew is not read. A `read_back` that raises an error stops the effect as a pass that raises
-- does: the render targets pushed are popped, the render state is put back and
-- `Specter:fail_effect` reports it. Called from `PreRender` while a read-back is asked for.
-- @warning [Internal]
function Specter:run_read_back()
  local effect = state.read_effect

  state.read_effect = nil

  if state.read_frame != FrameNumber() - 1 then return end

  if state.dirty then
    self:update_values()
  end

  if effects[effect.id] != effect or !effect.active or effect.failed or !effect.targets_made then return end

  local target = effect.render_targets[state.read_name]

  push_target(target)

  local ran, message = pcall(effect.read_back, effect, target)

  if ran then
    pop_target()

    return
  end

  self:reset_render_state()
  self:fail_effect(effect, 'read_back', message)
end

--- Draws one frame of the pipeline: advances the fades, computes the final values if something
-- changed and draws the passes of the active effects in order, each effect inside `pcall`. Called
-- from `RenderScreenspaceEffects` while there is anything to do.
function Specter:render_frame()
  if state.fading > 0 then
    self:advance_fades(RealTime())
  end

  if state.dirty then
    self:update_values()
  end

  if !state.active then
    state.awake = state.fading > 0 or state.dirty

    return
  end

  local copied = false
  local first_person

  for i = 1, #pass_list do
    local effect = pass_list[i]

    if !effect.active then continue end

    if effect.first_person then
      if first_person == nil then
        first_person = self:is_first_person()
      end

      if !first_person then continue end
    end

    local drawn, result = pcall(draw_effect, effect, copied)

    if drawn then
      copied = result
    else
      self:reset_render_state()
      copied = false

      self:fail_effect(effect, 'pass', result)
    end
  end
end
