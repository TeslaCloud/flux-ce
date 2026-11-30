--- ItemWearable is the base class for clothing: items that change the model or the
-- bodygroups of the player while equipped.
-- A derived item sets `equip_inv` (`'equipment_torso'` by default) and `equip_slot`, and
-- says what it changes:
--
-- - the model: the player's current model with the last folder of its path replaced by
--   `model_group`, or else `equip_model`, or else the `model` of the item itself;
--   `equip_model = false`: the item leaves the model of the wearer alone;
-- - `equip_bodygroups` maps bodygroup ids or names to the values they are set to. Names are
--   resolved on the model the wearer has once the item has put its own on, and a model put on
--   by the item starts with every bodygroup at 0.
--
-- One item that changes the model is worn at a time: such an item cannot be equipped while
-- another one has its model on the wearer (see `ItemWearable:can_equip`). When both kinds are
-- worn, an item that changes bodygroups only and was put on first does not show on the model
-- that the other item puts on, and shows again when that item comes off; one that is put on
-- over that model shows on it where that model has its bodygroups, and on the model underneath
-- once that item comes off.
--
-- `valid_models`, a list of model paths, or `valid_model_group`, a pattern that the path of the
-- player's model has to contain, restrict who can wear the item. `equip_model_classes` maps
-- 'male', 'female' and 'universal' to the animation classes of the models that `model_group`
-- dresses wearers in (see `ItemWearable:assign_model_classes`).
--
-- For as long as the item is worn, its `native_look` data keeps what it has to give back when
-- it comes off, as a map: an item that changes the model keeps the model the wearer had
-- (`model`), every bodygroup of that model (`bodygroups`, values by id) and the model it put
-- on (`worn_model`); an item that changes bodygroups only keeps the model it was put on
-- (`model`) and the values that the bodygroups it changes had before (`bodygroups`, empty when
-- that model has none of them). Kept values are only ever written onto the model they were kept
-- for, so a wearer comes out of clothing as they went in unless something else has changed
-- their model while they wore it: then they keep that model, and the bodygroups of an item that
-- changes bodygroups only are set to 0 where they still hold the item's values (see
-- `ItemWearable:post_unequipped`).

if !ItemEquipable then
  require_relative 'sh_item_equipable'
end

class 'ItemWearable' extends 'ItemEquipable'

ItemWearable.name = 'Clothing Base'
ItemWearable.description = 'Clothes that can be equipped.'
ItemWearable.category = 'item.category.clothing'
ItemWearable.equip_inv = 'equipment_torso'
ItemWearable.equip_slot = 'item.slot.chest'
ItemWearable.background_color = Color(50, 150, 50)

if CLIENT then
  --- Returns the model that is shown in inventory slots: the one the item would put
  -- on the local player, or the item's own model if there is none. Client-side only.
  -- @return [String path to the model]
  function ItemWearable:get_icon_model()
    return self:get_equip_model(PLAYER) or self:get_model()
  end
end

--- Returns a model path with the letters at the end of its last folder replaced by a model
-- group, wherever they appear in the path.
-- @param model_path [String]
-- @param model_group [String]
-- @return [String path to the model in lower case, Number amount of replacements made; nil if
--   the last folder of the path does not end in a letter]
local function model_in_group(model_path, model_group)
  local lowered = model_path:lower()
  local matched = lowered:GetPathFromFilename():match('(%a+)/$')

  if matched then
    return lowered:gsub(matched, model_group)
  end
end

local function same_model(first, second)
  return isstring(first) and isstring(second) and first:lower() == second:lower()
end

--- Returns what the item keeps of the look of its wearer (see the file doc).
-- @param item_obj [Item]
-- @return [Map nil if the item is not equipped or keeps nothing]
local function get_look(item_obj)
  local look = item_obj:get_data('native_look')

  if istable(look) and item_obj:is_equipped() then
    return look
  end
end

--- Collects the looks that the other equipped items of a player keep.
-- @param owner [Player]
-- @param item_obj [Item the item to leave out]
-- @return [Map look by item]
local function other_looks(owner, item_obj)
  local looks = {}

  for _, other in ipairs(owner:get_items()) do
    local look = other.instance_id != item_obj.instance_id and get_look(other)

    if look then
      looks[other] = look
    end
  end

  return looks
end

--- Finds the other equipped item of a player that has put its model on them, of which there
-- is one at most.
-- @param owner [Player]
-- @param item_obj [Item the item to leave out]
-- @return [Item, Map its look; nil if no other item has put its model on]
local function find_model_item(owner, item_obj)
  for other, look in pairs(other_looks(owner, item_obj)) do
    if look.worn_model then
      return other, look
    end
  end
end

--- Returns the id that a bodygroup of an item has on the current model of a player.
-- @param owner [Player]
-- @param bodygroup [Number/String the id or the name of the bodygroup]
-- @return [Number nil if the model has no such bodygroup]
local function find_bodygroup(owner, bodygroup)
  local id = bodygroup

  if isstring(id) then
    id = owner:FindBodygroupByName(id)
  end

  if id >= 0 and id < owner:GetNumBodyGroups() then
    return id
  end
end

--- Sets the bodygroups of an item on the current model of its wearer, resolving names there.
-- @param item_obj [Item]
-- @param owner [Player]
-- @param earlier [Map values by id that receives the values the bodygroups had, for the ids it
--   does not hold yet; nil to keep none]
local function apply_bodygroups(item_obj, owner, earlier)
  local bodygroups = item_obj:get_bodygroups(owner)

  if !bodygroups then return end

  for bodygroup, value in pairs(bodygroups) do
    local id = find_bodygroup(owner, bodygroup)

    if id then
      if earlier and earlier[id] == nil then
        earlier[id] = owner:GetBodygroup(id)
      end

      owner:SetBodygroup(id, value)
    end
  end
end

--- Builds the model for the player to wear by replacing the last folder in the path of their
-- current model with the item's model_group. For a player who wears the model that the item
-- has put on, the model they had before is used in place of the current one.
-- @param owner [Player]
-- @return [String path to the model, Number amount of replacements made;
--   nil if the item has no model_group or the model is not inside of a suitable folder]
function ItemWearable:get_model_by_group(owner)
  local model_group = self.model_group

  if !model_group then return end

  local model = owner:GetModel()
  local look = get_look(self)

  if look and same_model(model, look.worn_model) then
    model = look.model
  end

  return model_in_group(model, model_group)
end

--- Returns the model that the player gets when they equip the item.
-- @param owner [Player]
-- @return [String path to the model, the item's own model if it has no other one; nil if
--   `equip_model` is false]
function ItemWearable:get_equip_model(owner)
  if self.equip_model == false then return end

  return self:get_model_by_group(owner) or self.equip_model or self.model
end

--- Returns the bodygroups that the player gets when they equip the item.
-- @param _owner [Player]
-- @return [Map bodygroup id (Number) or bodygroup name (String) to its value,
--   or nil if the item does not change bodygroups]
function ItemWearable:get_bodygroups(_owner)
  return self.equip_bodygroups
end

--- Returns the player models that are able to wear the item.
-- @return [List<String> paths to the models, or nil if any model fits]
function ItemWearable:get_valid_models()
  return self.valid_models
end

--- Returns the pattern that the player's model has to contain for them to wear the item.
-- @return [String pattern, or nil if any model fits]
function ItemWearable:get_valid_model_group()
  return self.valid_model_group
end

--- Checks whether a model is able to wear the item: it has to be one of valid_models, or
-- contain valid_model_group, when the item sets them.
-- @param model_path [String path to the model]
-- @return [Boolean]
function ItemWearable:fits_model(model_path)
  local valid_models = self:get_valid_models()
  local valid_model_group = self:get_valid_model_group()
  local lowered = model_path:lower()

  if valid_models then
    for _, model in pairs(valid_models) do
      if model:lower() == lowered then
        return true
      end
    end

    return false
  end

  if valid_model_group then
    return lowered:find(valid_model_group) != nil
  end

  return true
end

--- Called by ItemEquipable:can_transfer before the item is equipped.
-- Checks whether the model of the player is able to wear the item, and that an item that
-- changes the model is not put on while another equipped item has its model on the player.
-- @param owner [Player the player who is about to wear the item]
-- @return [Boolean]
function ItemWearable:can_equip(owner)
  if !self:fits_model(owner:GetModel()) then
    return false
  end

  return self:get_equip_model(owner) == nil or find_model_item(owner, self) == nil
end

--- Assigns the animation classes of equip_model_classes to the models that the model_group of
-- the item dresses its wearers in (see `Flux.Anim:set_model_class`): every model of every
-- registered species that is able to wear the item (see `ItemWearable:fits_model`) gets the
-- class of the key of the species' model list it is in ('male', 'female' or 'universal'),
-- falling back to the 'universal' class, for its counterpart in the model group. The Items
-- plugin calls it for every item on both realms once all plugins, and with them all species,
-- have been loaded.
-- ```
-- ITEM.model_group = 'police'
-- ITEM.equip_model_classes = { male = 'metrocop', female = 'female' }
-- ```
function ItemWearable:assign_model_classes()
  local model_classes = self.equip_model_classes
  local model_group = self.model_group

  if !istable(model_classes) or !isstring(model_group) then return end

  for _, species in ipairs(Species.get_list()) do
    for gender, models in pairs(species:get_models()) do
      local model_class = model_classes[gender] or model_classes.universal

      if isstring(model_class) and istable(models) then
        for _, model_path in ipairs(models) do
          local group_model = self:fits_model(model_path) and model_in_group(model_path, model_group)

          if group_model then
            Flux.Anim:set_model_class(group_model, model_class)
          end
        end
      end
    end
  end
end

--- Puts the model of an item on its wearer, keeping the model and every bodygroup they had,
-- then sets the bodygroups of the item and those of the other equipped items that were put on
-- over that model. A look the item keeps already is kept while the wearer has the model it
-- belongs to or the one the item has put on.
-- @param item_obj [Item]
-- @param owner [Player]
-- @param model [String path to the model the item puts on]
local function wear_model(item_obj, owner, model)
  local current_model = owner:GetModel()
  local look = get_look(item_obj)

  if !look or !look.worn_model
  or !(same_model(current_model, look.worn_model) or same_model(current_model, look.model)) then
    look = { model = current_model, bodygroups = owner:bodygroups() }
  end

  look.worn_model = model
  item_obj:set_data('native_look', look)
  owner:SetModel(model)

  for id = 0, owner:GetNumBodyGroups() - 1 do
    owner:SetBodygroup(id, 0)
  end

  apply_bodygroups(item_obj, owner)

  for other, other_look in pairs(other_looks(owner, item_obj)) do
    if !other_look.worn_model and same_model(other_look.model, model) then
      other:post_equipped(owner)
    end
  end
end

--- Sets the bodygroups of an item that leaves the model alone, keeping the values they had and
-- the model they belong to, also when the model has none of the item's bodygroups. A look the
-- item keeps for the current model is kept, one kept for another model is replaced.
-- An item that is worn already sets nothing while the item that changes the model has not put
-- its model on yet, as right after a spawn: that item sets these bodygroups once it has. It
-- sets nothing either while the item that changes the model keeps the model that this item's
-- look was kept for: the bodygroups come back with that model when that item comes off.
-- @param item_obj [Item]
-- @param owner [Player]
local function wear_bodygroups(item_obj, owner)
  local current_model = owner:GetModel()
  local look = get_look(item_obj)
  local other_model = look and !same_model(current_model, look.model)

  if item_obj:is_equipped() then
    local _, model_look = find_model_item(owner, item_obj)

    if model_look and (!same_model(model_look.worn_model, current_model)
    or other_model and same_model(model_look.model, look.model)) then
      return
    end
  end

  if other_model then
    look = nil
  end

  local earlier = look and look.bodygroups or {}

  apply_bodygroups(item_obj, owner, earlier)
  item_obj:set_data('native_look', { model = current_model, bodygroups = earlier })
end

--- Called when the item gets equipped. Applies the model or else the bodygroups of the item
-- to the player, keeping what they had before in the `native_look` data of the item (see the
-- file doc). It also runs on a player who wears the item already, as `on_loadout` applies it
-- again whenever its wearer spawns and once the items of a character have been loaded, which
-- can follow right after the item has been put on: what the item has set itself is not taken
-- for what the player had before, so the look that was kept then stays. An item that changes
-- the model also sets again the bodygroups of the equipped items that were put on over its
-- model, so that they come back after a spawn in any order.
-- @param owner [Player]
function ItemWearable:post_equipped(owner)
  local model = self:get_equip_model(owner)

  if model then
    wear_model(self, owner, model)
  else
    wear_bodygroups(self, owner)
  end
end

--- Takes the model of an item off its wearer. While they wear that model, gives them back the
-- model and every bodygroup they had and puts on again the bodygroups of the equipped items
-- that were put on over it, those whose bodygroups that model lacks included, which then keep
-- the values of the model they get back. When something else has changed the model since, the
-- model stays and the look is dropped.
-- @param item_obj [Item]
-- @param owner [Player]
-- @param look [Map the look the item kept]
local function take_off_model(item_obj, owner, look)
  if !same_model(owner:GetModel(), look.worn_model) then return end

  owner:SetModel(look.model)
  owner:set_bodygroups(look.bodygroups)

  for other, other_look in pairs(other_looks(owner, item_obj)) do
    if !other_look.worn_model and same_model(other_look.model, look.worn_model) then
      other:set_data('native_look', nil)
      other:post_equipped(owner)
    end
  end
end

--- Sets to 0 the bodygroups of an item that still hold the item's values on the current model
-- of its wearer, resolving names there, and writes no other bodygroup.
-- @param item_obj [Item]
-- @param owner [Player]
local function clear_bodygroups(item_obj, owner)
  local bodygroups = item_obj:get_bodygroups(owner)

  if !bodygroups then return end

  for bodygroup, value in pairs(bodygroups) do
    local id = find_bodygroup(owner, bodygroup)

    if id and owner:GetBodygroup(id) == value then
      owner:SetBodygroup(id, 0)
    end
  end
end

--- Gives the bodygroups that an item has changed their values back. When the wearer has
-- another model than the one the values were kept for, the values go to the equipped item that
-- keeps that model, to come back with it. When no item keeps it, something else has changed
-- the model: the values are dropped, and the item's own bodygroups that still hold its values
-- on the current model are set to 0, since the engine carries bodygroup values over to a model
-- that is set.
-- @param item_obj [Item]
-- @param owner [Player]
-- @param look [Map the look the item kept]
local function take_off_bodygroups(item_obj, owner, look)
  if same_model(owner:GetModel(), look.model) then
    owner:set_bodygroups(look.bodygroups)

    return
  end

  local keeper, keeper_look = find_model_item(owner, item_obj)

  if keeper and same_model(keeper_look.model, look.model) then
    for id, value in pairs(look.bodygroups) do
      keeper_look.bodygroups[id] = value
    end

    keeper:set_data('native_look', keeper_look)
  else
    clear_bodygroups(item_obj, owner)
  end
end

--- Called when the item gets unequipped. Gives the player back what the item keeps in its
-- `native_look` data, on the model it was kept for, and clears it (see the file doc).
-- @param owner [Player]
function ItemWearable:post_unequipped(owner)
  local look = self:get_data('native_look')

  self:set_data('native_look', nil)

  if !istable(look) then return end

  if look.worn_model then
    take_off_model(self, owner, look)
  else
    take_off_bodygroups(self, owner, look)
  end
end
