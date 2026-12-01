--- The edges of the low health picture: below a fraction of their health the edges of the local
-- player's picture split into color fringes and turn red, a red that swells with the beats of
-- their heart, and every hit they take raises both at once before they settle back. It is part of
-- the 'low_health' effect (`effects/cl_low_health.lua`, which declares its gate and its numbers in
-- `Specter.defaults`) and is drawn by the grade from three layers:
--
-- * 'low_health_radius' holds the 'chromatic_aberration_radius' (`edge_radius`), which keeps the
--   fringes out of the middle of the picture: at the default of 0.5 (or anything from 0.48) the
--   middle third of the screen has none, unless a layer of a higher priority sets another radius.
--   It is at full weight and at `edge_radius` whenever one of the two layers below is there. When
--   the health falls below `edge_health` without a hit, it comes first at a radius of 0.0001 with
--   an 'edge_tint' of 0.0001, so that the grade switches to its edge variant on a frame that
--   differs from the one before by at most a level or two of 8 bits in a small part of the pixels;
--   from the next lazy tick the radius grows to `edge_radius` over half a second, and the first
--   swell waits for it. A hit brings it to `edge_radius` at once. It goes last: once both are gone
--   it shrinks back to 0.0001 and is forgotten. While it is there it also takes the middle away
--   from the chromatic aberration of the look and of every other layer, gradually as it grows and
--   shrinks.
-- * 'low_health_edges' holds the level: the 'edge_tint' and the 'chromatic_aberration'. A swell
--   fades it up to the level in 0.12 seconds, then the red down by `pulse_depth` of it in half the
--   time until the next swell is expected, and holds it there. The heartbeat
--   (`lib/cl_heartbeat.lua`) swells it with the beats it plays; when no beat follows within the
--   interval of the last one and a quarter of a second (the heartbeat switched off, not allowed,
--   vetoed, silenced or not beating at that health), a timer swells it every `pulse_calm` seconds.
--   Two swells are never closer than 0.35 seconds, whatever drives them, a stop and a start again
--   between them included: a beat within that time is skipped, and a start or a calm swell within
--   it swells when it is over. While the edges pulse the calm timer is always set; one that fires
--   at a level of 0 only sets itself again, so the swells go on once the level is above 0 unless
--   the lazy tick takes the edges away first.
-- * 'low_health_surge' holds a hit: `surge` times the level, at once, faded out in the time that
--   brings it back to the level after `surge_time` seconds (and below it afterward, where the
--   edges layer shows again). The fringes rise exactly `surge` times. The red is mixed in by an
--   amount that saturates toward the rim, so at the rim it rises less (from 0.46 to 0.84 of the
--   way to the color at health 0.3, from 0.75 to 0.98 at 0.05) while further in it rises `surge`
--   times, which also spreads it inward. A value that `surge` times the level would take above
--   the top of its range (3 for the 'edge_tint', 40 for the 'chromatic_aberration') stops there:
--   it rises less and is back at the level sooner than `surge_time`; with the defaults neither
--   does. A hit while the surge settles raises it again from where it is within a tenth of a
--   second and starts the settling over, so that hits closer together than `surge_time` hold the
--   picture up, falling a little between them and rising with each (between 2.25 and 3 times the
--   level for hits 0.3 seconds apart).
--
-- Whether the edges show is looked up eight times a second, on the lazy tick; the level of the
-- layers is taken from the health at every swell and every hit, and a hit is known from the
-- 'player_hurt' game event as soon as it arrives (see the handler of Specter in `cl_hooks.lua`).
-- The health is `Specter:get_health_fraction()`: a plugin that owns the condition of the player
-- answers the GetPlayerHealthFraction hook to replace it, and reports hits with
-- `Specter:surge_low_health`.
-- They stop with a fade of a second: the red and the fringes go in its first half and the radius
-- shrinks in the second, and nothing of them is left after it. While one of the layers fades,
-- every frame computes the final values again, which runs the AdjustScreenEffects hook and the
-- `prepare` of every active effect; a frame between two fades does nothing for them, and above the
-- threshold nothing runs for them but the look-up on the lazy tick. A health that moves back and
-- forth across `edge_health` faster than the edges start (under about a second) shows no red at all
-- and only moves the radius in and out, which keeps frames computing while it lasts.

if !Specter then
  PLUGIN:set_global('Specter')
end

const RealTime = RealTime
const math_max = math.max
const is_finite = math.is_finite
const edges_layer = 'low_health_edges'
const surge_layer = 'low_health_surge'
const radius_layer = 'low_health_radius'
const calm_timer = 'fl_specter_low_health_calm'
const ebb_timer = 'fl_specter_low_health_ebb'
const settle_timer = 'fl_specter_low_health_settle'
const withdraw_timer = 'fl_specter_low_health_withdraw'
const swell_time = 0.12
const swell_spacing = 0.35
const beat_grace = 0.25
const rise_time = 0.1
const radius_time = 0.5
const stop_fade = 1
const switch_radius = 0.0001
const switch_tint = 0.0001

--- The shortest wait of the calm timer, so that one that fires a moment before the spacing ends
-- comes back on a later frame.
const least_wait = 0.001

local defaults = Specter.defaults or {}
local edges = Specter.low_health_edges
  or { stage = 'off', last_swell = -math.huge, ebb = 0, settled = 0, withdraw = 0 }
local edges_values = { edge_tint = 0, chromatic_aberration = 0 }
local surge_values = { edge_tint = 0, chromatic_aberration = 0 }
local radius_values = { chromatic_aberration_radius = 0, edge_tint = switch_tint }
local layer_options = { fade = 0 }
local calm_swell

Specter.defaults = defaults
Specter.low_health_edges = edges

--- Returns the level of the edges of the low health picture for a fraction of health: 0 at
-- `edge_health` (taken between 0.01 and 1) and above, rising to 1 with no health left as one minus
-- the square of the fraction of the threshold that is left, times the player's strength of the
-- effect. It is 0 while the gate of the 'low_health' effect is closed, the effect has been stopped
-- by an error, effects are not active or the local player is dead.
-- @param fraction [Number how much of their health the local player has, 0 to 1]
-- @return [Number 0 to 1]
function Specter:get_low_health_level(fraction)
  if !self:is_effect_enabled('low_health') or self.effects.low_health.failed or !self:effects_active()
    or !PLAYER:Alive() then
    return 0
  end

  local threshold = math.Clamp(defaults.edge_health, 0.01, 1)

  if fraction >= threshold then
    return 0
  end

  local left = math_max(fraction, 0) / threshold

  return (1 - left * left) * self:get_effect_strength('low_health')
end

--- Sets the layer of the radius of the fringes to a radius, fading to it from where it is, or at
-- once, at full weight.
-- @param radius [Number the 'chromatic_aberration_radius']
-- @param fade [Number seconds, 0 for at once]
local function show_radius(radius, fade)
  local layer = Specter.layers[radius_layer]

  if fade <= 0 and layer and layer.fading then
    Specter:remove_layer(radius_layer)
  end

  radius_values.chromatic_aberration_radius = radius
  layer_options.fade = fade

  Specter:set_layer(radius_layer, radius_values, layer_options)
end

--- Lowers the red of the edges by `pulse_depth` of the level after a swell, over the time `swell`
-- has left for it.
const function ebb()
  edges_values.edge_tint *= 1 - math.Clamp(defaults.pulse_depth, 0, 1)
  layer_options.fade = edges.ebb

  Specter:set_layer(edges_layer, edges_values, layer_options)
end

--- Returns the seconds until the edges may swell again, `swell_spacing` after the last swell.
-- @return [Number above 0 within the spacing, 0 or less after it]
local function spacing_left()
  return swell_spacing - (RealTime() - edges.last_swell)
end

--- Swells the edges to a level and schedules the ebb after it.
-- @param level [Number above 0]
-- @param interval [Number seconds until the next swell is expected]
local function swell(level, interval)
  edges.last_swell = RealTime()
  edges.ebb = math_max(interval * 0.5, swell_time)
  edges_values.edge_tint = level * defaults.edge_tint
  edges_values.chromatic_aberration = level * defaults.edge_fringes
  layer_options.fade = swell_time

  Specter:set_layer(edges_layer, edges_values, layer_options)
  timer.Create(ebb_timer, swell_time, 1, ebb)
end

--- Swells the edges and has the calm timer swell them again after a while; within
-- `swell_spacing` of the last swell it only has the calm timer swell them when the spacing ends.
-- @param level [Number above 0]
-- @param wait [Number seconds after which the calm timer swells the edges]
local function pulse(level, wait)
  local left = spacing_left()

  if left > 0 then
    timer.Create(calm_timer, math_max(left, least_wait), 1, calm_swell)

    return
  end

  timer.Create(calm_timer, math_max(wait, swell_spacing), 1, calm_swell)
  swell(level, math_max(defaults.pulse_calm, swell_spacing))
end

--- Swells the edges at the calm rate while they are on. At a level of 0 it only has the calm timer
-- come back after `pulse_calm` seconds, so that the swells go on once the level is above 0 again
-- unless the lazy tick takes the edges away meanwhile.
function calm_swell()
  if edges.stage != 'on' then return end

  local level = Specter:get_low_health_level(Specter:get_health_fraction())

  if level > 0 then
    pulse(level, defaults.pulse_calm)

    return
  end

  timer.Create(calm_timer, math_max(defaults.pulse_calm, swell_spacing), 1, calm_swell)
end

--- Starts the swells of the edges at a level, with the radius of the fringes in already. Within
-- `swell_spacing` of the last swell, before a stop included, the first swell comes when the
-- spacing ends.
-- @param level [Number above 0]
local function begin(level)
  edges.stage = 'on'

  pulse(level, defaults.pulse_calm)
end

--- Forgets the layer of the radius once it has shrunk to the switch radius.
const function forget()
  edges.stage = 'off'

  Specter:remove_layer(radius_layer)
end

--- Shrinks the radius of the fringes to the switch radius once the red and the fringes are gone,
-- in four fifths of the time left, and forgets it at the end of that time.
const function withdraw()
  local fade = edges.withdraw

  edges.stage = 'withdrawing'

  Specter:remove_layer(edges_layer)
  Specter:remove_layer(surge_layer)
  show_radius(switch_radius, fade * 0.8)
  timer.Create(withdraw_timer, fade, 1, forget)
end

--- Swells the edges of the low health picture with a beat of the heartbeat while they pulse.
-- Called by the heartbeat for every beat it plays; the calm timer takes over when no beat follows
-- within the interval and a quarter of a second. A beat within `swell_spacing` of the last swell,
-- or at a level of 0, is skipped and leaves the calm timer as it is.
-- @param interval [Number seconds until the heartbeat's next beat]
function Specter:beat_low_health(interval)
  if edges.stage != 'on' or spacing_left() > 0 then return end

  local level = self:get_low_health_level(self:get_health_fraction())

  if level <= 0 then return end

  timer.Create(calm_timer, interval + beat_grace, 1, calm_swell)
  swell(level, interval)
end

--- Starts the edges when the level rises above 0 and takes them away when it falls to 0. Called by
-- the `update` of the 'low_health' effect eight times a second. A start sets the layer of the
-- radius at the switch radius on one tick, grows the radius to `edge_radius` over half a second
-- from the next, and starts the swells on the tick after it is in.
function Specter:update_low_health()
  local level = self:get_low_health_level(self:get_health_fraction())
  local stage = edges.stage

  if level <= 0 then
    if !self:effects_active() then
      if stage != 'off' then
        self:stop_low_health(0)
      end
    elseif stage == 'switching' or stage == 'arming' or stage == 'on' then
      self:stop_low_health(stop_fade)
    end

    return
  end

  if stage == 'on' then return end

  timer.Remove(withdraw_timer)

  if stage == 'off' then
    edges.stage = 'switching'
    show_radius(switch_radius, 0)

    return
  end

  if stage != 'arming' then
    edges.stage = 'arming'
    show_radius(defaults.edge_radius, radius_time)
  end

  local layer = self.layers[radius_layer]

  if layer and !layer.fading then
    begin(level)
  end
end

--- Starts the settling of a surge: the surge layer fades out in the time that brings `surge` times
-- the level back to the level after `surge_time` seconds.
const function settle()
  local factor = defaults.surge

  edges.settled = RealTime() + defaults.surge_time

  Specter:remove_layer(surge_layer, defaults.surge_time * factor / (factor - 1))
end

--- Tells Specter that the local player was hit: the way for any plugin to report a hit, called by
-- Specter itself for the 'player_hurt' game event. Raises the edges of the low health picture to
-- `surge` times the level of the fraction of health the hit leaves, at once, or within `rise_time`
-- while an earlier surge settles; then they settle back. Two reports of the same hit, from the game
-- event and from a plugin, a moment apart in either order, give one surge that settles a tenth of
-- a second later and never more than `surge` times the level. A hit that leaves the level at 0
-- shows nothing, and one that takes the player below `edge_health` brings the radius of the fringes
-- in at once, surges from the level it leaves them at and starts the swells. A plugin that sends
-- the hits of the local player from the server reports them from the client-side receiver of its
-- own net message:
-- ```
-- Cable.receive('fl_my_plugin_hit', function(fraction)
--   Specter:surge_low_health(fraction)
-- end)
-- ```
-- @param fraction [Number how much of their health the local player has after the hit, 0 to 1;
--   anything but a finite number is ignored]
function Specter:surge_low_health(fraction)
  if !is_finite(fraction) then return end

  local level = self:get_low_health_level(fraction)
  local factor = defaults.surge

  if level <= 0 or factor <= 1 then return end

  timer.Remove(withdraw_timer)
  show_radius(defaults.edge_radius, 0)

  if edges.stage != 'on' then
    begin(level)
  end

  local rising = RealTime() < edges.settled and self.layers[surge_layer] != nil

  surge_values.edge_tint = level * defaults.edge_tint * factor
  surge_values.chromatic_aberration = level * defaults.edge_fringes * factor
  layer_options.fade = rising ? rise_time : 0

  self:set_layer(surge_layer, surge_values, layer_options)

  if rising then
    timer.Create(settle_timer, rise_time, 1, settle)
  else
    timer.Remove(settle_timer)
    settle()
  end
end

--- Takes the edges of the low health picture away and stops their timers: the red and the
-- fringes, the surge included, fade out in the first half of the fade, then the radius of the
-- fringes shrinks to the switch radius and its layer is forgotten at the end, so that the fringes
-- never reach the middle and the grade leaves its edge variant on a frame that differs from the
-- one before by at most a level or two of 8 bits in a small part of the pixels; nothing of them is
-- left after the fade. Without a fade everything goes at once.
-- @param fade=0 [Number seconds]
function Specter:stop_low_health(fade)
  local layers = self.layers

  fade = fade or 0
  edges.settled = 0

  timer.Remove(calm_timer)
  timer.Remove(ebb_timer)
  timer.Remove(settle_timer)
  timer.Remove(withdraw_timer)

  if fade <= 0 or !layers[radius_layer] then
    self:remove_layer(edges_layer)
    self:remove_layer(surge_layer)
    forget()

    return
  end

  if layers[edges_layer] or layers[surge_layer] then
    local half = fade * 0.5

    edges.stage = 'stopping'
    edges.withdraw = half

    self:remove_layer(edges_layer, half)
    self:remove_layer(surge_layer, half)
    timer.Create(withdraw_timer, half, 1, withdraw)

    return
  end

  edges.withdraw = fade

  withdraw()
end
