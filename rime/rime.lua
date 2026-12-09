-- rime-tts-readback: write committed (on-screen) text to a queue file.
--
--   * one small file per commit, written as .tmp then renamed (atomic; the reader
--     never sees a half-written file)
--   * bare digits (0-9 typed while not composing) are reported too: Rime rejects
--     them and the front end inserts them, so no commit event would fire
--   * if the "muted"/disabled flag file exists, nothing is written at all
--   * pure file I/O inside pcall: no process spawn, no blocking, safe for the IME
--
-- Cross-platform: Weasel (Windows), Squirrel (macOS), ibus-rime / fcitx5-rime (Linux).
-- Set RIME_TTS_DIR to point the queue somewhere else (it names the queue directory).
--
-- Remove: delete this file and drop `lua_processor@tts_reporter` from your *.custom.yaml.

local SEP  = package.config:sub(1, 1)   -- '\' on Windows, '/' everywhere else
local IS_WIN = SEP == "\\"

-- Windows keeps using %USERPROFILE% (unchanged behaviour); elsewhere use $HOME.
local HOME
if IS_WIN then
  HOME = os.getenv("USERPROFILE") or os.getenv("HOME") or "."
else
  HOME = os.getenv("HOME") or "."
end

-- Where the queue and the mute flag live.
--   Windows : %USERPROFILE%\Rime_tts_queue   / %USERPROFILE%\Rime_tts_off
--   macOS   : ~/Library/Rime/tts_queue       / ~/Library/Rime/tts_off
--   Linux   : <front-end Rime user dir>/tts_queue / .../tts_off
-- (On macOS and Linux the queue lives *inside* the Rime user directory so that it
--  keeps working even if the front end runs sandboxed.)
local function exists(path)
  -- os.rename(dir, dir) succeeds on POSIX for an existing directory; the
  -- io.open fallback covers file paths on every platform.
  if os.rename(path, path) then
    return true
  end
  local f = io.open(path, "r")
  if f then
    f:close()
    return true
  end
  return false
end

local function first_existing(paths, fallback)
  for _, p in ipairs(paths) do
    if exists(p) then
      return p
    end
  end
  return fallback
end

local function is_linux()
  local f = io.open("/proc/version", "r")
  if f then
    f:close()
    return true
  end
  f = io.open("/etc/os-release", "r")
  if f then
    f:close()
    return true
  end
  return false
end

local function default_base()
  if IS_WIN then
    return HOME
  end
  -- Same override as the reader/panel: the Rime *user* directory.
  local override = os.getenv("RIME_USER_DIR")
  if override and override ~= "" then
    return override
  end
  if is_linux() then
    local data_home   = os.getenv("XDG_DATA_HOME")   or (HOME .. SEP .. ".local" .. SEP .. "share")
    local config_home = os.getenv("XDG_CONFIG_HOME") or (HOME .. SEP .. ".config")
    local candidates = {
      data_home   .. SEP .. "fcitx5" .. SEP .. "rime",  -- fcitx5-rime (most common)
      config_home .. SEP .. "ibus"   .. SEP .. "rime",  -- ibus-rime
      config_home .. SEP .. "fcitx"  .. SEP .. "rime",  -- fcitx4-rime
      data_home   .. SEP .. "fcitx"  .. SEP .. "rime",
    }
    return first_existing(candidates, candidates[1])
  end
  return HOME .. SEP .. "Library" .. SEP .. "Rime"     -- Squirrel / macOS
end

local BASE      = default_base()
-- RIME_TTS_DIR names the *queue directory* itself (same meaning as on the reader side).
local QUEUE_DIR = os.getenv("RIME_TTS_DIR") or (BASE .. SEP .. (IS_WIN and "Rime_tts_queue" or "tts_queue"))
local OFF_FILE  = BASE .. SEP .. (IS_WIN and "Rime_tts_off" or "tts_off")

-- Written in front of a commit that is just the raw input code (the "empty code"
-- case: no candidate, so the engine commits what you typed). The reader sees the
-- sentinel, plays a short tone instead, and does not speak the code.
local RAW_CODE = "\1"

local seq = 0

local function muted()
  local f = io.open(OFF_FILE, "r")
  if f then
    f:close()
    return true
  end
  return false
end

local function write_queue(text)
  if text == nil or text == "" then
    return
  end
  seq = seq + 1
  local base = string.format("%s%s%d_%d", QUEUE_DIR, SEP, os.time(), seq)
  local f = io.open(base .. ".tmp", "w")
  if f then
    f:write(text)
    f:close()
    os.rename(base .. ".tmp", base .. ".txt")
  end
end

-- Digits with no active composition are rejected by the engine (ascii_composer
-- returns kRejected) and inserted by the front end directly, so commit_notifier
-- never sees them. The same happens to ASCII letters while the IME is in ASCII
-- mode. Report those ourselves and still let the key through (kNoop), so typing
-- is completely unchanged.
--   * while composing, digits select candidates and letters build pinyin; skip
--   * Ctrl/Alt/Cmd combinations are left alone
--   * muted: not reported (the key still reaches the app)
local function bare_char(key)
  if key:release() or key:ctrl() or key:alt() or key:super() then
    return nil
  end
  local repr = key:repr()
  if #repr ~= 1 then
    return repr:match("^KP_(%d)$")
  end
  if repr:match("^%d$") then
    return key:shift() and nil or repr
  end
  if repr:match("^%a$") then
    return repr -- letters, including Shift-ed uppercase
  end
  return nil
end

local function on_commit(ctx)
  pcall(function()
    if muted() then
      return
    end
    local text = ctx:get_commit_text()
    -- Commit of the untouched input: every segment had no candidate, so the
    -- engine fell back to the raw code. commit_notifier fires *before*
    -- Context::Clear(), so ctx.input is still available here. ASCII mode
    -- commits one key at a time and legitimately equals the input, so skip it.
    local input = ctx.input
    -- Only letter/digit codes qualify: that keeps punctuation that happens to
    -- map to itself (e.g. '@') from being mistaken for an empty code.
    if text and text ~= "" and input and input ~= "" and input == text
       and text:match("^[A-Za-z0-9]+$")
       and not ctx:has_menu()
       and not ctx:get_option("ascii_mode") then
      write_queue(RAW_CODE .. text)
      return
    end
    write_queue(text)
  end)
end

tts_reporter = {
  init = function(env)
    pcall(function()
      env._tts_conn = env.engine.context.commit_notifier:connect(on_commit)
    end)
  end,
  func = function(key, env)
    pcall(function()
      local ctx = env.engine.context
      if ctx:is_composing() then
        return
      end
      if muted() then
        return
      end
      local ascii_mode = ctx:get_option("ascii_mode")
      -- keep word boundaries for English typed in ASCII mode
      if ascii_mode and key:repr() == " " then
        write_queue(" ")
        return
      end
      local ch = bare_char(key)
      if ch == nil then
        return
      end
      if ch:match("%d") or ascii_mode then
        write_queue(ch)
      end
    end)
    return 2 -- kNoop: never intercept keys, typing stays untouched
  end,
  fini = function(env)
    pcall(function()
      if env._tts_conn then
        env._tts_conn:disconnect()
      end
    end)
  end,
}