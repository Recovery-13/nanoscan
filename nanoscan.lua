-- nanoscan.lua: find which nanomachine inputs give which effects.
-- Needs a wireless network card; stand within 2 blocks of the computer.
local component = require("component")
local computer = require("computer")
local event = require("event")

local PORT = 1
local MIN_HEALTH = 100         -- stop below this (in half hearts)
local OUTFILE = "/home/nano_effects.txt"

local modem = component.modem
assert(modem.isWireless(), "A wireless network card is required")
modem.open(PORT)
modem.setStrength(4)

-- Send a command and wait for the matching reply; retries if it gets lost.
local function request(expect, command, ...)
  for _ = 1, 3 do
    modem.broadcast(PORT, "nanomachines", command, ...)
    local deadline = computer.uptime() + 4
    while computer.uptime() < deadline do
      local msg = {event.pull(deadline - computer.uptime(), "modem_message")}
      if msg[6] == "nanomachines" and msg[7] == expect then
        local first = ...
        -- for input replies, make sure it is the input we asked about
        if expect ~= "input" or msg[8] == first or type(msg[8]) == "string" then
          return table.unpack(msg, 8)
        end
      end
    end
  end
  error("No reply to " .. command .. " (in range? powered?)", 0)
end

local function setInput(i, on)
  local a = request("input", "setInput", i, on)
  if type(a) == "string" then error("setInput: " .. a, 0) end
end

local total, file

local function allOff()
  for i = 1, total do setInput(i, false) end
end

local function log(line)
  print(line)
  file:write(line .. "\n")
  file:flush()
end

local seen = {}

-- Turn one input on, read the effects, turn it off again.
local function probe(i)
  setInput(i, true)
  local effects = request("effects", "getActiveEffects")
  setInput(i, false)
  local names = {}
  for name in effects:gmatch("[^{},]+") do
    names[#names + 1] = name
  end
  return names
end

local function checkHealth()
  local health = request("health", "getHealth")
  if health < MIN_HEALTH then
    error("Health low (" .. health .. "), stopping. Heal and rerun.", 0)
  end
end

local function record(names, label)
  local text = #names > 0 and table.concat(names, ", ") or "(none)"
  log(label .. ": " .. text)
  for _, n in ipairs(names) do
    seen[n] = seen[n] or label
  end
end

local active = {} -- inputs currently on during the quad test

-- Switch to exactly this set of inputs, turning off before turning on.
local function setActive(list)
  local want = {}
  for _, i in ipairs(list) do want[i] = true end
  for i in pairs(active) do
    if not want[i] then
      setInput(i, false)
      active[i] = nil
    end
  end
  for _, i in ipairs(list) do
    if not active[i] then
      setInput(i, true)
      active[i] = true
    end
  end
end

local function effectSet()
  local set = {}
  for name in request("effects", "getActiveEffects"):gmatch("[^{},]+") do
    set[name] = true
  end
  return set
end

local function quad(list)
  setActive(list)
  for name in pairs(effectSet()) do
    if not seen[name] then
      -- drop inputs one at a time to find which ones are really needed
      local needed = {table.unpack(list)}
      for _, drop in ipairs(list) do
        local fewer = {}
        for _, i in ipairs(needed) do
          if i ~= drop then fewer[#fewer + 1] = i end
        end
        setActive(fewer)
        if effectSet()[name] then needed = fewer end
      end
      seen[name] = table.concat(needed, "+")
      log(seen[name] .. ": " .. name)
      setActive(list)
    end
  end
end

-- If health or power is low, switch everything off and wait.
local function rest()
  local health, maxHealth = request("health", "getHealth")
  local power, maxPower = request("power", "getPowerState")
  if health >= MIN_HEALTH and power >= maxPower * 0.2 then return end
  setActive({})
  print("Resting: heal up and/or recharge...")
  repeat
    os.sleep(10)
    health, maxHealth = request("health", "getHealth")
    power, maxPower = request("power", "getPowerState")
  until health >= maxHealth * 0.9 and power >= maxPower * 0.5
end

local function main()
  modem.broadcast(PORT, "nanomachines", "setResponsePort", PORT)
  os.sleep(2)

  total = request("totalInputCount", "getTotalInputCount")
  local safe = request("safeActiveInputs", "getSafeActiveInputs")
  print("Inputs: " .. total .. ", safe at once: " .. safe)
  file = assert(io.open(OUTFILE, "w"))
  allOff()

  log("--- single inputs ---")
  local singles = {}
  checkHealth()
  for i = 1, total do
    local names = probe(i)
    singles[i] = {}
    for _, n in ipairs(names) do singles[i][n] = true end
    record(names, tostring(i))
    if i % 3 == 0 or i == total then checkHealth() end
  end

  local max = request("maxActiveInputs", "getMaxActiveInputs")
  io.write("Test quads? You take damage throughout, with pauses to heal [y/N] ")
  local answer = io.read()
  if max >= 4 and total >= 4 and answer and answer:lower() == "y" then
    log("--- combos (effects not seen with single inputs) ---")
    local count = 0
    for a = 1, total - 3 do
      for b = a + 1, total - 2 do
        for c = b + 1, total - 1 do
          for d = c + 1, total do
            quad({a, b, c, d})
            count = count + 1
            if count % 3 == 0 then rest() end
          end
        end
      end
      print("Finished all quads starting with input " .. a)
    end
  end

  log("--- summary: effect <- input(s) ---")
  local keys = {}
  for n in pairs(seen) do keys[#keys + 1] = n end
  table.sort(keys)
  for _, n in ipairs(keys) do log(n .. " <- " .. seen[n]) end
end

local ok, err = pcall(main)
if total then pcall(allOff) end
if file then file:close() end
if not ok then io.stderr:write(tostring(err) .. "\n") end
print("Saved to " .. OUTFILE)
