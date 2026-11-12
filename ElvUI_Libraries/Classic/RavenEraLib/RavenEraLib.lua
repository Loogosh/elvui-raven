-- RavenEraLib — необязательная библиотека для вызова гейтов RavenEra.
--
-- Это НЕ аддон: нет CreateFrame, нет событий, нет автозагрузки. Аддон подключает файл
-- (или копирует нужные функции) и зовёт их сам. Ничего не делает, пока её не позовут.
--
-- Зачем: гейт принимает ровно два аргумента — команду и одну строку-payload. Если
-- значений несколько, их надо склеить. Разделитель зависит от команды:
--
--   \x01  — ExportFile, AppendFile, CombatLogAdd      -> LIB.Sept(...)
--   ,     — UnitDist, UnitBehindN, LosUnits, флаги    -> LIB.Pair(...), LIB.Scan(...)
--
-- Смешать нельзя: ExportFile с запятой и UnitDist с \x01 молча дадут неверный результат.
--
-- Учёт времени DLL: после каждого Call/Sept/Pair/Scan, если загружен RavenDiag,
-- зовётся RDiag:Note("lib", cmd, ms). RavenEraGate НЕ подменяется — иначе taint
-- ломает TargetByGuid/InteractIn (см. AutoLootedRaven).

local LIB = {}

LIB.VERSION = "1.3"
LIB.SEP = string.char(1)

local GATE_GROUPS = {
  { "RavenEraGateRaw", "RavenEraGate", "RavenEra_S1" },
  { "RavenEraProxy" },
  { "HearthDBGate", "RavenEra_S0" },
}

local function profilestop()
  return debugprofilestop and debugprofilestop() or 0
end

local function note(label, cmd, spent)
  local D = _G.RavenDiag
  if D and type(D.Note) == "function" then
    D:Note(label, cmd, spent)
  end
end

-- Сырой C-гейт RavenEra (не Lua-обёртка). Фиксируем в RavenEraGateRaw при первом успехе.
function LIB.Raw()
  local raw = _G.RavenEraGateRaw
  if type(raw) == "function" then return raw end
  local f = _G.RavenEraGate
  if type(f) == "function" and not _G.RavenDiagHooked_RavenEraGate then
    _G.RavenEraGateRaw = f
    return f
  end
  if type(f) == "function" then return f end
  local s1 = _G.RavenEra_S1
  return type(s1) == "function" and s1 or nil
end

function LIB.Gate(name)
  if name then
    local f = _G[name]
    return type(f) == "function" and f or nil
  end
  local raw = LIB.Raw()
  if raw then return raw end
  for g = 1, #GATE_GROUPS do
    local names = GATE_GROUPS[g]
    for i = 1, #names do
      local f = _G[names[i]]
      if type(f) == "function" then return f end
    end
  end
  return nil
end

local function invoke(label, f, cmd, payload)
  local t0 = profilestop()
  local a, b, c
  if payload == nil then
    a, b, c = f(cmd)
  else
    a, b, c = f(cmd, payload)
  end
  note(label, cmd, profilestop() - t0)
  return a, b, c
end

function LIB.Call(cmd, arg)
  local f = LIB.Gate()
  if not f then return nil, "gate missing" end
  if arg == nil then return invoke("lib", f, cmd, nil) end
  return invoke("lib", f, cmd, tostring(arg))
end

function LIB.Sept(cmd, ...)
  local n = select("#", ...)
  local f = LIB.Gate()
  if not f then return nil, "gate missing" end
  if n == 0 then return invoke("lib", f, cmd, nil) end
  if n == 1 then return invoke("lib", f, cmd, tostring((...))) end
  local t = {}
  for i = 1, n do t[i] = tostring((select(i, ...))) end
  return invoke("lib", f, cmd, table.concat(t, LIB.SEP))
end

function LIB.Pair(cmd, a, b)
  return LIB.Call(cmd, tostring(a) .. "," .. tostring(b))
end

function LIB.Scan(radius, ...)
  local parts = { tostring(radius) }
  for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
  return LIB.Call("ScanUnits", table.concat(parts, ","))
end

function LIB.BindInteract(key, action)
  local f = LIB.Gate("RavenEraProxy")
  if not f then return nil, "proxy gate missing" end
  local t0 = profilestop()
  local a, b, c = f(key or "F9", action or "INTERACTTARGET", "bind")
  note("lib", "ProxyBind", profilestop() - t0)
  return a, b, c
end

RavenEraLib = LIB

return LIB
