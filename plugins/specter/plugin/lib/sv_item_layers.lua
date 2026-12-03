--- The layers of equipped items. An equipable item of any plugin or project whose definition has
-- `specter_layer`, a Map of parameter values or the id of a look (what `Specter:set_layer`
-- takes), gives the player who has it equipped that layer for as long as it is equipped, fading
-- in and out over half a second. The layer id is 'item_<instance id>', so two equipped items
-- never share a layer and unequipping an item removes its own.
--
-- The layer is sent with `Specter:set_layer_for` whenever the Items plugin equips the item, which
-- it also does for every equipped item each time its owner spawns: a player who joins, loads or
-- switches a character or respawns gets the layers of what they wear. It is removed when the item
-- is unequipped (moved out of its equipment inventory or off the hotbar, dropped, destroyed or
-- moved to someone else), when it is taken out of its inventory by one of the `take_` functions
-- of an inventory, and when the character of its owner is unloaded or switched. An equipped item
-- that is deleted without being unequipped keeps its layer until its owner's character is switched
-- or unloaded. A player who disconnects is forgotten, and nothing is sent to them. These are
-- handlers of hooks that the Items and Characters plugins run (see `sv_hooks.lua`), so without
-- those plugins nothing here runs.
--
-- A value for a parameter that is not registered on the client when the layer arrives is
-- dropped there, and stays dropped if the parameter is registered later, so the effect that
-- declares the parameter is registered on the client before the item is equipped: an effect file
-- of a plugin or of the project always is.
--
-- A gas mask item of a project whose lens effect owns the 'gas_mask' parameter:
-- ```
-- ITEM:base_off 'wearable'
-- ITEM.name = 'item.gas_mask.name'
-- ITEM.equip_inv = 'equipment_mask'
-- ITEM.specter_layer = { gas_mask = 1 }
-- ```

if !Specter then
  PLUGIN:set_global('Specter')
end

const item_fade = 0.5
const layer_options = { fade = item_fade }

local holders = Specter.item_layer_holders or {}

Specter.item_layer_holders = holders

--- Returns the id of the layer an item gives.
-- @param item_obj [Item]
-- @return [String/Nil layer id, nil for an item that gives no layer or is no instance]
local function get_layer_id(item_obj)
  if item_obj.specter_layer == nil or !isnumber(item_obj.instance_id) then return end

  return 'item_'..item_obj.instance_id
end

--- Gives the player who has equipped an item the layer of the item, if it has one. Called when
-- the item is equipped and when its owner spawns with it equipped.
-- @param owner [Player]
-- @param item_obj [Item]
function Specter:apply_item_layer(owner, item_obj)
  local id = get_layer_id(item_obj)

  if !id or !IsValid(owner) or !owner:IsPlayer() then return end

  local holder = holders[id]

  if holder != owner and IsValid(holder) then
    self:remove_layer_for(holder, id, item_fade)
  end

  if self:set_layer_for(owner, id, item_obj.specter_layer, layer_options) then
    holders[id] = owner
  end
end

--- Takes the layer of an item from the player who has it, if anyone does.
-- @param item_obj [Item]
function Specter:remove_item_layer(item_obj)
  local id = get_layer_id(item_obj)
  local holder = id and holders[id]

  if !holder then return end

  holders[id] = nil

  if IsValid(holder) then
    self:remove_layer_for(holder, id, item_fade)
  end
end

--- Takes the layers of every item from a player.
-- @param owner [Player]
function Specter:remove_item_layers(owner)
  for id, holder in pairs(holders) do
    if holder == owner then
      holders[id] = nil

      if IsValid(owner) then
        self:remove_layer_for(owner, id, item_fade)
      end
    end
  end
end

--- Forgets the layers of every item of a player without sending anything. Called when the player
-- disconnects.
-- @param owner [Player]
function Specter:forget_item_layers(owner)
  for id, holder in pairs(holders) do
    if holder == owner then
      holders[id] = nil
    end
  end
end
