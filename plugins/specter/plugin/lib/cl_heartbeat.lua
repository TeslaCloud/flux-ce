--- The heartbeat of Specter: below a fraction of their health the local player hears their heart,
-- sooner and louder the lower the health. Whether it beats is looked up on the lazy tick, by the
-- `update` of the 'heartbeat' effect (`effects/cl_heartbeat.lua`, which declares its gate and its
-- numbers in `Specter.defaults`), and each beat schedules the next one with a timer, so the
-- heartbeat does no work on frames and none at all at full health. Below `edge_health`, once the
-- red edges of the low health picture have started, a beat that is heard swells them
-- (`Specter:beat_low_health`) unless it comes within 0.35 seconds of the last swell.

if !Specter then
  PLUGIN:set_global('Specter')
end

const beat_timer = 'fl_specter_heartbeat'
const end_timer = 'fl_specter_heartbeat_end'
const heartbeat_path = 'player/heartbeat1.wav'

local defaults = Specter.defaults or {}
local heartbeat_info = { interval = 0, volume = 0, pitch = 100 }

Specter.defaults = defaults

const function play_next_beat()
  Specter:play_heartbeat()
end

const function end_beat()
  local heartbeat = Specter.heartbeat

  if heartbeat then
    heartbeat:Stop()
  end
end

--- Returns the health fraction of the local player if their heart should be heard: the 'heartbeat'
-- effect is applied, effects are active, the player is alive and their health is below
-- `heartbeat_health` of `Specter.defaults`.
-- @return [Number/Nil the fraction of health, nil if no heartbeat is heard]
function Specter:get_heartbeat_fraction()
  if !self:is_effect_enabled('heartbeat') or !self:effects_active() or !PLAYER:Alive() then return end

  local fraction = self:get_health_fraction()

  if fraction >= defaults.heartbeat_health then return end

  return fraction
end

--- Starts the heartbeat when it should be heard and stops it when it should not. Called eight
-- times a second by the `update` of the 'heartbeat' effect.
function Specter:update_heartbeat()
  if !self:get_heartbeat_fraction() then
    self:stop_heartbeat()

    return
  end

  if !self.heartbeat_running then
    self:play_heartbeat()
  end
end

--- Plays one beat and schedules the next, or stops the heartbeat if it should not be heard. The
-- lower the health, the sooner the next beat follows and the louder it is. The sound of the
-- heartbeat is a loop of a single beat that would repeat at its own pace, so every beat starts
-- the sound over and the sound is cut off once that beat has been heard. Below `edge_health`, once
-- the edges of the low health picture have started, a beat that is played swells them unless it
-- comes within 0.35 seconds of the last swell; a skipped one leaves them to their calm timer.
function Specter:play_heartbeat()
  local fraction = self:get_heartbeat_fraction()

  if !fraction then
    self:stop_heartbeat()

    return
  end

  local threshold = defaults.heartbeat_health
  local danger = 1 - fraction / threshold
  local info = heartbeat_info

  info.interval = Lerp(danger, defaults.heartbeat_slow, defaults.heartbeat_fast)
  info.volume = Lerp(danger, defaults.heartbeat_quiet, defaults.heartbeat_loud) * self:get_effect_strength('heartbeat')
  info.pitch = Lerp(danger, 100, defaults.heartbeat_pitch)

  --- Lets plugins change the next beat of the low health heartbeat. Called on the client right
  -- before every beat, which is not every frame. Change the fields in place; do not return
  -- anything from the handler, or the plugins after it are not asked. A field left as something
  -- other than a finite number falls back to `heartbeat_slow` of `Specter.defaults` for the
  -- interval, 0 for the volume and 100 for the pitch.
  -- @param info [Map the beat: interval (Number seconds until the beat after this one, at
  --   least 0.1), volume (Number 0 to 1, 0 skips this beat) and pitch (Number percent, 100
  --   being the normal pitch)]
  -- @param fraction [Number how much of their health the local player has left, 0 to 1]
  hook.Run('AdjustHeartbeat', info, fraction)

  local interval = math.max(self:read_number(info.interval, defaults.heartbeat_slow), 0.1)

  self.heartbeat_running = true

  timer.Create(beat_timer, interval, 1, play_next_beat)

  local volume = math.Clamp(self:read_number(info.volume, 0), 0, 1)

  if volume <= 0 then return end

  local pitch = math.Clamp(self:read_number(info.pitch, 100), 1, 255)
  local client = PLAYER

  if !self.heartbeat or self.heartbeat_owner != client then
    if self.heartbeat then
      self.heartbeat:Stop()
    end

    self.heartbeat = CreateSound(client, heartbeat_path)
    self.heartbeat_owner = client
  end

  self.heartbeat:Stop()
  self.heartbeat:PlayEx(volume, pitch)

  timer.Create(end_timer, self:read_number(defaults.heartbeat_length, 0.68) * 100 / pitch, 1, end_beat)

  self:beat_low_health(interval)
end

--- Stops the heartbeat if it has been playing.
function Specter:stop_heartbeat()
  if !self.heartbeat_running then return end

  self.heartbeat_running = false

  timer.Remove(beat_timer)
  timer.Remove(end_timer)

  if self.heartbeat then
    self.heartbeat:Stop()
  end
end
