--- The balance of a container in one currency, a row of the `container_currencies` table: the
-- container (`container_id`), the currency (`currency_id`) and the amount as a whole number of the
-- smallest unit of the currency (`amount`). A balance is written with `Containers:save_balance`.
-- @module [Containers]

class 'ContainerCurrency' extends 'ActiveRecord::Base'

ContainerCurrency:belongs_to 'Container'
