--- The parameters of Specter and the layers that set them, combined into the final values.
--
-- A parameter is a number or a color with a neutral value at which it leaves the picture alone.
-- A layer is a named set of values for some of the parameters with a weight and a priority;
-- `Specter:set_layer` creates or changes one, fading from what it shows to the new values, and
-- `Specter:remove_layer` fades it out. Each parameter combines the layers that set it by its
-- `combine` mode, and the effect that declares a parameter neutralizes or scales it by its gate
-- unless the parameter is free (see `lib/cl_effects.lua`). Parameters are declared by the effect
-- files that use them; `Specter:register_parameter` registers one at runtime.
--
-- `Specter.values` holds the final value of every parameter under its id: a number, or for a
-- color parameter one `Color` object per parameter that keeps its identity and is changed in
-- place whenever the values are computed, with channels from 0 to 255 that are not rounded so
-- that fades are smooth. Alpha is not used. The values are computed by `Specter:update_values`
-- only when something changed (a layer was set, removed or is fading, a parameter or a gate
-- changed) and on the lazy tick; a frame with nothing to do computes nothing.

if !Specter then
  PLUGIN:set_global('Specter')
end

const RealTime = RealTime
const istable = istable
const isnumber = isnumber
const isstring = isstring
const pairs = pairs
const is_finite = math.is_finite
const table_remove = table.remove
const table_sort = table.sort
const math_huge = math.huge

const combine_modes = { add = true, multiply = true, max = true, min = true, mix = true }
const flag_keys = { 'passive', 'scaled', 'free' }

local parameters = Specter.parameters or {}
local parameter_ids = Specter.parameter_ids or {}
local layers = Specter.layers or {}
local layer_list = Specter.layer_list or {}
local values = Specter.values or {}
local looks = Specter.looks or {}
local gates = Specter.gates or {}
local state = Specter.state or {}

Specter.parameters = parameters
Specter.parameter_ids = parameter_ids
Specter.layers = layers
Specter.layer_list = layer_list
Specter.values = values
Specter.looks = looks
Specter.gates = gates
Specter.state = state

state.dirty = state.dirty ?? false
state.awake = state.awake ?? false
state.active = state.active ?? false
state.fading = state.fading ?? 0
state.sequence = state.sequence ?? 0
state.generation = state.generation ?? 0

local function clamp(value, low, high)
  if value < low then
    return low
  elseif value > high then
    return high
  end

  return value
end

--- Orders layers by priority, then by the order in which they were created.
const function compare_layers(a, b)
  if a.priority != b.priority then
    return a.priority < b.priority
  end

  return a.sequence < b.sequence
end

--- Reads a value of a layer into the `target` channels of the parameter's definition,
-- clamped to the parameter's range.
-- @param definition [Map parameter definition]
-- @param raw [Any value given for the parameter]
-- @return [Boolean false if the value does not fit the parameter: not a finite number for a
--   number parameter, not a table with finite r, g and b for a color parameter]
local function read_value(definition, raw)
  local target = definition.target
  local low, high = definition.low, definition.high

  if definition.channels == 1 then
    if !is_finite(raw) then
      return false
    end

    target[1] = clamp(raw, low, high)

    return true
  end

  if !istable(raw) then
    return false
  end

  local r, g, b = raw.r, raw.g, raw.b

  if !is_finite(r) or !is_finite(g) or !is_finite(b) then
    return false
  end

  target[1] = clamp(r, low, high)
  target[2] = clamp(g, low, high)
  target[3] = clamp(b, low, high)

  return true
end

--- Makes the entry of a parameter in a layer, showing the target channels of the definition.
-- @param definition [Map parameter definition whose `target` holds the value]
-- @param presence [Number how far the entry is there at first, 0 to 1]
-- @return [Map the entry: value, from and to (List<Number> channels), presence, presence_from,
--   presence_to and the generation of the call that set it last]
local function create_entry(definition, presence)
  local target = definition.target
  local entry = {
    value = {},
    from = {},
    to = {},
    presence = presence,
    presence_from = presence,
    presence_to = 1,
    generation = 0
  }

  for channel = 1, definition.channels do
    local value = target[channel]

    entry.value[channel] = value
    entry.from[channel] = value
    entry.to[channel] = value
  end

  return entry
end

--- Takes a layer out of the list and the registry.
-- @param layer [Map]
local function delete_layer(layer)
  for i = #layer_list, 1, -1 do
    if layer_list[i] == layer then
      table_remove(layer_list, i)

      break
    end
  end

  if layer.fading then
    layer.fading = false
    state.fading -= 1
  end

  layers[layer.id] = nil

  Specter:invalidate()
end

--- Ends the fade of a layer: everything shows its target, the parameters that left the layer
-- are forgotten, and a layer that faded out is deleted.
-- @param layer [Map]
local function finish_layer(layer)
  local entries = layer.entries

  for param_id, entry in pairs(entries) do
    if entry.presence_to == 0 then
      entries[param_id] = nil
    else
      local value, to = entry.value, entry.to

      for channel = 1, #to do
        value[channel] = to[channel]
      end

      entry.presence = entry.presence_to
    end
  end

  layer.weight = layer.weight_to

  if layer.fading then
    layer.fading = false
    state.fading -= 1
  end

  if layer.removing and layer.weight == 0 then
    delete_layer(layer)
  end
end

--- Moves a fading layer to what it shows at a time, finishing the fade if it is over.
-- @param layer [Map]
-- @param now [Number RealTime of the moment]
local function advance_layer(layer, now)
  local progress = (now - layer.fade_start) / layer.fade_length

  if progress >= 1 then
    finish_layer(layer)

    return
  end

  if progress < 0 then
    progress = 0
  end

  for _, entry in pairs(layer.entries) do
    local value, from, to = entry.value, entry.from, entry.to

    for channel = 1, #to do
      value[channel] = from[channel] + (to[channel] - from[channel]) * progress
    end

    entry.presence = entry.presence_from + (entry.presence_to - entry.presence_from) * progress
  end

  layer.weight = layer.weight_from + (layer.weight_to - layer.weight_from) * progress
end

--- Starts a fade of a layer from what it shows now to its targets, or shows the targets at
-- once.
-- @param layer [Map]
-- @param fade [Number seconds, 0 for at once]
-- @param now [Number RealTime of the moment]
local function start_fade(layer, fade, now)
  if fade <= 0 then
    finish_layer(layer)

    return
  end

  for _, entry in pairs(layer.entries) do
    local value, from = entry.value, entry.from

    for channel = 1, #value do
      from[channel] = value[channel]
    end

    entry.presence_from = entry.presence
  end

  layer.weight_from = layer.weight
  layer.fade_start = now
  layer.fade_length = fade

  if !layer.fading then
    layer.fading = true
    state.fading += 1
  end
end

--- Writes the targets of a layer from a Map of values: parameters it names fade to their
-- value (or in), parameters it leaves out fade out. A value for a parameter that is not
-- registered is dropped and not kept for later.
-- @param layer [Map]
-- @param layer_values [Map parameter ids to values]
-- @param presence [Number how far a parameter that joins is there at first]
-- @return [Boolean whether a target changed]
local function assign_entries(layer, layer_values, presence)
  local entries = layer.entries
  local generation = state.generation + 1
  local changed = false

  state.generation = generation

  for param_id, raw in pairs(layer_values) do
    local definition = parameters[param_id]

    if !definition or !read_value(definition, raw) then continue end

    local entry = entries[param_id]

    if !entry then
      entry = create_entry(definition, presence)
      entries[param_id] = entry
      changed = true
    else
      local to, target = entry.to, definition.target

      for channel = 1, definition.channels do
        if to[channel] != target[channel] then
          to[channel] = target[channel]
          changed = true
        end
      end

      if entry.presence_to != 1 then
        entry.presence_to = 1
        changed = true
      end
    end

    entry.generation = generation
  end

  for _, entry in pairs(entries) do
    if entry.generation != generation and entry.presence_to != 0 then
      entry.presence_to = 0
      changed = true
    end
  end

  return changed
end

--- Reads the options of `Specter:set_layer`.
-- @param options [Map/Nil]
-- @return [Number/Nil weight, Number/Nil priority, Number fade]
local function read_options(options)
  if !istable(options) then
    return nil, nil, 0
  end

  local weight, priority, fade = options.weight, options.priority, options.fade

  weight = is_finite(weight) ? clamp(weight, 0, 1) : nil
  priority = (isnumber(priority) and priority == priority) ? priority : nil
  fade = is_finite(fade) ? fade : 0

  return weight, priority, fade
end

--- Checks a parameter definition and reads its neutral value and range.
-- @param definition [Map parameter definition]
-- @return [List<Number> the neutral channels, nil if the definition does not fit, String/Number
--   why it does not fit, or the channels (1 or 3), Number low end of the range, Number high end of
--   the range]
local function read_definition(definition)
  local default, combine = definition.default, definition.combine or 'add'
  local low = definition.min ?? -math_huge
  local high = definition.max ?? math_huge
  local neutral

  if is_finite(default) then
    neutral = { default }
  elseif istable(default) and is_finite(default.r) and is_finite(default.g) and is_finite(default.b) then
    neutral = { default.r, default.g, default.b }
    low, high = 0, 255
  else
    return nil, 'Its default is not a number or a color!'
  end

  if !combine_modes[combine] then
    return nil, "Unknown combine mode: '"..tostring(combine).."'!"
  end

  if !isnumber(low) or !isnumber(high) or !(low <= high) then
    return nil, 'Its min and max are not numbers with min at most max!'
  end

  for _, key in ipairs(flag_keys) do
    local flag = definition[key]

    if flag != nil and !isbool(flag) then
      return nil, "Its '"..key.."' is not a Boolean!"
    end
  end

  for channel = 1, #neutral do
    local value = neutral[channel]

    if value < low or value > high then
      return nil, 'Its default is outside of its min and max!'
    end

    if combine == 'multiply' and value == 0 then
      return nil, "A 'multiply' default cannot be 0!"
    end
  end

  return neutral, #neutral, low, high
end

--- Checks whether `Specter:register_parameter` would take a parameter definition, without
-- registering anything.
-- @param definition [Any parameter definition]
-- @return [Boolean, String why it would refuse it]
function Specter:check_parameter(definition)
  if !istable(definition) then
    return false, 'It is not a table!'
  end

  local neutral, reason = read_definition(definition)

  if !neutral then
    return false, reason
  end

  return true
end

--- Marks the final values for computing on the next frame. Called by everything that changes
-- what they are made of; call it after changing a parameter definition in place.
function Specter:invalidate()
  state.dirty = true
  state.awake = true
end

--- Registers a parameter, or replaces the definition of a registered one while the values that
-- layers give it are kept. Its final value starts at the default. The definition table is
-- kept and completed with fields of Specter (`id`, `channels` and the arrays it computes in).
-- This is what the `parameters` of an effect file are registered with; code that registers a
-- parameter at runtime on its own gets a free parameter, which no gate affects.
-- ```
-- Specter:register_parameter('fog_density', {
--   default = 0,
--   min = 0,
--   max = 1,
--   combine = 'max'
-- })
--
-- Specter:register_parameter('fog_color', {
--   default = Color(128, 128, 128),
--   combine = 'mix',
--   passive = true
-- })
-- ```
-- How the layers that set a parameter combine, given that each layer contributes its value moved
-- from the default toward the layer's value by the layer's weight, so that a weight of 0 is the
-- same as no layer:
--
-- * 'add': the default plus what each layer adds to it (brightness, tints).
-- * 'multiply': the default times the factor of each layer (saturation, contrast); the default is
--   not 0, usually 1.
-- * 'max' and 'min': the highest or lowest contribution (intensities such as grain or blur).
-- * 'mix': the default pulled toward each layer's value by its weight, layers taken in rising
--   priority, so that the highest priority layer at weight 1 decides (thresholds, radii, shapes).
-- @param id [String parameter id, the key of its final value in `Specter.values`]
-- @param definition [Map default (Number, or Color for a color parameter: its channels combine
--   one by one), combine (String mode, 'add' by default), min and max (Number range of a number
--   parameter, unbounded by default; color channels are 0 to 255), passive (Boolean the
--   parameter does not make the pass that uses it active), scaled (Boolean, for a parameter an
--   effect declares: the player's strength of the effect scales it from the default) and free
--   (Boolean, for a parameter an effect declares: the gate and the strength of the effect leave
--   it alone, and unless it is also passive it makes the passes of the effect active whatever the
--   gate)]
-- @return [Boolean whether it was registered]
function Specter:register_parameter(id, definition)
  if !isstring(id) or !istable(definition) then
    return false
  end

  local neutral, channels, low, high = read_definition(definition)

  if !neutral then
    ErrorNoHalt("Not registering the '"..id.."' Specter parameter! "..channels..'\n')

    return false
  end

  local existing = parameters[id]

  definition.id = id
  definition.combine = definition.combine or 'add'
  definition.channels = channels
  definition.neutral = neutral
  definition.low = low
  definition.high = high
  definition.target = {}
  definition.computed = {}
  definition.result = {}

  for channel = 1, channels do
    definition.computed[channel] = neutral[channel]
    definition.result[channel] = neutral[channel]
  end

  if channels == 3 then
    local color = existing and existing.color or Color(255, 255, 255)

    color.r, color.g, color.b = neutral[1], neutral[2], neutral[3]
    definition.color = color
    values[id] = color
  else
    values[id] = neutral[1]
  end

  if !existing then
    parameter_ids[#parameter_ids + 1] = id
  elseif existing.channels != channels then
    for _, layer in pairs(layers) do
      layer.entries[id] = nil
    end
  end

  parameters[id] = definition

  self:refresh_look(id)
  self:invalidate()

  return true
end

--- Sets a layer: creates it, or moves it from what it shows now to the new values. A parameter
-- the values leave out fades to neutral and one they add fades in; the weight fades as well. A
-- call in the middle of a fade starts from what is on the screen, and a layer that is fading out
-- after `Specter:remove_layer` is picked up where it is. Calling it every frame with the same
-- table is cheap: it allocates nothing and changes nothing unless a value, the weight or the
-- priority changed. Unknown parameter ids and values that do not fit their parameter are
-- ignored, numbers are clamped to the parameter's range. A value for a parameter that is not
-- registered when the layer is set is dropped, and stays dropped if the parameter is registered
-- afterward (the base layer of the active look is the one that is set again, see
-- `Specter:refresh_look`): register effects before their layers are set. The id 'look' is the
-- base layer of `Specter:set_look`.
-- ```
-- Specter:set_layer('weather', 'storm', { fade = 300 })
--
-- local drunk_values = { saturation = 1, motion_blur = 0 }
-- local drunk_options = { fade = 0.5 }
--
-- function Drunkenness:LazyTick()
--   local level = PLAYER:get_nv('drunk', 0)
--
--   drunk_values.saturation = 1 + level * 0.5
--   drunk_values.motion_blur = level * 0.8
--   Specter:set_layer('drunk', drunk_values, drunk_options)
-- end
-- ```
-- @param id [String layer id]
-- @param layer_values [Map parameter ids to numbers or colors, or String id of a registered look,
--   whose values the layer takes]
-- @param options=nil [Map weight (Number 0 to 1, 1 for a new layer), priority (Number, 0 for a
--   new layer: the order of 'mix' parameters, and the tie-break everywhere; layers of equal
--   priority keep the order they were created in) and fade (Number seconds, 0 by default).
--   Weight and priority left out keep what the layer has]
-- @return [Boolean false if the id is not a non-empty string, the values are not a table or the
--   look is not registered]
function Specter:set_layer(id, layer_values, options)
  if !isstring(id) or id == '' then
    return false
  end

  if isstring(layer_values) then
    layer_values = looks[layer_values]
  end

  if !istable(layer_values) then
    return false
  end

  local weight, priority, fade = read_options(options)
  local now = RealTime()
  local layer = layers[id]

  if layer and layer.fading then
    advance_layer(layer, now)

    layer = layers[id]
  end

  local changed = false

  if !layer then
    state.sequence += 1

    layer = {
      id = id,
      priority = priority or 0,
      sequence = state.sequence,
      entries = {},
      weight = 0,
      weight_from = 0,
      weight_to = 0,
      base_weight = 1,
      fade_start = 0,
      fade_length = 0,
      fading = false,
      removing = false
    }

    layers[id] = layer
    layer_list[#layer_list + 1] = layer
    table_sort(layer_list, compare_layers)

    assign_entries(layer, layer_values, 1)

    changed = true
  else
    changed = assign_entries(layer, layer_values, 0)

    if priority != nil and priority != layer.priority then
      layer.priority = priority
      table_sort(layer_list, compare_layers)

      self:invalidate()
    end
  end

  if weight != nil then
    layer.base_weight = weight
  end

  layer.removing = false

  if layer.weight_to != layer.base_weight then
    layer.weight_to = layer.base_weight
    changed = true
  end

  if changed then
    start_fade(layer, fade, now)

    self:invalidate()
  end

  return true
end

--- Fades a layer out and then forgets it. Does nothing if there is no such layer. A layer that is
-- fading out already keeps its fade unless this one ends sooner, in which case it fades out from
-- where it is in the time given; a fade of 0 forgets it at once.
-- @param id [String layer id]
-- @param fade=0 [Number seconds]
function Specter:remove_layer(id, fade)
  local layer = layers[id]

  if !layer then return end

  fade = is_finite(fade) ? fade : 0

  local now = RealTime()

  if layer.fading then
    advance_layer(layer, now)

    if layers[id] != layer then return end
  end

  if fade <= 0 then
    delete_layer(layer)

    return
  end

  if layer.removing and now + fade >= layer.fade_start + layer.fade_length then return end

  layer.removing = true
  layer.weight_to = 0

  for _, entry in pairs(layer.entries) do
    local value, to = entry.value, entry.to

    for channel = 1, #value do
      to[channel] = value[channel]
    end

    entry.presence_to = entry.presence
  end

  start_fade(layer, fade, now)

  self:invalidate()
end

--- Moves every fading layer to what it shows at a time. Called once a frame while a fade runs.
-- @param now [Number RealTime of the moment]
function Specter:advance_fades(now)
  for i = #layer_list, 1, -1 do
    local layer = layer_list[i]

    if layer and layer.fading then
      advance_layer(layer, now)
    end
  end

  state.dirty = true
end

--- Combines one channel of a parameter over the layers that set it.
-- @param definition [Map parameter definition]
-- @param id [String parameter id]
-- @param channel [Number 1 for a number, 1 to 3 for a color]
-- @return [Number]
local function combine(definition, id, channel)
  local neutral = definition.neutral[channel]
  local mode = definition.combine
  local result = neutral
  local found = false

  for i = 1, #layer_list do
    local layer = layer_list[i]
    local entry = layer.entries[id]

    if !entry then continue end

    local weight = layer.weight * entry.presence

    if weight <= 0 then continue end

    local value = entry.value[channel]

    if mode == 'add' then
      result += (value - neutral) * weight
    elseif mode == 'multiply' then
      result *= 1 + (value / neutral - 1) * weight
    elseif mode == 'mix' then
      result += (value - result) * weight
    else
      local contribution = neutral + (value - neutral) * weight

      if !found then
        result = contribution
        found = true
      elseif mode == 'max' then
        if contribution > result then
          result = contribution
        end
      elseif contribution < result then
        result = contribution
      end
    end
  end

  return result
end

--- Checks one channel of a final value after the AdjustScreenEffects hook.
-- @param definition [Map parameter definition]
-- @param channel [Number]
-- @param value [Any what the hook left in the channel]
-- @param closed [Boolean whether the gate of the owning effect is closed]
-- @return [Number the neutral channel under a closed gate, otherwise the value, or the computed
--   channel if the value is not a finite number, clamped]
local function settle_channel(definition, channel, value, closed)
  if closed then
    value = definition.neutral[channel]
  elseif !is_finite(value) then
    value = definition.computed[channel]
  end

  return clamp(value, definition.low, definition.high)
end

--- Checks a final value after the AdjustScreenEffects hook: a value that is not a number or a
-- color falls back to the computed one, numbers and channels are clamped, a closed gate makes
-- the parameter neutral again, and a color is copied into the parameter's own Color object.
-- @param definition [Map parameter definition]
-- @param id [String parameter id]
-- @param closed [Boolean whether the gate of the owning effect is closed]
local function settle(definition, id, closed)
  local result = definition.result
  local given = values[id]

  if definition.channels == 1 then
    local value = settle_channel(definition, 1, given, closed)

    result[1] = value
    values[id] = value

    return
  end

  local r, g, b

  if istable(given) then
    r, g, b = given.r, given.g, given.b
  end

  local color = definition.color

  result[1] = settle_channel(definition, 1, r, closed)
  result[2] = settle_channel(definition, 2, g, closed)
  result[3] = settle_channel(definition, 3, b, closed)
  color.r, color.g, color.b = result[1], result[2], result[3]
  values[id] = color
end

--- Computes the final values: combines the layers of every parameter, applies the gates of the
-- effects that own parameters, runs the AdjustScreenEffects hook, checks what it left and
-- decides which passes are active. Runs on a frame after something changed, on every frame of a
-- fade and on the lazy tick.
function Specter:update_values()
  state.dirty = false

  for i = 1, #parameter_ids do
    local id = parameter_ids[i]
    local definition = parameters[id]
    local computed, neutral = definition.computed, definition.neutral
    local owner = definition.owner
    local gate = owner and gates[owner]
    local closed = gate and !gate.open
    local strength = (gate and definition.scaled) and gate.strength or 1
    local low, high = definition.low, definition.high

    for channel = 1, definition.channels do
      local value

      if closed then
        value = neutral[channel]
      else
        value = combine(definition, id, channel)
        value = neutral[channel] + (value - neutral[channel]) * strength
      end

      computed[channel] = clamp(value, low, high)
    end

    if definition.channels == 1 then
      values[id] = computed[1]
    else
      local color = definition.color

      color.r, color.g, color.b = computed[1], computed[2], computed[3]
      values[id] = color
    end
  end

  --- Lets plugins change the final values of Specter's parameters, after the layers have been
  -- combined and the gates of the effects applied. Called on the client whenever the values are
  -- computed: on a frame after a layer, a parameter or a gate changed, on every frame of a fade,
  -- and eight times a second on the lazy tick while the local player exists. The values are the
  -- final ones, the look and every layer included, so a handler combines its own with what is
  -- there (`math.max`, a factor, an offset) rather than writing a fixed value, which would replace
  -- the look of the server and every layer for that parameter. A change a handler makes holds
  -- until the hook runs again. Change the fields in place; do not return anything
  -- from the handler, or the plugins after it are not asked. A value left out of range is
  -- clamped, a field set to something that is not a number (or a color, for a color parameter)
  -- falls back to the computed value, and a parameter whose effect is turned off stays neutral
  -- unless it is free.
  -- @param values [Map one field per parameter id, among them saturation (Number, 1 leaves the
  --   colors alone and 0 is gray), brightness (Number, 0 leaves it alone), contrast (Number, 1
  --   leaves it alone), motion_blur (Number 0 to 1, 0 for none), refraction (Number how far the
  --   picture is distorted under water, 0 for none; the underwater state sets 0.1 at a strength
  --   of 100 percent) and blur (Number how far the picture is blurred under water, 0 for none;
  --   the underwater state sets 2.5 at a strength of 100 percent); color parameters are Color
  --   objects]
  hook.Run('AdjustScreenEffects', values)

  for i = 1, #parameter_ids do
    local id = parameter_ids[i]
    local definition = parameters[id]
    local owner = definition.owner
    local gate = owner and gates[owner]

    settle(definition, id, gate and !gate.open)
  end

  self:update_passes()
end
