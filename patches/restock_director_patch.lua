local RestockDirector = require 'stonehearth_ace.services.server.inventory.restock_director'
local log = radiant.log.create_logger('restock_director_patch')

-- Add cache field to __init
local _orig_init = RestockDirector.__init
function RestockDirector:__init(inventory, allow_stored, storage_predicate)
    _orig_init(self, inventory, allow_stored, storage_predicate)
    self._filter_uri_cache = {}
    -- log:debug('RestockDirector patch init overriden')
end

-- Override _eval_item_for_restocking with URI cache
local _orig_eval = RestockDirector._eval_item_for_restocking
function RestockDirector:_eval_item_for_restocking(item, is_primary, temp_failed)
   if not item or not item:is_valid() then return end

   local item_id = item:get_id()

   if self._failed_items[item_id] or self._reconsidering_items[item_id] or self._covered_items[item_id] then return end
   if not stonehearth.ai:fast_call_filter_fn(self._is_restockable_predicate, item) then
      return
   end

   local uri = item:get_uri()
   local item_quality = self._item_quality_cache[item_id]
   local best_storage, best_storage_score, filter_fn

   for filter_key, storage_entry in pairs(self._storages_by_filter) do
      local row = self._filter_uri_cache[filter_key]

      if not row then
         row = {}
         self._filter_uri_cache[filter_key] = row
         -- log:debug('RestockDirector patch filter cache write triggered')
      end
      local matched = row[uri]
      if matched == nil then
         matched = stonehearth.ai:fast_call_filter_fn(storage_entry.filter_fn, item) and true or false
         row[uri] = matched
      end
      
      if matched then
         -- first check the storages that prioritize the quality of item this item is
         local storages
         if (item_quality and is_primary) or (not item_quality and not is_primary) then
            storages = storage_entry.high_quality_storages
         else
            storages = storage_entry.storages
         end

         for _, storage in pairs(storages) do
            local storage_component = storage:get('stonehearth:storage')
            if storage_component and storage_component:can_reserve_space() then
               -- ACE: also check to make sure the item isn't currently stored in an input bin of equal or greater priority
               if self:_is_storage_higher_priority_for_item(item, storage_component) then
                  if self:_are_reachable(item, storage) then
                     local storage_score = self:_rate_storage_for_item(storage, storage_component, item, item_quality)
                     if not best_storage or storage_score > best_storage_score then
                        best_storage = storage
                        best_storage_score = storage_score
                        filter_fn = storage_entry.filter_fn
                     end
                  end
               end
            end
         end
      end
   end
   if best_storage then
      return best_storage, filter_fn
   else
      temp_failed[item_id] = item
   end
end

-- Add cache pruning to _on_storage_removed
local _orig_on_storage_removed = RestockDirector._on_storage_removed
function RestockDirector:_on_storage_removed(storage_id)
    if self._storage_filters[storage_id] then
      self._storage_filters[storage_id] = nil
      for filter_key, entry in pairs(self._storages_by_filter) do
         if entry.storages[storage_id] or entry.high_quality_storages[storage_id] then
            entry.storages[storage_id] = nil
            entry.high_quality_storages[storage_id] = nil
            entry.fullness_listeners[storage_id]:destroy()
            entry.fullness_listeners[storage_id] = nil
            if not next(entry.storages) and not next(entry.high_quality_storages) then
               self._storages_by_filter[filter_key] = nil
               self._filter_uri_cache[filter_key] = nil -- NEW: prune cache when filter has no storages
               -- log:debug('RestockDirector patch filter cache pruned')
            end
         end
      end
   end
   -- Some old errands may be invalid now, but for simplicity, let them fail on their own for now.

   if not next(self._storages_by_filter) then
      self:_ensure_stopped()
   end
end