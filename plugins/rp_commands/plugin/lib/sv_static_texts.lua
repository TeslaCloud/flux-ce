--- The static texts of the RolePlay Commands plugin on the server: loading those of the map,
-- adding and removing them with one row each in the `static_texts` table, and sending them and
-- their changes to every player. `RPCommands.texts` holds them by the id of their row, which is
-- also how the clients know them. Only the players who may see who placed a text (see
-- `RPCommands:can_see_static_text_authors`) receive the name and the SteamID of its author; a
-- player whose role or simulation of permissions changes is sent all of the texts again.

if !RPCommands then
  PLUGIN:set_global('RPCommands')
end

--- Static texts whose row has not been inserted yet, with the record that inserts it: its insert
-- is running or has failed, and `RPCommands:save_static_texts` saves the record again. A text
-- joins `RPCommands.texts` and is sent to the players once its row has been inserted; until
-- then it counts toward the limit of its author and keeps other texts away.
-- @return [Map static text to StaticText]
RPCommands.pending_inserts = RPCommands.pending_inserts or {}

--- The ids of the removed static texts whose rows could not be deleted, which
-- `RPCommands:save_static_texts` deletes again.
-- @return [Map id to true]
RPCommands.failed_deletes = RPCommands.failed_deletes or {}

--- Returns a static text as the players who may not see its author receive it.
-- @param data [Map static text]
-- @return [Map the id, the position, the text and the time of the static text]
local function without_author(data)
  return { id = data.id, pos = data.pos, text = data.text, created_at = data.created_at }
end

--- Checks whether a player is sent the name and the SteamID of the authors of static texts,
-- which staff see when they hold Alt.
-- @param target [Player]
-- @return [Boolean]
function RPCommands:can_see_static_text_authors(target)
  return target:is_assistant()
end

--- Counts the static texts that a player has placed, those whose row has not been inserted yet
-- included.
-- @param steam_id [String SteamID of the player]
-- @return [Number]
function RPCommands:count_static_texts(steam_id)
  local count = 0

  for _, text_data in pairs(self.texts) do
    if text_data.author_steam_id == steam_id then
      count += 1
    end
  end

  for text_data in pairs(self.pending_inserts) do
    if text_data.author_steam_id == steam_id then
      count += 1
    end
  end

  return count
end

--- Checks whether a static text stands within a distance of a position, those whose row has not
-- been inserted yet included.
-- @param pos [Vector]
-- @param distance [Number]
-- @return [Boolean]
function RPCommands:is_static_text_near(pos, distance)
  local distance_sqr = distance * distance

  for _, text_data in pairs(self.texts) do
    if text_data.pos:DistToSqr(pos) <= distance_sqr then return true end
  end

  for text_data in pairs(self.pending_inserts) do
    if text_data.pos:DistToSqr(pos) <= distance_sqr then return true end
  end

  return false
end

--- Sends every static text to a player, with or without their authors.
-- @param target [Player]
function RPCommands:send_static_texts(target)
  local texts = self.texts

  if !self:can_see_static_text_authors(target) then
    local public = {}

    for id, text_data in pairs(texts) do
      public[id] = without_author(text_data)
    end

    texts = public
  end

  Cable.send(target, 'fl_static_text_set', texts)
end

--- Sends a static text that has been added to every player, with its author to those who may
-- see it.
-- @param data [Map static text]
function RPCommands:send_added_static_text(data)
  local staff, others = {}, {}

  for _, target in player.Iterator() do
    local list = self:can_see_static_text_authors(target) ? staff : others

    list[#list + 1] = target
  end

  if #staff > 0 then
    Cable.send(staff, 'fl_static_text_add', data)
  end

  if #others > 0 then
    Cable.send(others, 'fl_static_text_add', without_author(data))
  end
end

--- Deletes the row of a removed static text. A row that could not be deleted is deleted again by
-- `RPCommands:save_static_texts`.
-- @param id [Number id of the row]
function RPCommands:delete_static_text_row(id)
  local failed_deletes = self.failed_deletes

  StaticText:where('id', id):delete_all(function()
    failed_deletes[id] = nil
  end, function()
    failed_deletes[id] = true
  end)
end

--- Inserts the row of a static text, keeping its record in `RPCommands.pending_inserts` until the
-- row exists; the text then gets the id of the row, joins `RPCommands.texts` and is sent to all
-- players. Saving the kept record while its insert is running does not insert again, and the
-- text joins once.
-- @param data [Map static text without an id]
function RPCommands:insert_static_text(data)
  local pending_inserts = self.pending_inserts
  local record = pending_inserts[data]

  if !record then
    local pos = data.pos

    record = StaticText.new()
    record.map = game.GetMap()
    record.text = data.text
    record.author_name = data.author_name
    record.author_steam_id = data.author_steam_id
    record.pos_x = pos.x
    record.pos_y = pos.y
    record.pos_z = pos.z
    record.created_at = data.created_at

    pending_inserts[data] = record
  end

  record:save(function(success)
    if !success or data.id then return end

    pending_inserts[data] = nil
    data.id = record.id
    self.texts[data.id] = data

    self:send_added_static_text(data)
  end)
end

--- Adds a static text: inserts its row, after which the text gets the id of the row, joins
-- `RPCommands.texts` and is sent to all players. A text whose insert fails is saved again by
-- `RPCommands:save_static_texts`. The name of the author is cut to the 255 characters of its
-- column.
-- @param data [Map static text with pos, text, author_name and author_steam_id fields; it gets
--   the time it was placed as created_at]
-- @return [Boolean false if the position has a number that is not finite or the data of the
--   server has not loaded, true otherwise]
function RPCommands.add_static_text(data)
  local pos = data.pos

  if !Flux.data_loaded or !math.is_finite(pos.x + pos.y + pos.z) then return false end

  data.author_name = isstring(data.author_name) ? utf8.sub(data.author_name, 1, 255) : nil
  data.created_at = to_datetime(os.time())

  RPCommands:insert_static_text(data)

  return true
end

--- Removes a static text, deletes its row and removes it for all players. Does nothing before
-- the data of the server has loaded.
-- @param id [Number id of the static text, the id of its row]
-- @return [Boolean true if there was a static text with that id]
function RPCommands.remove_static_text(id)
  if !Flux.data_loaded or !RPCommands.texts[id] then return false end

  RPCommands.texts[id] = nil

  RPCommands:delete_static_text_row(id)

  Cable.send(nil, 'fl_static_text_remove', id)

  return true
end

--- Reads the static texts of the map from the database, replacing the current ones. Called from
-- the `LoadData` hook while the adapter is in sync mode; a failed query aborts the data load and
-- leaves the texts as they are.
function RPCommands:load_static_texts()
  StaticText:where('map', game.GetMap()):get(function(records)
    local texts = {}

    for _, record in ipairs(records) do
      texts[record.id] = {
        id = record.id,
        pos = Vector(record.pos_x, record.pos_y, record.pos_z),
        text = record.text,
        author_name = record.author_name,
        author_steam_id = record.author_steam_id,
        created_at = record.created_at
      }
    end

    self.texts = texts
  end):on_error(function(error_text)
    Flux.abort_data_load('the static texts could not be loaded: '..error_text)
  end):fetch()
end

--- Saves again the static texts whose row has not been inserted and deletes again the rows that
-- could not be deleted. Called from the `SaveData` hook.
function RPCommands:save_static_texts()
  for _, data in ipairs(table.GetKeys(self.pending_inserts)) do
    self:insert_static_text(data)
  end

  for _, id in ipairs(table.GetKeys(self.failed_deletes)) do
    self:delete_static_text_row(id)
  end
end
