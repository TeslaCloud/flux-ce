--- An undo queue for every player. An undo entry is a list of callbacks that revert something
-- a player has done, such as removing an entity they have spawned. It is built in steps:
-- `Flux.Undo:create` starts an entry, `Flux.Undo:add` adds callbacks to it,
-- `Flux.Undo:set_player` sets its owner and `Flux.Undo:finish` puts it on top of the queue of
-- the owner. `Flux.Undo:do_player` undoes the most recent entry of a player; Flux calls it on
-- the server when the client of the player reports that they have pressed their undo key.
-- The server keeps the size of the queue of a player in their private `fl_undo_count`
-- networked variable, so that their client knows whether there is anything to undo.

mod 'Flux::Undo'

local queue = Flux.Undo.queue or {}
local buffer = {}
Flux.Undo.queue = queue

--- Tells the client of a player how many entries their undo queue has. Does nothing on the
-- client.
-- @param owner [Player]
function Flux.Undo:network_count(owner)
  if CLIENT or !IsValid(owner) then return end

  local owner_queue = queue[owner]

  owner:set_private_nv('fl_undo_count', owner_queue and #owner_queue or 0)
end

--- Starts a new undo entry. Add callbacks to it with Flux.Undo#add, assign it to a player
-- and finish it to put it into the undo queue of that player.
-- ```
-- Flux.Undo:create('prop', 'Prop')
-- Flux.Undo:add(function(obj, ent)
--   if IsValid(ent) then
--     ent:Remove()
--   end
-- end, entity)
-- Flux.Undo:set_player(owner)
-- Flux.Undo:finish()
-- ```
-- @param id [String ID of the entry, entries can be removed by it]
-- @param name [String name of the entry]
function Flux.Undo:create(id, name)
  buffer = {
    id = id,
    name = name,
    player = nil,
    functions = {}
  }
end

--- Adds a function to call when the current undo entry is undone. Does nothing when no entry
-- has been started with Flux.Undo#create since the last Flux.Undo#finish.
-- @param callback [Function receives the undo entry (Map), followed by the extra arguments]
-- @param ... [Vararg extra arguments for the callback]
function Flux.Undo:add(callback, ...)
  local functions = buffer.functions

  if !functions then return end

  functions[#functions + 1] = { func = callback, args = { ... } }
end

--- Sets the player that the current undo entry belongs to.
-- @param owner [Player]
function Flux.Undo:set_player(owner)
  buffer.player = owner
end

--- Puts the current undo entry on top of its player's undo queue. The entry is discarded
-- if it has no valid player.
function Flux.Undo:finish()
  local owner = istable(buffer) and buffer.player

  if IsValid(owner) then
    local owner_queue = queue[owner] or {}

    queue[owner] = owner_queue
    owner_queue[#owner_queue + 1] = buffer

    self:network_count(owner)
  end

  buffer = {}
end

--- Removes the undo entries with the specified ID from the undo queue of a player.
-- @param owner [Player]
-- @param id [String ID the entries were created with]
function Flux.Undo:remove(owner, id)
  local queue_table = queue[owner]

  if queue_table then
    for index = #queue_table, 1, -1 do
      if queue_table[index].id == id then
        table.remove(queue_table, index)
      end
    end

    self:network_count(owner)
  end
end

--- Calls all of the callbacks of an undo entry.
-- @param obj [Map undo entry]
function Flux.Undo:execute(obj)
  if istable(obj) and istable(obj.functions) then
    for _, callback in ipairs(obj.functions) do
      local success, exception = pcall(callback.func, obj, unpack(callback.args))

      if !success then
        error_with_traceback('[Undo] Failed to undo!\n'..tostring(exception))
      end
    end
  end
end

--- Undoes the most recent entry in the undo queue of a player and removes it from the queue.
-- @param owner [Player]
function Flux.Undo:do_player(owner)
  local owner_queue = queue[owner]

  if owner_queue and #owner_queue > 0 then
    self:execute(table.remove(owner_queue))

    self:network_count(owner)
  end
end

--- Returns the undo queue of a player.
-- @param owner [Player]
-- @return [List<Map> undo entries, oldest first]
function Flux.Undo:get_player(owner)
  return queue[owner] or {}
end

if SERVER then
  hook.Add('PlayerDisconnected', 'Undo', function(actor)
    queue[actor] = nil
  end)
end
