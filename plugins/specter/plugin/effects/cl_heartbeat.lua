--- The heartbeat: below a fraction of their health the local player hears their heart, sooner and
-- louder the lower the health. It draws nothing; its `update` starts and stops the heartbeat of
-- `lib/cl_heartbeat.lua` on the lazy tick. The effect is allowed by the 'specter_heartbeat' config
-- and turned on and made louder or quieter by the 'heartbeat_effect' and
-- 'heartbeat_effect_strength' settings.
--
-- Its numbers in `Specter.defaults`:
--
-- * `heartbeat_health`: the fraction of health below which the heartbeat is heard.
-- * `heartbeat_slow` and `heartbeat_fast`: the seconds between two beats at that health and with
--   no health left.
-- * `heartbeat_quiet` and `heartbeat_loud`: the volume at these two ends.
-- * `heartbeat_pitch`: the pitch of the beat with no health left, in percent.
-- * `heartbeat_length`: how many seconds of the heartbeat sound make up one beat at the normal
--   pitch. The sound is a loop of a single beat, so every beat is cut off after that time.

EFFECT.config = 'specter_heartbeat'
EFFECT.setting = 'heartbeat_effect'
EFFECT.strength = 'heartbeat_effect_strength'
EFFECT.settings_order = 600
EFFECT.defaults = {
  heartbeat_health = 0.6,
  heartbeat_slow = 1.5,
  heartbeat_fast = 0.6,
  heartbeat_quiet = 0.2,
  heartbeat_loud = 0.75,
  heartbeat_pitch = 115,
  heartbeat_length = 0.68
}

--- Starts the heartbeat when it should be heard and stops it when it should not.
function EFFECT:update()
  Specter:update_heartbeat()
end

--- Stops the heartbeat when an error stops the effect.
function EFFECT:stop()
  Specter:stop_heartbeat()
end
