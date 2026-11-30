--- Stamina limits how long players can sprint.
-- Running drains the player's stamina and jumping costs a flat amount of it; once it
-- runs low the player can no longer run or jump properly. Stamina regenerates after a
-- short delay when the player stops running. The server networks the stamina of a player to
-- that player alone, whose HUD shows it while it is below 98 percent: as a `stamina` top bar
-- while the theme shows the vitals as top bars, as a bar in the middle of the screen (or what
-- the `PaintStaminaBar` theme hook paints) otherwise. The rates are set through the `stamina_`
-- config keys, and other plugins can scale them per player through the
-- `GetStaminaDrainScale` and `GetStaminaRegenScale` hooks, or stop the stamina of a
-- player from changing through the `ShouldDrainStamina` and
-- `ShouldRegenerateStamina` hooks. Stamina never drains for players who are
-- noclipping or in observer mode.
--
-- Further `stamina_` config keys, all off by default, make wounded players tire faster, let
-- crouching players recover faster, slow a running player down gradually as the stamina runs
-- out and save the stamina with the character instead of refilling it whenever a character
-- is loaded. The saved value is kept in the generic data of the character under the
-- `stamina` key, which needs the Characters plugin.
-- @module [Stamina]

PLUGIN:set_global('Stamina')

require_relative 'cl_plugin'
require_relative 'cl_hooks'
require_relative 'sv_hooks'
