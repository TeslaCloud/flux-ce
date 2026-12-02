--- Server-side receiver of the Static Entities plugin: the removed static entity that a player
-- aims at in the overlay, as their client says, see `StaticEnts:set_aimed_removed`.

Cable.receive('fl_static_removed_aim', function(actor, id)
  if !IsValid(actor) or !isnumber(id) then return end

  StaticEnts:set_aimed_removed(actor, id)
end)
