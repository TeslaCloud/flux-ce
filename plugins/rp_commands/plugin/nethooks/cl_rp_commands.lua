--- Client-side receivers of the RolePlay Commands plugin: the static texts that the server
-- sends, adds and removes, which `RPCommands.texts` holds by their id.

Cable.receive('fl_static_text_add', function(data)
  RPCommands.texts[data.id] = data
end)

Cable.receive('fl_static_text_set', function(data)
  RPCommands.texts = data
end)

Cable.receive('fl_static_text_remove', function(id)
  RPCommands.texts[id] = nil
end)
