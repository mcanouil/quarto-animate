--- Extension Test - Run one unit test file and print TAP 13.
---
--- The unit layer runs this script once for each `tests/unit/*_test.lua`
--- file, in a process of its own, so a test that replaces a module or a
--- global cannot change the runner or the next file:
---
---     quarto pandoc lua run-unit.lua <file>
---
--- The file returns a table of named cases. A case passes when it returns
--- without raising. The directory of the file comes first on
--- `package.path`, so a test can `require` a helper module beside it.
--- Each failing case is followed by its error as `#` comment lines, which
--- the unit layer reads back as the failure message.

local file = arg and arg[1]
if not file then
  io.stdout:write('Bail out! no unit test file given\n')
  os.exit(1, true)
end

local dir = pandoc.path.directory(file)
package.path = table.concat({
  pandoc.path.join({ dir, '?.lua' }),
  package.path,
}, ';')

--- Write each line of an error as a TAP comment.
--- @param message any
local function comment(message)
  for line in (tostring(message) .. '\n'):gmatch('(.-)\r?\n') do
    io.stdout:write('# ', line, '\n')
  end
end

local loaded, cases = pcall(dofile, file)
if not loaded then
  io.stdout:write('Bail out! the file did not load\n')
  comment(cases)
  os.exit(1, true)
end
if type(cases) ~= 'table' then
  io.stdout:write('Bail out! the file returned ', type(cases), ', not a table of cases\n')
  os.exit(1, true)
end

local names = {}
for name in pairs(cases) do
  names[#names + 1] = tostring(name)
end
table.sort(names)

io.stdout:write('TAP version 13\n1..', #names, '\n')
local failed = 0
for index, name in ipairs(names) do
  local case = cases[name]
  local ok, err
  if type(case) == 'function' then
    ok, err = pcall(case)
  else
    ok, err = false, 'the case is a ' .. type(case) .. ', not a function'
  end
  if ok then
    io.stdout:write('ok ', index, ' - ', name, '\n')
  else
    failed = failed + 1
    io.stdout:write('not ok ', index, ' - ', name, '\n')
    comment(err)
  end
  io.stdout:flush()
end

os.exit(failed == 0 and 0 or 1, true)
