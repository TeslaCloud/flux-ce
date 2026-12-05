--- Raise Weapon keeps weapons lowered until the player raises them by holding the reload key
-- for a second.
-- Holding the key again lowers the weapon, and so does switching weapons. A lowered weapon
-- cannot fire and is held in a lowered pose; the physgun, gravity gun, tool gun and camera
-- always count as raised. The attack keys are kept out of the commands of a player whose
-- weapon is lowered, except those that a `ShouldBlockLoweredAttack` handler leaves in them for
-- a plugin to read, such as secondary attack with the hands, which the Pickup Objects plugin
-- picks things up with. The state is read and changed with `Player:is_weapon_raised`,
-- `Player:set_weapon_raised` and `Player:toggle_weapon_raised`, and plugins take part through
-- the `PlayerCanRaiseWeapon`, `ShouldWeaponBeRaised`, `WeaponRaiseStateChanged`,
-- `PlayerApplyWeaponRaiseState`, `WeaponRaised`, `WeaponLowered`, `PlayerCanAttack`,
-- `ShouldBlockLoweredAttack` and `GetWeaponLoweredView` hooks. A short press of the reload key,
-- released before it toggles, is left to other plugins through the `ReloadKeyTapped` hook.
--
-- A weapon can fix its own state and its lowered pose with fields, which are read from the
-- item that gives the weapon (the item template whose `weapon_class` is the class of the
-- weapon) and, where the item does not set them, from the weapon itself:
-- ```
-- -- In an item file. The weapon is held in the lowered pose and cannot be raised, but it
-- -- can still be used.
-- ITEM.never_raised = true
-- -- The weapon cannot be lowered, like the physgun.
-- ITEM.always_raised = true
-- -- The lowered pose: how far the view model is turned and moved.
-- ITEM.lowered_angles = Angle(0, 45, 0)
-- ITEM.lowered_origin = Vector(3, 0, -4)
--
-- -- The same in a scripted weapon.
-- SWEP.NeverRaised = true
-- SWEP.AlwaysRaised = true
-- SWEP.LoweredAngles = Angle(0, 45, 0)
-- SWEP.LoweredOrigin = Vector(3, 0, -4)
-- ```
-- The angles turn the view model around its up (pitch field), forward (yaw field) and right
-- (roll field) axes, and the origin moves it to the right (x), forward (y) and up (z).
-- `RaiseGun:get_fixed_state` tells what the fields make of a weapon.
--
-- The plugin has three configs, whose defaults leave it working the way it does without
-- them: `raise_gun_enabled` turns the lowering of weapons off altogether,
-- `raise_gun_sprint_lowers_weapon` lowers the weapon of a running player, and `raise_gun_fire_delay`
-- is the time a weapon cannot fire for after it has been raised.
-- @module [RaiseGun]

PLUGIN:set_global('RaiseGun')

local config_get = Config.get

BOOL_WEAPON_RAISED = 1

RaiseGun.weapon_items = RaiseGun.weapon_items or {}

--- Generation of the answers of `RaiseGun:get_fixed_state` that are remembered on the
-- weapons; a weapon whose answer is of another generation is asked again.
RaiseGun.fixed_state_generation = RaiseGun.fixed_state_generation or 1

local blocked_weapons = {
  ['weapon_physgun'] = true,
  ['gmod_tool'] = true,
  ['gmod_camera'] = true,
  ['weapon_physcannon'] = true
}

--- How far ahead, in seconds, the next fire of a lowered weapon is put to keep it from
-- firing.
local fire_block_time = 86_400

--- The next fire of a lowered weapon that is closer than this many seconds has been moved
-- by the weapon itself since it was blocked, and has to be blocked again.
local fire_block_floor = 3600

--- Finds the item that gives a weapon: the item template whose `weapon_class` is the class
-- of the weapon. Base items are skipped, and of several items that give the same weapon the
-- one whose ID comes first alphabetically is taken, so that the server and the clients agree.
-- The answer is remembered for every class until the project is loaded again.
-- @param class [String weapon class]
-- @return [Item item template, or nil if no item gives the weapon or the items plugin is not
--   loaded]
function RaiseGun:find_weapon_item(class)
  local cached = self.weapon_items[class]

  if cached != nil then
    return cached or nil
  end

  local found = false

  if Item then
    for id, item_obj in pairs(Item.all()) do
      if item_obj.weapon_class == class and !item_obj.is_base
      and (!found or tostring(id) < tostring(found.id)) then
        found = item_obj
      end
    end
  end

  self.weapon_items[class] = found

  return found or nil
end

--- Reads one of the raise settings of a weapon: from the item that gives the weapon if the
-- item sets it, from the weapon itself otherwise.
-- @param weapon [Weapon]
-- @param class [String class of the weapon]
-- @param item_key [String name of the field of the item, e.g. 'never_raised']
-- @param weapon_key [String name of the field of the weapon, e.g. 'NeverRaised']
-- @return [Any value of the field, nil if neither the item nor the weapon sets it]
function RaiseGun:weapon_option(weapon, class, item_key, weapon_key)
  local item_obj = self:find_weapon_item(class)

  if item_obj and item_obj[item_key] != nil then
    return item_obj[item_key]
  end

  return weapon[weapon_key]
end

--- Works out what the fields of a weapon make of its raised state, see
-- `RaiseGun:get_fixed_state`.
-- @param weapon [Weapon]
-- @return [Boolean true if the weapon is always raised, false if it is never raised, nil if
--   it can be raised and lowered]
local function find_fixed_state(weapon)
  local class = weapon:GetClass()

  if blocked_weapons[class] or RaiseGun:weapon_option(weapon, class, 'always_raised', 'AlwaysRaised') then
    return true
  end

  if RaiseGun:weapon_option(weapon, class, 'never_raised', 'NeverRaised') then
    return false
  end
end

--- Tells whether the raised state of a weapon is fixed by the weapon itself.
-- The physgun, gravity gun, tool gun and camera are always raised, and so is a weapon with
-- the `always_raised` item field or the `AlwaysRaised` weapon field. A weapon with the
-- `never_raised` item field or the `NeverRaised` weapon field is never raised. The answer is
-- remembered on the weapon until the project is loaded again.
-- @param weapon [Weapon]
-- @return [Boolean true if the weapon is always raised, false if it is never raised, nil if
--   it can be raised and lowered]
function RaiseGun:get_fixed_state(weapon)
  local generation = self.fixed_state_generation

  if weapon.fl_fixed_state_generation != generation then
    weapon.fl_fixed_state = find_fixed_state(weapon)
    weapon.fl_fixed_state_generation = generation
  end

  return weapon.fl_fixed_state
end

--- Checks whether holding the reload key raises and lowers a weapon, which is the case while the
-- `raise_gun_enabled` config is on for a weapon whose raised state is not fixed (see
-- `RaiseGun:get_fixed_state`). A plugin that acts on the reload key then waits for the
-- `ReloadKeyTapped` hook, which a short press runs, rather than acting on every press.
-- @param weapon [Weapon the active weapon of the player who presses the key; an invalid one,
--   such as no weapon at all, gives false]
-- @return [Boolean]
function RaiseGun:toggles_on_reload_key(weapon)
  return config_get('raise_gun_enabled', true) == true and IsValid(weapon) and self:get_fixed_state(weapon) == nil
end

--- Returns the time a weapon that has just been raised cannot fire for.
-- @return [Number seconds from the `raise_gun_fire_delay` config; 0 while the
--   `raise_gun_enabled` config is off]
function RaiseGun:get_fire_delay()
  if !config_get('raise_gun_enabled', true) then
    return 0
  end

  return config_get('raise_gun_fire_delay', 0)
end

--- Keeps a weapon from firing, for a day unless `RaiseGun:release_fire` lets it fire again
-- before that, and marks it as blocked by the plugin.
-- @param weapon [Weapon]
-- @param cur_time [Number CurTime() of the call]
function RaiseGun:block_fire(weapon, cur_time)
  weapon:SetNextPrimaryFire(cur_time + fire_block_time)
  weapon:SetNextSecondaryFire(cur_time + fire_block_time)

  weapon.fl_fire_blocked = true
end

--- Tells whether a weapon that `RaiseGun:block_fire` has blocked has moved its own next fire
-- closer since, on a reload for example, so that it could fire although it is lowered.
-- @param weapon [Weapon]
-- @param cur_time [Number CurTime() of the call]
-- @return [Boolean true if either fire is less than an hour away]
function RaiseGun:is_fire_unblocked(weapon, cur_time)
  local floor = cur_time + fire_block_floor

  return weapon:GetNextPrimaryFire() < floor or weapon:GetNextSecondaryFire() < floor
end

--- Lets a weapon fire again from the given time on and clears the mark left by
-- `RaiseGun:block_fire`.
-- @param weapon [Weapon]
-- @param next_fire [Number CurTime() based time of the first shot that is allowed]
function RaiseGun:release_fire(weapon, next_fire)
  weapon:SetNextPrimaryFire(next_fire)
  weapon:SetNextSecondaryFire(next_fire)

  weapon.fl_fire_blocked = nil
end

require_relative 'cl_hooks'
require_relative 'sh_hooks'
require_relative 'sv_hooks'
