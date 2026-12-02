--- Server-side hooks of the Recognize plugin: loads the recognitions together with the
-- characters, networks the recognitions of a loaded character, decides who an introduction
-- reaches, follows the renames of characters, erases recognitions when a character dies or
-- is deleted and names the characters on the access lists of doors.

--- Loads the recognitions of characters together with them.
-- @param preloads [Map relations of the characters, changed in place]
function Recognition:AdjustCharacterPreloads(preloads)
  preloads[#preloads + 1] = 'recognizes'
end

--- Networks the names a character recognizes others by once it is loaded.
-- @param owner [Player player the character belongs to]
-- @param _character [Character loaded character]
function Recognition:PostLoadCharacter(owner, _character)
  self:sync(owner)
end

--- Takes the networked recognitions of a character away from the player who drops it.
-- @param owner [Player player the character belongs to]
-- @param _character [Character the character that is being dropped]
function Recognition:ActiveCharacterCleared(owner, _character)
  owner:set_private_nv('fl_recognizes', {})
end

--- Prevents players from recognizing themselves or, if the 'recognize_must_see' config is on,
-- players they cannot see.
-- @param actor [Player player introducing themselves]
-- @param target [Player player that would recognize them]
-- @return [Boolean false to prevent recognizing, nil otherwise]
function Recognition:PlayerCanRecognize(actor, target)
  if actor == target then
    return false
  end

  if Config.get('recognize_must_see')
    and util.vector_obstructed(actor:EyePos(), target:EyePos(), { actor, target }) then
    return false
  end
end

--- Erases recognitions when a character dies, as the configs ask for: the character
-- forgets everyone (`recognize_forget_on_death`), and everyone who knew the character by its
-- real name forgets it (`recognize_forgotten_on_death`). Nothing happens while the
-- recognition system is off.
-- @param victim [Player]
-- @param _inflictor [Entity]
-- @param _attacker [Entity]
function Recognition:PlayerDeath(victim, _inflictor, _attacker)
  if !self:is_enabled() or victim:IsBot() or !victim:is_character_loaded() then return end

  if Config.get('recognize_forget_on_death') and victim:clear_recognizes() > 0 then
    victim:notify('notification.recognize.forgot_everyone', nil, Color('salmon'))
  end

  if Config.get('recognize_forgotten_on_death') then
    self:forget_character(victim:get_character_id(), victim:name(true))
  end
end

--- Keeps the recognitions of a renamed character in step with its name: everyone who knew
-- it by its real name knows it by the name it has been given, on the characters that are
-- loaded and in the database. Those who know it by a false name keep that name.
-- @param _owner [Player the player whose active character has been renamed]
-- @param char [Character the renamed character, nil if the player has none]
-- @param new_name [String]
-- @param old_name [String]
function Recognition:CharacterNameChanged(_owner, char, new_name, old_name)
  local character_id = char and tonumber(char.id)

  if !character_id or !isstring(old_name) or old_name == new_name then return end

  self:rename_character(character_id, old_name, new_name)
end

--- Deletes the recognitions of a character that is about to be deleted, and makes every
-- other character forget it. The foreign keys of the `recognizes` table delete its rows with
-- the character as well; this also takes them off the characters that are loaded.
-- @param _actor [Player player who deletes the character]
-- @param id [Number ID of the character]
-- @param character [Character the character that is about to be deleted]
function Recognition:PreDeleteCharacter(_actor, id, character)
  self:clear_records(character)
  self:forget_character(id)
end

--- Names the owner of a door and the characters on its access list as the player who looks at
-- the door menu knows them, so that the menu does not give away a real name. A stranger is
-- named by the start of their physical description.
-- @param viewer [Player the player who looks at the door menu]
-- @param target [Player the player whose active character owns the door or is on the list]
-- @param _entity [Entity the door, or the main door of its group]
-- @return [String the name to show the viewer, nil while the recognition system is off]
function Recognition:GetDoorAccessName(viewer, target, _entity)
  if !self:is_enabled() then return end

  return self:get_known_name(viewer, target)
end
