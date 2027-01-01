--- Extension Test - The options of the schema that no test document uses.
---
--- An option that no test sets can break without a failed case. This module
--- gives each item that `_schema.yml` declares an id, reads each test document
--- that asserts something, and reports the items that none of them sets to a
--- value other than the default.
---
--- It reads the files only. It never calls `quarto inspect`, so the
--- conformance layer stays fast and needs no staged extension.

local util = require('util')
local schema = require('schema')
local stage = require('stage')
local documents = require('documents')
local frontmatter = require('frontmatter')
local render = require('render')
local types_of = require('values').types_of

local M = {}

--- The attributes of a table stay in its caption, as in the Markdown of Quarto,
--- and their quotes stay straight, so that they can be read there. Pandoc 3.8
--- reads the attributes itself, and an older version refuses the name of that
--- extension.
local MARKDOWN = 'markdown-smart'
  .. (pandoc.format.extensions('markdown').table_attributes ~= nil and '-table_attributes' or '')

--- Read Markdown with Pandoc, without its warnings.
---
--- The document check reads the same files first, and shows the warnings once.
--- @param text string
--- @return boolean ok
--- @return any document or error
local function read_markdown(text)
  local ok, result
  pandoc.log.silence(function()
    ok, result = pcall(pandoc.read, text, MARKDOWN)
  end)
  return ok, result
end

--- The keys of a descriptor map, sorted, or nothing when it is not a map.
local function names_of(map)
  return type(map) == 'table' and util.sorted_keys(map) or {}
end

--- The aliases of a descriptor.
--- @param descriptor any
--- @return string[]
local function aliases_of(descriptor)
  local aliases = type(descriptor) == 'table' and descriptor.aliases or nil
  return type(aliases) == 'table' and aliases or {}
end

--- The positional arguments of a shortcode, each with its name.
--- @param entry table the shortcode in the schema
--- @return table[] arguments {name, type, default}
local function arguments_of(entry)
  local out = {}
  for index, argument in ipairs(type(entry.arguments) == 'table' and entry.arguments or {}) do
    out[index] = { name = tostring(argument.name or index), type = argument.type, default = argument.default }
  end
  return out
end

--- Add the ids of a descriptor map, at any depth.
--- @param out string[] list to add to
--- @param descriptors any
--- @param prefix string the start of each id
local function declare(out, descriptors, prefix)
  for _, name in ipairs(names_of(descriptors)) do
    local descriptor = type(descriptors[name]) == 'table' and descriptors[name] or {}
    local id = prefix .. name
    out[#out + 1] = id
    for _, alias in ipairs(aliases_of(descriptor)) do
      out[#out + 1] = id .. '@' .. tostring(alias)
    end
    while type(descriptor) == 'table' do
      declare(out, descriptor.properties, id .. '.')
      descriptor, id = descriptor.items, id .. '[]'
    end
  end
end

--- The id of every item that a schema declares.
---
--- A positional argument has no alias, because a call never names it.
--- @param loaded table the loaded schema
--- @return string[] ids sorted
function M.items(loaded)
  local out = {}
  declare(out, loaded.options, 'options.')
  for _, group in ipairs(names_of(loaded.attributes)) do
    declare(out, loaded.attributes[group], 'attributes.' .. group .. '.')
  end
  for _, class in ipairs(names_of(loaded.classes)) do
    out[#out + 1] = 'classes.' .. class
  end
  for _, name in ipairs(names_of(loaded.shortcodes)) do
    local entry = type(loaded.shortcodes[name]) == 'table' and loaded.shortcodes[name] or {}
    for _, argument in ipairs(arguments_of(entry)) do
      out[#out + 1] = 'shortcodes.' .. name .. '.arguments.' .. argument.name
    end
    declare(out, entry.attributes, 'shortcodes.' .. name .. '.attributes.')
  end
  for _, language in ipairs(names_of(loaded.cells)) do
    local entry = loaded.cells[language]
    declare(out, type(entry) == 'table' and entry.options, 'cells.' .. language .. '.')
  end
  for _, format in ipairs(names_of(loaded.formats)) do
    declare(out, loaded.formats[format], 'formats.' .. format .. '.')
  end
  table.sort(out)
  return out
end

--- Whether an item declares a numeric type.
local function is_numeric(descriptor)
  local types = types_of(descriptor)
  return util.contains(types, 'number') or util.contains(types, 'integer')
end

--- A value as text, so that two spellings of one value compare equal.
---
--- An attribute and a shortcode argument are always strings, and a schema can
--- quote the default of a number. A numeric string is read as a number only
--- when the item declares a numeric type, so the version `1.10` stays
--- different from `1.1`.
--- @param value any
--- @param descriptor table the item
--- @return string
local function as_text(value, descriptor)
  if type(value) == 'table' then
    local parts = {}
    for _, key in ipairs(util.sorted_keys(value)) do
      parts[#parts + 1] = string.format('%q:%s', tostring(key), as_text(value[key], {}))
    end
    return '{' .. table.concat(parts, ',') .. '}'
  end
  local number = type(value) == 'number' and value
    or (type(value) == 'string' and is_numeric(descriptor) and tonumber(value))
  if number then
    return string.format('%q', tostring(math.tointeger(number) or number))
  end
  return string.format('%q', tostring(value))
end

--- The descriptor that a key of a document names, and its id.
---
--- The validator accepts a hyphen for an underscore and the reverse, so the
--- exact spellings are tried first, then the other ones.
--- @param key string
--- @param descriptors table
--- @return string|nil id the declared name, with `@<alias>` for an alias
--- @return string|nil name the declared name
local function resolve(key, descriptors)
  local function exact(name) return name end
  local function hyphenated(name) return (name:gsub('_', '-')) end
  local names = util.sorted_keys(descriptors)
  for _, spelling in ipairs({ exact, hyphenated }) do
    for _, name in ipairs(names) do
      if spelling(name) == spelling(key) then
        return name, name
      end
    end
    for _, name in ipairs(names) do
      for _, alias in ipairs(aliases_of(descriptors[name])) do
        if spelling(tostring(alias)) == spelling(key) then
          return name .. '@' .. tostring(alias), name
        end
      end
    end
  end
  return nil, nil
end

--- Record that an item is used.
--- @param found table<string, true|table<string, true>>
--- @param id string
--- @param where true|string `true` for the whole document, or a format
local function add(found, id, where)
  if where == true then
    found[id] = true
  elseif found[id] ~= true then
    found[id] = found[id] or {}
    found[id][where] = true
  end
end

local mark

--- Record what a value sets inside an item.
--- @param value any
--- @param descriptor table
--- @param path string the id of the item, without an alias
--- @param where true|string
--- @param found table
--- @return boolean whether the value holds anything other than defaults
local function mark_inside(value, descriptor, path, where, found)
  if type(value) ~= 'table' then
    return true
  end
  if #value > 0 then
    local items = type(descriptor.items) == 'table' and descriptor.items or {}
    for _, item in ipairs(value) do
      mark_inside(item, items, path .. '[]', where, found)
    end
    return true
  end
  local properties = type(descriptor.properties) == 'table' and descriptor.properties or {}
  return mark(value, properties, path .. '.', where, found)
end

--- Record the items that a map of values sets.
--- @param values table
--- @param descriptors any
--- @param prefix string the start of each id
--- @param where true|string
--- @param found table
--- @return boolean whether a key is undeclared, or is set to another value than its default
mark = function(values, descriptors, prefix, where, found)
  descriptors = type(descriptors) == 'table' and descriptors or {}
  local any = false
  for _, key in ipairs(util.sorted_keys(values)) do
    local value = values[key]
    local id, name = resolve(tostring(key), descriptors)
    if not id then
      any = true
    else
      local descriptor = type(descriptors[name]) == 'table' and descriptors[name] or {}
      local default = descriptor.default
      if default == nil or as_text(value, descriptor) ~= as_text(default, descriptor) then
        if mark_inside(value, descriptor, prefix .. name, where, found) or default ~= nil then
          add(found, prefix .. id, where)
          any = true
        end
      end
    end
  end
  return any
end

--- Split a document into the text for Pandoc, its prose, and its code cells.
---
--- Pandoc does not know the `{python}` fence of a code cell: it reads the cell
--- as inline code, and the lines after a blank line as Markdown. Each such
--- fence loses its header here, and the cell is returned on its own.
--- @param body string the document without its front matter
--- @return string markdown the text that Pandoc can read
--- @return string prose the text with an empty line for each line of a code block
--- @return table[] cells {language, lines}
local function split_code(body)
  local markdown, prose, cells = {}, {}, {}
  local fence
  for _, line in ipairs(util.lines(body)) do
    line = line:gsub('\r$', '')
    local bare = line:gsub('^[%s>]+', '')
    if fence then
      local ticks = bare:match('^(' .. fence.character .. '+)%s*$')
      if ticks and #ticks >= fence.length then
        fence = nil
      elseif fence.cell then
        fence.cell.lines[#fence.cell.lines + 1] = bare
      end
      prose[#prose + 1] = ''
    else
      local item = bare:gsub('^[%-%*%+]%s+', ''):gsub('^%d+[%.%)]%s+', '')
      local ticks, info = item:match('^(```+)%s*([^`]*)$')
      if not ticks then
        ticks, info = item:match('^(~~~+)%s*(.*)$')
      end
      if ticks then
        fence = { character = ticks:sub(1, 1), length = #ticks }
        local language = info:match('^{+([%w_][%w_%-]*)')
        if language then
          line = line:sub(1, #line - #item) .. ticks
          if not info:match('^{{') then
            fence.cell = { language = language, lines = {} }
            cells[#cells + 1] = fence.cell
          end
        end
      end
      prose[#prose + 1] = ticks and '' or line
    end
    markdown[#markdown + 1] = line
  end
  return table.concat(markdown, '\n') .. '\n', table.concat(prose, '\n') .. '\n', cells
end

--- Remove each inline code span, and keep a run of backticks that no other closes.
--- @param text string
--- @return string
local function without_inline_code(text)
  local out, position = {}, 1
  while true do
    local first, last = text:find('`+', position)
    if not first then
      break
    end
    local limit = text:find('\n%s*\n', last + 1) or #text + 1
    local from, close_first, close_last = last + 1, nil, nil
    if text:sub(first - 1, first - 1) ~= '\\' then
      repeat
        close_first, close_last = text:find('`+', from)
        from = (close_last or limit) + 1
      until not close_first or close_first >= limit or close_last - close_first == last - first
    end
    if close_first and close_first < limit then
      out[#out + 1] = text:sub(position, first - 1) .. ' '
      position = close_last + 1
    else
      out[#out + 1] = text:sub(position, last)
      position = last + 1
    end
  end
  return table.concat(out) .. text:sub(position)
end

local read_call

--- Read one word of a shortcode call.
--- @param text string
--- @param position integer
--- @param calls table[] list that a nested call is added to
--- @return string|nil value nil when the word does not end
--- @return integer|nil position the position after the word
local function read_word(text, position, calls)
  local quote = text:sub(position, position)
  if quote == '"' or quote == "'" then
    local out = {}
    position = position + 1
    while position <= #text do
      local character = text:sub(position, position)
      if character == quote then
        return table.concat(out), position + 1
      end
      if character == '\\' then
        position = position + 1
        character = text:sub(position, position)
      end
      out[#out + 1] = character
      position = position + 1
    end
    return nil, nil
  end
  if text:sub(position, position + 2) == '{{<' then
    local after = read_call(text, position + 3, calls)
    return after and text:sub(position, after - 1), after
  end
  local word = text:match('^%S*', position)
  local stop = word:find('>}}', 1, true)
  word = stop and word:sub(1, stop - 1) or word
  return word, position + #word
end

--- Read a shortcode call, from the position after its `{{<`.
--- @param text string
--- @param position integer
--- @param calls table[] list that the call is added to
--- @return integer|nil position the position after its `>}}`, nil when it does not end
read_call = function(text, position, calls)
  local call = { args = {}, attributes = {} }
  while true do
    position = text:find('%S', position)
    if not position then
      return nil
    end
    if text:sub(position, position + 2) == '>}}' then
      if call.name then
        calls[#calls + 1] = call
      end
      return position + 3
    end
    local key, after_key = text:match('^([%a_][%w_.:%-]*)=()', position)
    local value, after = read_word(text, after_key or position, calls)
    if not value then
      return nil
    end
    position = after
    if key then
      call.attributes[key] = value
    elseif not call.name then
      call.name = value
    else
      call.args[#call.args + 1] = value
    end
  end
end

--- The shortcode calls of a text, without the ones that are examples: in a
--- code block, in inline code, in an HTML comment, or in the escaped form
--- `{{{< name >}}}`.
---
--- Pandoc does not parse a shortcode, so the calls are read from the source.
--- @param text string a document without its front matter
--- @return table[] calls {name, args, attributes}
function M.shortcode_calls(text)
  local _, prose = split_code(text)
  prose = without_inline_code(prose):gsub('<!%-%-.-%-%->', ' '):gsub('{{{+<.->}}}+', ' ')
  local calls, position = {}, 1
  while true do
    local _, last = prose:find('{{<', position, true)
    if not last then
      return calls
    end
    position = read_call(prose, last + 1, calls) or last + 1
  end
end

--- Record the items that the shortcode calls of a document set.
local function mark_calls(body, loaded, found)
  for _, call in ipairs(M.shortcode_calls(body)) do
    local entry = loaded.shortcodes and loaded.shortcodes[call.name]
    if type(entry) == 'table' then
      local prefix = 'shortcodes.' .. call.name
      for index, argument in ipairs(arguments_of(entry)) do
        mark({ [argument.name] = call.args[index] }, { [argument.name] = argument }, prefix .. '.arguments.', true, found)
      end
      mark(call.attributes, entry.attributes, prefix .. '.attributes.', true, found)
    end
  end
end

--- Record the classes and the attributes of each element.
---
--- The groups of an element, and their order, are those of `validate_element`
--- of the validator: its classes, the prefix of its identifier, its type, then
--- `_any`. The first group that declares an attribute owns it.
---
--- Quarto gives the attributes of a table caption to a filter only when the
--- caption has a `#tbl-` identifier. Without one, only its classes count.
local function mark_elements(blocks, loaded, found)
  local groups = {}
  for _, group in ipairs(names_of(loaded.attributes)) do
    groups[group:lower()] = group
  end
  local function visit(element)
    if not element.attr then
      return
    end
    local attr, tag = element.attr, element.tag
    if tag == 'Table' then
      local text = pandoc.utils.stringify(element.caption.long):match('{[^{}]*}%s*$')
      local _, doc = read_markdown('[]' .. (text or '{}'))
      local span = doc.blocks[1].content[1]
      attr = span.attr or attr
      if not attr.identifier:match('^tbl%-') then
        attr = pandoc.Attr('', attr.classes)
      end
    end
    local owners = {}
    for _, class in ipairs(attr.classes) do
      if loaded.classes and loaded.classes[class] ~= nil then
        add(found, 'classes.' .. class, true)
      end
      owners[#owners + 1] = class
    end
    owners[#owners + 1] = attr.identifier:match('^([^-]+)%-')
    owners[#owners + 1] = tag
    owners[#owners + 1] = '_any'
    for key, value in pairs(attr.attributes) do
      for _, owner in ipairs(owners) do
        local group = groups[owner:lower()]
        if group and resolve(key, loaded.attributes[group]) then
          mark({ [key] = value }, loaded.attributes[group], 'attributes.' .. group .. '.', true, found)
          break
        end
      end
    end
  end
  blocks:walk({ Block = visit, Inline = visit })
end

--- Record the comment-pipe options of the code cells.
---
--- The comment characters depend on the language, such as `#|` for Python and
--- `//|` for Typst, so each of them is accepted.
--- @return string|nil error when the options of a cell are not valid YAML
local function mark_cells(cells, loaded, found)
  local declared = {}
  for _, language in ipairs(names_of(loaded.cells)) do
    declared[language:lower()] = language
  end
  for _, cell in ipairs(cells) do
    local language = declared[cell.language:lower()]
    local entry = language and loaded.cells[language]
    if type(entry) == 'table' then
      local lines = {}
      for _, line in ipairs(cell.lines) do
        local option = line:match('^[#/%%;%-]+|%s?(.*)$')
        if not option then
          break
        end
        lines[#lines + 1] = option
      end
      local values, err = schema._parse_yaml_text(table.concat(lines, '\n'))
      if not values then
        return string.format('the options of a `%s` cell: %s', cell.language, tostring(err))
      end
      mark(values, entry.options, 'cells.' .. language .. '.', true, found)
    end
  end
  return nil
end

--- The formats that a document names, in `format` or in `_quarto.tests`.
---
--- They come from Pandoc, because the YAML reader of the runner drops a key
--- with no value, such as `typst:`.
--- @param meta table Pandoc metadata
--- @param names table<string, true> set to add to
local function add_formats(meta, names)
  local function keys(value)
    if pandoc.utils.type(value) == 'table' then
      for name in pairs(value) do
        names[name] = name ~= 'run' or nil
      end
    end
  end
  if pandoc.utils.type(meta.format) == 'Inlines' then
    names[pandoc.utils.stringify(meta.format)] = true
  end
  keys(meta.format)
  if pandoc.utils.type(meta._quarto) == 'table' then
    keys(meta._quarto.tests)
  end
end

--- The items that a source sets to a value other than the default.
--- @param source table from `frontmatter.parse`
--- @param name string the extension name
--- @param loaded table the loaded schema
--- @param formats table<string, true>|nil formats that the project of the document names
--- @return table<string, true|table<string, true>>|nil found by id: `true`, or the formats under which it is set
--- @return string|nil error when the document cannot be read
local function uses_of(source, name, loaded, formats)
  if source.err then
    return nil, source.err
  end
  local meta = source.meta or {}
  local markdown, _, cells = split_code(source.body)
  local ok, doc = read_markdown(source.header .. markdown)
  if not ok then
    return nil, tostring(doc)
  end

  local found = {}
  local function mark_options(block, where)
    local values
    if loaded.optionsKey then
      values = block[loaded.optionsKey]
    else
      values = type(block.extensions) == 'table' and block.extensions[name] or nil
    end
    if type(values) == 'table' then
      mark(values, loaded.options, 'options.', where, found)
    end
  end
  mark_options(meta, true)
  local blocks = type(meta.format) == 'table' and meta.format or {}
  for _, format in ipairs(util.sorted_keys(blocks)) do
    if type(blocks[format]) == 'table' then
      mark_options(blocks[format], format)
    end
  end

  local named = {}
  for format in pairs(formats or {}) do
    named[format] = true
  end
  add_formats(doc.meta, named)
  for _, format in ipairs(names_of(loaded.formats)) do
    local prefix = 'formats.' .. format .. '.'
    if type(blocks[format]) == 'table' then
      mark(blocks[format], loaded.formats[format], prefix, format, found)
    end
    if named[format] then
      mark(meta, loaded.formats[format], prefix, format, found)
    end
  end

  mark_elements(doc.blocks, loaded, found)
  mark_calls(source.body, loaded, found)
  local err = mark_cells(cells, loaded, found)
  if err then
    return nil, err
  end
  return found, nil
end

--- The items that a document sets to a value other than the default.
--- @param text string the document
--- @param name string the extension name
--- @param loaded table the loaded schema
--- @return table<string, true|table<string, true>>|nil found as `uses_of` returns it
--- @return string|nil error
function M.uses(text, name, loaded)
  return uses_of(frontmatter.parse(text), name, loaded)
end

--- The formats with a pattern that must match the output.
--- @param spec table from `frontmatter.spec`
--- @return table<string, true>
local function asserting_formats(spec)
  local formats = {}
  for _, entry in ipairs(spec.formats) do
    for _, assertion in ipairs(entry.assertions) do
      local must = type(assertion.value) == 'table' and assertion.value[1] or nil
      if assertion.class == 'executed' and assertion.key:match('^ensure%w*RegexMatches$')
        and type(must) == 'table' and type(must[1]) == 'string' then
        formats[entry.name] = true
      end
    end
  end
  return formats
end

--- Whether a document sets the check hook itself.
--- @param own_run any the `run.extension-test` block of its own front matter
--- @return boolean
local function sets_check(own_run)
  return type(own_run) == 'table' and type(own_run.check) == 'string' and own_run.check:match('%S') ~= nil
end

--- What the documents that carry the `_quarto.tests` block assert.
--- @param leads table[] files {relative, source}
--- @return table|nil result {formats = asserting formats, all = whether a check runs, named = formats}
--- @return string|nil note why a document cannot be read
local function judge(leads)
  local result = { formats = {}, all = false, named = {} }
  for _, lead in ipairs(leads) do
    local source = lead.source
    local ok, doc = read_markdown(source.header)
    if source.err or not ok then
      return nil, string.format('`%s` cannot be read (%s)', lead.relative, source.err or tostring(doc))
    end
    local quarto = source.meta and source.meta._quarto
    local spec, problem = frontmatter.spec(type(quarto) == 'table' and quarto.tests or nil)
    if problem or documents.expects_error(doc.meta) or frontmatter.skip_reason(spec.run) then
      return nil, nil
    end
    add_formats(doc.meta, result.named)
    for format in pairs(asserting_formats(spec)) do
      result.formats[format] = true
    end
    result.all = result.all or sets_check(spec.run['extension-test'])
  end
  if not result.all and next(result.formats) == nil then
    return nil, nil
  end
  return result, nil
end

--- The files of each render that asserts something.
---
--- The render layer decides what a test document and a project case are. The
--- assertions of a project case are those of `index.qmd` merged with the
--- project file, as the render layer reads them.
--- @param tests string|nil
--- @return table[] renders {result, files}, with `files` a list of {relative, source}
--- @return string[] notes what cannot be read
local function asserting_renders(tests)
  local renders, notes = {}, {}
  local function file(relative)
    return { relative = relative, source = frontmatter.load(util.join(tests, relative)) or frontmatter.parse('') }
  end
  for _, entry in ipairs(type(tests) == 'string' and render.collect(tests) or {}) do
    local files, leads = {}, {}
    if entry.project then
      for _, name in ipairs(stage.PROJECT_FILES) do
        if #files == 0 and util.exists(util.join(tests, entry.relative, name)) then
          files[1] = file(entry.relative .. '/' .. name)
        end
      end
      for _, inner in ipairs(render.collect(util.join(tests, entry.relative))) do
        if not inner.project then
          files[#files + 1] = file(entry.relative .. '/' .. inner.relative)
          if inner.relative == 'index.qmd' then
            leads = { files[1], files[#files] }
          end
        end
      end
    else
      files[1] = file(entry.relative)
      leads = files
    end
    if #leads == 0 then
      notes[#notes + 1] = string.format('the project `%s` has no `index.qmd`, so it covers nothing', entry.relative)
    else
      local result, note = judge(leads)
      notes[#notes + 1] = note
      if result then
        renders[#renders + 1] = { result = result, files = files }
      end
    end
  end
  return renders, notes
end

--- Whether a use counts for a render.
--- @param where true|table<string, true> from `uses_of`
--- @param result table from `judge`
--- @return boolean
local function counts(where, result)
  if where == true or result.all then
    return true
  end
  for format in pairs(where) do
    if result.formats[format] then
      return true
    end
  end
  return false
end

--- Read `coverage` from the project file of the tests directory.
--- @param tests string|nil
--- @param descriptors table the options of `test-schema.yml`
--- @return table settings {exempt, problem, note}
function M.settings(tests, descriptors)
  for _, name in ipairs(type(tests) == 'string' and stage.PROJECT_FILES or {}) do
    local source = frontmatter.load(util.join(tests, name))
    if source then
      if source.err then
        return { exempt = {}, note = string.format('`%s` cannot be read (%s), so no exemption applies', name, source.err) }
      end
      local declared = frontmatter.own_options(source.meta).coverage
      local settings, problem = frontmatter.options({ ['extension-test'] = { coverage = declared } }, descriptors, name)
      local coverage = type(settings.coverage) == 'table' and settings.coverage or {}
      for _, key in ipairs(util.sorted_keys(coverage)) do
        if key ~= 'exempt' then
          problem = problem
            or string.format('`coverage.%s` is not a key of `coverage`, which has `exempt` only', key)
        end
      end
      return { exempt = coverage.exempt or {}, problem = problem }
    end
  end
  return { exempt = {} }
end

--- Check that a test document uses each item of one extension.
--- @param ext table {name, schema}
--- @param ids string[] from `M.items`
--- @param renders table[] from `asserting_renders`
--- @param notes string[] what no extension can count
--- @param exempt table<string, string>
--- @param emit function(case)
local function check_extension(ext, ids, renders, notes, exempt, emit)
  local case_id = 'conformance/coverage/' .. ext.name
  local covered, unread = {}, {}
  for _, id in ipairs(ids) do
    covered[id] = {}
  end
  for _, group in ipairs(renders) do
    for _, file in ipairs(group.files) do
      local found, err = uses_of(file.source, ext.name, ext.schema, group.result.named)
      if err then
        unread[#unread + 1] = string.format('`%s` cannot be read (%s)', file.relative, err)
      end
      for id, where in pairs(found or {}) do
        if covered[id] and counts(where, group.result) then
          covered[id][#covered[id] + 1] = file.relative
        end
      end
    end
  end

  local messages, missing, defects = {}, {}, {}
  for _, id in ipairs(ids) do
    local reason = exempt[id]
    if #covered[id] == 0 then
      if reason == nil then
        missing[#missing + 1] = id
      elseif tostring(reason):match('^defect:') then
        defects[#defects + 1] = string.format('`%s` is not tested, %s', id, reason)
      end
    elseif reason ~= nil then
      messages[#messages + 1] = string.format('`%s` is exempt, and `%s` covers it', id, covered[id][1])
    end
  end

  local entry = { id = case_id, layer = 'conformance', status = 'pass', coverage = #ids > 0 and covered or nil }
  local reason = #messages > 0 and 'stale-exemption' or 'not-covered'
  if #missing > 0 then
    messages[#messages + 1] = 'no test document that asserts something sets `' .. table.concat(missing, '`, `')
      .. '` to a value other than the default'
  end
  if #messages > 0 then
    table.move(notes, 1, #notes, #messages + 1, messages)
    table.move(unread, 1, #unread, #messages + 1, messages)
    entry.status = 'fail'
    entry.failure = {
      stage = 'conformance',
      reason = reason,
      message = table.concat(messages, '; '),
    }
  end
  emit(entry)
  if #defects > 0 then
    emit({
      id = case_id .. '/defect',
      layer = 'conformance',
      status = 'pass',
      diagnostics = { warnings = defects, errors = {} },
    })
  end
end

--- Check the coverage of every extension of a repository.
---
--- The exemptions are one map for the repository, so a fault of the map itself
--- gives one case, `conformance/coverage-exemptions`.
--- @param extensions table[] each {name, schema}
--- @param tests string|nil the tests directory
--- @param settings table from `M.settings`
--- @param emit function(case)
function M.run(extensions, tests, settings, emit)
  local function outcome(id, status, reason, message)
    emit({
      id = id,
      layer = 'conformance',
      status = status,
      failure = { stage = 'conformance', reason = reason, message = message },
    })
  end
  if settings.problem then
    outcome('conformance/coverage-exemptions', 'fail', 'options-invalid', settings.problem)
    return
  end

  local renders, notes = asserting_renders(tests)
  notes[#notes + 1] = settings.note
  local declared, usable = {}, false
  for _, ext in ipairs(extensions) do
    if type(ext.schema) ~= 'table' then
      outcome('conformance/coverage/' .. ext.name, 'skip', 'no-usable-schema',
        'no v2 `_schema.yml` to read the items from')
    else
      usable = true
      local ids = M.items(ext.schema)
      for _, id in ipairs(ids) do
        declared[id] = true
      end
      check_extension(ext, ids, renders, notes, settings.exempt, emit)
    end
  end

  local unknown = {}
  for _, id in ipairs(usable and util.sorted_keys(settings.exempt) or {}) do
    if not declared[id] then
      unknown[#unknown + 1] = id
    end
  end
  if #unknown > 0 then
    outcome('conformance/coverage-exemptions', 'fail', 'stale-exemption',
      'no `_schema.yml` declares the exempt `' .. table.concat(unknown, '`, `') .. '`')
  end
end

return M
