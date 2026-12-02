--- Server side of the 3D Texts plugin: loading the texts and pictures of the map, adding and
-- removing them with one row each, the id of the row being the ID clients address them by, and
-- asking a client which one its player looks at to remove it.

local insert = table.insert
local cable_send = Cable.send
local default_color = Color(255, 255, 255)
local default_extra_color = Color(255, 0, 0, 100)

--- What the texts and the pictures are stored and sent with: the model of their rows, the
-- functions that turn an entry into the columns of its own and back, and the messages that add
-- and remove one on the clients. Keyed by the name of the list in `SurfaceText`.
local kinds = {}

--- Texts and pictures whose row has not been inserted yet, with the record that inserts it: its
-- insert is running or has failed, and `SurfaceText:save` saves the record again. An entry
-- joins its list and is sent to the clients once its row has been inserted.
-- @return [Map the name of the list, 'texts' or 'pictures', to a Map of entry to record]
SurfaceText.pending_inserts = SurfaceText.pending_inserts or { texts = {}, pictures = {} }

--- The IDs of the removed texts and pictures whose rows could not be deleted, which
-- `SurfaceText:save` deletes again.
-- @return [Map the name of the list, 'texts' or 'pictures', to a Map of ID to true]
SurfaceText.failed_deletes = SurfaceText.failed_deletes or { texts = {}, pictures = {} }

--- Rounds a color channel and clamps it to 0 to 255.
-- @param value [Any]
-- @return [Number]
local function channel(value)
  return math.Clamp(math.Round(tonumber(value) or 0), 0, 255)
end

--- Writes a color as eight hex digits, `RRGGBBAA`.
-- @param color [Color]
-- @return [String]
local function color_to_hex(color)
  return string.format('%02X%02X%02X%02X', channel(color.r), channel(color.g), channel(color.b),
    channel(color.a ?? 255))
end

--- Turns a color into one that is stored exactly as it is held: whole channels from 0 to 255.
-- @param color [Any]
-- @param fallback [Color returned for a value that is not a table]
-- @return [Color]
local function stored_color(color, fallback)
  return util.hex_to_color(color_to_hex(istable(color) ? color : fallback))
end

--- Builds the columns of a row that every text and picture has: the map, the position, the
-- normal of the surface and the angles.
-- @param entry [Map text or picture]
-- @param row [Map the columns of its own kind, which the others are added to]
-- @return [Map row]
local function placement_row(entry, row)
  local pos, normal, angle = entry.pos, entry.normal, entry.angle

  row.map = game.GetMap()
  row.pos_x, row.pos_y, row.pos_z = pos.x, pos.y, pos.z
  row.normal_x, row.normal_y, row.normal_z = normal.x, normal.y, normal.z
  row.pitch, row.yaw, row.roll = angle.p, angle.y, angle.r

  return row
end

--- Builds a text or picture from its row: the ID, the position, the normal and the angles.
-- @param record [WorldText/WorldPicture]
-- @param entry [Map the fields of its own kind, which the others are added to]
-- @return [Map entry]
local function placement_entry(record, entry)
  entry.id = record.id
  entry.pos = Vector(record.pos_x, record.pos_y, record.pos_z)
  entry.normal = Vector(record.normal_x, record.normal_y, record.normal_z)
  entry.angle = Angle(record.pitch, record.yaw, record.roll)

  return entry
end

kinds.texts = {
  model = WorldText,
  added = 'fl_surface_text_add',
  removed = 'fl_surface_text_remove',
  row = |text| -> placement_row(text, {
    text = text.text,
    style = text.style,
    scale = text.scale,
    fade_offset = text.fade_offset,
    color = color_to_hex(text.color),
    extra_color = color_to_hex(text.extra_color)
  }),
  entry = |record| -> placement_entry(record, {
    text = record.text,
    style = record.style,
    scale = record.scale,
    fade_offset = record.fade_offset,
    color = util.hex_to_color(record.color or 'FFFFFFFF'),
    extra_color = util.hex_to_color(record.extra_color or 'FF000064')
  })
}

kinds.pictures = {
  model = WorldPicture,
  added = 'fl_surface_picture_add',
  removed = 'fl_surface_picture_remove',
  row = |picture| -> placement_row(picture, {
    url = picture.url,
    width = picture.width,
    height = picture.height,
    fade_offset = picture.fade_offset
  }),
  entry = |record| -> placement_entry(record, {
    url = record.url,
    width = record.width,
    height = record.height,
    fade_offset = record.fade_offset
  })
}

--- Reads the texts or the pictures of the map from the database into their list. A failed query
-- aborts the data load and leaves the list as it is.
-- @param list_name [String 'texts' or 'pictures']
function SurfaceText:load_list(list_name)
  local kind = kinds[list_name]

  kind.model:where('map', game.GetMap()):order('id'):get(function(records)
    local list = {}

    for index, record in ipairs(records) do
      list[index] = kind.entry(record)
    end

    self[list_name] = list
  end):on_error(function(error_text)
    Flux.abort_data_load('the 3D '..list_name..' could not be loaded: '..error_text)
  end):fetch()
end

--- Inserts the row of a text or picture, keeping its record in `SurfaceText.pending_inserts`
-- until the row exists; the entry then gets the id of the row, joins its list and is sent to all
-- clients. Saving the kept record while its insert is running does not insert again, and the
-- entry joins once.
-- @param list_name [String 'texts' or 'pictures']
-- @param entry [Map text or picture without an ID]
function SurfaceText:insert_entry(list_name, entry)
  local kind = kinds[list_name]
  local pending_inserts = self.pending_inserts[list_name]
  local record = pending_inserts[entry]

  if !record then
    record = kind.model.new()

    for column, value in pairs(kind.row(entry)) do
      record[column] = value
    end

    pending_inserts[entry] = record
  end

  record:save(function(success)
    if !success or entry.id then return end

    pending_inserts[entry] = nil
    entry.id = record.id

    insert(self[list_name], entry)

    cable_send(nil, kind.added, entry)
  end)
end

--- Deletes the row of a removed text or picture. A row that could not be deleted is deleted
-- again by `SurfaceText:save`.
-- @param list_name [String 'texts' or 'pictures']
-- @param id [Number ID of the text or picture]
function SurfaceText:delete_row(list_name, id)
  local failed_deletes = self.failed_deletes[list_name]

  kinds[list_name].model:where('id', id):delete_all(function()
    failed_deletes[id] = nil
  end, function()
    failed_deletes[id] = true
  end)
end

--- Removes the text or picture with an ID from its list, deletes its row and tells all clients.
-- Does nothing before the data of the server has loaded.
-- @param list_name [String 'texts' or 'pictures']
-- @param id [Number ID of the text or picture]
-- @return [Boolean true if there was an entry with that ID]
function SurfaceText:delete_entry(list_name, id)
  if !Flux.data_loaded then return false end

  local list = self[list_name]
  local index = self:find_index(list, id)

  if !index then return false end

  table.remove(list, index)

  self:delete_row(list_name, id)

  cable_send(nil, kinds[list_name].removed, id)

  return true
end

--- Reads the 3D texts and pictures of the map from the database, replacing the current ones.
-- Called from the `LoadData` hook while the adapter is in sync mode; a failed query aborts the
-- data load. Serverside only.
function SurfaceText:load()
  self:load_list('texts')
  self:load_list('pictures')
end

--- Saves again the texts and pictures whose row has not been inserted and deletes again the rows
-- that could not be deleted. Serverside only.
function SurfaceText:save()
  for list_name, pending_inserts in pairs(self.pending_inserts) do
    for _, entry in ipairs(table.GetKeys(pending_inserts)) do
      self:insert_entry(list_name, entry)
    end
  end

  for list_name, failed_deletes in pairs(self.failed_deletes) do
    for _, id in ipairs(table.GetKeys(failed_deletes)) do
      self:delete_row(list_name, id)
    end
  end
end

--- Clamps a number to the range of two of the limits, or returns the fallback for a value
-- that is not a number.
-- @param value [Any]
-- @param min [Number]
-- @param max [Number]
-- @param fallback [Number]
-- @return [Number]
local function clamp_number(value, min, max, fallback)
  value = tonumber(value)

  if !value or value != value then return fallback end

  return math.Clamp(value, min, max)
end

--- Checks whether the placement of a text or picture can be stored: a position and a normal
-- that are vectors and angles, all with finite numbers, on a server whose data has loaded.
-- @param data [Map]
-- @return [Boolean]
local function can_place(data)
  local pos, normal, angle = data.pos, data.normal, data.angle

  if !Flux.data_loaded or !isvector(pos) or !isvector(normal) or !isangle(angle) then
    return false
  end

  return math.is_finite(pos.x + pos.y + pos.z + normal.x + normal.y + normal.z + angle.p + angle.y + angle.r)
end

--- Adds a 3D text: inserts its row, after which the text gets the ID of the row, joins
-- `SurfaceText.texts` and is sent to all clients. Serverside only.
-- Does nothing unless text, pos, normal and angle are present. The style is rounded and the
-- numbers are clamped to `SurfaceText.limits`, the text is cut to its length and the colors
-- get whole channels.
-- fade_offset defaults to 0: the text is drawn up to 1024 units away and fades out from 768
-- units on, and the offset moves both distances.
-- ```
-- local trace = actor:GetEyeTrace()
--
-- SurfaceText:add_text({
--   text        = 'Sample Text',
--   style       = 5,                      -- 1 to 10, see the texts tool
--   scale       = 1,
--   color       = Color(255, 255, 255),
--   extra_color = Color(255, 0, 0, 100),  -- background / shadow color
--   fade_offset = 0,
--   pos         = trace.HitPos,
--   normal      = trace.HitNormal,
--   angle       = SurfaceText:surface_angle(trace.HitNormal)
-- })
-- ```
-- @param data [Map text data: text, pos, normal, angle and the optional style=1, scale=1,
--   color=white, extra_color=Color(255, 0, 0, 100) and fade_offset=0]
-- @return [Map the text, which has its `id` once its row has been inserted, or nil if a
--   required field is missing, the placement has a number that is not finite or the data of the
--   server has not loaded]
function SurfaceText:add_text(data)
  if !istable(data) or !isstring(data.text) or data.text == '' or !can_place(data) then return end

  local limits = self.limits

  data.text = utf8.sub(data.text, 1, limits.text_length)
  data.style = math.Round(clamp_number(data.style, limits.min_style, limits.max_style, 1))
  data.scale = clamp_number(data.scale, limits.min_scale, limits.max_scale, 1)
  data.fade_offset = clamp_number(data.fade_offset, limits.min_fade, limits.max_fade, 0)
  data.color = stored_color(data.color, default_color)
  data.extra_color = stored_color(data.extra_color, default_extra_color)

  self:insert_entry('texts', data)

  return data
end

--- Adds a 3D picture: inserts its row, after which the picture gets the ID of the row, joins
-- `SurfaceText.pictures` and is sent to all clients. Serverside only.
-- Does nothing unless the URL is an `https://` link to a png or jpg image and pos, normal and
-- angle are present. The width, the height and the fade offset are clamped to
-- `SurfaceText.limits`; fade_offset defaults to 0, as for texts.
-- ```
-- SurfaceText:add_picture({
--   url         = 'https://example.com/poster.png',
--   width       = 512,
--   height      = 512,
--   fade_offset = 0,
--   pos         = trace.HitPos,
--   normal      = trace.HitNormal,
--   angle       = SurfaceText:surface_angle(trace.HitNormal)
-- })
-- ```
-- @param data [Map picture data: url, pos, normal, angle and the optional width=512,
--   height=512 and fade_offset=0]
-- @return [Map the picture, which has its `id` once its row has been inserted, or nil if a
--   required field is missing, the URL is not allowed, the placement has a number that is not
--   finite or the data of the server has not loaded]
-- @see [SurfaceText:is_picture_url]
function SurfaceText:add_picture(data)
  if !istable(data) or !self:is_picture_url(data.url) or !can_place(data) then return end

  local limits = self.limits

  data.width = clamp_number(data.width, limits.min_size, limits.max_size, 512)
  data.height = clamp_number(data.height, limits.min_size, limits.max_size, 512)
  data.fade_offset = clamp_number(data.fade_offset, limits.min_fade, limits.max_fade, 0)

  self:insert_entry('pictures', data)

  return data
end

--- Removes the 3D text with an ID, deletes its row and tells all clients. Does nothing before
-- the data of the server has loaded. Serverside only.
-- @param id [Number ID of the text, the id of its row]
-- @return [Boolean true if there was a text with that ID]
function SurfaceText:delete_text(id)
  return self:delete_entry('texts', id)
end

--- Removes the 3D picture with an ID, deletes its row and tells all clients. Does nothing
-- before the data of the server has loaded. Serverside only.
-- @param id [Number ID of the picture, the id of its row]
-- @return [Boolean true if there was a picture with that ID]
function SurfaceText:delete_picture(id)
  return self:delete_entry('pictures', id)
end

--- Asks the player's client to find the 3D text they are looking at and request its removal.
-- Serverside only; does nothing if the player lacks the 'manage_texts' permission.
-- @param actor [Player]
function SurfaceText:remove_text(actor)
  if actor:can('manage_texts') then
    cable_send(actor, 'fl_surface_text_calculate', true)
  end
end

--- Asks the player's client to find the 3D picture they are looking at and request its
-- removal. Serverside only; does nothing if the player lacks the 'manage_pictures' permission.
-- @param actor [Player]
function SurfaceText:remove_picture(actor)
  if actor:can('manage_pictures') then
    cable_send(actor, 'fl_surface_picture_calculate', true)
  end
end
