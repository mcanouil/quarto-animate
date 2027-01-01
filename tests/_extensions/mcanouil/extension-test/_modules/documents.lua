--- Extension Test - The options of the test documents, checked against the schema.
---
--- A test document that sets an option the schema does not declare tests
--- nothing: the extension ignores the key, or warns, and the render still
--- passes. This module reads each test document with Pandoc and reports:
---
--- - a key under `extensions.<name>` that `options` does not declare, and a
---   key of an object option that its `properties` do not declare when the
---   option sets `additionalProperties: false`, as the vendored validator
---   reports them;
--- - an attribute of a div or a span with a class that the schema declares
---   under `classes` or `attributes`, when no attribute group of that class,
---   of the element, or `_any` declares it. An attribute with a `data-` or `aria-`
---   prefix, and the attributes that Pandoc and Quarto read on any element, are free.
---
--- `<name>` is the directory of the extension under `_extensions/`.
--- A document that sets `shouldError` for a format is left out, because it
--- may use a wrong key on purpose.

local util = require('util')
local schema = require('schema')

local M = {}

--- Directory names that never hold a test document.
--- @param name string
--- @param top boolean true at the top of the tests directory
--- @return boolean
local function is_ignored_dir(name, top)
  return name:match('^[_.]') ~= nil or name == 'node_modules' or (top and name == 'generated')
end

--- The `.qmd` documents under the tests directory, relative to it, sorted.
---
--- The documents of a project case are included, because each of them can
--- set options.
--- @param tests string
--- @param prefix string|nil
--- @param found string[]|nil
--- @return string[]
function M.collect(tests, prefix, found)
  found = found or {}
  local base = prefix and util.join(tests, prefix) or tests
  for _, name in ipairs(util.list_dir(base)) do
    local relative = prefix and (prefix .. '/' .. name) or name
    if util.is_dir(util.join(base, name)) then
      if not is_ignored_dir(name, prefix == nil) then
        M.collect(tests, relative, found)
      end
    elseif name:match('%.qmd$') and not name:match('^_') then
      found[#found + 1] = relative
    end
  end
  table.sort(found)
  return found
end

--- Whether a `_quarto.tests` block sets `shouldError` for a format.
--- @param meta table Pandoc metadata
--- @return boolean
function M.expects_error(meta)
  local quarto = meta._quarto
  local block = pandoc.utils.type(quarto) == 'table' and quarto.tests or nil
  if pandoc.utils.type(block) ~= 'table' then
    return false
  end
  for _, entry in pairs(block) do
    if pandoc.utils.type(entry) == 'table' and entry.shouldError ~= nil then
      return true
    end
  end
  return false
end

--- The attribute names a group declares, with their aliases, in both spellings.
--- @param names table<string, boolean> set to add to
--- @param group table|nil
local function add_names(names, group)
  for name, descriptor in pairs(type(group) == 'table' and group or {}) do
    local spellings = { tostring(name) }
    for _, alias in ipairs(type(descriptor) == 'table' and descriptor.aliases or {}) do
      spellings[#spellings + 1] = tostring(alias)
    end
    for _, spelling in ipairs(spellings) do
      names[spelling] = true
      names[(spelling:gsub('_', '-'))] = true
      names[(spelling:gsub('-', '_'))] = true
    end
  end
end

--- Attributes that Pandoc and Quarto put on any div or span.
local FREE_ATTRIBUTES = {}
for _, name in ipairs({
  'style', 'lang', 'dir', 'width', 'height', 'title', 'label', 'caption', 'column', 'layout',
  'layout-ncol', 'layout-nrow', 'fig-cap', 'fig-alt', 'fig-align', 'tbl-cap',
}) do
  FREE_ATTRIBUTES[name] = true
end

--- Attribute groups that name an element or every element, not a class.
local ELEMENT_GROUPS = { _any = true, div = true, span = true, code = true, codeblock = true, header = true }

--- The classes the schema declares, each with the attribute names it accepts
--- on a div and on a span.
--- @param loaded table the loaded schema
--- @return table<string, table<string, table<string, boolean>>> classes by name, then element
local function declared_classes(loaded)
  local attributes = loaded.attributes or {}
  local classes = {}
  local function declare(class)
    if classes[class] then
      return
    end
    classes[class] = {}
    for _, element in ipairs({ 'div', 'span' }) do
      local names = {}
      add_names(names, attributes[class])
      add_names(names, attributes._any)
      add_names(names, attributes[element])
      classes[class][element] = names
    end
  end
  for _, class in ipairs(schema.key_order(loaded.classes or {})) do
    declare(tostring(class))
  end
  for _, group in ipairs(schema.key_order(attributes)) do
    if not ELEMENT_GROUPS[tostring(group):lower()] then
      declare(tostring(group))
    end
  end
  return classes
end

local classes_by_schema = setmetatable({}, { __mode = 'k' })

--- `declared_classes`, built once for each loaded schema.
--- @param loaded table the loaded schema
--- @return table<string, table<string, table<string, boolean>>>
local function classes_of(loaded)
  local classes = classes_by_schema[loaded]
  if not classes then
    classes = declared_classes(loaded)
    classes_by_schema[loaded] = classes
  end
  return classes
end

--- The undeclared keys and attributes of one document.
--- @param text string the document
--- @param name string the extension name
--- @param loaded table the loaded schema
--- @return string[]|nil found key paths, sorted; nil when the document expects an error
--- @return string|nil error when Pandoc cannot read the document
function M.check_text(text, name, loaded)
  local ok, doc = pcall(pandoc.read, text, 'markdown')
  if not ok then
    return nil, tostring(doc)
  end
  if M.expects_error(doc.meta) then
    return nil, nil
  end

  local found = {}
  local extensions = doc.meta.extensions
  local scoped = pandoc.utils.type(extensions) == 'table' and extensions[name] or nil
  local values = pandoc.utils.type(scoped) == 'table' and schema.extract_meta_options(doc.meta, name) or {}
  if next(values) ~= nil then
    local _, _, _, _, findings = schema.validate(values, loaded.options or {}, { unknown = 'error' })
    for _, finding in ipairs(findings or {}) do
      if finding.keyword == 'additionalProperties' then
        found[#found + 1] = 'extensions.' .. name .. '.' .. tostring(finding.path)
      end
    end
  end

  local classes = classes_of(loaded)
  local function check_element(element, kind)
    local declared = {}
    for _, class in ipairs(element.classes) do
      if classes[class] then
        declared[#declared + 1] = class
      end
    end
    if #declared == 0 then
      return
    end
    for attribute in pairs(element.attributes) do
      local accepted = FREE_ATTRIBUTES[attribute] or attribute:match('^data%-') or attribute:match('^aria%-')
      for _, class in ipairs(declared) do
        accepted = accepted or classes[class][kind][attribute]
      end
      if not accepted then
        found[#found + 1] = '.' .. declared[1] .. ' ' .. attribute
      end
    end
  end
  doc:walk({
    Div = function(div) check_element(div, 'div') end,
    Span = function(span) check_element(span, 'span') end,
  })

  table.sort(found)
  local unique = {}
  for _, item in ipairs(found) do
    if unique[#unique] ~= item then
      unique[#unique + 1] = item
    end
  end
  return unique, nil
end

--- Check the test documents of one extension.
--- @param ext table {name, schema}
--- @param tests string the tests directory
--- @param emit function(case)
function M.check(ext, tests, emit)
  local id = 'conformance/document-options/' .. ext.name
  local function case(case_id, status, reason, message)
    local entry = { id = case_id, layer = 'conformance', status = status }
    if status ~= 'pass' then
      entry.failure = { stage = 'conformance', reason = reason, message = message }
    end
    return entry
  end

  if type(ext.schema) ~= 'table' then
    emit(case(id, 'skip', 'no-usable-schema', 'no v2 `_schema.yml` to check the test documents against'))
    return
  end
  local relatives = type(tests) == 'string' and util.is_dir(tests) and M.collect(tests) or {}
  if #relatives == 0 then
    emit(case(id, 'skip', 'no-documents', string.format('no test document under `%s`', tostring(tests))))
    return
  end

  local failed = false
  for _, relative in ipairs(relatives) do
    local text = util.read_file(util.join(tests, relative)) or ''
    local found, err = M.check_text(text, ext.name, ext.schema)
    local document_id = id .. '/' .. relative:gsub('%.qmd$', '')
    if err then
      failed = true
      emit(case(document_id, 'fail', 'document-unreadable', 'Pandoc cannot read the document: ' .. err))
    elseif found and #found > 0 then
      failed = true
      local entry = case(document_id, 'fail', 'undeclared-option',
        'the schema does not declare `' .. table.concat(found, '`, `') .. '`')
      entry.target = { kind = 'tests', document = relative }
      emit(entry)
    end
  end
  if not failed then
    emit(case(id, 'pass'))
  end
end

return M
