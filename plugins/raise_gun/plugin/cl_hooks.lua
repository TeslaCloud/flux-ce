--- Client side of the Raise Weapon plugin: holds the view model of a lowered weapon in its
-- lowered pose and keeps the attack keys of the local player out of their commands while
-- their weapon is lowered, but for those that the ShouldBlockLoweredAttack hook leaves to it.

local rotation_translate = {
  ['default'] = Angle(30, -30, -25),
  ['weapon_fists'] = Angle(30, -30, -50)
}

local lowered_offset = Vector()

--- The keys that the PlayerCanAttack hook is asked about for every user command.
const attack_keys = { IN_ATTACK, IN_ATTACK2 }

--- Works out the lowered pose of a weapon: how far its view model is turned and moved
-- when the weapon is fully lowered.
-- The angles come from the `lowered_angles` field of the item that gives the weapon, the
-- `LoweredAngles` field of the weapon or the defaults of the plugin, the origin from
-- `lowered_origin`, `LoweredOrigin` or no offset. The GetWeaponLoweredView hook can
-- replace either.
-- @param weapon [Weapon]
-- @return [Angle rotation around the up (pitch field), forward (yaw field) and right (roll
--   field) axes of the view, Vector offset to the right (x), forward (y) and up (z)]
local function lowered_view(weapon)
  local class = weapon:GetClass()
  local item_obj = RaiseGun:find_weapon_item(class)
  local angles = RaiseGun:weapon_option(weapon, class, 'lowered_angles', 'LoweredAngles')
    or rotation_translate[class] or rotation_translate['default']
  local origin = RaiseGun:weapon_option(weapon, class, 'lowered_origin', 'LoweredOrigin') or vector_origin

  --- Lets plugins change the lowered pose of a weapon.
  -- Called on the client on every frame the view model of the local player's weapon is
  -- positioned while the weapon is lowered or on its way up or down; not while it is fully
  -- raised. The angles and the origin that are passed in are shared between calls: return
  -- new ones rather than changing them.
  -- @param weapon [Weapon The active weapon of the local player]
  -- @param angles [Angle How far the lowered view model is turned around the up (pitch
  --   field), forward (yaw field) and right (roll field) axes of the view]
  -- @param origin [Vector How far the lowered view model is moved to the right (x), forward
  --   (y) and up (z)]
  -- @param item_obj [Item Template of the item that gives the weapon, nil if there is none]
  -- @return [Angle Angles to use instead, Vector Origin to use instead. The origin can be left
  --   out to keep it; a handler that only changes the origin has to return the angles it
  --   was given in front of it, since a nil first value counts as no answer]
  local new_angles, new_origin = hook.Run('GetWeaponLoweredView', weapon, angles, origin, item_obj)

  return new_angles or angles, new_origin or origin
end

--- Turns and moves the view model into the lowered pose while the local player's weapon is
-- not raised, then lets the weapon's GetViewModelPosition and CalcViewModelView adjust it.
-- The pose eases in and out over `PLAYER.fl_raised_fraction`, from 0 (raised) to 100 (lowered),
-- and snaps to either end once it is close; while the weapon is fully raised the view model
-- is left as it is, apart from what the weapon itself adjusts.
-- @param weapon [Weapon]
-- @param view_model [Entity]
-- @param old_eye_pos [Vector]
-- @param old_eye_angles [Angle]
-- @param eye_pos [Vector]
-- @param eye_angles [Angle]
-- @return [Vector view model position, Angle view model angles; nothing if the weapon
--   is not valid]
function RaiseGun:CalcViewModelView(weapon, view_model, old_eye_pos, old_eye_angles, eye_pos, eye_angles)
  if !IsValid(weapon) then
    return
  end

  local client = PLAYER
  local target_val = client:is_weapon_raised() ? 0 : 100
  local current = client.fl_raised_fraction or 0
  local fraction = current * 0.01

  current = Lerp(FrameTime() * 2, current, target_val)

  if math.abs(current - target_val) < 0.1 then
    current = target_val
  end

  client.fl_raised_fraction = current

  local offset

  if fraction > 0 then
    local rotation, origin = lowered_view(weapon)

    eye_angles:RotateAroundAxis(eye_angles:Up(), rotation.p * fraction)
    eye_angles:RotateAroundAxis(eye_angles:Forward(), rotation.y * fraction)
    eye_angles:RotateAroundAxis(eye_angles:Right(), rotation.r * fraction)

    if origin.x != 0 or origin.y != 0 or origin.z != 0 then
      local forward, up = eye_angles:Forward(), eye_angles:Up()

      offset = lowered_offset

      offset:Set(eye_angles:Right())
      offset:Mul(origin.x)
      forward:Mul(origin.y)
      offset:Add(forward)
      up:Mul(origin.z)
      offset:Add(up)
      offset:Mul(fraction)
    end
  end

  view_model:SetAngles(eye_angles)

  if weapon.GetViewModelPosition then
    local position, angles = weapon:GetViewModelPosition(eye_pos, eye_angles)

    old_eye_pos = position or old_eye_pos
    eye_angles = angles or eye_angles
  end

  if weapon.CalcViewModelView then
    local position, angles = weapon:CalcViewModelView(view_model, old_eye_pos, old_eye_angles, eye_pos, eye_angles)

    old_eye_pos = position or old_eye_pos
    eye_angles = angles or eye_angles
  end

  if offset then
    return old_eye_pos + offset, eye_angles
  end

  return old_eye_pos, eye_angles
end

--- Removes every attack key that the PlayerCanAttack hook refuses from the command. A key
-- that is removed here does not reach the server either, since the command is sent the way
-- the client leaves it.
-- @param _actor [Player]
-- @param user_cmd [CUserCmd]
function RaiseGun:StartCommand(_actor, user_cmd)
  local client = PLAYER

  for _, key in ipairs(attack_keys) do
    --- Asks whether the local player may attack with a key.
    -- Called on the client for every user command that is built, once for primary and once
    -- for secondary attack. The plugin's own handler refuses both while the weapon is
    -- lowered, apart from the keys that `ShouldBlockLoweredAttack` leaves to the weapon.
    -- @param client [Player The local player]
    -- @param key [Number IN_ATTACK or IN_ATTACK2]
    -- @return [Boolean Return false to take the key out of the command]
    if hook.Run('PlayerCanAttack', client, key) == false then
      user_cmd:RemoveKey(key)
    end
  end
end

--- Prevents the local player from attacking while their weapon is lowered. A weapon that is
-- never raised is used in the lowered pose and keeps both keys, and so does any key that the
-- ShouldBlockLoweredAttack hook leaves to the weapon; such a key reaches the server, where the
-- fire of a lowered weapon stays blocked.
-- @param client [Player the local player]
-- @param key [Number IN_ATTACK or IN_ATTACK2]
-- @return [Boolean false if the weapon is lowered and the key is kept from it, nil otherwise]
function RaiseGun:PlayerCanAttack(client, key)
  if client:is_weapon_raised() then return end

  local weapon = client:GetActiveWeapon()

  if !IsValid(weapon) then return false end
  if self:get_fixed_state(weapon) == false then return end

  --- Asks whether an attack key is taken out of the commands of the local player while their
  -- weapon is lowered. Called on the client for every user command that is built while the
  -- weapon is lowered, once for each attack key, but not for a weapon that is never raised.
  -- A key that is left in the command reaches the server and the plugins that read it there,
  -- while the weapon still does not fire: the server keeps the next fire of a lowered weapon
  -- out of reach, and the weapon brings that time to the client. The Pickup Objects plugin
  -- leaves secondary attack to the hands, which pick things up with it, and primary attack
  -- while they hold something, which throws it.
  -- @param client [Player The local player]
  -- @param weapon [Weapon The lowered active weapon of the player]
  -- @param key [Number IN_ATTACK or IN_ATTACK2]
  -- @return [Boolean Return false to leave the key in the command]
  -- @realm [client]
  if hook.Run('ShouldBlockLoweredAttack', client, weapon, key) != false then
    return false
  end
end
