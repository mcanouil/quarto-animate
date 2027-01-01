--- Extension Test - Layer U, unit.
---
--- Runs each `tests/unit/*_test.lua` file with `run-unit.lua`, in a process
--- of its own, and reads the TAP it prints back as one case for each test.
--- The process starts in the repository root, with `EXTENSION_TEST_ROOT`
--- and `EXTENSION_TEST_TESTS` set, so a test can find the extension code.

local util = require('util')
local check = require('check')

local M = {}

--- The time limit of one unit file, in seconds.
M.TIMEOUT = 300

--- The unit test files of a tests directory, sorted by name.
--- @param tests string the tests directory
--- @return string[] names file names under `<tests>/unit/`
function M.discover(tests)
  local found = {}
  local dir = util.join(tests, 'unit')
  if not util.is_dir(dir) then
    return found
  end
  for _, name in ipairs(util.list_dir(dir)) do
    if name:match('_test%.lua$') and not util.is_dir(util.join(dir, name)) then
      found[#found + 1] = name
    end
  end
  table.sort(found)
  return found
end

--- The TAP records of one file, each with the comment lines that follow it.
--- @param text string the standard output of `run-unit.lua`
--- @return table[] records from `check.parse_tap`, with `comments`
--- @return integer|nil planned the count of the `1..n` plan line
function M.parse(text)
  local records, planned = {}, nil
  for _, line in ipairs(util.lines(text)) do
    local plan = line:match('^1%.%.(%d+)%s*$')
    local comment = line:match('^#%s?(.*)$')
    if plan then
      planned = tonumber(plan)
    elseif comment and #records > 0 then
      local last = records[#records]
      last.comments[#last.comments + 1] = comment
    else
      local record = check.parse_tap(line)[1]
      if record then
        record.comments = {}
        records[#records + 1] = record
      end
    end
  end
  return records, planned
end

--- The cases that the output of one file gives.
--- @param stem string the file name without `_test.lua`
--- @param code integer the exit code of `run-unit.lua`
--- @param stdout string
--- @param stderr string
--- @param log_path string
--- @return table[] cases
function M.grade(stem, code, stdout, stderr, log_path)
  local cases = {}
  local function fail(id, reason, message)
    cases[#cases + 1] = {
      id = 'unit/' .. stem .. '/' .. id,
      layer = 'unit',
      status = 'fail',
      failure = { stage = 'unit', reason = reason, message = message, log = log_path },
    }
  end

  local records, planned = M.parse(stdout)
  local ran, failed = 0, false
  for _, record in ipairs(records) do
    if record.bail then
      local detail = table.concat(record.comments, '\n')
      fail('load', 'unit-load-failed',
        util.trim(record.reason .. (detail ~= '' and (': ' .. detail) or '')))
      failed = true
    else
      ran = ran + 1
      local entry = { id = 'unit/' .. stem .. '/' .. record.description, layer = 'unit' }
      if record.ok then
        entry.status = 'pass'
      else
        failed = true
        entry.status = 'fail'
        local message = util.trim(table.concat(record.comments, '\n'))
        entry.failure = {
          stage = 'unit',
          reason = 'unit-failed',
          message = message ~= '' and message or 'the case raised an error',
          log = log_path,
        }
      end
      cases[#cases + 1] = entry
    end
  end

  if #records == 0 then
    local last = util.lines(util.trim(stderr))
    fail('run', 'unit-no-output', last[#last] or ('run-unit.lua exited ' .. code .. ' and printed no TAP line'))
  elseif planned and ran < planned and not failed then
    fail('plan', 'unit-incomplete',
      string.format('the file planned %d cases and %d reported, so the process ended early', planned, ran))
  elseif code ~= 0 and not failed then
    fail('exit', 'unit-exit', 'run-unit.lua exited ' .. code .. ' with every case passing')
  end
  return cases
end

--- Run the unit layer.
--- @param options table {root, tests, extension_dir}
--- @param emit function(case)
function M.run(options, emit)
  local files = M.discover(options.tests)
  if #files == 0 then
    emit({
      id = 'unit/discover',
      layer = 'unit',
      status = 'skip',
      failure = {
        stage = 'discover',
        reason = 'no-unit-tests',
        message = string.format('no `*_test.lua` file in `%s`', util.join(options.tests, 'unit')),
      },
    })
    return
  end

  local child = util.join(options.extension_dir, 'run-unit.lua')
  local log_dir = util.join(options.tests, '_results', 'logs')
  local timeout = options.timeout or M.TIMEOUT
  pcall(pandoc.system.make_directory, log_dir, true)

  for _, name in ipairs(files) do
    local stem = name:gsub('_test%.lua$', '')
    local log_path = util.join(log_dir, 'unit-' .. stem .. '.log')
    local stdout_path, stderr_path = log_path .. '.stdout', log_path .. '.stderr'
    local command = string.format(
      'cd %s && { EXTENSION_TEST_ROOT=%s EXTENSION_TEST_TESTS=%s %squarto pandoc lua %s %s < /dev/null > %s 2> %s; }',
      util.shell_quote(options.root), util.shell_quote(options.root), util.shell_quote(options.tests),
      util.timeout_prefix(timeout), util.shell_quote(child), util.shell_quote(util.join(options.tests, 'unit', name)),
      util.shell_quote(stdout_path), util.shell_quote(stderr_path))
    local started = os.time()
    local code = util.capture(command)
    local elapsed = os.time() - started
    local stdout, stderr = util.read_file(stdout_path) or '', util.read_file(stderr_path) or ''
    os.remove(stdout_path)
    os.remove(stderr_path)
    util.write_file(log_path, table.concat({
      '$ quarto pandoc lua run-unit.lua ' .. name, 'exit ' .. code, '', '# stdout', stdout, '', '# stderr', stderr, '',
    }, '\n'))
    local cases
    if util.timed_out(code, util.timeout_command() and timeout, elapsed) then
      cases = { {
        id = 'unit/' .. stem .. '/timeout',
        layer = 'unit',
        status = 'fail',
        failure = {
          stage = 'unit',
          reason = 'unit-timeout',
          message = 'the unit file exceeded ' .. timeout .. ' seconds',
          log = log_path,
        },
      } }
    else
      cases = M.grade(stem, code, stdout, stderr, log_path)
    end
    for _, case in ipairs(cases) do
      case.target = { kind = 'unit', document = 'unit/' .. name }
      emit(case)
    end
  end
end

return M
