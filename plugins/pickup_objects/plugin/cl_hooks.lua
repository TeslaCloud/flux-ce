--- Client hooks of the Pickup Objects plugin: keeps primary attack for the throw while the local
-- player holds something, and keeps the keys of the hands in the commands of the local player
-- while their hands are lowered.

--- Leaves primary attack to the throw, and runs no hotbar action, while the local player carries
-- or drags an object.
-- @param client [Player the local player]
-- @param _item_obj [Item the item of the hotbar in their hands]
-- @return [Boolean false while they hold something, nil otherwise]
function PickupObjects:PlayerCanUseHotbarItem(client, _item_obj)
  if client:get_nv('pickup_holding') then
    return false
  end
end

--- Leaves secondary attack in the commands of the local player while their hands are lowered,
-- so that the server sees it pick up, drop or grab an object, and primary attack while they
-- hold something, so that the server sees it throw. The lowered hands do not punch all the
-- same: the server keeps the fire of a lowered weapon blocked, and takes both keys out of the
-- commands of a player who holds something.
-- @param client [Player the local player]
-- @param weapon [Weapon the lowered active weapon of the local player]
-- @param key [Number IN_ATTACK or IN_ATTACK2]
-- @return [Boolean false to leave the key in the command, nil otherwise]
function PickupObjects:ShouldBlockLoweredAttack(client, weapon, key)
  if !weapon:GetClass():include('fists') then return end

  if key == IN_ATTACK2 or client:get_nv('pickup_holding') then
    return false
  end
end
