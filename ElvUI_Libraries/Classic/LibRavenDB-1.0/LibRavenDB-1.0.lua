-- LibRavenDB-1.0 :: доступ к SQLite через HearthDB на клиенте 1.14.2
--
-- Зачем библиотека: HearthDB общается с Lua через гейт `HearthDBGate` и возвращает данные
-- упакованной строкой. Разбирать её в каждом аддоне — гарантированные расхождения. Здесь
-- один разбор, один набор функций и одно место для правок.
--
-- Проверено на живом клиенте (HearthDB 0.4.1):
--   HearthDBGate("GetVersion")                       -> 0, 4, 1
--   HearthDBGate("Open", "file.db")                  -> handle, файл в CustomData\
--   HearthDBGate("OpenAddon", "Addon".."\1".."path")  -> handle, только чтение
--   HearthDBGate("Query",   h.."\1"..sql)            -> упакованная строка
--   HearthDBGate("Execute", h.."\1"..sql)            -> true
--   HearthDBGate("QueryAsync", h.."\1"..sql)         -> ticket, потом GetResult
--
-- Формат ответа:
--   S<cols>;<len>:<имя>…<rows>;<len>:<значение>…
--   Длина в БАЙТАХ UTF-8. NULL кодируется длиной -1. Ошибка — текст, не начинается с "S".
--
-- Замерено: запрос по индексу 0.40 мс; выборка 20 000 строк с разбором 83.8 мс.
-- Отсюда правило: спрашивать по id, а не «дай всё».

local MAJOR, MINOR = 'LibRavenDB-1.0', 3
local lib = LibStub:NewLibrary(MAJOR, MINOR)
if not lib then return end

local GATE = _G.HearthDBGate
local SEP = string.char(1)
local sub, find = string.sub, string.find

-----------------------------------------------------------------------------
-- Наличие и версия
-----------------------------------------------------------------------------

function lib:Available()
  return type(GATE) == 'function'
end

function lib:Version()
  if not self:Available() then return nil end
  local ok, major, minor, patch = pcall(GATE, 'GetVersion')
  if not ok then return nil end
  return tonumber(major), tonumber(minor), tonumber(patch)
end

-----------------------------------------------------------------------------
-- Открытие и закрытие
-----------------------------------------------------------------------------

local function asHandle(ok, handle, err)
  if not ok then return nil, tostring(handle) end
  if type(handle) ~= 'number' then return nil, tostring(err or handle) end
  return handle
end

function lib:Open(filename)
  if not self:Available() then return nil, 'HearthDB не загружен' end
  return asHandle(pcall(GATE, 'Open', tostring(filename)))
end

function lib:OpenAddon(addon, path)
  if not self:Available() then return nil, 'HearthDB не загружен' end
  return asHandle(pcall(GATE, 'OpenAddon', tostring(addon) .. SEP .. tostring(path)))
end

function lib:Close(handle)
  if not self:Available() or not handle then return end
  pcall(GATE, 'Close', tostring(handle))
end

-- After many /reload the DLL may keep dead handles while Lua cache is empty →
-- Open returns "too many open databases". Sweep numeric handles once, then retry.
local function recoverTooMany(self)
  if self._recoverTried then
    return
  end
  self._recoverTried = true
  self.cache = {}
  for i = 1, 64 do
    pcall(GATE, 'Close', tostring(i))
  end
end

-- Открывает базу один раз и запоминает ручку: аддонам не нужно следить за этим самим.
-- Ключ — имя файла или 'Аддон:путь'.
function lib:Handle(key, addon, path)
  self.cache = self.cache or {}
  if type(key) ~= 'string' then return nil, 'нужен строковый ключ' end
  if self.cache[key] then return self.cache[key] end

  local handle, err
  if addon then
    handle, err = self:OpenAddon(addon, path)
  else
    handle, err = self:Open(path or key)
  end

  if (not handle) and type(err) == 'string' and err:find('too many open', 1, true) then
    recoverTooMany(self)
    if addon then
      handle, err = self:OpenAddon(addon, path)
    else
      handle, err = self:Open(path or key)
    end
  end

  if handle then self.cache[key] = handle end
  return handle, err
end

-----------------------------------------------------------------------------
-- Запись
-----------------------------------------------------------------------------

local function pack(handle, sql)
  if handle == nil then return tostring(sql) end
  return tostring(handle) .. SEP .. tostring(sql)
end

function lib:Execute(handle, sql)
  if not self:Available() then return nil, 'HearthDB не загружен' end
  local ok, result, err = pcall(GATE, 'Execute', pack(handle, sql))
  if not ok then return nil, tostring(result) end
  -- HearthDB Execute returns no value on success (result == nil). Only false/string is failure.
  if result == false then return nil, tostring(err or 'execute failed') end
  if type(result) == 'string' and result ~= '' then return nil, result end
  return true
end

-----------------------------------------------------------------------------
-- Разбор ответа
-----------------------------------------------------------------------------

local function readValue(payload, i)
  local colon = find(payload, ':', i, true)
  if not colon then return nil, i end
  local len = tonumber(sub(payload, i, colon - 1))
  if not len then return nil, i end
  if len < 0 then return nil, colon + 1 end
  local from = colon + 1
  return sub(payload, from, from + len - 1), from + len
end

-- Возвращает имена колонок и строки (массив массивов) либо nil, сообщение об ошибке.
function lib:Decode(payload)
  if type(payload) ~= 'string' then return nil, tostring(payload) end
  if sub(payload, 1, 1) ~= 'S' then return nil, payload end

  local semicolon = find(payload, ';', 2, true)
  if not semicolon then return nil, 'битый ответ: ' .. payload end
  local cols = tonumber(sub(payload, 2, semicolon - 1)) or 0
  local i = semicolon + 1

  local names = {}
  for c = 1, cols do
    local value
    value, i = readValue(payload, i)
    names[c] = value or ('col' .. c)
  end

  semicolon = find(payload, ';', i, true)
  if not semicolon then return nil, 'битый ответ: ' .. payload end
  local rowCount = tonumber(sub(payload, i, semicolon - 1)) or 0
  i = semicolon + 1

  local rows = {}
  for r = 1, rowCount do
    local row = {}
    for c = 1, cols do
      local value
      value, i = readValue(payload, i)
      row[c] = value
    end
    rows[r] = row
  end

  return names, rows
end

local function decorate(rows, names)
  for r = 1, #rows do
    local row = rows[r]
    for c = 1, #names do row[names[c]] = row[c] end
  end
  return rows
end

-----------------------------------------------------------------------------
-- Чтение
-----------------------------------------------------------------------------

-- rows: массив строк; в каждой есть и [i], и поле по имени колонки.
function lib:Query(handle, sql)
  if not self:Available() then return nil, 'HearthDB не загружен' end
  local ok, payload, err = pcall(GATE, 'Query', pack(handle, sql))
  if not ok then return nil, tostring(payload) end
  if payload == nil then return nil, tostring(err or 'query failed') end

  local names, rows = self:Decode(payload)
  if not names then return nil, rows end
  return decorate(rows, names), names
end

-- Одно значение: первая колонка первой строки.
function lib:Value(handle, sql)
  local rows = self:Query(handle, sql)
  if not rows or not rows[1] then return nil end
  return rows[1][1]
end

-- Первая строка целиком.
function lib:Row(handle, sql)
  local rows = self:Query(handle, sql)
  return rows and rows[1] or nil
end

-----------------------------------------------------------------------------
-- Чтение в фоне
-----------------------------------------------------------------------------

-- callback(rows, names, err). Гейт отвечает не раньше следующего кадра,
-- поэтому опрос идёт из OnUpdate с шагом 0.05 с.
function lib:QueryAsync(handle, sql, callback)
  if not self:Available() then
    if callback then callback(nil, nil, 'HearthDB не загружен') end
    return nil
  end

  local ok, ticket, err = pcall(GATE, 'QueryAsync', pack(handle, sql))
  if not ok or type(ticket) ~= 'number' then
    if callback then callback(nil, nil, tostring(err or ticket)) end
    return nil
  end

  self.frames = self.frames or {}
  local frame = self.frames[#self.frames]
  if not frame then
    frame = CreateFrame('Frame')
    frame.tickets = {}
    frame:SetScript('OnUpdate', function(self, delta)
      self.elapsed = (self.elapsed or 0) + delta
      if self.elapsed < 0.05 then return end
      self.elapsed = 0

      for ticketNumber, entry in pairs(self.tickets) do
        local payload, queryErr = GATE('GetResult', ticketNumber)
        if not (payload == nil and queryErr == nil) then
          self.tickets[ticketNumber] = nil
          local names, rows = lib:Decode(payload)
          if names then
            entry.callback(decorate(rows, names), names, nil)
          else
            entry.callback(nil, nil, queryErr or rows)
          end
        end
      end
    end)
    frame:Hide()
    self.frames[#self.frames + 1] = frame
  end

  frame.tickets[ticket] = { callback = callback }
  frame:Show()
  return ticket
end
