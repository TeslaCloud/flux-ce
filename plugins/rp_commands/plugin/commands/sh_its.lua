--- The `its` command: places a static text that describes a detail of the surroundings and
-- stays there for everyone who comes near.

CMD.name = 'Its'
CMD.description = 'command.its.description'
CMD.syntax = 'command.its.syntax'
CMD.category = 'permission.categories.roleplay'
CMD.aliases = { 'itstatic', 'describe' }
CMD.arguments = 1
CMD.arg_types = { 'text' }
CMD.no_console = true

--- Places a static text at the player's position unless another one is within 50 units, with
-- a 5 second cooldown. A player may have as many static texts as the
-- 'rp_commands_max_static_texts' config allows.
-- @param actor [Player player running the command]
-- @param text [String the static text, as it was typed]
function CMD:on_run(actor, text)
  if !Flux.check_data_loaded(actor) then return end

  local cur_time = CurTime()

  if actor.next_its and actor.next_its >= cur_time then
    actor:notify('error.wait')

    return
  end

  local limit = Config.get('rp_commands_max_static_texts', 10)

  if RPCommands:count_static_texts(actor:SteamID()) >= limit then
    actor:notify('error.its_limit', { limit = limit })

    return
  end

  text = Chatbox.check_command_text(actor, text:chomp(' '))

  if !text then return end

  local pos = actor:GetPos()

  text = text:spelling()

  if RPCommands:is_static_text_near(pos, 50) then
    actor:notify('error.its_too_close')

    return
  end

  local data = {
    pos = pos + Vector(0, 0, 30),
    text = text,
    author_name = actor:Name(true),
    author_steam_id = actor:SteamID()
  }

  if !RPCommands.add_static_text(data) then return end

  actor.next_its = cur_time + 5
  actor:notify('notification.static_text.added')

  Log:print(
    actor:Name(true)..' ('..actor:SteamID()..') added static text: '..text..'; pos: '..tostring(pos),
    'player_action'
  )
end
