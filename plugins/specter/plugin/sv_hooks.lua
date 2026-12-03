--- Server-side hooks of Specter: the layers of equipped items (see `lib/sv_item_layers.lua`),
-- which follow the hooks of the Items and Characters plugins, and the check of the
-- 'specter_look' config against the registered looks (see `lib/sv_specter.lua`).

--- Checks the 'specter_look' config once every plugin and the project, and with them every look,
-- have loaded.
function Specter:ProjectLoaded()
  self.looks_loaded = true
  self:check_look_config()
end

--- Checks the 'specter_look' config whenever it is set to another value after loading.
-- @param key [String config key]
-- @param old_value [Any]
-- @param new_value [Any]
function Specter:ConfigChanged(key, old_value, new_value)
  if key != 'specter_look' or old_value == new_value or !self.looks_loaded then return end

  self:check_look_config()
end

--- Gives the owner of an item that has been equipped the layer of the item. The Items plugin
-- runs this hook when an item is equipped and for every equipped item when its owner spawns.
-- @param owner [Player]
-- @param item_obj [Item]
function Specter:ItemEquipped(owner, item_obj)
  self:apply_item_layer(owner, item_obj)
end

--- Takes the layer of an item that has been unequipped.
-- @param _owner [Player]
-- @param item_obj [Item]
function Specter:ItemUnequipped(_owner, item_obj)
  self:remove_item_layer(item_obj)
end

--- Takes the layer of an item that has been taken out of its inventory, which does not
-- unequip an item of an equipment inventory.
-- @param item_obj [Item]
-- @param _inventory [Inventory]
function Specter:ItemTaken(item_obj, _inventory)
  self:remove_item_layer(item_obj)
end

--- Takes the layers of the items of the character a player switches away from, before the items
-- of the next character are equipped.
-- @param owner [Player]
-- @param _new_char [Character]
-- @param _old_char [Character]
function Specter:PreSwitchCharacter(owner, _new_char, _old_char)
  self:remove_item_layers(owner)
end

--- Takes the layers of the items of a character that is unloaded.
-- @param owner [Player]
-- @param _character [Character]
function Specter:ActiveCharacterCleared(owner, _character)
  self:remove_item_layers(owner)
end

--- Forgets the layers of the items of a player who leaves, without sending them anything.
-- @param actor [Player]
function Specter:PlayerDisconnected(actor)
  self:forget_item_layers(actor)
end
