--- Server side of the Chatbox plugin: builds chat messages, decides who can hear them, sends
-- them to the clients, and turns what players type into messages. Every text a player submits,
-- from the chatbox or the `say` console command, goes through the same guard: it is cut to the
-- 'chatbox_max_message_length' config and dropped while the 'chatbox_interval' config has not passed since
-- their last submission. What a client adds with `chat.AddText`, which only that client
-- receives, is cut to the same length and relayed `Chatbox.relay_limit` times a second at most.

local IsValid = IsValid
local config_get = Config.get

local filters = {}
local client_mode = false
local submitting = false

Chatbox.relay_limit = 20

--- The options of a message that stay on the server: `Chatbox.add_text` leaves them out of the
-- copies that the AdjustChatMessageData and PlayerCanHearChat hooks see and the listeners
-- receive, and puts them back before the ChatMessageSent hook. A plugin adds the options of
-- its own that the clients have no use for.
-- ```
-- Chatbox.server_options.voice_line = true
-- ```
Chatbox.server_options = Chatbox.server_options or {
  listeners = true,
  filter = true,
  rich = true,
  team_chat = true,
  text = true,
  refused = true
}

--- Tells a player that they are sending messages too fast, once a second at most. Serverside
-- only.
-- @param actor [Player]
function Chatbox.notify_too_fast(actor)
  local cur_time = CurTime()

  if cur_time >= (actor.fl_next_chat_notice_at or 0) then
    actor.fl_next_chat_notice_at = cur_time + 1

    actor:notify('error.chat.too_fast')
  end
end

--- Stores a message filter under the specified id. Serverside only.
-- The chatbox itself does not read the stored filters.
-- @param id [String unique filter id]
-- @param data [Map filter data]
function Chatbox.add_filter(id, data)
  filters[id] = data
end

--- Checks whether the listener should receive the message. Serverside only.
-- The PlayerCanHearChat hook can force a message through. Otherwise a radius of 0 reaches
-- every initialized player, a negative radius reaches nobody, and a positive radius
-- reaches the players whose eyes are within it from the position of the message.
-- @param listener [Player]
-- @param message_data [Map message data with radius (Number) and position (Vector or
--   List<Vector>), see Chatbox.add_text]
-- @return [Boolean]
function Chatbox.can_hear(listener, message_data)
  --- Lets plugins make a listener receive a message regardless of its radius. Called on the
  -- server by `Chatbox.can_hear` before the radius is checked; gamemode hooks are not called.
  -- @param listener [Player]
  -- @param message_data [Map message data, see Chatbox.add_text]
  -- @return [Boolean return true to let the listener receive the message. Any other value
  --   leaves the decision to the radius check, so a handler cannot block a message]
  if Plugin.call('PlayerCanHearChat', listener, message_data) then
    return true
  end

  if IsValid(listener) and listener:has_initialized() then
    local position, radius = message_data.position, message_data.radius

    if !isnumber(radius) then return false end
    if radius == 0 then return true end
    if radius < 0 then return false end

    local eye_pos = listener:EyePos()
    local radius_sqr = radius * radius

    if istable(position) then
      for _, origin in pairs(position) do
        if isvector(origin) and origin:DistToSqr(eye_pos) <= radius_sqr then
          return true
        end
      end
    end

    if isvector(position) and position:DistToSqr(eye_pos) <= radius_sqr then
      return true
    end
  end

  return false
end

--- Builds a chat message from the arguments and sends it to the listeners that can
-- hear it. Serverside only.
-- Strings are displayed as text, numbers set the font size of the following text,
-- colors set its color, players and entities are displayed by their names. Tables with
-- is_data = true are displayed as icons, images or Steam avatars (see `Chatbox.avatar`).
-- Any other table is merged into the message options: sender, position, radius (0 is
-- global), size, should_translate, time (when the message was sent, the current
-- os.time() by default; shown when the 'chatbox_timestamps' config is enabled).
--
-- The ShouldSendChatMessage hook can cancel the message before anyone receives it, and
-- the ChatMessageSent hook is run with the players who have received it. Neither is run
-- for the text that a client adds with chat.AddText.
-- ```
-- -- Message for everyone.
-- Chatbox.add_text(nil, Color(255, 200, 0), 'The server restarts in 5 minutes!')
--
-- -- Message from a player that is heard within 300 units of them.
-- Chatbox.add_text(nil,
--   { icon = 'fa-shield-alt', size = 14, margin = 8, is_data = true },
--   team.GetColor(actor:Team()), actor, Color(255, 255, 255), ': ', text,
--   { sender = actor, position = actor:GetPos(), radius = 300 }
-- )
--
-- -- Message for certain players only.
-- Chatbox.add_text(Bolt:get_staff(), Color(234, 255, 208), '@staff ', actor, ': ', text)
-- ```
-- @param listeners [List<Player>/Player the receivers, nil to send to all players; a player
--   who is not valid receives nothing]
-- @param ... [Vararg pieces of the message and option tables]
-- @see [Chatbox.can_hear]
-- @see [Chatbox.avatar]
function Chatbox.add_text(listeners, ...)
  local message_data = {
    sender = nil,
    listeners = listeners or {},
    data = {},
    position = nil,
    radius = 0,
    filter = nil,
    rich = false,
    size = config_get('chatbox_default_font_size', 20),
    text = nil,
    team_chat = false,
    time = os.time()
  }

  if !istable(listeners) then
    if !listeners then
      listeners = player.GetAll()
    elseif IsValid(listeners) then
      listeners = { listeners }
    else
      listeners = {}
    end
  end

  local last_string = false
  local pieces = message_data.data

  for index, piece in ipairs({ ... }) do
    if isstring(piece) then
      if !last_string then
        pieces[#pieces + 1] = piece
      else
        local last = #pieces

        pieces[last] ..= piece
      end

      if index == 1 then
        message_data.text = piece
      end

      last_string = true
    else
      last_string = false

      if isnumber(piece) then
        pieces[#pieces + 1] = piece
      elseif IsColor(piece) then
        pieces[#pieces + 1] = piece
      elseif istable(piece) then
        if !piece.is_data and !client_mode then
          table.Merge(message_data, piece)

          pieces = message_data.data
        elseif piece.avatar != nil and !isstring(piece.avatar) then
          pieces[#pieces + 1] = Chatbox.avatar(piece.avatar, piece.size, piece.margin)
        else
          pieces[#pieces + 1] = piece
        end
      elseif IsValid(piece) then
        pieces[#pieces + 1] = piece
      end
    end
  end

  --- Decides whether a chat message is sent at all. Called on the server by
  -- `Chatbox.add_text` once the message has been put together, before the AdjustChatMessageData
  -- and PlayerCanHearChat hooks are run for its listeners. Not called for the text that a client
  -- adds with `chat.AddText`, which only that client receives.
  -- @param message_data [Map message data: data (the pieces), sender, position, radius, size,
  --   time and the other options given to Chatbox.add_text; a change made to it applies to
  --   every listener]
  -- @param listeners [List<Player> the players the message is meant for, before it is checked
  --   who of them can hear it]
  -- @return [Boolean return false to cancel the message, so that nobody receives it and
  --   ChatMessageSent is not run]
  if !client_mode and hook.Run('ShouldSendChatMessage', message_data, listeners) == false then
    return
  end

  local receivers = {}
  local receiver_count = 0
  local server_data = {}

  for key in pairs(Chatbox.server_options) do
    server_data[key] = message_data[key]
    message_data[key] = nil
  end

  for _, listener in ipairs(listeners) do
    local data = table.Copy(message_data)

    --- Lets plugins change a message before it is checked against a listener and sent to them.
    -- Called on the server once for every potential listener. Every listener gets their own
    -- copy of the message data, so a change made for one of them does not affect the others.
    -- @param listener [Player the player who may receive the message]
    -- @param message_data [Map message data: data (the pieces), sender, position, radius, size
    --   and the other options given to Chatbox.add_text, without the ones of
    --   `Chatbox.server_options`]
    hook.Run('AdjustChatMessageData', listener, data)

    if Chatbox.can_hear(listener, data) then
      Cable.send(listener, 'fl_chat_message_add', data)

      receiver_count += 1
      receivers[receiver_count] = listener
    end
  end

  for key, value in pairs(server_data) do
    message_data[key] = value
  end

  if !client_mode then
    --- Called on the server after a chat message has been sent to everyone who can hear it.
    -- Not called for a message that ShouldSendChatMessage has canceled, nor for the text
    -- that a client adds with `chat.AddText`.
    -- @param message_data [Map message data as it was before the AdjustChatMessageData hook
    --   changed the copies of the listeners: data (the pieces), sender, position, radius,
    --   size, time and the other options given to Chatbox.add_text]
    -- @param receivers [List<Player> the players the message has been sent to, in the order
    --   they received it; empty if nobody could hear it]
    hook.Run('ChatMessageSent', message_data, receivers)
  end
end

--- Toggles the mode in which Chatbox.add_text displays every table instead of merging
-- tables into the message options. Enabled while relaying chat.AddText of a client.
-- @warning [Internal]
-- @param val [Boolean]
function Chatbox.set_client_mode(val)
  client_mode = val
end

--- Joins the strings of a message into a single string. Players and entities are
-- replaced with their names, numbers and other values are skipped.
-- @param message_data [List pieces of a message, such as the data of a message]
-- @param concatenator='' [String separator to put between the pieces]
-- @return [String]
function Chatbox.message_to_string(message_data, concatenator)
  local to_string = {}

  for _, piece in pairs(message_data) do
    if isnumber(piece) then continue end

    if isstring(piece) then
      to_string[#to_string + 1] = piece
    elseif IsValid(piece) then
      local name = ''

      if piece:IsPlayer() then
        --- Asks for the name to display for a player, here while a message is being turned
        -- into a string. It is the hook behind `Player:name`; `Chatbox.compile` also runs it
        -- on the client for the players in a message, unless the ShouldProcessChatPlayerName hook
        -- returns false.
        -- @param target [Player]
        -- @return [String name to use instead of the name of the player]
        name = hook.Run('GetPlayerName', piece) or piece:name()
      else
        name = tostring(piece)
      end

      to_string[#to_string + 1] = name
    end
  end

  return table.concat(to_string, concatenator)
end

--- Makes the player say the text in the chat, by default to all players.
-- Runs the PlayerSay hook first, which may change or suppress the text. The icon
-- and colors come from the GetChatPlayerIcon, GetChatPlayerColor and
-- GetChatMessageColor hooks, and the AdjustPlayerSay hook can alter the
-- finished message. Serverside only.
-- @param actor [Player the speaker]
-- @param text [String the message]
-- @param team_chat=nil [Boolean whether the message was sent to the team chat]
function Chatbox.player_say(actor, text, team_chat)
  if !IsValid(actor) then return end

  --- The PlayerSay hook of GMod, run by the chatbox itself: chat typed into the chatbox is
  -- sent through its own network message, so the engine never runs the hook for it. Called on
  -- the server before the text is turned into a chat message. The engine runs the same hook
  -- for the `say` console command, where the plugin's own `Chatbox:PlayerSay` handler takes
  -- the text over.
  -- @param actor [Player the speaker]
  -- @param text [String the text as it was typed]
  -- @param team_chat [Boolean whether the message is meant for the team chat, as sent by the
  --   chatbox of the speaker; nil when Chatbox.player_say is called without it]
  -- @return [String text to say instead; an empty string suppresses the message, which is how
  --   commands are kept out of the chat]
  local player_say_override = hook.Run('PlayerSay', actor, text, team_chat)

  if isstring(player_say_override) then
    if player_say_override == '' then return end

    text = player_say_override
  end

  text = text:strip()

  if text == '' then return end

  local message = {
    --- Provides the icon displayed before the name of a player in what they say. Called on
    -- the server by `Chatbox.player_say`. The Chatbox plugin's own handler supplies the
    -- default icon.
    -- @param actor [Player the speaker]
    -- @param text [String the message]
    -- @param team_chat [Boolean whether the message is meant for the team chat]
    -- @return [Map icon piece for Chatbox.add_text; no icon is shown when nothing is returned]
    hook.Run('GetChatPlayerIcon', actor, text, team_chat) or {},
    --- Provides the color of the name of a player in what they say. Called on the server by
    -- `Chatbox.player_say`. The Chatbox plugin's own handler supplies the team color.
    -- @param actor [Player the speaker]
    -- @param text [String the message]
    -- @param team_chat [Boolean whether the message is meant for the team chat]
    -- @return [Color color of the name; the color of the speaker's team when nothing is
    --   returned]
    hook.Run('GetChatPlayerColor', actor, text, team_chat) or team.GetColor(actor:Team()),
    actor,
    --- Provides the color of the text of what a player says. Called on the server by
    -- `Chatbox.player_say`. The Chatbox plugin's own handler supplies white.
    -- @param actor [Player the speaker]
    -- @param text [String the message]
    -- @param team_chat [Boolean whether the message is meant for the team chat]
    -- @return [Color color of the text; white when nothing is returned]
    hook.Run('GetChatMessageColor', actor, text, team_chat) or Color(255, 255, 255),
    ': ',
    text,
    { sender = actor }
  }

  if config_get('chatbox_avatars') then
    table.insert(message, 2, Chatbox.avatar(actor))
  end

  --- Lets plugins alter or replace the message a player is about to say. Called on the server
  -- by `Chatbox.player_say` once the default message has been put together, before it is
  -- passed to `Chatbox.add_text`.
  -- @param actor [Player the speaker]
  -- @param text [String the text being said, without surrounding whitespace]
  -- @param message [List arguments for Chatbox.add_text: the icon, the name color, the
  --   speaker, the text color, ': ', the text and the options table; modify it in place.
  --   While the 'chatbox_avatars' config is enabled the avatar of the speaker (see
  --   Chatbox.avatar) comes right after the icon, moving the rest one place further]
  hook.Run('AdjustPlayerSay', actor, text, message)

  Chatbox.add_text(nil, unpack(message))
end

--- Checks whether the player may submit a chat message now, that is whether the
-- 'chatbox_interval' config (in milliseconds) has passed since their last accepted submission.
-- A submission that is accepted starts the next interval. Serverside only.
-- @param actor [Player the player who submits a message]
-- @return [Boolean false if the player has to wait, true otherwise]
function Chatbox.check_interval(actor)
  local interval = (tonumber(config_get('chatbox_interval')) or 0) * 0.001

  if interval <= 0 then return true end

  local cur_time = CurTime()

  if cur_time < (actor.fl_next_chat_at or 0) then
    return false
  end

  actor.fl_next_chat_at = cur_time + interval

  return true
end

--- Cuts a text that a player has submitted down to the 'chatbox_max_message_length' config, counted
-- in characters like the limit of the chatbox text entry, and turns its line breaks into
-- spaces, so that only the messages the server puts together span several lines. A text that
-- is not valid UTF-8 is cut to that many bytes instead. Serverside only.
-- @param text [String the submitted text]
-- @return [String the text on one line, cut to the limit]
function Chatbox.limit_text(text)
  text = text:gsub('\n', ' ')

  local limit = config_get('chatbox_max_message_length', 512)

  if #text <= limit then return text end

  local length = utf8.len(text)

  if length and length <= limit then return text end

  local success, cut = pcall(string.utf8sub, text, 1, limit)

  return success and cut or text:sub(1, limit)
end

--- Checks the text that a command such as `/me` or `/message` says in the chat the way
-- `Chatbox.submit` checks what is typed. A command typed into the chatbox has passed that guard
-- already; one run from the console is held to the 'chatbox_interval' config here, and the
-- player is told that they are too fast once a second at most. Serverside only.
-- ```
-- function CMD:on_run(actor, text)
--   text = Chatbox.check_command_text(actor, text)
--
--   if !text then return end
--
--   Chatbox.player_say(actor, text)
-- end
-- ```
-- @param actor [Player the player who runs the command]
-- @param text [String the text given to the command]
-- @return [String the text cut to the 'chatbox_max_message_length' config, nil while the player
--   has to wait]
function Chatbox.check_command_text(actor, text)
  if !submitting and !Chatbox.check_interval(actor) then
    Chatbox.notify_too_fast(actor)

    return
  end

  return Chatbox.limit_text(text)
end

--- Checks whether a text that a player has submitted is being turned into a message at the
-- moment, that is whether `Chatbox.submit` is running. The PlayerSay hook that
-- `Chatbox.player_say` runs then comes from the chatbox itself and not from the engine.
-- Serverside only.
-- @return [Boolean]
function Chatbox.is_submitting()
  return submitting
end

--- Hands a text that a player has submitted to the callback of the chat prefix it starts with
-- (see `Chatbox.add_prefix`), without the prefix, then runs the PlayerUsedChatPrefix hook. Neither
-- is run if nothing is left of the text once the prefix is cut off. Serverside only.
-- @param actor [Player the speaker]
-- @param text [String the text as it was typed]
-- @param team_chat [Boolean whether the text is meant for the team chat]
-- @return [Boolean true if the text starts with a chat prefix, false otherwise]
function Chatbox.use_prefix(actor, text, team_chat)
  local prefix_id, prefix = Chatbox.find_prefix(text)

  if !prefix_id then return false end

  local message = text:sub(#prefix + 1)

  if message != '' then
    Chatbox.prefixes[prefix_id].callback(actor, message, team_chat)

    --- Called on the server after a chat message has been handled by the callback of a
    -- registered chat prefix.
    -- @param actor [Player The player who sent the message]
    -- @param prefix_id [String ID the prefix was registered with]
    -- @param message [String The message without the prefix]
    -- @param team_chat [Boolean Whether the message was sent to the team chat]
    hook.Run('PlayerUsedChatPrefix', actor, prefix_id, message, team_chat)
  end

  return true
end

--- Makes a player say a text they have submitted, from the chatbox or the `say` console
-- command: the text is dropped, and the player told so once a second at most, while the
-- 'chatbox_interval' config has not passed since their last submission (see
-- `Chatbox.check_interval`); otherwise it is cut to the 'chatbox_max_message_length' config (see
-- `Chatbox.limit_text`) and passed to `Chatbox.player_say`. Serverside only.
-- @param actor [Player the player who has submitted the text]
-- @param text [String the text as it was typed]
-- @param team_chat=nil [Boolean whether the text is meant for the team chat]
-- @return [Boolean true if the text has been passed to Chatbox.player_say without an error,
--   false otherwise]
function Chatbox.submit(actor, text, team_chat)
  if !IsValid(actor) or !isstring(text) then return false end

  if !Chatbox.check_interval(actor) then
    Chatbox.notify_too_fast(actor)

    return false
  end

  submitting = true

  local success, exception = pcall(Chatbox.player_say, actor, Chatbox.limit_text(text), team_chat)

  submitting = false

  if !success then
    ErrorNoHalt('[Flux - Chatbox] Failed to say the text of '..tostring(actor)..': '..tostring(exception)..'\n')
  end

  return success
end
