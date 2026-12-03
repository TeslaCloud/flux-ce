--- The effects of Specter, their gates, their settings and their lazy tick. An effect is a named
-- unit that the server and the player can turn off: it may declare parameters, which read
-- neutral while its gate is closed unless they are free, it may draw one or more passes (see
-- `lib/cl_pipeline.lua`) and
-- it may follow a state of the game in its `update` method. An effect with a gate and nothing
-- else is a switch that its own code asks, as the heartbeat and headbob effects are. Effects are
-- files of the `effects` folders (see `lib/sh_folders.lua`); `Specter:register_effect` takes what
-- such a file declares.
--
-- The gate of an effect is open when Specter is on (the 'specter_enabled' config), the
-- effect's own config allows it, the player has not turned it off and no handler of the
-- ShouldApplyScreenEffect hook vetoes it. Gates are looked up eight times a second and right
-- after a config or a client setting changes, never on every frame; `Specter:is_effect_enabled`
-- and `Specter:get_effect_strength` return what was last looked up.
--
-- The client settings of every effect that names them are registered by Specter in the
-- 'settings.categories.specter' category, under the master switch 'specter_effects', which turns
-- off every effect that has a player switch. They are registered from the RegisterClientSettings
-- hook, once every plugin and the project have loaded, by rising `settings_order` of their effects
-- and then by effect id, so that the menu does not follow the order in which files are
-- included; an effect registered later gets its settings at once, after the others. Their phrases
-- follow the effect id: 'settings.specter.<effect id>.name' and '.desc' for the switch, and
-- 'settings.specter.<effect id>.strength.name' and '.desc' for the strength slider; a project or a
-- plugin whose effect has settings adds these phrases to its own language files. The settings are
-- named '<effect id>_effect' and '<effect id>_effect_strength' by convention. The switch of an
-- effect is on until the player turns it off, or, for an effect with `opt_in`, off until they turn
-- it on. Further rows an effect declares in `extra_settings`, complete setting definitions with
-- their own phrases, follow its switch and slider in the same category, whatever its gate.

if !Specter then
  PLUGIN:set_global('Specter')
end

--- The id of the client setting that is the player's master switch of the effects.
const master_setting = 'specter_effects'

--- The client settings category of the master switch and of the settings of every effect.
const category = 'settings.categories.specter'

const default_order = 1000
const method_keys = { 'prepare', 'fallback', 'update', 'stop', 'read_back' }
const table_keys = { 'parameters', 'reads', 'defaults', 'extra_settings' }
const number_keys = { 'order', 'settings_order', 'max_strength' }
const string_keys = { 'config', 'setting', 'strength' }
const boolean_keys = { 'always', 'first_person', 'opt_in' }
const is_finite = math.is_finite

local effects = Specter.effects or {}
local effect_ids = Specter.effect_ids or {}
local gates = Specter.gates or {}
local parameters = Specter.parameters or {}
local config_keys = Specter.effect_configs or {}
local setting_ids = Specter.effect_settings or {}
local update_list = Specter.update_list or {}
local defaults = Specter.defaults or {}

Specter.effects = effects
Specter.effect_ids = effect_ids
Specter.gates = gates
Specter.parameters = parameters
Specter.effect_configs = config_keys
Specter.effect_settings = setting_ids
Specter.update_list = update_list
Specter.settings_ready = false

--- The numbers the built-in effects are built from, by name, declared in the `defaults` of their
-- effect files; a project may change any of them. It exists on the client only.
Specter.defaults = defaults

local function is_switch_visible(setting)
  return Specter:is_effect_allowed(setting.effect) and ClientSettings:get(master_setting, true) != false
end

--- Checks whether the player has the switch of an effect on, which is on by default unless the
-- effect is `opt_in`.
-- @param effect [Map effect definition with a `setting`]
-- @return [Boolean]
local function is_switched_on(effect)
  return ClientSettings:get(effect.setting, !effect.opt_in) != false
end

local function is_strength_visible(setting)
  local effect = effects[setting.effect]

  if !effect or !is_switch_visible(setting) then
    return false
  end

  return !effect.setting or is_switched_on(effect)
end

const function compare_effects(a, b)
  if a.order != b.order then
    return a.order < b.order
  end

  return a.id < b.id
end

const function compare_settings(a, b)
  if a.settings_order != b.settings_order then
    return a.settings_order < b.settings_order
  end

  return a.id < b.id
end

--- Registers the switch and the strength slider of an effect as client settings, if it names
-- them, and then its `extra_settings`, in Specter's category.
-- @warning [Internal]
-- @param id [String effect id]
-- @param effect [Map effect definition]
function Specter:register_effect_settings(id, effect)
  local phrase = 'settings.specter.'..id

  if effect.setting then
    ClientSettings:register_setting(effect.setting, {
      type = 'boolean',
      default = !effect.opt_in,
      category = category,
      name = phrase..'.name',
      description = phrase..'.desc',
      effect = id,
      visible = is_switch_visible
    })
  end

  if effect.strength then
    ClientSettings:register_setting(effect.strength, {
      type = 'number',
      default = 100,
      min = 10,
      max = effect.max_strength or 100,
      category = category,
      name = phrase..'.strength.name',
      description = phrase..'.strength.desc',
      effect = id,
      visible = is_strength_visible
    })
  end

  for _, setting in ipairs(effect.extra_settings or {}) do
    setting.category = category

    ClientSettings:register_setting(setting.id, setting)
  end
end

--- Registers the master switch, then the settings of every registered effect, its `extra_settings`
-- included, by rising `settings_order` and effect id; the settings of effects registered
-- afterward are registered when their effect is. Called from the RegisterClientSettings hook, once
-- every plugin and the project have loaded and again after a refresh of the code; the menu keeps
-- the place of a setting that is registered again.
function Specter:register_settings()
  ClientSettings:register_setting(master_setting, {
    type = 'boolean',
    default = true,
    category = category,
    name = 'settings.specter.enabled.name',
    description = 'settings.specter.enabled.desc',
    visible = || -> Config.get('specter_enabled', true) != false
  })

  local sorted = {}

  for _, effect in pairs(effects) do
    if effect.setting or effect.strength or effect.extra_settings then
      sorted[#sorted + 1] = effect
    end
  end

  table.sort(sorted, compare_settings)

  for i = 1, #sorted do
    self:register_effect_settings(sorted[i].id, sorted[i])
  end

  self.settings_ready = true
end

--- Adds numbers to `Specter.defaults` that it does not have yet, so that values a project has
-- changed survive a refresh of the code.
-- @param numbers [Map names to numbers]
function Specter:add_defaults(numbers)
  for key, value in pairs(numbers) do
    if defaults[key] == nil then
      defaults[key] = value
    end
  end
end

--- Refuses an effect definition with an error that names the effect.
-- @warning [Internal]
-- @param id [String effect id]
-- @param reason [String]
function Specter:refuse_effect(id, reason)
  ErrorNoHalt("Not registering the '"..id.."' Specter effect! "..reason..'\n')
end

--- Checks that the fields of a definition under some keys are nil or pass a check.
-- @param id [String effect id]
-- @param definition [Map effect definition]
-- @param keys [List<String> the keys]
-- @param test [Function the check of a value]
-- @param kind [String what a value is, for the error]
-- @return [Boolean true if they fit, nil if the definition is refused]
local function check_fields(id, definition, keys, test, kind)
  for _, key in ipairs(keys) do
    local value = definition[key]

    if value != nil and !test(value) then
      return Specter:refuse_effect(id, "Its '"..key.."' is not "..kind..'!')
    end
  end

  return true
end

--- Checks the parameters, the `reads`, the `defaults` and the `extra_settings` of an effect
-- definition.
-- @param id [String effect id]
-- @param definition [Map effect definition]
-- @return [Boolean true if they fit, nil if the definition is refused]
local function check_tables(id, definition)
  for param_id, param in pairs(definition.parameters or {}) do
    if !isstring(param_id) or !istable(param) then
      return Specter:refuse_effect(id, "Its parameter '"..tostring(param_id).."' is not a table under a string id!")
    end

    local fits, reason = Specter:check_parameter(param)

    if !fits then
      return Specter:refuse_effect(id, "Its parameter '"..param_id.."' does not fit: "..reason)
    end
  end

  for _, param_id in pairs(definition.reads or {}) do
    if !isstring(param_id) then
      return Specter:refuse_effect(id, "Its 'reads' is not a list of parameter ids!")
    end
  end

  for key, value in pairs(definition.defaults or {}) do
    if !isstring(key) or !is_finite(value) then
      return Specter:refuse_effect(id, "Its 'defaults' is not a Map of names to finite numbers!")
    end
  end

  local extra_settings = definition.extra_settings or {}
  local is_list = table.IsSequential(extra_settings)

  for _, setting in pairs(extra_settings) do
    if !is_list or !istable(setting) or !isstring(setting.id) then
      return Specter:refuse_effect(id, "Its 'extra_settings' is not a list of setting definitions with a string id!")
    end
  end

  return true
end

--- Checks the fields of an effect definition that are not about its passes.
-- @param id [String effect id]
-- @param definition [Map effect definition]
-- @return [Boolean true if it fits, nil if it is refused]
local function check_definition(id, definition)
  return check_fields(id, definition, method_keys, isfunction, 'a function')
    and check_fields(id, definition, table_keys, istable, 'a table')
    and check_fields(id, definition, number_keys, is_finite, 'a finite number')
    and check_fields(id, definition, string_keys, isstring, 'a string')
    and check_fields(id, definition, boolean_keys, isbool, 'a Boolean')
    and check_tables(id, definition)
end

--- Makes the parameters an earlier definition of an effect declared and a later one does not list
-- free parameters again.
-- @param previous [Map earlier effect definition]
-- @param definition [Map later effect definition]
local function release_parameters(previous, definition)
  local listed = definition.parameters or {}
  local owned = previous.owned

  for i = 1, #owned do
    local param_id = owned[i]
    local param = parameters[param_id]

    if param and param.owner == previous.id and listed[param_id] == nil then
      param.owner = nil
    end
  end
end

--- Registers the parameters an effect declares, which `check_tables` has checked.
-- @param id [String effect id]
-- @param definition [Map effect definition]
-- @return [List<String> the ids of every parameter, sorted, List<String> the ids of the free ones,
--   sorted]
local function register_parameters(id, definition)
  local owned, free = {}, {}

  for param_id, param in pairs(definition.parameters or {}) do
    if param.free then
      param.owner = nil
      free[#free + 1] = param_id
    else
      param.owner = id
    end

    Specter:register_parameter(param_id, param)
    owned[#owned + 1] = param_id
  end

  table.sort(owned)
  table.sort(free)

  return owned, free
end

--- Rebuilds the list of the effects that have an `update` method, by rising `order` and id.
local function rebuild_update_list()
  for i = #update_list, 1, -1 do
    update_list[i] = nil
  end

  for _, effect in pairs(effects) do
    if effect.update then
      update_list[#update_list + 1] = effect
    end
  end

  table.sort(update_list, compare_effects)
end

--- Registers an effect, or replaces a registered one. This is what the files of the `effects`
-- folders are registered with (see the module overview for the file, every field and method,
-- and examples); code that has to register an effect at runtime calls it with a table of the
-- same fields, whose functions are called with the effect as `self` all the same. Every field is
-- optional, and the definition table is kept and completed with fields of Specter (`id`, `owned`,
-- `free_parameters`, `steps`, `active`, `failed`, `render_targets` and `targets_made`, and
-- `reads`, `order` and `settings_order` where it has none; the `category` of each of its
-- `extra_settings`), which an effect does not use for anything of its own.
-- ```
-- Specter:register_effect('film_grain', {
--   config = 'my_plugin_grain',
--   setting = 'film_grain_effect',
--   strength = 'film_grain_effect_strength',
--   parameters = {
--     film_grain = { default = 0, min = 0, max = 1, combine = 'max', scaled = true }
--   },
--   shader = 'my_plugin/grain',
--   order = 350,
--   constants = function(self, material, values)
--     Shadow.set_constants(material, values.film_grain, RealTime() % 1000)
--   end
-- })
-- ```
-- The gate: `config` is the key of a Boolean config with which the server allows the effect
-- (none: always allowed), `setting` and `strength` are the ids of the player's switch and strength
-- slider (none: the player has no say; the strength is 1), `opt_in` (Boolean) turns the switch off
-- until the player turns it on, `max_strength` is the top of the slider in percent (100 by
-- default) and `settings_order` places the two settings in the menu (1000 by default, lower first,
-- then by effect id). `extra_settings` is a list of further client setting definitions, each a
-- table that `ClientSettings:register_setting` takes with the setting id in its `id` field, which
-- Specter registers as they are, in its category, right after the switch and the slider of the
-- effect and whatever the gate (the antialiasing shows the game's own antialiasing level in a
-- read-only 'info' row this way). `parameters` maps the ids of the parameters
-- the effect declares to their definitions (see `Specter:register_parameter`): they read neutral
-- while the gate is closed, those marked `scaled` are scaled by the player's strength, and those
-- marked `free` are left alone by the gate and the strength. `reads` lists the ids of parameters
-- of other effects that the passes use. `defaults` is a Map of names to numbers added to
-- `Specter.defaults` (`Specter:add_defaults`).
--
-- When the passes draw: while the gate is open and a parameter the effect declares or reads,
-- other than a passive one, differs from neutral; with `always` (Boolean) while the gate is open,
-- whatever the parameters are (the antialiasing, behind a player switch); and, whatever the
-- gate, while a `free` parameter of the effect that is not `passive` differs from neutral, which
-- then draws with the other parameters of the effect neutral; a passive parameter never makes the
-- passes draw, free or not. Nothing draws while the 'specter_enabled' config is off.
--
-- The frame: `order` (Number, 1000 by default) places the passes of the effect among those of
-- the others and its `update` among the other updates, by id where orders are equal (the module
-- overview lists the orders open to plugins and projects), and `first_person` (Boolean) draws the
-- passes only while `Specter:is_first_person()` holds. The passes are `shader`, `constants` and
-- the other fields of a pass on the effect itself, or a list of them in `passes`, with the
-- render targets they draw into in `targets` (see `lib/cl_pipeline.lua`).
--
-- The methods, each optional: `prepare(values)` when the final values are computed while a pass
-- is active, `fallback(values)` in place of the passes while a shader of theirs is unavailable,
-- `update()` on the lazy tick (see `Specter:update_effects`), `stop()` when an error stops the
-- effect (see `Specter:fail_effect`), and `read_back(target)` at the start of the frame after one in
-- which a pass asked for a read-back of that render target with `Specter:request_read_back`, with
-- the target pushed (see `lib/cl_pipeline.lua`). Every method and function of a pass runs
-- protected: one that raises an error is reported once with the id of the effect, every render
-- target the pipeline pushed is popped, the render state a failed pass may have left on is turned
-- off (see `lib/cl_pipeline.lua`), the `stop` method of the effect runs, and the effect is neither
-- drawn nor updated again until it is registered again (a refresh of its file does that), while
-- the other effects go on.
--
-- Registering an effect again replaces its definition; parameters the earlier definition declared
-- and the later one does not list stay registered as free parameters, which no gate affects. A
-- definition with a field of the wrong type, a parameter definition that `Specter:register_parameter`
-- would refuse or a pass that does not fit is refused as a whole with an error that names the
-- effect, before anything of it is registered.
-- @param id [String effect id]
-- @param definition [Map effect definition]
-- @return [Boolean whether it was registered]
function Specter:register_effect(id, definition)
  if !isstring(id) or !istable(definition) or !check_definition(id, definition) then
    return false
  end

  local steps = self:read_passes(id, definition)

  if !steps then
    return false
  end

  local previous = effects[id]

  if previous then
    release_parameters(previous, definition)
  end

  definition.id = id
  definition.owned, definition.free_parameters = register_parameters(id, definition)
  definition.reads = definition.reads or {}
  definition.order = definition.order or default_order
  definition.settings_order = definition.settings_order or default_order
  definition.steps = steps
  definition.render_targets = {}
  definition.targets_made = false
  definition.active = false
  definition.failed = false

  if !previous then
    effect_ids[#effect_ids + 1] = id
  end

  effects[id] = definition

  if !gates[id] then
    local gated = definition.config != nil or definition.setting != nil

    gates[id] = { open = !gated, strength = 1 }
  end

  if definition.config then
    config_keys[definition.config] = true
  end

  if definition.setting then
    setting_ids[definition.setting] = true
  end

  if definition.strength then
    setting_ids[definition.strength] = true
  end

  if definition.defaults then
    self:add_defaults(definition.defaults)
  end

  if self.settings_ready then
    self:register_effect_settings(id, definition)
  end

  rebuild_update_list()

  self:update_pass_list()
  self:invalidate()

  return true
end

--- Stops an effect whose method or pass raised an error: reports the error with the id of the
-- effect, and the effect is neither drawn nor updated again until it is registered again. The
-- first time, the `stop` method of the effect, if it has one, runs inside `pcall` to take away what
-- the effect keeps on the screen or running; an error in it is reported and goes no further.
-- @warning [Internal]
-- @param effect [Map effect definition]
-- @param stage [String what raised the error: 'update', 'prepare', 'shader', 'pass' or 'read_back']
-- @param message [Any the error]
-- @return [Boolean false]
function Specter:fail_effect(effect, stage, message)
  local stopping = !effect.failed

  effect.failed = true
  effect.active = false

  ErrorNoHalt("Specter: the '"..effect.id.."' effect raised an error in its "..stage..' and is stopped until it is '
    ..'registered again: '..tostring(message)..'\n')

  local stop = effect.stop

  if stopping and stop then
    local ran, stop_message = pcall(stop, effect)

    if !ran then
      ErrorNoHalt("Specter: the '"..effect.id.."' effect raised an error in its stop as well: "
        ..tostring(stop_message)..'\n')
    end
  end

  self:invalidate()

  return false
end

--- Calls the `update` method of every registered effect that has one, by rising `order` and id;
-- effects without one cost nothing here. Called on the lazy tick, eight times a second while the
-- local player exists, after the gates are looked up and before the final values are computed;
-- never on a frame. An update follows a state of the game and sets or removes the layer of its
-- effect; it is called whether the gate of the effect is open or not, so that it can take its
-- layer away when the gate closes. An update that raises an error stops its effect
-- (`Specter:fail_effect`); the others are called all the same.
function Specter:update_effects()
  for i = 1, #update_list do
    local effect = update_list[i]

    if effect.failed then continue end

    local ran, message = pcall(effect.update, effect)

    if !ran then
      self:fail_effect(effect, 'update', message)
    end
  end
end

--- Reads a number that a handler of a hook left in a table: the value if it is a finite number,
-- the default otherwise.
-- @param value [Any what the handler left]
-- @param default [Number]
-- @return [Number]
function Specter:read_number(value, default)
  return is_finite(value) ? value : default
end

--- Checks whether the server allows an effect: Specter is on and the config of the effect, if it
-- has one, is on.
-- @param id [String effect id]
-- @return [Boolean false if it is not allowed or there is no such effect]
function Specter:is_effect_allowed(id)
  local effect = effects[id]

  if !effect or Config.get('specter_enabled', true) == false then
    return false
  end

  local key = effect.config

  return !key or Config.get(key, true) != false
end

--- Checks whether an effect is applied to the local player: the server allows it, the player has
-- not turned it or every effect off and no handler of the ShouldApplyScreenEffect hook vetoes it.
-- Returns what was last looked up, eight times a second or right after a config or a setting
-- changed.
-- @param id [String effect id]
-- @return [Boolean]
function Specter:is_effect_enabled(id)
  local gate = gates[id]

  return gate != nil and gate.open and effects[id] != nil
end

--- Returns the strength the local player has set for an effect, as last looked up.
-- @param id [String effect id]
-- @return [Number multiplier of the effect, 1 being the default and for an effect without a
--   strength slider; 0 if there is no such effect]
function Specter:get_effect_strength(id)
  local gate = gates[id]

  if !gate or !effects[id] then
    return 0
  end

  return gate.strength
end

--- Looks up whether an effect would apply right now.
-- @param id [String effect id]
-- @param effect [Map effect definition]
-- @return [Boolean]
local function evaluate_gate(id, effect)
  if !Specter:is_effect_allowed(id) then
    return false
  end

  if effect.setting then
    if ClientSettings:get(master_setting, true) == false or !is_switched_on(effect) then
      return false
    end
  end

  --- Asks whether an effect of Specter should be applied to the local player. Called on the client
  -- eight times a second and right after a config or a client setting changes, for every
  -- registered effect that the server allows and the player has not turned off, while the local
  -- player exists. The built-in effects are 'grade', 'grain', 'chromatic_aberration', 'sharpen',
  -- 'bloom', 'adaptation', 'antialiasing', 'vignette', 'motion_blur', 'low_health', 'heartbeat',
  -- 'underwater', 'headbob', 'lens_distortion', 'compression' and 'tape'. A vetoed effect counts as
  -- turned off: the parameters it declares read neutral, except free ones, and its passes are not
  -- drawn, except while a free parameter of it differs from neutral (a vetoed 'underwater' still
  -- wobbles and blurs when another plugin sets 'refraction' or 'blur', without its tint). The id of
  -- the color grade, which has no switch of its own, is asked as well, so a handler that returns
  -- false for every id also turns off the server's look; the bloom is not drawn while the grade,
  -- which adds it, is vetoed.
  -- ```
  -- function MyPlugin:ShouldApplyScreenEffect(id)
  --   if id == 'heartbeat' and PLAYER:get_nv('observer') then
  --     return false
  --   end
  -- end
  -- ```
  -- @param id [String effect id]
  -- @return [Boolean Return false to veto the effect; return nothing to let the other handlers
  --   decide]
  return hook.Run('ShouldApplyScreenEffect', id) != false
end

--- Reads the strength the player has set for an effect.
-- @param effect [Map effect definition]
-- @return [Number 1 for an effect without a strength slider]
local function read_strength(effect)
  local setting = effect.strength

  if !setting then
    return 1
  end

  return (tonumber(ClientSettings:get(setting, 100)) or 100) * 0.01
end

--- Looks up the gate of every effect, and marks the final values for computing if a gate that
-- matters to them changed. Called eight times a second and when a config or a client setting
-- that a gate depends on changes; does nothing before the local player exists.
function Specter:update_gates()
  if !IsValid(PLAYER) then return end

  local changed = false

  for i = 1, #effect_ids do
    local id = effect_ids[i]
    local effect = effects[id]
    local gate = gates[id]
    local open = evaluate_gate(id, effect)
    local strength = read_strength(effect)

    if gate.open != open or gate.strength != strength then
      gate.open = open
      gate.strength = strength

      if #effect.owned > 0 or #effect.steps > 0 then
        changed = true
      end
    end
  end

  if changed then
    self:invalidate()
  end
end

--- Checks whether a config key is one that a gate depends on.
-- @param key [String config key]
-- @return [Boolean]
function Specter:is_gate_config(key)
  return key == 'specter_enabled' or config_keys[key] == true
end

--- Checks whether a client setting is one that a gate depends on: the master switch, or the
-- switch or the strength slider of a registered effect.
-- @param id [String setting id]
-- @return [Boolean]
function Specter:is_gate_setting(id)
  return id == master_setting or setting_ids[id] == true
end

--- Checks whether effects that follow the local player make sense right now: the local player
-- has been initialized, has a character loaded if the Characters plugin is there, and neither
-- the intro nor the main menu is open.
-- @return [Boolean]
function Specter:effects_active()
  local client = PLAYER

  if !IsValid(client) or !client:has_initialized() or IsValid(Flux.intro_panel) then
    return false
  end

  if client.is_character_loaded and !client:is_character_loaded() then
    return false
  end

  return true
end

--- Checks whether the local player sees the world through their own eyes: effects are active
-- (`Specter:effects_active`), the player is alive, not seen in third person, not looking through
-- another entity and not observing.
-- @return [Boolean]
function Specter:is_first_person()
  if !self:effects_active() then
    return false
  end

  local client = PLAYER

  if !client:Alive() or client:ShouldDrawLocalPlayer() or GetViewEntity() != client then
    return false
  end

  return !client:get_nv('observer') and client:GetObserverMode() == OBS_MODE_NONE
end

--- Returns a health of the local player as a fraction of their maximum health, from 0 to 1: the
-- stock source of `Specter:get_health_fraction`, also used for the health a hit leaves.
-- @param health [Number a health of the local player]
-- @return [Number 0 to 1]
function Specter:get_stock_health_fraction(health)
  return math.Clamp(health / math.max(PLAYER:GetMaxHealth(), 1), 0, 1)
end

--- Returns how much of their health the local player has left, the one place Specter reads their
-- condition from: the answer of the GetPlayerHealthFraction hook when a handler gives a finite
-- number, otherwise their health over their maximum health; 0 while they are dead. The low health
-- picture, the saturation drain, the motion blur and the heartbeat all follow it. Called on the lazy
-- tick, at the swells of the low health picture and the beats of the heartbeat, and at each hit,
-- never on a frame.
-- @return [Number 1 at full health or above, 0 with no health left or dead, Boolean true when a
--   handler of GetPlayerHealthFraction gave it]
function Specter:get_health_fraction()
  local client = PLAYER

  if !IsValid(client) or !client:Alive() then
    return 0, false
  end

  --- Lets a plugin that owns the condition of the local player say how much of their health they
  -- have left, in place of the health and maximum health of the player, for the low health
  -- picture, the saturation drain, the motion blur and the heartbeat of Specter. Called on the
  -- client on the lazy tick, at the swells of the low health picture and the beats of the
  -- heartbeat, and at each hit, never on a frame, and not while the player is dead. The first
  -- handler that returns a value decides; a finite number is clamped to 0 to 1, anything else
  -- leaves the fraction to the health of the player. A plugin that answers it reports the hits of
  -- the player with `Specter:surge_low_health`, and the 'player_hurt' game event then surges with
  -- its answer.
  -- @param client [Player the local player]
  -- @return [Number 0 (no health left) to 1 (full health), or nil for the health of the player]
  local answer = hook.Run('GetPlayerHealthFraction', client)

  if is_finite(answer) then
    return math.Clamp(answer, 0, 1), true
  end

  return self:get_stock_health_fraction(client:Health()), false
end
