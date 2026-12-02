--- The static texts of the RolePlay Commands plugin on the server: loading those of the map,
-- adding and removing them with one row each in the `static_texts` table, and sending them and
-- their changes to every player. `RPCommands.texts` holds them by the id of their row, which is
-- also how the clients know them. Only the players who may see who placed a text (see
-- `RPCommands:can_see_static_text_authors`) receive the name and the SteamID of its author; a
-- player whose role or simulation of permissions changes is sent all of the texts again.

if !RPCommands then
  PLUGIN:set_global('RPCommands')
end

--- Static texts whose insert has failed, which `RPCommands:flush_static_texts` inserts again. A
-- text joins `RPCommands.texts` and is sent to the players once its row has been inserted.
-- @return [Map static text to true]
RPCommands.failed_inserts = RPCommands.failed_inserts or {}

--- The ids of the removed static texts whose rows could not be deleted, which
-- `RPCommands:flush_static_texts` deletes again.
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

--- Counts the static texts that a player has placed.
-- @param steam_id [String SteamID of the player]
-- @return [Number]
function RPCommands:count_static_texts(steam_id)
  local count = 0

  for _, text_data in pairs(self.texts) do
    if text_data.author_steam_id == steam_id then
      count += 1
    end
  end

  return count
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
local function send_added(data)
  local staff, others = {}, {}

  for _, target in player.Iterator() do
    local list = RPCommands:can_see_static_text_authors(target) ? staff : others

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
-- `RPCommands:flush_static_texts`.
-- @param id [Number id of the row]
local function delete_row(id)
  local failed_deletes = RPCommands.failed_deletes

  StaticText:where('id', id):delete_all(function()
    failed_deletes[id] = nil
  end, function()
    failed_deletes[id] = true
  end)
end

--- Adds a static text: inserts its row, after which the text gets the id of the row, joins
-- `RPCommands.texts` and is sent to all players. A text whose insert fails is inserted again by
-- `RPCommands:flush_static_texts`.
-- @param data [Map static text with pos, text, author_name and author_steam_id fields; it gets
--   the time it was placed as created_at]
function RPCommands.add_static_text(data)
  local record = StaticText.new()
  local pos = data.pos

  record.map = game.GetMap()
  record.text = data.text
  record.author_name = data.author_name
  record.author_steam_id = data.author_steam_id
  record.pos_x = pos.x
  record.pos_y = pos.y
  record.pos_z = pos.z

  data.created_at = to_datetime(os.time())

  record:save(function(success)
    local failed_inserts = RPCommands.failed_inserts

    if !success then
      failed_inserts[data] = true

      return
    end

    failed_inserts[data] = nil
    data.id = record.id
    RPCommands.texts[data.id] = data

    send_added(data)
  end)
end

--- Removes a static text, deletes its row and removes it for all players.
-- @param id [Number id of the static text, the id of its row]
-- @return [Boolean true if there was a static text with that id]
function RPCommands.remove_static_text(id)
  if !RPCommands.texts[id] then return false end

  RPCommands.texts[id] = nil

  delete_row(id)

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

--- Inserts again the static texts whose insert has failed and deletes again the rows that could
-- not be deleted. Called from the `SaveData` hook.
function RPCommands:flush_static_texts()
  for _, data in ipairs(table.GetKeys(self.failed_inserts)) do
    RPCommands.add_static_text(data)
  end

  for _, id in ipairs(table.GetKeys(self.failed_deletes)) do
    delete_row(id)
  end
end
