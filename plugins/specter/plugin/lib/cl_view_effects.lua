--- The view effects of Specter: the headbob, which sways the view while the local player walks or
-- runs, the drift, which lets it wander as a camera held in the hand while a look asks for it, and
-- the fall shake, which dips and wobbles it when they land after a fall. All three are the
-- 'headbob' effect (`effects/cl_headbob.lua`, which declares its gate, its parameters and its
-- numbers in `Specter.defaults`).
--
-- `Specter.view` holds the `pitch`, `yaw` and `roll` that are added to the view angles, in
-- degrees: the headbob, the drift and the fall shake, and what handlers of the AdjustViewEffects
-- hook add. What the headbob and the drift should be for the way the player moves and what the
-- hook adds are looked up eight times a second, by the `update` of the effect; on frames the view
-- only follows them smoothly, the drift wanders, the fall is watched for a landing and the shake
-- plays. That frame work runs while the effect is on and until the view has settled after it was
-- turned off; with the effect off and the view settled, frames do nothing but the check of the
-- view in `CalcView`.
--
-- The headbob sways the view only while the player is alive and walking on the ground, out of a
-- vehicle, and the AdjustHeadbob hook changes it then. The drift follows the 'headbob_drift' value
-- times the strength of the effect while the player sees through their own eyes (alive, in first
-- person and not observing, `Specter:is_first_person`) and is not in noclip, wherever they are:
-- standing, walking, jumping, falling, in water or in a vehicle, so that the wander of a camera
-- held in the hand goes on through a jump while a camera flying in noclip stays steady; no hook of
-- its own changes it, a plugin changes the 'headbob_drift' value in AdjustScreenEffects. It is a
-- sum of three waves on each angle, at rates of half the square roots of the primes from 2 to 23
-- radians a second (periods of 2.6 to 8.9 seconds), which no lag brings back in step: 0.4, 0.35
-- and 0.25 of the amplitude from the slowest wave of the angle to the fastest, so that the pitch
-- and the yaw never go beyond the amplitude and the roll, at half of it, beyond half.

if !Specter then
  PLUGIN:set_global('Specter')
end

const IsValid = IsValid
const lerp = Lerp
const math_abs = math.abs
const math_max = math.max
const math_min = math.min
const math_sin = math.sin
const math_cos = math.cos
const math_sqrt = math.sqrt
const pi = math.pi
const two_pi = pi * 2
const four_pi = pi * 4
const settled = 0.001
const pitch_rate_1 = 0.5 * math_sqrt(2)
const pitch_rate_2 = 0.5 * math_sqrt(3)
const pitch_rate_3 = 0.5 * math_sqrt(19)
const yaw_rate_1 = 0.5 * math_sqrt(7)
const yaw_rate_2 = 0.5 * math_sqrt(11)
const yaw_rate_3 = 0.5 * math_sqrt(17)
const roll_rate_1 = 0.5 * math_sqrt(5)
const roll_rate_2 = 0.5 * math_sqrt(13)
const roll_rate_3 = 0.5 * math_sqrt(23)

local defaults = Specter.defaults or {}
local values = Specter.values or {}
local view = Specter.view or { pitch = 0, yaw = 0, roll = 0 }
local view_state = Specter.view_state or { running = false, fall_speed = 0 }
local view_offsets = { pitch = 0, yaw = 0, roll = 0 }
local bob_view = { pitch = 0, yaw = 0, roll = 0 }
local adjusted_view = { pitch = 0, yaw = 0, roll = 0 }
local bob = { phase = 0, speed = 0, pitch = 0, yaw = 0, roll = 0, lean = 0, drift = 0, clock = 0 }
local bob_info = { speed = 0, pitch = 0, yaw = 0, roll = 0, lean = 0 }
local bob_target = { speed = 0, pitch = 0, yaw = 0, roll = 0, lean = 0, drift = 0 }
local shake = { pitch = 0, roll = 0, duration = 0, elapsed = 0 }
local shake_info = { pitch = 0, roll = 0, duration = 0 }

Specter.defaults = defaults
Specter.values = values
Specter.view = view
Specter.view_state = view_state

--- Moves one field of the headbob toward its target by a blend, and puts it at 0 once it is
-- within the settled threshold of a target of 0.
-- @param current [Number]
-- @param target [Number]
-- @param blend [Number 0 to 1]
-- @return [Number]
local function follow(current, target, blend)
  local value = current + (target - current) * blend

  if target == 0 and math_abs(value) < settled then
    return 0
  end

  return value
end

--- Sets the five fields of a headbob to 0.
-- @param info [Map speed, pitch, yaw, roll and lean]
local function reset_bob(info)
  info.speed = 0
  info.pitch = 0
  info.yaw = 0
  info.roll = 0
  info.lean = 0
end

--- Puts the three angles of a view table to 0.
-- @param angles [Map pitch, yaw and roll]
local function reset_angles(angles)
  angles.pitch = 0
  angles.yaw = 0
  angles.roll = 0
end

--- Writes the sum of the headbob and of what the AdjustViewEffects hook adds to `Specter.view`.
local function update_sum()
  view.pitch = bob_view.pitch + view_offsets.pitch
  view.yaw = bob_view.yaw + view_offsets.yaw
  view.roll = bob_view.roll + view_offsets.roll
end

--- Brings the headbob to rest and stops the frame work of the view effects, leaving what the
-- AdjustViewEffects hook adds and the fall shake as they are.
-- @warning [Internal]
function Specter:stop_headbob()
  reset_angles(bob_view)
  reset_bob(bob)

  bob.drift = 0
  view_state.running = false
  view_state.fall_speed = 0
end

--- Puts the view back to where nothing is added to it. Called while effects are not active.
function Specter:reset_view()
  self:stop_headbob()
  reset_angles(view_offsets)
  reset_bob(bob_info)
  reset_bob(bob_target)

  bob_target.drift = 0
  shake.pitch = 0
  shake.roll = 0
  shake.duration = 0
  shake.elapsed = 0

  update_sum()
end

--- Looks up what the view effects should be: the headbob for the way the local player moves and
-- what the AdjustViewEffects hook adds. Called eight times a second by the `update` of the
-- 'headbob' effect; puts the view back while effects are not active or Specter is off.
function Specter:update_view_effects()
  if !self:effects_active() or Config.get('specter_enabled', true) == false then
    self:reset_view()

    return
  end

  self:update_headbob_target()

  if self:is_effect_enabled('headbob') then
    view_state.running = true
  end

  self:update_view_offsets()
end

--- Starts the shake of the view that follows a landing. Does nothing if the local player came
-- down slower than `Specter.defaults.fall_min_speed`.
-- @param speed [Number downward speed right before the landing, in units per second]
function Specter:start_fall_shake(speed)
  local min_speed = defaults.fall_min_speed

  if speed < min_speed then return end

  local intensity = math.Clamp((speed - min_speed) / math_max(defaults.fall_max_speed - min_speed, 1), 0, 1)
  local strength = self:get_effect_strength('headbob')
  local side = math.random(2) == 1 ? 1 : -1
  local info = shake_info

  info.pitch = lerp(intensity, defaults.fall_pitch_min, defaults.fall_pitch_max) * strength
  info.roll = defaults.fall_roll * intensity * strength * side
  info.duration = lerp(intensity, defaults.fall_duration_min, defaults.fall_duration_max)

  --- Lets plugins change the shake of the view that follows a landing. Called on the client
  -- when the local player lands on their feet faster than the fall shake needs, while the
  -- 'headbob' effect is applied. Change the fields in place; do not return anything from the
  -- handler, or the plugins after it are not asked. A field left as something other than a
  -- finite number counts as 0.
  -- @param info [Map the shake: pitch (Number degrees the view dips at most), roll (Number
  --   degrees the view wobbles sideways, the sign being the side it starts on) and duration
  --   (Number seconds, 0 for no shake)]
  -- @param speed [Number downward speed right before the landing, in units per second]
  hook.Run('AdjustFallShake', info, speed)

  shake.pitch = self:read_number(info.pitch, 0)
  shake.roll = self:read_number(info.roll, 0)
  shake.duration = math_max(self:read_number(info.duration, 0), 0)
  shake.elapsed = 0
end

--- Checks whether the local player sways with the headbob: the 'headbob' effect is applied and
-- they are alive and walking on the ground, out of a vehicle.
-- @param client [Player the local player]
-- @return [Boolean]
local function can_bob(client)
  if !Specter:is_effect_enabled('headbob') or !client:Alive() or !client:IsOnGround() then
    return false
  end

  return client:GetMoveType() == MOVETYPE_WALK and !client:InVehicle()
end

--- Writes the headbob for the way the local player moves right now into a headbob table: while
-- they move, the sway of their steps, times the 'headbob_steps' parameter, and the lean into
-- strafing.
-- @param client [Player the local player]
-- @param info [Map speed, pitch, yaw, roll and lean, all 0 when this is called]
local function compute_bob(client, info)
  local velocity = client:GetVelocity()
  local speed = velocity:Length2D()

  if speed <= defaults.bob_min_speed then return end

  local run_speed = math_max(Specter:read_number(Config.get('flow_run_speed', 200), 200), 1)
  local fraction = math_min(speed / run_speed, 1)
  local strength = Specter:get_effect_strength('headbob')
  local steps = values.headbob_steps
  local sideways = math.Clamp(client:EyeAngles():Right():Dot(velocity) / run_speed, -1, 1)

  info.speed = lerp(fraction, defaults.bob_rate_min, defaults.bob_rate_max)
  info.pitch = defaults.bob_pitch * fraction * strength * steps
  info.yaw = defaults.bob_yaw * fraction * strength * steps
  info.roll = defaults.bob_roll * fraction * strength * steps
  info.lean = defaults.bob_lean * sideways * strength
end

--- Returns how far the view of the local player wanders as a camera held in the hand: the
-- 'headbob_drift' value times the strength of the headbob while the 'headbob' effect is applied,
-- they see through their own eyes (`Specter:is_first_person`) and they are not in noclip:
-- standing, walking, in the air, in water or in a vehicle alike; 0 otherwise.
-- @param client [Player the local player]
-- @return [Number degrees]
local function compute_drift(client)
  local drift = values.headbob_drift

  if drift == 0 or !Specter:is_effect_enabled('headbob') or client:GetMoveType() == MOVETYPE_NOCLIP
  or !Specter:is_first_person() then
    return 0
  end

  return drift * Specter:get_effect_strength('headbob')
end

--- Works out what the headbob should be for the way the local player moves right now and runs
-- the AdjustHeadbob hook, and what the drift should be; the view follows the result smoothly every
-- frame. A field that a handler leaves as something other than a finite number counts as 0.
-- Called eight times a second while effects are active.
function Specter:update_headbob_target()
  local client = PLAYER
  local info = bob_info
  local target = bob_target

  reset_bob(info)

  if can_bob(client) then
    compute_bob(client, info)

    --- Lets plugins change the headbob of the local player. Called on the client eight times a
    -- second while the player is alive, on foot and on the ground and the 'headbob' effect is
    -- applied, also when they stand still, in which case every field is 0. The view follows the
    -- result smoothly. Change the fields in place; do not return anything from the handler, or
    -- the plugins after it are not asked. A field left as something other than a finite number
    -- counts as 0.
    -- @param info [Map the headbob: speed (Number how fast the sway cycles, in radians per
    --   second), pitch, yaw and roll (Number degrees of sway on each axis) and lean (Number
    --   degrees the view is rolled to one side, positive to the right)]
    hook.Run('AdjustHeadbob', info)
  end

  target.speed = self:read_number(info.speed, 0)
  target.pitch = self:read_number(info.pitch, 0)
  target.yaw = self:read_number(info.yaw, 0)
  target.roll = self:read_number(info.roll, 0)
  target.lean = self:read_number(info.lean, 0)
  target.drift = compute_drift(client)
end

--- Runs the AdjustViewEffects hook with what the headbob and the fall shake add to the view
-- right now and keeps what the handlers add or take off. Called eight times a second while
-- effects are active.
function Specter:update_view_offsets()
  adjusted_view.pitch = bob_view.pitch
  adjusted_view.yaw = bob_view.yaw
  adjusted_view.roll = bob_view.roll

  --- Lets plugins change what Specter adds to the view angles of the local player. Called on the
  -- client eight times a second while the player is in the game with a character and Specter is
  -- on (the 'specter_enabled' config), with what the headbob and the fall shake add on their own,
  -- and also when the 'headbob' effect is turned off, in which case the angles are 0. What a
  -- handler adds to or takes off an angle is kept and added every frame until the hook runs
  -- again; an angle left as something other than a finite number adds nothing. The angles are
  -- not added while the player is seen in third person or looks through another entity. Change
  -- the fields in place; do not return anything from the handler, or the plugins after it are
  -- not asked.
  -- @param view [Map angles added to the view, in degrees: pitch (Number, positive looks down),
  --   yaw (Number, positive turns left) and roll (Number, positive tilts to the right)]
  hook.Run('AdjustViewEffects', adjusted_view)

  view_offsets.pitch = self:read_number(adjusted_view.pitch, bob_view.pitch) - bob_view.pitch
  view_offsets.yaw = self:read_number(adjusted_view.yaw, bob_view.yaw) - bob_view.yaw
  view_offsets.roll = self:read_number(adjusted_view.roll, bob_view.roll) - bob_view.roll

  update_sum()
end

--- Notices a landing: tracks the downward speed while the local player is in the air and starts
-- the fall shake when they land on their feet.
-- @param client [Player the local player]
local function watch_fall(client)
  local on_foot = client:Alive() and client:GetMoveType() == MOVETYPE_WALK and !client:InVehicle()

  if on_foot and !client:IsOnGround() then
    view_state.fall_speed = math_max(-client:GetVelocity().z, 0)
  elseif view_state.fall_speed > 0 then
    if on_foot and client:WaterLevel() < 2 then
      Specter:start_fall_shake(view_state.fall_speed)
    end

    view_state.fall_speed = 0
  end
end

--- Advances the view effects by a frame: notices landings while the 'headbob' effect is on,
-- moves the headbob and the drift toward what `Specter:update_headbob_target` last asked for,
-- lets the view wander by the drift, plays the fall shake and writes the result to
-- `Specter.view`. A field of the headbob whose target is 0 is put at 0 once it is within 0.001 of
-- it, so that the view of a player who stands still without a drift is exactly unchanged and
-- `CalcView` returns at once. Once the effect is off and the view has settled it stops running
-- until the effect is on again.
-- @param frame_time [Number seconds since the last frame]
function Specter:update_view(frame_time)
  local client = PLAYER

  if !IsValid(client) then return end

  local enabled = self:is_effect_enabled('headbob')

  if enabled then
    watch_fall(client)
  end

  local target = bob_target
  local blend = math_min(frame_time * defaults.bob_smoothing, 1)

  bob.speed = follow(bob.speed, target.speed, blend)
  bob.pitch = follow(bob.pitch, target.pitch, blend)
  bob.yaw = follow(bob.yaw, target.yaw, blend)
  bob.roll = follow(bob.roll, target.roll, blend)
  bob.lean = follow(bob.lean, target.lean, blend)
  bob.drift = follow(bob.drift, target.drift, blend)

  local phase = (bob.phase + bob.speed * frame_time) % two_pi

  bob.phase = phase

  local pitch = math_sin(phase * 2) * bob.pitch
  local yaw = math_sin(phase) * bob.yaw
  local roll = math_cos(phase) * bob.roll + bob.lean
  local drift = bob.drift

  if drift != 0 then
    local clock = bob.clock + frame_time

    bob.clock = clock
    pitch += drift * (0.4 * math_sin(clock * pitch_rate_1) + 0.35 * math_sin(clock * pitch_rate_2 + 1.7)
      + 0.25 * math_sin(clock * pitch_rate_3 + 3.4))
    yaw += drift * (0.4 * math_sin(clock * yaw_rate_1 + 5.1) + 0.35 * math_sin(clock * yaw_rate_2 + 0.6)
      + 0.25 * math_sin(clock * yaw_rate_3 + 2.3))
    roll += drift * (0.2 * math_sin(clock * roll_rate_1 + 4) + 0.175 * math_sin(clock * roll_rate_2 + 5.7)
      + 0.125 * math_sin(clock * roll_rate_3 + 1.1))
  end

  if shake.duration > 0 then
    local elapsed = shake.elapsed + frame_time

    shake.elapsed = elapsed

    local progress = elapsed / shake.duration

    if progress < 1 then
      pitch += shake.pitch * math_sin(pi * math_sqrt(progress))
      roll += shake.roll * math_sin(four_pi * progress) * (1 - progress)
    else
      shake.duration = 0
    end
  end

  bob_view.pitch = pitch
  bob_view.yaw = yaw
  bob_view.roll = roll

  if !enabled and shake.duration == 0 and math_abs(bob.pitch) + math_abs(bob.yaw) + math_abs(bob.roll)
  + math_abs(bob.lean) + math_abs(drift) < settled then
    self:stop_headbob()
  end

  update_sum()
end
