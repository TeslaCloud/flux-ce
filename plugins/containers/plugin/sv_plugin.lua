--- Server side of the Containers plugin: creates the inventory of a container and opens it
-- for a player, asking for its password first if it has one; sets the name, the message
-- and the password of a container, writes them to its row and networks what clients may know
-- of them; fills a container with random items; and destroys or spills the items of a
-- container that is gone for good.

Containers.pending = Containers.pending or {}

local name_length = 64
local message_length = 256
local password_length = 64
local password_timeout = 60

--- Cleans a text that was entered by a player with `string.clean_line`: replaces control
-- characters with spaces, trims the text and cuts it to the given length.
-- @param text [String the text; anything else gives nil]
-- @param max_length [Number longest allowed text in characters]
-- @return [String the cleaned text, or nil if nothing is left of it]
local function sanitize(text, max_length)
  if !isstring(text) then return end

  text = text:clean_line(max_length)

  if text != '' then
    return text
  end
end

local function count_used_slots(inventory)
  local used = 0

  for y = 1, inventory:get_height() do
    for x = 1, inventory:get_width() do
      local slot = inventory:get_slot(x, y)

      if istable(slot) and !table.IsEmpty(slot) then
        used += 1
      end
    end
  end

  return used
end

local function close_for_receivers(inventory)
  local receivers = inventory.receivers

  for i = #receivers, 1, -1 do
    local receiver = receivers[i]

    if IsValid(receiver) then
      receiver:close_inventory(inventory)
    end
  end
end

--- Sends what clients may know about a container to them: its custom name and whether it
-- has a password. Called whenever either changes and after the containers are loaded.
-- @param entity [Entity the container prop]
function Containers:update_netvars(entity)
  entity:set_nv('fl_container_name', entity.container_name)
  entity:set_nv('fl_container_locked', entity.container_password_hash != nil or nil)
end

--- Returns the number that the items of a container are saved under, giving the container
-- one if it has none yet. The number is kept in the `container_id` field of the prop, is the
-- id of the row of the container and comes from the item instance ids, so no two containers
-- ever share one. A prop that gets a number is made static and gets its row, see
-- `Containers:save_container`.
-- @param entity [Entity the container prop]
-- @return [Number]
function Containers:get_container_id(entity)
  if !entity.container_id then
    self:save_container(entity)
  end

  return entity.container_id
end

--- Remembers loaded items of a container whose inventory does not exist, until the
-- container claims them with `Containers:get_inventory`.
-- @param container_id [Number]
-- @param items [List<Item>]
function Containers:add_pending_items(container_id, items)
  local pending = self.pending[container_id] or {}

  for _, item_obj in ipairs(items) do
    pending[#pending + 1] = item_obj
  end

  self.pending[container_id] = pending
end

--- Returns the loaded items of a container that wait for its inventory.
-- @param container_id=nil [Number the number of the container]
-- @return [List<Item> the items that are still loaded and saved in the container]
function Containers:get_pending_items(container_id)
  local items = {}

  for _, item_obj in ipairs(container_id and self.pending[container_id] or {}) do
    local loaded = Item.find_instance_by_id(item_obj.instance_id) == item_obj

    if loaded and item_obj.container_id == container_id and !item_obj.inventory_id then
      items[#items + 1] = item_obj
    end
  end

  return items
end

--- Returns the inventory of a container, creating it if it does not exist yet. The
-- inventory takes in the items that have been loaded for the container in the meantime:
-- those whose saved slot lies inside of it first, then the others, which get the best free
-- slot, so that they do not take a slot that an item has been saved in.
-- @param entity [Entity the container prop]
-- @return [Inventory the inventory, or nil if the entity is not a container]
function Containers:get_inventory(entity)
  local container_data = self:get_container_data(entity)

  if !container_data then return end

  local inventory = entity.inventory

  if !inventory then
    inventory = Inventory.new()
    inventory:set_size(container_data.w, container_data.h)
    inventory.title = self:get_container_name(entity)
    inventory.type = 'container'
    inventory.multislot = true
    inventory.owner = entity
    inventory.container_id = self:get_container_id(entity)

    entity.inventory = inventory
  end

  local pending = self:get_pending_items(entity.container_id)

  if #pending > 0 then
    local deferred = {}

    for _, item_obj in ipairs(pending) do
      local w, h = inventory:get_item_size(item_obj)

      if inventory:fits_in_bounds(item_obj.x, item_obj.y, w, h) then
        inventory:add_item(item_obj, item_obj.x, item_obj.y)
      else
        deferred[#deferred + 1] = item_obj
      end
    end

    for _, item_obj in ipairs(deferred) do
      inventory:add_item(item_obj)
    end

    inventory:sync()
  end

  self.pending[inventory.container_id] = nil

  return inventory
end

--- Unloads the loaded items whose container prop is not on the map, ten seconds from now,
-- once the persistent entities have had the time to be spawned. Their rows stay as they
-- are, so they come back if the prop does; each of them is reported in the console. The items
-- of a container whose static entity is removed stay loaded and are not reported, so that they
-- are there when it is restored or deleted for good.
function Containers:release_unclaimed_items_later()
  timer.Create('fl_containers_release', 10, 1, function()
    local present = {}

    for _, entity in ents.Iterator() do
      if entity.container_id and self:is_container(entity) then
        present[entity.container_id] = true
      end
    end

    for container_id, items in pairs(self.pending) do
      if !present[container_id] and !self:is_removed(container_id) then
        local loaded = {}

        for _, item_obj in ipairs(items) do
          local still_loaded = Item.find_instance_by_id(item_obj.instance_id) == item_obj

          if still_loaded and !item_obj.inventory_id then
            loaded[#loaded + 1] = item_obj
          end
        end

        if #loaded > 0 then
          ErrorNoHalt('Container #'..container_id..' is not on the map; its '..#loaded
            ..' item(s) stay saved for it.\n')

          Item.unload(loaded)
        end

        self.pending[container_id] = nil
      end
    end
  end)
end

--- Gives a container a name of its own, which replaces the name of its model in its target
-- text and in the title of its inventory.
-- ```
-- Containers:set_container_name(entity, 'Evidence locker')
-- -- Back to the name registered for the model.
-- Containers:set_container_name(entity)
-- ```
-- @param entity [Entity the container prop]
-- @param name=nil [String the name, cut to 64 characters; nil or an empty text removes the
--   custom name]
-- @return [String the name that was set, or nil if the container has none now or the
--   entity is not a container]
function Containers:set_container_name(entity, name)
  if !self:is_container(entity) then return end

  name = sanitize(name, name_length)

  entity.container_name = name

  self:update_netvars(entity)
  self:save_container(entity)

  local inventory = entity.inventory

  if inventory then
    inventory.title = self:get_container_name(entity)
    inventory:sync()
  end

  return name
end

--- Returns the message that is shown to the players who open a container.
-- @param entity [Entity the container prop]
-- @return [String the message, or nil if the container has none]
function Containers:get_container_message(entity)
  return entity.container_message
end

--- Sets the message that is shown to the players who open a container.
-- @param entity [Entity the container prop]
-- @param message=nil [String the message, cut to 256 characters; nil or an empty text
--   removes it]
-- @return [String the message that was set, or nil if the container has none now or the
--   entity is not a container]
function Containers:set_container_message(entity, message)
  if !self:is_container(entity) then return end

  message = sanitize(message, message_length)

  entity.container_message = message

  self:save_container(entity)

  return message
end

--- Returns the hash that a password is kept as: the SHA-256 hash of the salt followed by the
-- password, in hexadecimal digits.
-- @param salt [String]
-- @param password [String]
-- @return [String]
local function hash_password(salt, password)
  return util.SHA256(salt..password)
end

--- Sets the password that a player has to enter to open a container, and closes the
-- container for those who have it open. The container keeps the password as a hash with a
-- random salt of its own, in its `container_password_hash` and `container_password_salt`
-- fields and in its row; the password itself is neither kept nor sent to clients.
-- @param entity [Entity the container prop]
-- @param password=nil [String the password, cut to 64 characters; nil or an empty text
--   removes it]
-- @return [String the password that was set, or nil if the container has none now or the
--   entity is not a container]
function Containers:set_container_password(entity, password)
  if !self:is_container(entity) then return end

  password = sanitize(password, password_length)

  local salt = password and util.SHA256(tostring(SysTime())..math.random()..entity:EntIndex()):sub(1, 32)

  entity.container_password_salt = salt
  entity.container_password_hash = salt and hash_password(salt, password) or nil

  self:update_netvars(entity)
  self:save_container(entity)

  if password and entity.inventory then
    close_for_receivers(entity.inventory)
  end

  return password
end

--- Checks a text against the password of a container by its hash. The spaces around the text
-- are ignored, as they are when the password is set.
-- @param entity [Entity the container prop]
-- @param password [String the text to check]
-- @return [Boolean true if the text is the password; false if it is not, or if the
--   container has no password]
function Containers:check_container_password(entity, password)
  local expected, salt = entity.container_password_hash, entity.container_password_salt
  local text = sanitize(password, password_length)

  return expected != nil and salt != nil and text != nil and hash_password(salt, text) == expected
end

--- Checks whether a player may open a container right now: the entity has to be a
-- container within reach and in sight of the player, and the `PlayerCanOpenContainer` hook
-- must not object. The password of the container is not a part of this check.
-- @param actor [Player]
-- @param entity [Entity the container prop]
-- @return [Boolean true if the player may open the container, String error phrase when
--   they may not and there is something to tell them]
function Containers:can_open(actor, entity)
  if !self:is_container(entity) then
    return false
  end

  if !actor:is_in_reach(entity) or !actor:can_see(entity) then
    return false, 'error.too_far'
  end

  --- Called on the server before a container is opened for a player who has asked for it,
  -- and once more after they have entered its password. The entity is a container within
  -- reach and in sight of the player at this point.
  -- @param actor [Player The player who wants to open the container]
  -- @param entity [Entity The container prop]
  -- @return [Boolean Return false to keep the container closed for the player, String
  --   Error phrase to notify the player with]
  local allowed, reason = hook.Run('PlayerCanOpenContainer', actor, entity)

  if allowed == false then
    return false, reason
  end

  return true
end

--- Opens a container for a player without any checks: plays its opening sound, runs the
-- `PreOpenContainer` hook, shows its inventory and its message to the player.
-- @param actor [Player]
-- @param entity [Entity the container prop]
-- @return [Boolean true if the container was opened, false if the entity is not a container]
function Containers:open(actor, entity)
  local container_data = self:get_container_data(entity)

  if !container_data then return false end

  local inventory = self:get_inventory(entity)

  if container_data.open_sound then
    entity:EmitSound(container_data.open_sound, 55)
  end

  --- Called on the server when a container is opened for a player, after its inventory has
  -- been created or found and its opening sound played, right before the inventory is
  -- shown to the player. The return value is ignored: `PlayerCanOpenContainer` decides whether
  -- the container may be opened.
  -- @param entity [Entity the container prop; its inventory is entity.inventory]
  -- @param actor [Player the player the container is opened for]
  hook.Run('PreOpenContainer', entity, actor)

  actor:open_inventory(inventory)

  --- Called on the server right after the inventory of a container has been shown to a
  -- player, before the message of the container is sent to them.
  -- @param entity [Entity the container prop; its inventory is entity.inventory]
  -- @param actor [Player the player the container has been opened for]
  hook.Run('PostOpenContainer', entity, actor)

  local message = entity.container_message

  if message then
    actor:notify('notification.container.message', {
      name = self:get_container_name(entity) or '',
      message = message
    })
  end

  return true
end

--- Handles the password that a player has entered for a container: opens the container if
-- it is right, and makes the player wait before the next attempt if it is wrong.
-- @param actor [Player]
-- @param entity [Entity the container prop]
-- @param answer [String the entered text]
function Containers:submit_password(actor, entity, answer)
  local allowed, reason = self:can_open(actor, entity)

  if !allowed then
    if reason then
      actor:notify(reason)
    end

    return
  end

  local correct = !self:has_container_password(entity) or self:check_container_password(entity, answer)

  --- Called on the server when a player has entered the password of a container, before
  -- the container is opened or the player is told that the password is wrong.
  -- @param actor [Player The player who entered the password]
  -- @param entity [Entity The container prop]
  -- @param correct [Boolean Whether the password was right; also true if the password of
  --   the container was removed while the player was typing]
  hook.Run('PlayerEnteredContainerPassword', actor, entity, correct)

  if correct then
    self:open(actor, entity)
  else
    actor.next_container_password = CurTime() + Config.get('containers_password_delay', 3)
    actor:notify('error.container.wrong_password')
  end
end

--- Asks a player for the password of a container, unless they have entered a wrong one
-- too recently. A question that the player has not answered yet is replaced.
-- @param actor [Player]
-- @param entity [Entity the container prop]
function Containers:ask_password(actor, entity)
  local time_left = (actor.next_container_password or 0) - CurTime()

  if time_left > 0 then
    actor:notify('error.container.password_wait', {
      time = Flux.Lang:duration(math.ceil(time_left))
    })

    return
  end

  if actor.container_prompt then
    Flux.Prompt:cancel(actor.container_prompt)
  end

  local prompt_id

  prompt_id = actor:request_string(
    'ui.container.password.title',
    'ui.container.password.message',
    function(target, answer)
      if !IsValid(target) then return end

      if target.container_prompt == prompt_id then
        target.container_prompt = nil
      end

      if answer then
        self:submit_password(target, entity, answer)
      end
    end,
    { max_length = password_length, timeout = password_timeout }
  )

  actor.container_prompt = prompt_id
end

--- Opens a container for a player the way the 'open' option of its interaction menu does:
-- checks that the player may open it, then opens it right away, or asks for its password
-- first if it has one.
-- @param actor [Player]
-- @param entity [Entity the container prop]
-- @return [Boolean true if the container was opened; false if it was not, or not yet
--   because the player has been asked for the password]
function Containers:request_open(actor, entity)
  local allowed, reason = self:can_open(actor, entity)

  if !allowed then
    if reason then
      actor:notify(reason)
    end

    return false
  end

  if self:has_container_password(entity) then
    --- Called on the server when a player is about to be asked for the password of a
    -- container that they may otherwise open.
    -- @param actor [Player The player who wants to open the container]
    -- @param entity [Entity The container prop]
    -- @return [Boolean Return false to open the container for the player without the
    --   password]
    if hook.Run('ShouldAskContainerPassword', actor, entity) != false then
      self:ask_password(actor, entity)

      return false
    end
  end

  return self:open(actor, entity)
end

--- Fills a container with random items until the given share of its slots is taken. Items
-- are picked with `Containers:get_loot_items`; an item that does not fit, or that would
-- take the container past the share, is skipped. What is in the container already counts
-- towards the share.
-- ```
-- -- Fills half of the container with food and drinks.
-- local added, error_text = Containers:fill(entity, 0.5, 'item.category.consumables')
-- ```
-- @param entity [Entity the container prop]
-- @param share=1 [Number share of the slots to fill, from 0 to 1]
-- @param category=nil [String item category to pick from; all categories if nil]
-- @return [Number amount of items that were added, or false if nothing could be added,
--   String error phrase when nothing could be added]
function Containers:fill(entity, share, category)
  local inventory = self:get_inventory(entity)

  if !inventory then
    return false, 'error.container.not_valid'
  end

  local candidates = self:get_loot_items(category)

  if #candidates == 0 then
    return false, 'error.container.no_items'
  end

  local capacity = inventory:get_width() * inventory:get_height()
  local target = math.floor(capacity * math.Clamp(tonumber(share) or 1, 0, 1) + 0.5)
  local used = count_used_slots(inventory)
  local added = 0
  local attempts = 0

  while used < target and added < target and attempts < capacity * 4 do
    local item_table = candidates[math.random(#candidates)]
    local w, h = inventory:get_item_size(item_table)
    local x, y = inventory:find_position(item_table, w, h)

    attempts += 1

    if x and y then
      local stacked = !table.IsEmpty(inventory:get_slot(x, y))

      if stacked or used + w * h <= target then
        if !inventory:give_item(item_table.id) then break end

        added += 1
        used = count_used_slots(inventory)
      end
    end
  end

  if added == 0 then
    return false, 'error.container.no_space'
  end

  inventory:sync()

  return added
end

do
  --- Checks whether an item is somewhere else than in the inventory that is being emptied:
  -- lying in the world, or in the slots of another inventory. Such items are left alone.
  -- @param item_obj [Item]
  -- @param inventory [Inventory the inventory that is being emptied, nil if it was never
  --   created]
  -- @return [Boolean]
  local function is_held_elsewhere(item_obj, inventory)
    if IsValid(item_obj.entity) then
      return true
    end

    local holder = item_obj.inventory_id and Inventories.find(item_obj.inventory_id)

    return holder != nil and holder != inventory and holder:has_item_by_id(item_obj.instance_id)
  end

  --- Removes item instances for good, along with everything that the container items among
  -- them hold.
  -- @param item_ids [List<Number> instance ids]
  -- @param inventory [Inventory the inventory the items are in, nil if it was never created]
  -- @param seen=nil [Map instance ids that have been dealt with already]
  local function destroy_items(item_ids, inventory, seen)
    seen = seen or {}

    for _, instance_id in pairs(item_ids) do
      local item_obj = !seen[instance_id] and Item.find_instance_by_id(instance_id)

      seen[instance_id] = true

      if item_obj and !is_held_elsewhere(item_obj, inventory) then
        local inner_inventory = item_obj.inventory

        if inner_inventory then
          destroy_items(inner_inventory:get_items_ids(), inner_inventory, seen)

          Inventories.stored[inner_inventory.id] = nil
        end

        Item.remove(item_obj)
      end
    end
  end

  --- Takes items out of a container and puts them into the world around the place where it
  -- was.
  -- @param origin [Vector the center of the container prop]
  -- @param inventory [Inventory the inventory of the container, nil if it was never created]
  -- @param item_ids [List<Number> instance ids of the items of the container]
  local function spill_items(origin, inventory, item_ids)
    for _, instance_id in pairs(item_ids) do
      local item_obj = Item.find_instance_by_id(instance_id)

      if item_obj and !is_held_elsewhere(item_obj, inventory) then
        if inventory then
          inventory:take_item_table(item_obj)
        else
          item_obj.inventory_id = nil
          item_obj.inventory_type = nil
          item_obj.x = nil
          item_obj.y = nil
          item_obj.rotated = false
        end

        Item.spawn(origin + VectorRand() * 8, Angle(0, math.random(0, 359), 0), item_obj)
      end
    end
  end

  --- Deals with the items and the money of a container that is gone for good: a container
  -- prop without a row that is removed, or a container whose static entity is deleted for good.
  -- Drops the items on the ground around where the container was if the
  -- `containers_spill_items` config is on and destroys them otherwise, and runs the
  -- `ContainerRemoved` hook. Does nothing while the server is shutting down or changing the map,
  -- or while the map is being cleaned up: the items stay saved as being in the container then, to
  -- come back with it. Items that turn out to be in the world or in another inventory are left
  -- alone.
  --
  -- The items are dropped or destroyed on the next tick. A map that is unloading never gets
  -- there, so the items of the containers are safe even if the shutdown was not noticed.
  -- @param container_id=nil [Number the number of the container, nil if it never had one]
  -- @param origin [Vector where the container was]
  -- @param inventory=nil [Inventory the inventory of the container, nil if it was never created]
  -- @param item_ids [List<Number> instance ids of the items of the container]
  -- @param balances=nil [Map<String, Number> the money of the container by currency id]
  function Containers:handle_removal(container_id, origin, inventory, item_ids, balances)
    if Flux.shutting_down or self.cleaning_up then return end

    local spilled = Config.get('containers_spill_items', false) == true

    if !table.IsEmpty(item_ids) then
      timer.Simple(0, function()
        if spilled then
          spill_items(origin, inventory, item_ids)
        else
          destroy_items(item_ids, inventory)
        end
      end)
    end

    --- Called on the server when a container is gone for good: when a container prop that has
    -- no row is removed from a running server, which happens for every removed prop with a
    -- container model whether it held anything or not, and when the static entity of a
    -- container is deleted for good, whose row and balances the database has deleted with it.
    -- Its items are dropped on the ground or destroyed on the next tick. It is not run when the
    -- map unloads or is cleaned up, nor when a container whose static entity is removed is
    -- removed from the world: that container keeps its row, its money and its items.
    -- @param container_id [Number The number of the container, nil if it never had one]
    -- @param spilled [Boolean true if the items are dropped on the ground, false if they
    --   are destroyed]
    -- @param origin [Vector Where the container was]
    -- @param balances [Map<String, Number> The money of the container by currency id, nil if
    --   it has none]
    hook.Run('ContainerRemoved', container_id, spilled, origin, balances)
  end
end
