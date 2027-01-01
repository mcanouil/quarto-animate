--- Extension Test - The share of the test documents that one run takes.
---
--- A document goes to a shard by a hash of its path, not by its position in
--- the list. Its shard then depends on nothing but its own path and the
--- number of shards, so an extra file in one job cannot move another document
--- and leave it in no shard, or in two.

local M = {}

--- Read `<index>/<count>`, such as `2/4`.
--- @param text string
--- @return table|nil shard {index, count}
--- @return string|nil error
function M.parse(text)
  local first, second = text:match('^(%d+)/(%d+)$')
  local index, count = tonumber(first), tonumber(second)
  if not index or index < 1 or index > count then
    return nil, string.format(
      '`--shard` needs `<index>/<count>`, such as `2/4`, with an index from 1 to the count, not `%s`', text)
  end
  return { index = index, count = count }, nil
end

--- Whether this run takes the cases that are not split between shards.
--- @param shard table|nil from `M.parse`
--- @return boolean
function M.is_first(shard)
  return not shard or shard.index == 1
end

--- The shard that runs a document.
--- @param relative string path of the document
--- @param count integer number of shards
--- @return integer index
function M.of(relative, count)
  return tonumber(pandoc.utils.sha1(relative):sub(1, 7), 16) % count + 1
end

--- Keep the documents of one shard, in their order.
--- @param documents table[] each with a `relative` path
--- @param shard table|nil from `M.parse`; nil keeps every document
--- @return table[]
function M.filter(documents, shard)
  if not shard then
    return documents
  end
  local kept = {}
  for _, document in ipairs(documents) do
    if M.of(document.relative, shard.count) == shard.index then
      kept[#kept + 1] = document
    end
  end
  return kept
end

return M
