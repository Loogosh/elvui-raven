-- RavenCore :: единственное место, где ElvUI разговаривает с DLL RavenEra.
--
-- Зачем отдельный слой. Модулей будет несколько (угроза, DPS, статы, логгер), и каждому
-- нужны три вещи: найти гейт, склеить payload правильным разделителем и записать строку
-- в файл. Если каждый сделает это сам, разделители перепутаются (это уже случалось в
-- RavenEraLib 1.2), а проверка «есть ли DLL» размажется по десяти местам.
--
-- Поэтому здесь:
--   E.Raven.Ready        — bool, есть ли гейт
--   E.Raven.Call(cmd,..)  — один аргумент
--   E.Raven.Sept(cmd, ...) — значения через \x01 (файлы, CombatLogAdd)
--   E.Raven.Pair(cmd,a,b)  — два через запятую (UnitDist, UnitBehindN, LosUnits)
--   E.Raven.Scan(r, ...)   — "40,p,d" для ScanUnits
--   E.Raven.Log(tag, fmt, ...) — отладочная строка в Logs\RavenDebug.txt
--
-- Лог важен отдельно: SavedVariables пишутся только при /reload, а при отладке результат
-- нужен сразу. AppendFile из DLL пишет немедленно (замерено: 0.13-0.17 мс на строку).

local E = unpack(ElvUI)
if type(E) ~= 'table' then return end

local R = E.Raven or {}
E.Raven = R

local SEP = string.char(1)
local DEBUG_FILE = 'Logs\\RavenDebug.txt'
local MAX_BYTES = 5 * 1024 * 1024

-- запасные имена офлайн-сборки: RavenEra_S1 — слот гейта RavenEra, RavenEra_S0 — HearthDB
local GATES = { 'RavenEraGate', 'RavenEra_S1', 'RavenEraProxy', 'HearthDBGate', 'RavenEra_S0', 'RavenEra' }

R.enabled = false     -- release: DLL file debug off
R.gate = nil
R.written = 0
R.dllFileDebug = false -- hard-disable AppendFile logging in this build

function R.GateName()
  for i = 1, #GATES do
    if type(_G[GATES[i]]) == 'function' then return GATES[i] end
  end
  return nil
end

function R.Ready()
  return R.GateName() ~= nil
end

function R.Call(cmd, arg)
  local gate = R.gate or _G.RavenEra
  if type(gate) ~= 'function' then return nil, 'gate missing' end
  if arg == nil then return gate(cmd) end
  return gate(cmd, tostring(arg))
end

function R.Sept(cmd, ...)
  local gate = R.gate or _G.RavenEra
  if type(gate) ~= 'function' then return nil, 'gate missing' end
  local n = select('#', ...)
  if n == 0 then return gate(cmd) end
  if n == 1 then return gate(cmd, tostring((...))) end
  local parts = {}
  for i = 1, n do parts[i] = tostring((select(i, ...))) end
  return gate(cmd, table.concat(parts, SEP))
end

function R.Pair(cmd, a, b)
  return R.Call(cmd, tostring(a) .. ',' .. tostring(b))
end

function R.Scan(radius, ...)
  local parts = { tostring(radius) }
  for i = 1, select('#', ...) do parts[#parts + 1] = tostring((select(i, ...))) end
  return R.Call('ScanUnits', table.concat(parts, ','))
end

-- ---------------------------------------------------------------- отладочный лог
local buffer = {}

local function flush(force)
  if #buffer == 0 then return end
  local text = table.concat(buffer, '\n') .. '\n'
  buffer = {}
  if not R.dllFileDebug or not R.Ready() then return end

  R.written = R.written + #text
  if R.written > MAX_BYTES then
    -- файл разросся: начинаем заново с шапки, а не дописываем бесконечно
    R.written = #text
    R.Sept('ExportFile', DEBUG_FILE, '=== RavenDebug ' .. date('%Y-%m-%d %H:%M:%S') .. ' (rotated) ===\n' .. text)
  else
    R.Sept('AppendFile', DEBUG_FILE, text)
  end
end

function R.Log(tag, fmt, ...)
  if not R.dllFileDebug or not R.enabled then return end
  local message
  if fmt == nil then
    message = tostring(tag)
  elseif select('#', ...) > 0 then
    local ok, formatted = pcall(string.format, fmt, ...)
    message = ok and formatted or tostring(fmt)
  else
    message = tostring(fmt)
  end
  buffer[#buffer + 1] = date('%H:%M:%S') .. ' [' .. tostring(tag) .. '] ' .. message
  if #buffer >= 50 then flush(true) end
end

-- Сброс раз в секунду: писать на каждый вызов дорого, а ждать /reload бессмысленно.
local ticker = CreateFrame('Frame')
ticker:RegisterEvent('PLAYER_LOGIN')
ticker:SetScript('OnEvent', function(self, event)
  self:UnregisterEvent(event)
  R.gate = _G[R.GateName() or ''] or _G.RavenEra
  if R.gate then
    R.Log('core', 'gate=%s, GetVersion=%s, Caps=%s',
      tostring(R.GateName()), tostring(R.Call('GetVersion')), tostring(R.Call('Caps')))
  else
    R.Log('core', 'gate не найден: DLL-функции будут молчать')
  end
end)

if C_Timer and C_Timer.NewTicker then
  C_Timer.NewTicker(1, function() flush() end)
end

-- ---------------------------------------------------------------- команды
SLASH_RAVLOG1 = '/ravlog'
SlashCmdList['RAVLOG'] = function(input)
  if not R.dllFileDebug then
    print('|cff8c8c8cRavenEra|r: file debug disabled in this build')
    return
  end
  input = (input or ''):lower()
  if input == 'off' then
    R.enabled = false
    print('|cff8c8c8cRavenEra|r: debug log off')
  elseif input == 'on' then
    R.enabled = true
    R.Log('cmd', 'лог включён вручную')
    print('|cff8c8c8cRavenEra|r: debug log on → ' .. DEBUG_FILE)
  elseif input == 'test' then
    R.Log('test', 'проверка записи, время %s', date('%H:%M:%S'))
    flush(true)
    print('|cff8c8c8cRavenEra|r: test line → ' .. DEBUG_FILE)
  else
    print('|cff8c8c8cRavenEra|r: /ravlog on | off | test')
    print('  gate: ' .. tostring(R.GateName() or 'none') .. ', log: ' .. tostring(R.enabled and 'on' or 'off'))
  end
end

-- ---------------------------------------------------------------- перехват ошибок
-- При подключении чужих аддонов (Details, ElvUI-модули) ошибки летят в чат, а нам нужен
-- файл: чат уходит за пределы экрана, скриншоты приходится читать глазами. Пишем их в тот
-- же отладочный лог, не мешая стандартному обработчику.
local originalHandler = geterrorhandler and geterrorhandler()

seterrorhandler(function(message)
  pcall(R.Log, 'error', '%s', tostring(message))
  -- Стек нужен, когда ошибка в коде Blizzard: по одной строке непонятно, чей это вызов и
  -- что привело к ней. Пример: PetStable.lua:168 при нажатии на хилпот в панели питомца.
  if debugstack then
    pcall(R.Log, 'error', 'стек:\n%s', tostring(debugstack(2, 12, 0)))
  end
  if originalHandler then return originalHandler(message) end
  return false
end)

-- Заблокированные и запрещённые действия: это не ошибка Lua, но именно они объясняют
-- «кнопка не работает». Ловим и пишем строкой.
local watch = CreateFrame('Frame')
for _, event in ipairs({ 'ADDON_ACTION_BLOCKED', 'ADDON_ACTION_FORBIDDEN' }) do
  pcall(watch.RegisterEvent, watch, event)
end
watch:SetScript('OnEvent', function(_, event, addonName, functionName)
  R.Log('blocked', '%s: %s хочет вызвать %s', event, tostring(addonName), tostring(functionName))
  -- без стека видно только UNKNOWN(): непонятно, чей это вызов
  if debugstack then
    R.Log('blocked', 'stack:\n%s', tostring(debugstack(2, 12, 0)))
  end
end)