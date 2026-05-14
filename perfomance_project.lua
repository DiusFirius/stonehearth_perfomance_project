local log = radiant.log.create_logger('performance_project')
require 'patches.restock_director_patch'

log:info('RestockDirector patch applied')

--function perfomance_project:_on_init()
-- radiant.log.write_('perfomance_project', 0, 'perfomance_project initialized')
--end