--- The headbob: the view sways while the local player walks or runs, and dips and wobbles when
-- they land after a fall; a look may make every step show more and let the view wander as a
-- camera held in the hand does. It draws nothing; its `update` looks up the headbob and what the
-- AdjustViewEffects hook adds to the view on the lazy tick, and `lib/cl_view_effects.lua` moves
-- the view on frames. The effect is allowed by the 'specter_headbob' config and turned on and
-- scaled (up to 300 percent) by the 'headbob_effect' and 'headbob_effect_strength' settings,
-- which govern its parameters too: with the effect off they read neutral and the view is left
-- alone. Its parameters:
--
-- * 'headbob_steps' ('multiply', 1, 0 to 4): how many times the sway of the steps (its pitch, yaw
--   and roll, not the lean into strafing) is the one of `Specter.defaults`, before the AdjustHeadbob
--   hook; 2.5 makes every step show, 0 keeps the view level while walking.
-- * 'headbob_drift' ('max', 0, 0 to 1): the slow wander of a camera held in the hand, in degrees:
--   the pitch and the yaw wander up to that far and the roll half of it, times the strength of the
--   effect (3 degrees at most, at 1 and 300 percent); 0.3 is a steady hand, 1 a loose one. It goes
--   on while the player sees through their own eyes (`Specter:is_first_person`) out of noclip,
--   wherever they are: standing still, walking, in the air, in water or in a vehicle; in noclip, in
--   third person, while observing and while dead the view does not wander. The AdjustHeadbob hook
--   does not carry it; a plugin that wants another drift changes the 'headbob_drift' value in
--   AdjustScreenEffects, as for any parameter. The wander is a sum of slow waves whose periods,
--   from 2.6 to 8.9 seconds, have no common multiple, so that it never repeats.
--
-- Its numbers in `Specter.defaults`:
--
-- * `bob_min_speed`: the speed below which the player counts as standing still.
-- * `bob_rate_min` and `bob_rate_max`: how fast the sway of the headbob cycles at a standstill
--   and at the run speed, in radians per second.
-- * `bob_pitch`, `bob_yaw` and `bob_roll`: the sway of the headbob at the run speed, in degrees.
-- * `bob_lean`: how far the view leans into strafing at the run speed, in degrees.
-- * `bob_smoothing`: how quickly the headbob follows a change of movement.
-- * `fall_min_speed` and `fall_max_speed`: the landing speeds at which the fall shake starts and
--   reaches its full strength.
-- * `fall_pitch_min` and `fall_pitch_max`: how far the view dips at these two speeds, in degrees.
-- * `fall_roll`: how far the view wobbles sideways at the highest speed, in degrees.
-- * `fall_duration_min` and `fall_duration_max`: how long the shake lasts, in seconds.

EFFECT.config = 'specter_headbob'
EFFECT.setting = 'headbob_effect'
EFFECT.strength = 'headbob_effect_strength'
EFFECT.max_strength = 300
EFFECT.settings_order = 800
EFFECT.parameters = {
  headbob_steps = { default = 1, min = 0, max = 4, combine = 'multiply' },
  headbob_drift = { default = 0, min = 0, max = 1, combine = 'max' }
}
EFFECT.defaults = {
  bob_min_speed = 10,
  bob_rate_min = 5.5,
  bob_rate_max = 10.5,
  bob_pitch = 0.4,
  bob_yaw = 0.3,
  bob_roll = 0.5,
  bob_lean = 0.8,
  bob_smoothing = 8,
  fall_min_speed = 220,
  fall_max_speed = 800,
  fall_pitch_min = 1.5,
  fall_pitch_max = 8,
  fall_roll = 1.5,
  fall_duration_min = 0.3,
  fall_duration_max = 0.7
}

--- Looks up the headbob and what the AdjustViewEffects hook adds to the view, or puts the view
-- back while effects are not active.
function EFFECT:update()
  Specter:update_view_effects()
end

--- Puts the view back when an error stops the effect.
function EFFECT:stop()
  Specter:reset_view()
end
