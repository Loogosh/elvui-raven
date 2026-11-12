-- RavenStat :: статы персонажа, вклад снаряжения и сравнение с целью.
--
-- Три части:
--   1. подсказка предмета — разница с надетым в том же слоте
--   2. /ravstat — сводка, вклад снаряжения, /ravstat target — сравнение с целью
--   3. всё пишется в Logs\RavenDebug.txt под меткой [stat]
--
-- Только проверенное на клиенте: GetItemStats, GetItemInfo, GetInventoryItemLink,
-- UnitStat, UnitArmor, UnitAttackPower, UnitRangedAttackPower, UnitDamage, GetCritChance,
-- GetRangedCritChance, UnitDefense, NotifyInspect, CanInspect.
--
-- Названия статов берутся из глобальных строк клиента (_G[key]) — они уже локализованы.
-- Именно поэтому в подсказке больше не появляется ITEM_MOD_..., как в первой версии:
-- раньше неизвестный ключ печатался как есть.

local E = unpack(ElvUI)
local R = E.Raven
local M = E:NewModule('RavenStat', 'AceEvent-3.0')

-- ---------------------------------------------------------------- язык
-- Подписи берём по языку клиента: ElvUI не переводит чужие аддоны, поэтому таблицу держим
-- свою. Ваш клиент английский — при ruRU подписи русские, иначе английские.
local CLIENT_LOCALE = GetLocale()

-- Язык подписей. Клиент английский, но ElvUI чужие строки не переводит, а названия статов
-- берёт из глобальных строк клиента — значит на английском клиенте они останутся
-- английскими. Поэтому язык выбирается настройкой: auto следует клиенту, ru/en задают явно.
local function currentLocale()
  local db = E.db and E.db.ravenStat
  local wanted = db and db.locale
  if wanted == 'ruRU' or wanted == 'enUS' then return wanted end
  return (STRINGS and STRINGS[CLIENT_LOCALE] and CLIENT_LOCALE) or 'enUS'
end
local STRINGS = {
  ruRU = {
    base = 'Основное', melee = 'Ближний и дальний бой', health = 'Здоровье и мана',
    spells = 'Заклинания', gear = 'Снаряжение', buffs = 'Бафы', talents = 'Таланты',
    strength = 'Сила', agility = 'Ловкость', intellect = 'Интеллект', spirit = 'Дух',
    stamina = 'Выносливость', armor = 'Броня', attackPower = 'Сила атаки',
    crit = 'Крит', critRanged = 'Крит дальний', dodge = 'Уклонение', parry = 'Парирование',
    damage = 'Урон', healthPoints = 'Здоровье', mana = 'Мана',
    critSchool = 'Крит %s', bonusHealing = 'Бонус лечения', bonusDamage = 'Бонус урона',
    empty = 'пусто', none = 'нет', worn = 'надето', noTarget = 'цели нет — сравнивать не с чем',
    notPlayer = 'цель не игрок', tooFar = 'цель слишком далеко',
    noStats = 'клиент не отдаёт статы этого игрока', waiting = 'данные осмотра ещё не пришли',
    noTalents = 'клиент не отдаёт таланты другого игрока',
    noResist = 'DLL не отдаёт сопротивления другого игрока',
    resist = 'Сопротивления', sets = 'Комплекты', holy = 'свет', fire = 'огонь', nature = 'природа',
    frost = 'лёд', shadow = 'тьма', arcane = 'тайная',
    comparing = 'сравнение с %s, ваши значения минус их',
  },
  enUS = {
    base = 'Base stats', melee = 'Melee and ranged', health = 'Health and mana',
    spells = 'Spells', gear = 'Equipped items', buffs = 'Buffs', talents = 'Talents',
    strength = 'Strength', agility = 'Agility', intellect = 'Intellect', spirit = 'Spirit',
    stamina = 'Stamina', armor = 'Armor', attackPower = 'Attack power',
    crit = 'Crit', critRanged = 'Ranged crit', dodge = 'Dodge', parry = 'Parry',
    damage = 'Damage', healthPoints = 'Health', mana = 'Mana',
    critSchool = '%s crit', bonusHealing = 'Bonus healing', bonusDamage = 'Bonus damage',
    empty = 'empty', none = 'none', worn = 'worn', noTarget = 'no target to compare with',
    notPlayer = 'target is not a player', tooFar = 'target is too far',
    noStats = 'the client does not expose this player stats',
    noTalents = 'the client does not expose another player talents',
    noResist = 'the DLL does not expose another player resistances',
    resist = 'Resistances', sets = 'Sets', holy = 'holy', fire = 'fire', nature = 'nature',
    frost = 'frost', shadow = 'shadow', arcane = 'arcane',
    waiting = 'inspect data has not arrived yet',
    comparing = 'compared with %s, yours minus theirs',
  },
}

local function L(key, ...)
  local table_ = STRINGS[currentLocale()] or STRINGS.enUS
  local text = table_[key] or STRINGS.enUS[key] or key
  if select('#', ...) > 0 then return format(text, ...) end
  return text
end
local _G = _G
local format, tonumber, pairs, sort = format, tonumber, pairs, sort
local GetItemStats, GetItemInfo = GetItemStats, GetItemInfo
local GetInventoryItemLink = GetInventoryItemLink
local UnitStat, UnitArmor = UnitStat, UnitArmor
local UnitAttackPower, UnitRangedAttackPower = UnitAttackPower, UnitRangedAttackPower
local UnitDamage, GetCritChance = UnitDamage, GetCritChance
local GetRangedCritChance, UnitDefense = GetRangedCritChance, UnitDefense
local UnitExists, UnitIsPlayer = UnitExists, UnitIsPlayer
local NotifyInspect, CanInspect, GetUnitName = NotifyInspect, CanInspect, GetUnitName

-- equipLoc → слоты экипировки
local SLOTS = {
  INVTYPE_HEAD = { 1 }, INVTYPE_NECK = { 2 }, INVTYPE_SHOULDER = { 3 },
  INVTYPE_BODY = { 4 }, INVTYPE_CHEST = { 5 }, INVTYPE_ROBE = { 5 },
  INVTYPE_WAIST = { 6 }, INVTYPE_LEGS = { 7 }, INVTYPE_FEET = { 8 },
  INVTYPE_WRIST = { 9 }, INVTYPE_HAND = { 10 }, INVTYPE_FINGER = { 11, 12 },
  INVTYPE_TRINKET = { 13, 14 }, INVTYPE_CLOAK = { 15 },
  INVTYPE_WEAPON = { 16, 17 }, INVTYPE_2HWEAPON = { 16 }, INVTYPE_WEAPONMAINHAND = { 16 },
  INVTYPE_WEAPONOFFHAND = { 17 }, INVTYPE_HOLDABLE = { 17 }, INVTYPE_SHIELD = { 17 },
  INVTYPE_RANGED = { 18 }, INVTYPE_RANGEDRIGHT = { 18 }, INVTYPE_THROWN = { 18 },
  INVTYPE_RELIC = { 18 }, INVTYPE_TABARD = { 19 },
}

-- Запасные подписи, если клиент не отдал глобальную строку. Глобальная приоритетнее:
-- она уже на языке клиента.
local LABELS = {
  ITEM_MOD_STRENGTH_SHORT = 'Сила',
  ITEM_MOD_AGILITY_SHORT = 'Ловкость',
  ITEM_MOD_INTELLECT_SHORT = 'Интеллект',
  ITEM_MOD_SPIRIT_SHORT = 'Дух',
  ITEM_MOD_STAMINA_SHORT = 'Выносливость',
  ITEM_MOD_ARMOR = 'Броня',
  ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 'Урон в секунду',
  ITEM_MOD_MANA = 'Мана',
  ITEM_MOD_HEALTH = 'Здоровье',
  ITEM_MOD_CRIT_RATING_SHORT = 'Крит',
  ITEM_MOD_HIT_RATING_SHORT = 'Меткость',
}

-- Порядок строк в подсказке: сначала то, что ищут глазами
local ORDER = {
  ITEM_MOD_STRENGTH_SHORT = 1, ITEM_MOD_AGILITY_SHORT = 2, ITEM_MOD_INTELLECT_SHORT = 3,
  ITEM_MOD_SPIRIT_SHORT = 4, ITEM_MOD_STAMINA_SHORT = 5,
  ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 6, ITEM_MOD_ARMOR = 7,
}

-- Порядок: сначала наша таблица, потом строка клиента. Иначе в русском интерфейсе
-- появляются английские 'Damage Per Second' из глобальных строк.
local function labelFor(key)
  if currentLocale() == 'ruRU' and LABELS[key] then return LABELS[key] end
  local global = _G[key]
  if type(global) == 'string' and global ~= '' then return tostring(global) end
  return LABELS[key]
end

-- Значения из GetItemStats бывают дробными: 45.555556058884 в подсказке — мусор.
local function formatValue(value)
  local number = tonumber(value) or 0
  if number == math.floor(number) then return tostring(number) end
  return format('%.1f', number)
end

local function statTable(link)
  if not link then return nil end
  return GetItemStats(link) or nil
end

local function sortedKeys(a, b)
  local oa, ob = ORDER[a] or 99, ORDER[b] or 99
  if oa ~= ob then return oa < ob end
  return a < b
end

local function colored(delta, text)
  local value = tonumber(delta)
  if not value then return nil end
  if value > 0 then return format('|cff40c040+%s %s|r', tostring(delta), text) end
  if value < 0 then return format('|cffff4040%s %s|r', tostring(delta), text) end
  return nil
end

-- ---------------------------------------------------------------- 1. подсказка
local compared = {}

function M:CompareItem(tooltip, link)
  if not link then return end
  local _, _, _, _, _, _, _, _, equipLoc = GetItemInfo(link)
  local slots = equipLoc and SLOTS[equipLoc]
  if not slots then return end

  local equippedLink
  for i = 1, #slots do
    local candidate = GetInventoryItemLink('player', slots[i])
    if candidate then equippedLink = candidate break end
  end
  if not equippedLink then return end

  local mine, worn = statTable(link) or {}, statTable(equippedLink) or {}

  local keys, seen = {}, {}
  for key in pairs(mine) do
    if labelFor(key) and not seen[key] then seen[key] = true keys[#keys + 1] = key end
  end
  for key in pairs(worn) do
    if labelFor(key) and not seen[key] then seen[key] = true keys[#keys + 1] = key end
  end
  sort(keys, sortedKeys)

  local shown = 0
  for i = 1, #keys do
    local key = keys[i]
    local delta = (tonumber(mine[key]) or 0) - (tonumber(worn[key]) or 0)
    if delta ~= 0 then
      tooltip:AddLine(colored(formatValue(delta), labelFor(key)), 1, 1, 1)
      shown = shown + 1
    end
  end

  if shown > 0 then
    tooltip:AddLine('|cff8c8c8c' .. L('worn') .. ': ' .. (GetItemInfo(equippedLink) or '?') .. '|r', 1, 1, 1)
    if R and not compared[link] then
      compared[link] = true
      R.Log('stat', 'сравнение: %s, строк %d, слот %s', link, shown, tostring(equipLoc))
    end
  end
end

-- ---------------------------------------------------------------- 2. данные
-- Сумма статов по надетому: вклад снаряжения без бафов и талантов.
function M:GearStats(unit)
  local total, count = {}, 0
  for slot = 1, 19 do
    local link = GetInventoryItemLink(unit or 'player', slot)
    if link then
      local stats = GetItemStats(link)
      if stats then
        count = count + 1
        for key, value in pairs(stats) do
          total[key] = (total[key] or 0) + (tonumber(value) or 0)
        end
      end
    end
  end
  return total, count
end

-- Порядок обязан совпадать с UnitStat: 1 сила, 2 ловкость, 3 выносливость, 4 интеллект,
-- 5 дух. Раньше здесь был другой порядок, и подписи с третьего индекса съезжали.
local STAT_NAMES = { L('strength'), L('agility'), L('stamina'), L('intellect'), L('spirit') }

function M:UnitStats(unit)
  unit = unit or 'player'
  local values = {}
  for i = 1, 5 do
    local _, effective = UnitStat(unit, i)
    values[i] = effective or 0
  end
  local _, armor = UnitArmor(unit)
  local attackPower = UnitAttackPower(unit)
  local rangedPower = UnitRangedAttackPower(unit)
  local minDamage, maxDamage = UnitDamage(unit)
  return {
    stats = values,
    armor = armor or 0,
    attackPower = attackPower or 0,
    rangedPower = rangedPower or 0,
    minDamage = minDamage,
    maxDamage = maxDamage,
    crit = GetCritChance and GetCritChance() or nil,
    rangedCrit = GetRangedCritChance and GetRangedCritChance() or nil,
    defense = UnitDefense and select(1, UnitDefense(unit)) or nil,
  }
end

local function out(text)
  print('|cff8c8c8cRavenStat|r: ' .. text)
  if R then R.Log('stat', '%s', text) end
end

function M:PrintSelf()
  local data = M:UnitStats('player')
  local parts = {}
  for i = 1, 5 do parts[i] = format('%s %d', STAT_NAMES[i], data.stats[i]) end
  out(table.concat(parts, ' · '))

  out(format('Броня %d · Сила атаки %d · Дальний бой %d', data.armor, data.attackPower, data.rangedPower))
  if data.minDamage and data.maxDamage then
    out(format('Урон %.1f–%.1f', data.minDamage, data.maxDamage))
  end

  local crit = {}
  if data.crit then crit[#crit + 1] = format('ближний %.2f%%', data.crit) end
  if data.rangedCrit then crit[#crit + 1] = format('дальний %.2f%%', data.rangedCrit) end
  if #crit > 0 then out('Крит: ' .. table.concat(crit, ' · ')) end

  -- вклад снаряжения
  local gear, count = M:GearStats('player')
  local keys = {}
  for key in pairs(gear) do
    if labelFor(key) then keys[#keys + 1] = key end
  end
  sort(keys, sortedKeys)

  local parts2 = {}
  for i = 1, math.min(#keys, 6) do
    local key = keys[i]
    parts2[#parts2 + 1] = format('%+d %s', gear[key], labelFor(key))
  end
  if #parts2 > 0 then
    out(format('Снаряжение (%d слотов): %s', count, table.concat(parts2, ' · ')))
  end
end

-- Сравнение с целью: запрос осмотра, ответ приходит событием INSPECT_READY.
function M:CompareWithTarget()
  if not UnitExists('target') then
    out(L('noTarget'))
    return
  end
  if not UnitIsPlayer('target') then
    out(L('notPlayer'))
    return
  end
  if not CanInspect('target') then
    out(L('tooFar'))
    return
  end

  M.pendingCompare = true
  if M.RequestInspect then
    M:RequestInspect('target')
  else
    NotifyInspect('target')
  end
  out('запросил осмотр цели, жду данные')
end

function M:PLAYER_TARGET_CHANGED()
  if M.EnsureFrameHooks then M:EnsureFrameHooks() end
end

function M:INSPECT_READY(event, guid)
  M.inspectReady = true

  -- Осмотр приходит (событие есть), но предметы по 'target' не читаются. Проверяем, каким
  -- токеном клиент реально отдаёт снаряжение осмотренного.
  if R then
    R.Log('stat', 'осмотр готов: guid %s, target guid %s', tostring(guid), tostring(UnitGUID('target')))
    local candidates = {
      { 'target', 'target' },
      { 'by name', UnitName('target') },
      { 'by guid', guid },
      { 'player', 'player' },
    }
    for i = 1, #candidates do
      local label, unit = candidates[i][1], candidates[i][2]
      local found = 0
      if unit then
        for slot = 1, 19 do
          if GetInventoryItemLink(unit, slot) then found = found + 1 end
        end
      end
      R.Log('stat', '  токен %s (%s): слотов %d', label, tostring(unit), found)
    end
  end

  -- кнопка «Статы» на окне осмотра: это событие приходит, когда окно уже создано
  if M.EnsureFrameHooks then M:EnsureFrameHooks() end

  -- окно показывает цель: после осмотра данных стало больше, перерисовать
  if M.RefreshWindow and M.window and M.window:IsShown() and M.unit == 'target' then
    M:RefreshWindow()
  end

  if not M.pendingCompare then return end
  M.pendingCompare = false

  local mine = M:UnitStats('player')
  local theirs = M:UnitStats('target')
  local name = GetUnitName('target', true) or 'цель'

  out('сравнение с ' .. name .. ', ваши значения минус их:')
  local parts = {}
  for i = 1, 5 do
    local delta = mine.stats[i] - theirs.stats[i]
    parts[i] = colored(delta, STAT_NAMES[i]) or format('%s %d (=)', STAT_NAMES[i], theirs.stats[i])
  end
  out(table.concat(parts, ' · '))

  local armorDelta = mine.armor - theirs.armor
  local apDelta = mine.attackPower - theirs.attackPower
  out(format('Броня %d %s · Сила атаки %d %s',
    theirs.armor, colored(armorDelta, '') or '', theirs.attackPower, colored(apDelta, '') or ''))
end

-- ---------------------------------------------------------------- сканер подсказок
-- GetItemStats на этом клиенте возвращает почти пустую таблицу (замерено: за девять
-- слотов только ITEM_MOD_DAMAGE_PER_SECOND_SHORT). Поэтому статы вещей читаем из текста
-- подсказки — тем же путём, что эталон, но через скрытый GameTooltip, а не копируя базу.
local scanner

local STAT_BY_NAME = {
  ['Strength'] = 'str', ['Сила'] = 'str',
  ['Agility'] = 'agi', ['Ловкость'] = 'agi',
  ['Stamina'] = 'sta', ['Выносливость'] = 'sta',
  ['Intellect'] = 'int', ['Интеллект'] = 'int',
  ['Spirit'] = 'spi', ['Дух'] = 'spi',
}

local function ensureScanner()
  if not scanner then
    scanner = CreateFrame('GameTooltip', 'RavenStatScanner', UIParent, 'GameTooltipTemplate')
    scanner:SetOwner(UIParent, 'ANCHOR_NONE')
  end
  return scanner
end

-- Возвращает список строк левой колонки подсказки предмета в слоте.
local function itemTooltipLines(unit, slot)
  local tip = ensureScanner()
  tip:ClearLines()
  local ok = pcall(tip.SetInventoryItem, tip, unit, slot)
  if not ok then return nil end

  local lines = {}
  for i = 1, tip:NumLines() do
    local left = _G['RavenStatScannerTextLeft' .. i]
    if left then
      local text = left:GetText()
      if text then lines[#lines + 1] = text end
    end
  end
  tip:ClearLines()
  return lines
end

-- Сумма статов по надетому из текста подсказок.
function M:ScannedGearStats(unit)
  unit = unit or 'player'
  local totals = { str = 0, agi = 0, sta = 0, int = 0, spi = 0, armor = 0 }
  local extras = {}
  M.scannedSets = {}
  local slots = 0

  for slot = 1, 19 do
    local link = GetInventoryItemLink(unit, slot)
    if link then
      slots = slots + 1
      local lines = itemTooltipLines(unit, slot)
      if lines then
        -- Граница чар: собственные Equip: строки предмета идут после Classes:/Requires Level
        local cut = #lines + 1
        for i = 1, #lines do
          local text = lines[i]
          if text:find('^Classes:') or text:find('^Requires Level')
            or text:find('^Требуется') or text:find('^Уровень') then
            cut = i
            break
          end
        end

        -- Комплект этой вещи: строка вида 'Bloodmail Regalia (1/5)'.
        -- Числа в скобках — сколько надето и сколько всего, их и показываем.
        local setName, have, total
        for i = 1, #lines do
          local name, count, sum = lines[i]:match('^(.-)%s*%((%d+)/(%d+)%)%s*$')
          if name and name ~= '' then
            setName, have, total = name, tonumber(count), tonumber(sum)
            break
          end
        end

        local effects = {}
        for i = 1, #lines do
          local text = lines[i]
          local value, statName = text:match('^%+(%d+)%s+(.+)$')
          local matched = false
          if value then
            local key = STAT_BY_NAME[statName]
            if key then
              totals[key] = totals[key] + tonumber(value)
              matched = true
            end
          else
            local armor = text:match('^(%d+)%s+Armor$')
            if armor then
              totals.armor = totals.armor + tonumber(armor)
              matched = true
            end
          end

          if not matched and i < cut and not text:find('^Equip:')
            and (text:find('%%') or text:lower():find('chance')) then
            effects[#effects + 1] = text
          end

          if setName then
            local need, body = text:match('^%((%d+)%)%s*(.+)$')
            if need and body then
              local entry = M.scannedSets[setName]
              if not entry then
                entry = { have = have or 0, total = total or 0, bonuses = {} }
                M.scannedSets[setName] = entry
              end
              local list = entry.bonuses
              local exists = false
              for k = 1, #list do
                if list[k].need == tonumber(need) then exists = true break end
              end
              if not exists then list[#list + 1] = { need = tonumber(need), text = body } end
            end
          end
        end

        if setName then
          local entry = M.scannedSets[setName]
          if not entry then
            entry = { have = 0, total = total or 0, bonuses = {} }
            M.scannedSets[setName] = entry
          end
          entry.have = math.max(entry.have or 0, have or 0)
          entry.total = math.max(entry.total or 0, total or 0)
        end

        if #effects > 0 then extras[slot] = effects end
      end
    end
  end
  M.scannedExtras = extras
  return totals, slots
end
-- ---------------------------------------------------------------- броня и сопротивления через DLL
-- Клиент не отдаёт сопротивления вообще, а броню для чужих — нулями. Зато DLL умеет
-- UnitResistN(<low>) -> ok, armor, holy, fire, nature, frost, shadow, arcane.
-- Юнит адресуется младшей частью GUID: UnitGUID("target"):match("(%x+)$").
function M:LowGuid(unit)
  local guid = UnitGUID(unit or 'player')
  if not guid then return nil end
  return string.match(guid, '(%x+)$')
end

function M:DllResist(unit)
  if not R or not R.Ready() then return nil end

  -- Для другого игрока DLL бесполезен, а вызовы могут быть дорогими: команда ищет объект
  -- в памяти. Поэтому чужого игрока не спрашиваем совсем.
  if UnitIsPlayer(unit) and not UnitIsUnit(unit, 'player') then return nil end

  -- Кэш на секунду: RefreshWindow вызывается на события, и без него DLL дёргается зря
  local now = GetTime()
  M.resistCache = M.resistCache or {}
  local cached = M.resistCache[unit]
  if cached and now - cached.time < 1 then return cached.value end

  local low = M:LowGuid(unit)
  if not low then return nil end

  local ok, armor, holy, fire, nature, frost, shadow, arcane = R.Call('UnitResistN', low)
  if not ok or ok == 0 then
    if R then R.Log('stat', 'UnitResistN(%s) не ответил: %s', tostring(low), tostring(ok)) end
    return nil
  end
  local result = {
    armor = tonumber(armor) or 0,
    holy = tonumber(holy) or 0,
    fire = tonumber(fire) or 0,
    nature = tonumber(nature) or 0,
    frost = tonumber(frost) or 0,
    shadow = tonumber(shadow) or 0,
    arcane = tonumber(arcane) or 0,
  }
  M.resistCache[unit] = { time = now, value = result }
  return result
end

-- ---------------------------------------------------------------- 3. строки для окна
-- Возвращает плоский список строк: подзаголовки и значения. Окно только рисует.
-- unit = 'player' — свои статы, 'target' — цель осмотра и разница с собой.
local SLOT_NAMES_BY_LOCALE = ({
  ruRU = {
    'Голова', 'Шея', 'Плечо', 'Рубашка', 'Грудь', 'Пояс', 'Ноги', 'Ступни', 'Запястья',
    'Кисти', 'Палец 1', 'Палец 2', 'Аксессуар 1', 'Аксессуар 2', 'Плащ',
    'Правая рука', 'Левая рука', 'Дальний бой', 'Табард',
  },
  enUS = {
    'Head', 'Neck', 'Shoulder', 'Shirt', 'Chest', 'Waist', 'Legs', 'Feet', 'Wrist',
    'Hands', 'Finger 1', 'Finger 2', 'Trinket 1', 'Trinket 2', 'Cloak',
    'Main hand', 'Off hand', 'Ranged', 'Tabard',
  },
})

local function slotName(index)
  local names = SLOT_NAMES_BY_LOCALE[currentLocale()] or SLOT_NAMES_BY_LOCALE.enUS
  return names[index] or index
end

local SCHOOL_NAMES_BY_LOCALE = ({
  ruRU = { 'Физика', 'Свет', 'Огонь', 'Природа', 'Лёд', 'Тьма', 'Тайная' },
  enUS = { 'Physical', 'Holy', 'Fire', 'Nature', 'Frost', 'Shadow', 'Arcane' },
})

local function schoolName(index)
  local names = SCHOOL_NAMES_BY_LOCALE[currentLocale()] or SCHOOL_NAMES_BY_LOCALE.enUS
  return names[index] or index
end

-- Разница «цель минус вы»: показываем только когда есть с чем сравнивать.
local function deltaText(theirs, mine)
  if not theirs or not mine or theirs == 0 or mine == 0 then return '' end
  local diff = theirs - mine
  if diff == 0 then return ' |cff8c8c8c(=)|r' end
  if diff > 0 then return format(' |cff40c040(%+d)|r', diff) end
  return format(' |cffff4040(%+d)|r', diff)
end

function M:BuildLines(groups, unit)
  unit = unit or 'player'
  local isTarget = unit ~= 'player'

  -- Клиент не всегда отдаёт статы и снаряжение по токену 'target'. Если по нему пусто,
  -- пробуем тот юнит, которым адресует окно осмотра.
  local readUnit = unit
  if isTarget then
    -- Осмотр адресуется своим юнитом: InspectFrame.unit. Если читать всегда 'target', то
    -- при смене цели окно остаётся с чужим именем и пустым списком.
    local alt = M.inspectUnit or (_G.InspectFrame and _G.InspectFrame.unit)
    if type(alt) == 'string' and alt ~= '' then readUnit = alt end
  end

  local out = {}
  local gearTotals = M:GearStats(readUnit)
  local data = M:UnitStats(readUnit)
  -- сканер запускаем всегда: для цели из него статы, для себя — эффекты чар в подсказках
  local scanned = select(1, M:ScannedGearStats(readUnit))
  local resist = M:DllResist(readUnit)

  local mineStats
  if isTarget then mineStats = M:UnitStats('player') end

  local function header(text) out[#out + 1] = { header = true, text = text } end
  local function row(text, good) out[#out + 1] = { text = text, good = good } end

  header(L('base'))
  if isTarget and (data.stats[1] or 0) == 0 and gearTotals.ITEM_MOD_STRENGTH_SHORT == nil then
    row('|cff8c8c8c' .. L('waiting') .. '|r')
  end
  local keys = { 'ITEM_MOD_STRENGTH_SHORT', 'ITEM_MOD_AGILITY_SHORT', 'ITEM_MOD_STAMINA_SHORT',
                 'ITEM_MOD_INTELLECT_SHORT', 'ITEM_MOD_SPIRIT_SHORT' }
  for i = 1, 5 do
    local gear = tonumber(gearTotals[keys[i]]) or 0
    if isTarget and scanned then
      local names = { 'str', 'agi', 'sta', 'int', 'spi' }
      gear = scanned[names[i]] or 0
    end
    local total = data.stats[i] or 0
    if isTarget then
      -- клиент не отдаёт UnitStat для чужого игрока (замерено: 0|0|0|0), но отдаёт его
      -- снаряжение — 18 слотов после осмотра. Считаем по вещам
      row(format('%s: %+s', STAT_NAMES[i], formatValue(gear)), gear ~= 0)
    else
      row(format('%s: +%s / %d', STAT_NAMES[i], formatValue(gear), total), gear > 0)
    end
  end
  -- Броня считается по всем надетым вещам: складываем строки '317 Armor' из подсказок.
  -- Единый путь для себя и для цели, DLL тут не нужен.
  local armorValue = (scanned and scanned.armor) or 0
  if armorValue == 0 then
    if resist and (resist.armor or 0) > 0 then
      armorValue = resist.armor
    elseif not isTarget then
      armorValue = data.armor or 0
    end
  end
  -- Ловкость добавляет по 2 брони за очко, поэтому сумма по предметам не равна итогу
  -- в окне персонажа. Показываем оба слагаемых, чтобы цифра сходилась с клиентом.
  local agility = 0
  if isTarget then
    agility = (scanned and scanned.agi) or 0
  else
    agility = data.stats[2] or 0
  end
  local agilityArmor = agility * 2

  if armorValue and armorValue > 0 then
    if agilityArmor > 0 then
      row(format('%s: %d (+%d) = %d', L('armor'), armorValue, agilityArmor, armorValue + agilityArmor))
    else
      row(format('%s: %d', L('armor'), armorValue))
    end
  else
    row('|cff8c8c8c' .. L('armor') .. ': ' .. L('noStats') .. '|r')
  end

  -- Сопротивления есть только через DLL: клиентский API их не отдаёт. Замерено: команды
  -- данных юнита работают для себя и для существ, но не для другого игрока — у его объекта
  -- другая vtable (08c8 против 1bf8 у себя и 40f0 у существа). Для чужого игрока DLL
  -- отвечает true с нулями, поэтому такие нули показывать нельзя.
  local otherPlayer = isTarget and UnitIsPlayer(readUnit) and not UnitIsUnit(readUnit, 'player')
  if resist and not otherPlayer then
    header(L('resist'))
    row(format('%s %d · %s %d · %s %d · %s %d · %s %d · %s %d',
      L('fire'), resist.fire, L('nature'), resist.nature, L('frost'), resist.frost,
      L('shadow'), resist.shadow, L('arcane'), resist.arcane, L('holy'), resist.holy))
  elseif otherPlayer then
    row('|cff8c8c8c' .. L('resist') .. ': ' .. L('noResist') .. '|r')
  end
  if not isTarget then
    header(L('melee'))
    row(format('%s: %d', L('attackPower'), data.attackPower))
  end
  if not isTarget then
    if data.crit then row(format('%s: %.2f%%', L('crit'), data.crit)) end
    if data.rangedCrit then row(format('%s: %.2f%%', L('critRanged'), data.rangedCrit)) end
    local dodge = GetDodgeChance and GetDodgeChance()
    local parry = GetParryChance and GetParryChance()
    if dodge then row(format('%s: %.2f%%', L('dodge'), dodge)) end
    if parry then row(format('%s: %.2f%%', L('parry'), parry)) end
  end
  if data.minDamage and data.maxDamage then
    row(format('%s: %.1f–%.1f', L('damage'), data.minDamage, data.maxDamage))
  end

  header(L('health'))
  row(format('%s: %d / %d', L('healthPoints'), UnitHealth(readUnit) or 0, UnitHealthMax(readUnit) or 0))
  row(format('%s: %d / %d', L('mana'), UnitPower(readUnit) or 0, UnitPowerMax(readUnit) or 0))

  if groups.spells and not isTarget then
    header(L('spells'))
    for school = 1, 7 do
      local chance = GetSpellCritChance and GetSpellCritChance(school)
      if chance then row(format('%s: %.2f%%', L('critSchool', schoolName(school)), chance)) end
    end
    local healing = GetSpellBonusHealing and GetSpellBonusHealing()
    if healing and healing > 0 then row(format('%s: +%d', L('bonusHealing'), healing)) end
    local damage = GetSpellBonusDamage and GetSpellBonusDamage(2)
    if damage and damage > 0 then row(format('%s: +%d', L('bonusDamage'), damage)) end
  end

  if groups.gear then
    header(L('gear'))
    local count = 0
    for slot = 1, 19 do
      local link = GetInventoryItemLink(readUnit, slot)
      if link then
        local name = GetItemInfo(link)
        -- номер зачарования во втором поле ссылки: item:47121:2657:...
        local enchantId = tonumber(string.match(link, 'item:%d+:(%d+)'))
        -- Чары показываем только для себя. Замерено: при осмотре другого игрока клиент
        -- не передаёт их ни в ссылке (все поля пустые), ни в подсказке (строки эффекта
        -- нет), поэтому у цели этой информации физически нет.
        local suffix = ''
        if not isTarget then
          local enchant = enchantId and enchantId > 0 and M.EnchantsById and M.EnchantsById[enchantId]
          if not enchant then
            local effects = M.scannedExtras and M.scannedExtras[slot]
            if effects and effects[1] then enchant = effects[1] end
          end
          if enchant then suffix = ' |cff40c040> ' .. tostring(enchant) .. '|r' end
        end
        row(format('%s: %s%s', slotName(slot), name or '?', suffix))
        count = count + 1
      end
    end
    if count == 0 then
      row(format('%s |cff8c8c8c(юнит %s, цель %s, осмотр готов: %s)|r', L('empty'),
        tostring(readUnit), tostring(UnitName('target')), tostring(M.inspectReady)))
    end
  end

  if groups.buffs then
    header(L('buffs'))
    local shown = 0
    for i = 1, 32 do
      local name = UnitBuff(readUnit, i)
      if not name then break end
      row(name)
      shown = shown + 1
      if shown >= 12 then break end
    end
    if shown == 0 then row(L('none')) end
  end

  if M.scannedSets then
    local names = {}
    for name in pairs(M.scannedSets) do names[#names + 1] = name end
    if #names > 0 then
      table.sort(names)
      header(L('sets'))
      for i = 1, #names do
        local name = names[i]
        local entry = M.scannedSets[name]
        row(format('%s |cff8c8c8c(%d/%d)|r', name, entry.have, entry.total))
        table.sort(entry.bonuses, function(a, b) return a.need < b.need end)
        for k = 1, #entry.bonuses do
          local bonus = entry.bonuses[k]
          local active = entry.have >= bonus.need
          local color = active and '|cff40c040' or '|cff8c8c8c'
          row(format('  %s(%d) %s|r', color, bonus.need, bonus.text))
        end
      end
    end
  end

  header(L('talents'))
  if isTarget then
    -- Замерено на 1.14.2: GetTalentTabInfo(tab, true) отдаёт pointsSpent 0, а
    -- GetTalentInfo(tab, i, true) — rank 0. Так же поступает LibClassicInspector: на клиентах
    -- 1.x он таланты осматриваемого не читает вовсе. Значит данных нет, и ноль печатать нельзя.
    row('|cff8c8c8c' .. L('noTalents') .. '|r')
  else
    local points, names, best, bestPoints = {}, {}, nil, 0
    for tab = 1, (GetNumTalentTabs() or 0) do
      -- замерено: у этого клиента вложенные очки это ТРЕТИЙ возврат
      local name, _, spent = GetTalentTabInfo(tab)
      points[#points + 1] = tostring(spent or 0)
      names[#names + 1] = name
      if (spent or 0) > bestPoints then
        bestPoints = spent or 0
        best = name
      end
    end
    local text = table.concat(points, '/')
    if best and bestPoints > 0 then text = text .. ' |cff8c8c8c(' .. tostring(best) .. ')|r' end
    row(text)
  end
  return out
end
-- ---------------------------------------------------------------- 3. жизненный цикл
function M:Initialize()
  if not E.db then return end
  E.db.ravenStat = E.db.ravenStat or {}
  local db = E.db.ravenStat
  if db.enabled == nil then db.enabled = true end
  if db.tooltip == nil then db.tooltip = true end
  if not db.enabled then return end

  if db.tooltip then
    GameTooltip:HookScript('OnTooltipSetItem', function(tooltip)
      local _, link = tooltip:GetItem()
      if link then M:CompareItem(tooltip, link) end
    end)
  end

  M:RegisterEvent('INSPECT_READY')

  if M.SetupHooks then M:SetupHooks() end

  SLASH_RAVENSTAT1 = '/ravstat'
  SlashCmdList['RAVENSTAT'] = function(input)
    input = (input or ''):lower()
    if input == 'diag' then
      M:Diag()
    elseif input == 'target' or input == 't' then
      M:CompareWithTarget()
    elseif input:match('^lang') then
      local value = input:match('^lang%s+(%a+)') or 'auto'
      local db = E.db and E.db.ravenStat
      if not db then return end
      if value == 'ru' or value == 'ruRU' then db.locale = 'ruRU'
      elseif value == 'en' or value == 'enUS' then db.locale = 'enUS'
      else db.locale = 'auto' end
      if M.RefreshWindow then M:RefreshWindow() end
      print('|cff8c8c8cRavenStat|r: язык ' .. tostring(db.locale))
    elseif input == 'chat' then
      M:PrintSelf()
    else
      M:ToggleWindow()
    end
  end

  if R then R.Log('stat', 'модуль включён (подсказка: %s)', db.tooltip and 'да' or 'нет') end
end

-- регистрация вызывается в конце Window.lua: к этому моменту определены функции окна,
-- а Initialize их использует

-- ---------------------------------------------------------------- диагностика
-- Один прогон печатает сырые возвраты всего, что нужно для окна: без этого приходится
-- угадывать, какой по счёту возврат содержит вложенные очки и отдаёт ли клиент снаряжение
-- осматриваемого игрока.
local function dumpReturns(label, fn, ...)
  local results = { pcall(fn, ...) }
  if not results[1] then
    if R then R.Log('diag', '%s -> ошибка: %s', label, tostring(results[2])) end
    return
  end
  local parts = {}
  for i = 2, math.min(#results, 10) do
    parts[#parts + 1] = tostring(results[i])
  end
  if R then R.Log('diag', '%s -> %s', label, table.concat(parts, ' | ')) end
end

function M:Diag()
  if not R then return end
  R.Log('diag', '--- старт диагностики ---')

  for tab = 1, math.min(GetNumTalentTabs() or 0, 3) do
    dumpReturns('GetTalentTabInfo(' .. tab .. ')', GetTalentTabInfo, tab)
  end
  dumpReturns('GetNumTalentTabs', GetNumTalentTabs)

  local units = { 'player', 'target' }
  if _G.InspectFrame and _G.InspectFrame.unit then units[#units + 1] = _G.InspectFrame.unit end
  R.Log('diag', 'InspectFrame.unit = %s', tostring(_G.InspectFrame and _G.InspectFrame.unit))

  for i = 1, #units do
    local unit = units[i]
    M.scannedSets = {}
  M.currentSetName = nil
  local slots = 0
    for slot = 1, 19 do
      if GetInventoryItemLink(unit, slot) then slots = slots + 1 end
    end
    dumpReturns('UnitStat(' .. unit .. ',1)', UnitStat, unit, 1)
    dumpReturns('UnitArmor(' .. unit .. ')', UnitArmor, unit)
    dumpReturns('UnitLevel(' .. unit .. ')', UnitLevel, unit)
    R.Log('diag', 'слотов с предметами у %s: %d', tostring(unit), slots)
  end

  -- какие ключи вообще отдаёт GetItemStats: от этого зависит, есть ли броня у цели
  local gear, count = M:GearStats('player')
  local keys = {}
  for key in pairs(gear) do keys[#keys + 1] = key end
  table.sort(keys)
  local parts = {}
  for i = 1, #keys do parts[#parts + 1] = format('%s=%d', keys[i], gear[keys[i]]) end
  R.Log('diag', 'GearStats(player), слотов %d: %s', count, table.concat(parts, ', '))

  -- разбор по слотам: видно, какие ключи отдаёт GetItemStats для каждой вещи
  for slot = 1, 19 do
    local link = GetInventoryItemLink('player', slot)
    if link then
      local name = GetItemInfo(link) or '?'
      local stats = GetItemStats(link)
      local parts2 = {}
      if stats then
        for key, value in pairs(stats) do parts2[#parts2 + 1] = format('%s=%s', key, tostring(value)) end
        table.sort(parts2)
      end
      R.Log('diag', 'слот %d %s: %s', slot, tostring(name), table.concat(parts2, ', '))
    end
  end

  -- чары: видно, есть ли номер в ссылке и нашлась ли запись в таблице
  R.Log('diag', 'таблица чар: %s записей', tostring(M.EnchantsById and (function() local n = 0 for _ in pairs(M.EnchantsById) do n = n + 1 end return n end)() or 0))
  for slot = 1, 19 do
    local link = GetInventoryItemLink('player', slot)
    if link then
      local enchantId = tonumber(string.match(link, 'item:%d+:(%d+)')) or 0
      local resolved = (enchantId > 0 and M.EnchantsById and M.EnchantsById[enchantId]) or 'нет'
      -- полная ссылка и все числовые поля: видно, где клиент хранит зачарование
      local fields = {}
      for value in string.gmatch(link, ':(%d+)') do fields[#fields + 1] = value end
      R.Log('diag', 'чары слот %d: номер %d -> %s | ссылка %s | поля %s',
        slot, enchantId, tostring(resolved), tostring(link), table.concat(fields, ','))
    end
  end

  -- таланты цели: все варианты вызова, чтобы увидеть, что реально отдаёт клиент
  if UnitExists('target') and UnitIsPlayer('target') then
    -- таланты цели проверить достаточно одним вызовом: на 1.x их не отдают
    dumpReturns('GetTalentTabInfo(1, true)', GetTalentTabInfo, 1, true)
    -- ссылки цели: есть ли в них номер чар
    for slot = 1, 19 do
      local link = GetInventoryItemLink('target', slot)
      if link then
        local fields = {}
        for value in string.gmatch(link, ':(%d*)') do fields[#fields + 1] = value end
        R.Log('diag', 'цель слот %d: %s | поля %s', slot, tostring(link), table.concat(fields, ','))
        if slot == 3 then
          local lines = itemTooltipLines('target', slot)
          if lines then
            for i = 1, math.min(#lines, 14) do
              R.Log('diag', '  строка %d: %s', i, tostring(lines[i]))
            end
          end
        end
      end
    end

    local scanned = select(1, M:ScannedGearStats('target'))
    R.Log('diag', 'сканер цели: сила %d ловк %d выносл %d инт %d дух %d броня %d',
      scanned.str, scanned.agi, scanned.sta, scanned.int, scanned.spi, scanned.armor)
  end
  -- DLL: проверяем UnitResistN на player и target, плюс соседние команды для сравнения
  for i = 1, 2 do
    local unit = (i == 1) and 'player' or 'target'
    if UnitExists(unit) then
      local low = M:LowGuid(unit)
      R.Log('diag', 'DLL %s: low=%s', unit, tostring(low))
      if low then
        R.Log('diag', '  UnitResistN(low)      -> %s', tostring(select(1, R.Call('UnitResistN', low))))
        R.Log('diag', '  UnitResistN(нижний)   -> %s', tostring(select(1, R.Call('UnitResistN', low:lower()))))
        R.Log('diag', '  UnitResistN(без нулей) -> %s', tostring(select(1, R.Call('UnitResistN', (low:gsub('^0+', ''))))))
        R.Log('diag', '  UnitResistN(токен)    -> %s', tostring(select(1, R.Call('UnitResistN', unit))))
        R.Log('diag', '  UnitHPN(токен)        -> %s', tostring(select(1, R.Call('UnitHPN', unit))))
        R.Log('diag', '  ObjByGuid(токен)      -> %s', tostring(select(1, R.Call('ObjByGuid', unit))))
        R.Log('diag', '  ObjByGuid(low)        -> %s', tostring(select(1, R.Call('ObjByGuid', low))))
        R.Log('diag', '  ResolveToken          -> %s', tostring(select(1, R.Call('ResolveToken', unit))))
      end
    end
  end

  R.Log('diag', '--- конец диагностики ---')
  print('|cff8c8c8cRavenStat|r: диагностика записана в Logs\RavenDebug.txt')
end