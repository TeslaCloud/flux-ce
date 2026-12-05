--- Shared hooks of the Items plugin: keeps a weapon that a weapon item is reloading from firing
-- until its reload animation is over, on the server and in the prediction of its player.

local IsValid = IsValid
local CurTime = CurTime

--- The attack keys that a weapon being reloaded is kept from firing with.
const attack_buttons = IN_ATTACK | IN_ATTACK2

--- Removes the attack keys from the commands of a player whose weapon is being reloaded by its
-- weapon item (see `ItemWeapon:play_reload`).
-- @param actor [Player]
-- @param user_cmd [CUserCmd]
function Items:StartCommand(actor, user_cmd)
  if (user_cmd:GetButtons() & attack_buttons) == 0 then return end

  local weapon = actor:GetActiveWeapon()

  if IsValid(weapon) and weapon:GetNW2Float('fl_reload_end', 0) > CurTime() then
    user_cmd:RemoveKey(attack_buttons)
  end
end
