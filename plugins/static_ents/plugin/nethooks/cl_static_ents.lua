--- Client-side receiver of the Static Entities plugin: the removed static entities of the map
-- that the overlay shows, empty when it is turned off.

Cable.receive('fl_static_removed', function(list)
  StaticEnts:set_removed(istable(list) and list or {})
end)
