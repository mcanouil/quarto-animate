--- Extension Test - The keys of a `_quarto.tests` format entry.
---
--- The tables match q2 `crates/quarto-test/src/spec.rs` at `origin/main`
--- `e7d4eab` and the quarto-cli smoke-all verify map of the same date. When
--- q2 adds an assertion, add it here, and say whether this runner executes it.

local util = require('util')

local M = {}

--- The q2 commit of `crates/quarto-test/src/spec.rs` that the tables match.
M.Q2_COMMIT = 'e7d4eab'

--- The keys that choose the log rule. A key applies when it is present,
--- whatever its value, as in q2.
local POLICY = { noErrors = true, noErrorsOrWarnings = true, shouldError = true }

--- Keys this runner executes, mapped to whether `q2 call test` rejects them.
local EXECUTED = {
  ensureFileRegexMatches = false,
  ensureTypstFileRegexMatches = false,
  printsMessage = false,
  fileExists = false,
  ensureDocxRegexMatches = true,
}

--- Keys this runner knows and does not execute, mapped the same way.
local KNOWN = {
  ensureHtmlElements = false,
  ensureCssRegexMatches = false,
  ensurePdfRegexMatches = false,
  ensurePdfTextPositions = false,
  ensurePdfMetadata = false,
  folderExists = false,
  pathDoesNotExist = false,
  pathDoNotExists = false,
  ['dom-parity'] = false,
  postRenderCleanup = true,
  fileNotExists = true,
  ensureHtmlElementContents = true,
  ensureHtmlElementCount = true,
  ensureLatexFileRegexMatches = true,
  ensureEpubFileRegexMatches = true,
  ensureIpynbCellMatches = true,
  ensureDocxXpath = true,
  ensureOdtXpath = true,
  ensureJatsXpath = true,
  ensurePptxRegexMatches = true,
  ensurePptxXpath = true,
  ensurePptxLayout = true,
  ensurePptxMaxSlides = true,
  ensureSnapshotMatches = true,
  ensureLlmsMdRegexMatches = true,
  ensureLlmsMdExists = true,
  ensureLlmsMdDoesNotExist = true,
  ensureLlmsTxtRegexMatches = true,
  ensureLlmsTxtExists = true,
  ensureLlmsTxtDoesNotExist = true,
}

--- Classify one key of a format entry.
--- @param key string
--- @return table {class = 'executed'|'known'|'unknown', q2_rejects = boolean}
function M.classify(key)
  if POLICY[key] then
    return { class = 'executed', q2_rejects = false }
  end
  if EXECUTED[key] ~= nil then
    return { class = 'executed', q2_rejects = EXECUTED[key] }
  end
  if KNOWN[key] ~= nil then
    return { class = 'known', q2_rejects = KNOWN[key] }
  end
  return { class = 'unknown', q2_rejects = true }
end

--- Whether a key chooses the log rule.
--- @param key string
--- @return boolean
function M.is_policy(key)
  return POLICY[key] == true
end

--- Every key the tables know, sorted, for the message of an unknown key.
--- @return string[]
function M.known_keys()
  local keys = {}
  for _, map in ipairs({ POLICY, EXECUTED, KNOWN }) do
    for _, key in ipairs(util.sorted_keys(map)) do
      keys[#keys + 1] = key
    end
  end
  table.sort(keys)
  return keys
end

--- The keys whose first list holds patterns that the output must match.
local MUST_MATCH = { ensureFileRegexMatches = true, ensureTypstFileRegexMatches = true }

--- Whether a format asserts something that only a working extension gives.
---
--- q2 passes a document with `noErrors` alone when its shortcode or plugin is
--- missing. A policy conflict counts, because q2 fails it.
--- @param format table a format entry from `frontmatter.spec`
--- @return boolean
local function judges(format)
  if format.policy == 'shouldError' or (format.problem and format.problem.reason == 'policy-conflict') then
    return true
  end
  for _, assertion in ipairs(format.assertions) do
    if assertion.key == 'fileExists' then
      return true
    end
    if MUST_MATCH[assertion.key] and type(assertion.value) == 'table' then
      local first = assertion.value[1]
      if type(first) == 'table' and next(first) ~= nil then
        return true
      end
    end
  end
  return false
end

--- Decide whether `q2 call test` can judge a test document.
--- The rules match the measurements of q2 `0.34.0`. The check hook does not
--- take a document out, because q2 ignores the option. A policy conflict stays
--- in, because q2 fails it too.
--- @param spec table the specification from `frontmatter.spec`
--- @param settings table the options from `frontmatter.options`
--- @return table {included = boolean, marked = boolean|nil, reason = string|nil}
function M.q2_selection(spec, settings)
  local function excluded(reason)
    return { included = false, reason = reason }
  end
  local function rejected(format, key)
    return excluded(string.format('`%s.%s` is a key that q2 call test rejects', format, key))
  end
  if not spec.has_format_keys then
    return excluded('no format keys, so q2 call test skips it')
  end
  for _, format in ipairs(spec.formats) do
    if format.problem and format.problem.reason == 'unknown-assertion' then
      return rejected(format.name, format.problem.key)
    end
    for _, assertion in ipairs(format.assertions) do
      if assertion.q2_rejects then
        return rejected(format.name, assertion.key)
      end
      if assertion.key == 'printsMessage' then
        return excluded(string.format(
          '`%s.printsMessage` matches the quarto-cli log, and q2 matches its own diagnostics', format.name))
      end
    end
  end
  if settings.warnings == 'exhaustive' then
    return excluded('`warnings: exhaustive` is a rule of this runner only')
  end
  -- Only a `shouldError` format reads `errors: strict`, so a project default
  -- leaves the other documents in the q2 run.
  if settings.errors == 'strict' then
    for _, format in ipairs(spec.formats) do
      if format.policy == 'shouldError' then
        return excluded('`errors: strict` is a rule of this runner only')
      end
    end
  end
  local judged = false
  for _, format in ipairs(spec.formats) do
    judged = judged or judges(format)
  end
  if not judged then
    return excluded('nothing that q2 can judge')
  end
  -- Last, so that only a document q2 would run otherwise is listed as marked.
  if settings.q2 then
    return { included = false, marked = true, reason = settings.q2 }
  end
  return { included = true }
end

return M
