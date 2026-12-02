--- A config changed in game, a row of the `config_entries` table: the key of the config
-- (`config_key`), the value it was changed to (`value`, nil when only a pending value is
-- stored) and, for a config that needs a restart, whether a value is pending (`pending`) and
-- that value (`pending_value`). `Config.load` reads every row and `Config.change` and
-- `Config.reset` write the row of the config they change.

class 'ConfigEntry' extends 'ActiveRecord::Base'
