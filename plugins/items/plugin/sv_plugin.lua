--- Server side of the weapon items of the Items plugin: the reload of the weapon item in the
-- hands of a player, the reserves of a player that hold the rounds of the active weapon item
-- and nothing else for the ammo types of their weapon items, and the ammo entities of the
-- game that such reserves refuse.

--- The ammo entities of the game and the ammo type that each of them gives on pickup. A player
-- does not pick up those whose type a weapon item of theirs keeps its rounds in (see
-- `Items:PlayerCanPickupItem`); a project adds the ammo entities of its own content here.
Items.ammo_entities = Items.ammo_entities or {
  item_ammo_pistol = 'Pistol',
  item_ammo_pistol_large = 'Pistol',
  item_ammo_smg1 = 'SMG1',
  item_ammo_smg1_large = 'SMG1',
  item_ammo_smg1_grenade = 'SMG1_Grenade',
  item_ammo_ar2 = 'AR2',
  item_ammo_ar2_large = 'AR2',
  item_ammo_ar2_altfire = 'AR2AltFire',
  item_ammo_357 = '357',
  item_ammo_357_large = '357',
  item_ammo_crossbow = 'XBowBolt',
  item_box_buckshot = 'Buckshot',
  item_rpg_round = 'RPG_Round'
}

local ammo_entity_ids = {}

--- Returns the ammo type that an ammo entity of the game gives on pickup (see
-- `Items.ammo_entities`). The id is looked up by name once per class.
-- @param class [String the class of the entity]
-- @return [Number the ammo id, nil for an entity that gives no ammo listed there or whose ammo
--   type the game does not know]
function Items:get_ammo_entity_type(class)
  local ammo_id = ammo_entity_ids[class]

  if ammo_id == nil then
    local ammo_name = self.ammo_entities[class]

    ammo_id = ammo_name and game.GetAmmoID(ammo_name) or false

    if ammo_id and ammo_id < 0 then
      ammo_id = false
    end

    ammo_entity_ids[class] = ammo_id
  end

  return ammo_id or nil
end

--- Reloads the weapon item in the hands of a player (see `ItemWeapon:reload`), unless they
-- cannot handle items, a reload is in progress or the weapon is lowered (see
-- `Player:is_weapon_raised`, when the Raise Weapon plugin is loaded); a weapon that is never
-- raised (see `RaiseGun:get_fixed_state`) reloads all the same. Called on the reload key.
-- @param actor [Player]
function Items:reload_active_weapon(actor)
  if !actor:can_handle_items() then return end

  local weapon = actor:GetActiveWeapon()

  if !IsValid(weapon) or weapon:GetNW2Float('fl_reload_end', 0) > CurTime() then return end
  if RaiseGun and !actor:is_weapon_raised() and RaiseGun:get_fixed_state(weapon) != false then return end

  local item_obj = weapon.fl_weapon_item

  if item_obj and weapon.fl_weapon_owner == actor and Item.find_instance_by_id(item_obj.instance_id) == item_obj then
    item_obj:reload(actor, weapon)
  end
end

--- Gives the reserves of a player to the weapon item whose weapon is their active one: takes
-- the reserve rounds of the weapon that had them back into its item and gives those of the
-- active weapon to the reserves (see `ItemWeapon:release_reserve` and
-- `ItemWeapon:apply_reserve`). Does nothing while they belong to the active weapon already.
-- @param actor [Player]
function Items:update_reserve(actor)
  local active = actor:GetActiveWeapon()
  local current = actor.fl_reserve_weapon

  if current == active and current != nil then return end

  if current != nil then
    self:release_reserve(actor)
  end

  local item_obj = IsValid(active) and active.fl_weapon_item

  if item_obj and active.fl_weapon_owner == actor then
    item_obj:apply_reserve(actor, active)
  end
end

--- Takes the reserve rounds of the weapon item that a player's reserves belong to back into the
-- item and empties those reserves (see `ItemWeapon:release_reserve`).
-- @param actor [Player]
function Items:release_reserve(actor)
  local weapon = actor.fl_reserve_weapon

  if weapon == nil then return end

  local item_obj = IsValid(weapon) and weapon.fl_weapon_item

  if item_obj then
    item_obj:release_reserve(actor, weapon)
  end

  actor.fl_reserve_weapon = nil
  actor.fl_reserve_ammo = nil
end

--- Returns what the reserve of an ammo type of a player may hold: the rounds of the weapon item
-- whose weapon is their active one, if that item keeps rounds of the type there, otherwise
-- nothing at all while a weapon item of their hotbar has a weapon out that keeps rounds of the
-- type (see `ItemWeapon:holds_ammo_type`). Allocates nothing.
-- @param actor [Player]
-- @param ammo_id [Number]
-- @return [Number, nil if no weapon item of the player keeps rounds of the type]
function Items:get_item_reserve(actor, ammo_id)
  local reserve = actor.fl_reserve_ammo
  local count = reserve and reserve[ammo_id]

  if count then return count end

  local entries = Hotbar.get_entries(actor)

  for slot = 1, Hotbar.max_slots do
    local entry = entries[slot]
    local item_obj = isnumber(entry) and Item.find_instance_by_id(entry)

    if item_obj and item_obj.holds_ammo_type then
      local weapon, owner = item_obj:get_weapon()

      if weapon and owner == actor and item_obj:holds_ammo_type(weapon, ammo_id) then
        return 0
      end
    end
  end
end
