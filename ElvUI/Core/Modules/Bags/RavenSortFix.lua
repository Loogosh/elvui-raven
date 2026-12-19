-- ElvUI :: сортировка и состакивание для клиента 1.14.2 (Raven build)
--
-- Зачем этот файл
-- --------------
-- Родная сортировка ElvUI (Sort.lua) на этом клиенте не работает, а кнопки Stack
-- тащат за собой её очереди и таймеры. Здесь свой планировщик и свой исполнитель,
-- проверенные замерами на 1.14.2.
--
-- Что выяснено про клиент (замеры, не догадки):
--   1. GetItemFamily существует, но возвращает не битовую маску семейств, а номера
--      категорий: стрела=1, осколок души=3, трава=6, наложение=7, инженерия=8,
--      ключ=9, мясо=10, кожа=12, руда=13. band() с такой нумерацией бессмыслен:
--      руда (13) прошла бы в колчан (маска 3). Проверено: клиент руду в колчан НЕ пускает.
--      Поэтому семейства определяем по строкам class/subclass из GetItemInfo.
--   2. GetContainerItemQuestInfo отсутствует. Квестовость берём из класса "Quest":
--      GetItemInfo отдаёт его строкой, тултип до загрузки данных пуст.
--   3. Банк: BANK_CONTAINER = -1 (24 слота), банковские сумки — контейнеры 5..10
--      (слоты инвентаря 76..81). Их размеры и содержимое видны только при открытом
--      банке. KEYRING_CONTAINER = -2 (32 слота) — это связка ключей, в сортировке
--      не участвует.
--   4. Перемещения идут пачками: 48 пар PickupContainerItem в одном кадре проходят,
--      проверка курсора внутри пачки возвращает предмет при неудачном броске.
--      Опрос готовности — каждые 0.05 с, верхняя граница ожидания 0.3 с.
--
-- Публичный интерфейс
-- -------------------
--   scan(containers)            — снимок контейнеров (B:RavenScan для отладки)
--   B:RavenStack(scope[, to])   — слить неполные стопки; scope/to = 'bags' | 'bank'
--   B:RavenSortBags(scope)      — полная раскладка; scope = 'bags' (по умолчанию) | 'bank'
--   B:RavenSpecialtyFill(scope) — только состак + наполнить спец-сумки (stage 1)
--   B:RavenNeedsSpecialtyFill(scope) — есть свободный спецслот и кандидат
--   B:RavenOrderItems(items)    — сортировка списка предметов компаратором Raven
--   B:RavenIsBusy()             — идёт ли job
--   B:RavenSortDebug(scope)     — что в плане и почему
--   B:RavenSortTest()           — проверка планировщика на синтетических досках
--
-- Кнопки (перевешиваются на PLAYER_LOGIN):
--   сумки:  Sort → RavenSortBags('bags');            Stack → RavenStack('bags')
--           Shift+Stack → RavenStack('bags', 'bank')
--   банк:   Sort → RavenSortBags('bank');            Stack → RavenStack('bank')
--           Shift+Stack → RavenStack('bank', 'bags')
--
-- Порядок фаз сортировки:
--   A merge → C спец-сумки (наполнить + раскладка) → обычные:
--     B только ходы в пустые (+ сброс блокеров в хвост) → D свопы (лимит BATCH/2 за
--     волну плана; остаток добивает rebuild очереди). Спец-сумки ДО обычных: иначе
--     трава уезжает в пустой обычный слот и потом снова в Herb Bag (лишние ходы).
-- План на виртуальной доске; после провала пачки — пересчёт с живого scan.

local E = unpack(ElvUI)
local B = E:GetModule('Bags')

local band = bit.band
local tinsert = table.insert
local sort = table.sort
local min = math.min
local format = string.format
local GetContainerItemLink = GetContainerItemLink
local GetContainerItemInfo = GetContainerItemInfo
local GetContainerNumSlots = GetContainerNumSlots
local GetInventoryItemLink = GetInventoryItemLink
local ContainerIDToInventoryID = ContainerIDToInventoryID
local GetItemInfo = GetItemInfo
local PickupContainerItem = PickupContainerItem
local GetCursorInfo = GetCursorInfo
local C_Timer = C_Timer

-- Контейнеры
local BACKPACK = 0
local BANK = BANK_CONTAINER or -1            -- -1
local BAG_SLOTS = NUM_BAG_SLOTS or 4         -- надетые сумки 1..4
local BANK_BAG_FIRST = BAG_SLOTS + 1         -- 5
local BANK_BAG_LAST = BANK_BAG_FIRST + 5     -- 10, как B.BankFrame.BagIDs

-- Тайминги (замерены на 1.14.2)
local BATCH = 48
local WAIT = 0.15 -- was 0.3; landed check usually finishes on first POLL
local POLL = 0.03
local MAX_STALLS = 25
-- After a batch, link may already match while locked is still true. Next Pickup
-- on a soft-locked slot can hard-lock until /reload (any item, not bag-class).
local UNLOCK_POLL = 0.05
local UNLOCK_WAIT = 1.5

-- Банк обрабатывает взятие не в том же кадре: замерено — ход «взял и бросил» в одном
-- кадре отменяется и предмет возвращается, а с паузой 0.05 с проходит. Поэтому ходы,
-- затрагивающие банк, идут по одному с паузой между взятием и броском.
local BANK_DROP_DELAY = 0.1

local function log(text)
  local gate = _G.RavenEraGate
  if gate then
    pcall(gate, 'AppendFile', 'Logs\\RavenDebug.txt' .. string.char(1) ..
      date('%H:%M:%S') .. ' [sort] ' .. text .. '\n')
  end
end

-- ---------------------------------------------------------------- семейства
-- Флаги WoW: их понимает и сам ElvUI, и наши маски сумок.
local F = {
  ARROWS = 1, BULLETS = 2, SOUL_SHARDS = 4, LEATHERWORKING = 8, INSCRIPTION = 16,
  HERBS = 32, ENCHANTING = 64, ENGINEERING = 128, KEYS = 256, GEMS = 512, MINING = 1024,
}

-- Сумка → маска того, что она принимает. Строки, потому что classID/subID на этом
-- клиенте — строки ("Quiver", "Herb Bag", ...). Колчан — только стрелы, подсумок
-- (Ammo Pouch) — только пули; профессии — по подклассу сумки.
local BAG_BY_CLASS = {
  ['Quiver'] = F.ARROWS,
  ['Ammo Pouch'] = F.BULLETS,
}

local BAG_BY_SUBCLASS = {
  ['Bag'] = 0,
  ['Quiver'] = F.ARROWS,
  ['Ammo Pouch'] = F.BULLETS,
  ['Soul Bag'] = F.SOUL_SHARDS,
  ['Herb Bag'] = F.HERBS,
  ['Enchanting Bag'] = F.ENCHANTING,
  ['Engineering Bag'] = F.ENGINEERING,
  ['Gem Bag'] = F.GEMS,
  ['Mining Bag'] = F.MINING,
  ['Leatherworking Bag'] = F.LEATHERWORKING,
  ['Inscription Bag'] = F.INSCRIPTION,
}

-- Предмет → к какому семейству он относится. 0 — обычная сумка (или неизвестно).
local ITEM_BY_SUBCLASS = {
  ['Arrow'] = F.ARROWS,
  ['Bullet'] = F.BULLETS,
  ['Soul Shard'] = F.SOUL_SHARDS,
}

-- Родной GetItemFamily на этом клиенте отдаёт НОМЕР КАТЕГОРИИ, а не битовую маску
-- (замерено: стрела=1, осколок души=3, трава=6, наложение=7, инженерия=8, ключ=9,
-- кожа=12, руда=13). Для профессий это единственный способ отличить траву от руды:
-- class/subclass у всех "Trade Goods/Trade Goods". Мясо (10) и прочее без сумок — 0.
local NATIVE_FAMILY = {
  [1] = F.ARROWS,
  [2] = F.BULLETS,
  [3] = F.SOUL_SHARDS,
  [6] = F.HERBS,
  [7] = F.ENCHANTING,
  [8] = F.ENGINEERING,
  [9] = F.KEYS,
  [12] = F.LEATHERWORKING,
  [13] = F.MINING,
}

local function itemFamily(link)
  if type(link) ~= 'string' then return 0 end
  local _, _, _, _, _, classID, subID = GetItemInfo(link)
  if type(classID) ~= 'string' then return 0 end
  local bySub = ITEM_BY_SUBCLASS[subID or '']
  if bySub then return bySub end
  if classID == 'Gem' then return F.GEMS end
  if classID == 'Key' then return F.KEYS end

  if type(GetItemFamily) == 'function' then
    local native = GetItemFamily(link)
    local mapped = NATIVE_FAMILY[native]
    if mapped then return mapped end
  end
  return 0
end

-- Числовые class/subclass контейнеров (GetItemInfo на Raven часто отдаёт числа,
-- пока строковый кэш не прогрет — тогда старый путь возвращал 0 и колчан
-- попадал в общий пул виртуального рюкзака).
-- class 11 = Quiver; class 1 = Container (subclass > 0 = спецсумка).
local BAG_BY_CLASS_NUM = {
  [11] = { -- Quiver / Ammo Pouch
    [0] = F.ARROWS,
    [1] = F.ARROWS,
    [2] = F.ARROWS,  -- Quiver
    [3] = F.BULLETS, -- Ammo Pouch
  },
  [1] = { -- Container subclasses
    [1] = F.SOUL_SHARDS,
    [2] = F.HERBS,
    [3] = F.ENCHANTING,
    [4] = F.ENGINEERING,
    [5] = F.GEMS,
    [6] = F.MINING,
    [7] = F.LEATHERWORKING,
    [8] = F.INSCRIPTION,
  },
}

-- Sticky: пока на слоте тот же itemID, не роняем маску в 0 из‑за холодного GetItemInfo.
local bagFamilyCache = {} -- bag → { itemID, mask }

local function bagFamilyFromInfo(classID, subID, subName)
  -- Подкласс строкой первым: "Ammo Pouch" при классе "Quiver".
  if type(subID) == 'string' then
    local bySub = BAG_BY_SUBCLASS[subID]
    if bySub then return bySub end
  end
  if type(subName) == 'string' then
    local bySub = BAG_BY_SUBCLASS[subName]
    if bySub then return bySub end
  end
  if type(classID) == 'string' then
    local byClass = BAG_BY_CLASS[classID]
    if byClass then return byClass end
  end
  local cn, sn = tonumber(classID), tonumber(subID) or 0
  local byNum = cn and BAG_BY_CLASS_NUM[cn]
  if byNum then
    local mask = byNum[sn]
    if mask then return mask end
    -- Неизвестный subclass колчана — всё равно не обычная сумка.
    if cn == 11 then return F.ARROWS end
  end
  return 0
end

-- Маска контейнера. 0 — обычная сумка (рюкзак, банк, обычные сумки и банковские сумки).
local function bagFamily(bag)
  if bag == BACKPACK or bag == BANK then return 0 end
  local ok, inv = pcall(ContainerIDToInventoryID, bag)
  if not ok or not inv then
    local cached = bagFamilyCache[bag]
    return cached and cached.mask or 0
  end
  local link = GetInventoryItemLink('player', inv)
  if type(link) ~= 'string' then
    bagFamilyCache[bag] = nil
    return 0
  end
  local itemID = tonumber(link:match('item:(%d+)'))
  local _, _, _, _, _, classID, subID = GetItemInfo(link)
  local subName
  -- GetItemInfoInstant всегда знает subclass-имя и числа, даже когда GetItemInfo холодный.
  if itemID and type(GetItemInfoInstant) == 'function' then
    local _, _, instantSub, _, _, iClass, iSub = GetItemInfoInstant(itemID)
    subName = instantSub
    if classID == nil then classID = iClass end
    if subID == nil then subID = iSub end
  end
  local mask = bagFamilyFromInfo(classID, subID, subName)
  local cached = bagFamilyCache[bag]
  if mask == 0 and cached and cached.itemID == itemID and cached.mask ~= 0 then
    -- Не сбрасываем спецмаску на том же колчане/сумке при глюке кэша.
    return cached.mask
  end
  bagFamilyCache[bag] = { itemID = itemID, mask = mask }
  return mask
end

local function fits(family, mask)
  if mask == 0 then return true end
  if family == 0 then return false end
  return band(family, mask) ~= 0
end

-- Отказы клиента по паре «предмет + маска сумки»: если бросок в спец-сумку не прошёл,
-- запоминаем и больше этот предмет туда не планируем (семейства профессий угадываются
-- по номерам категорий, и одна ошибка не должна крутить сортировку).
local familyReject = {}

local function canGoIn(item, mask)
  if mask == 0 then return true end
  if item.family == 0 then return false end
  if band(item.family, mask) == 0 then return false end
  return not familyReject[(item.itemID or 0) .. ':' .. mask]
end

local function itemID(link)
  if type(link) ~= 'string' then return nil end
  return tonumber(link:match('item:(%d+)'))
end

-- ---------------------------------------------------------------- обзор
-- scan(containers) — единственная точка чтения сумок. Принимает список id контейнеров,
-- чтобы сумки, банк и точечные контейнеры обходились одним и тем же кодом.
local function scan(containers)
  local bags, list = {}, {}
  for _, bag in ipairs(containers or {}) do
    if not bags[bag] then
      local slots = GetContainerNumSlots(bag) or 0
      if slots > 0 then
        local info = { bag = bag, mask = bagFamily(bag), items = {}, free = {}, slots = {} }
        for slot = 1, slots do
          info.slots[#info.slots + 1] = slot
          local link = GetContainerItemLink(bag, slot)
          if link then
            local _, count, locked = GetContainerItemInfo(bag, slot)
            local name, _, quality, _, _, classID, subID, maxStack = GetItemInfo(link)
            info.items[#info.items + 1] = {
              bag = bag, slot = slot, link = link, itemID = itemID(link),
              name = name or (link:match('%[(.-)%]') or '?'),
              count = tonumber(count) or 0,
              maxStack = tonumber(maxStack) or 1,
              locked = locked and true or false,
              quality = tonumber(quality) or 0,
              class = tostring(classID or ''),
              subclass = tostring(subID or ''),
              -- Квестовость — по классу предмета: GetContainerItemQuestInfo нет.
              quest = (tostring(classID or '') == 'Quest'),
              family = itemFamily(link),
            }
          else
            info.free[#info.free + 1] = slot
          end
        end
        bags[bag] = info
        list[#list + 1] = bag
      end
    end
  end
  return bags, list
end

-- Список контейнеров области. Сумки всегда включают рюкзак; банк — BANK_CONTAINER
-- и только те банковские сумки, что реально куплены (у них есть слоты).
local function containerList(scope)
  local list = {}
  if scope == 'bank' then
    list[#list + 1] = BANK
    for bag = BANK_BAG_FIRST, BANK_BAG_LAST do
      if (GetContainerNumSlots(bag) or 0) > 0 then list[#list + 1] = bag end
    end
  else
    list[#list + 1] = BACKPACK
    for bag = 1, BAG_SLOTS do
      if (GetContainerNumSlots(bag) or 0) > 0 then list[#list + 1] = bag end
    end
  end
  return list
end

local function bankOpen()
  local blizzard = _G.BankFrame
  if blizzard and blizzard:IsShown() then return true end
  local elv = B.BankFrame
  return (elv and elv:IsShown()) and true or false
end

-- Контейнер банка: основной -1 и купленные банковские сумки 5..10.
local function isBankContainer(bag)
  return bag == BANK or (bag >= BANK_BAG_FIRST and bag <= BANK_BAG_LAST)
end

-- ---------------------------------------------------------------- порядок
-- Hearthstone при любом направлении остаётся в первом слоте.
local HEARTHSTONE = 'Hearthstone'

-- Строгий порядок: -1 / 0 / 1. Булево «not» при развороте ломает строгость,
-- и два предмета начинают меняться местами бесконечно.
local function compareItems(a, b)
  -- 1. Hearthstone всегда первый
  local ah = (a.name == HEARTHSTONE) and 1 or 0
  local bh = (b.name == HEARTHSTONE) and 1 or 0
  if ah ~= bh then return ah > bh and -1 or 1 end

  -- 2. Квестовые — сразу после камня
  if a.quest ~= b.quest then return a.quest and -1 or 1 end

  -- 3. Качество: эпики, синие, зелёные, белые, серые
  if a.quality ~= b.quality then return a.quality > b.quality and -1 or 1 end

  -- 4-5. Внутри качества — класс и подкласс: химия к химии, еда к еде
  if a.class ~= b.class then return a.class < b.class and -1 or 1 end
  if a.subclass ~= b.subclass then return a.subclass < b.subclass and -1 or 1 end

  -- 6. Имя, количество, id, ссылка — чтобы порядок был строгим и без качелей
  if a.name ~= b.name then return a.name < b.name and -1 or 1 end
  if a.count ~= b.count then return a.count > b.count and -1 or 1 end
  if a.itemID ~= b.itemID then return (a.itemID or 0) < (b.itemID or 0) and -1 or 1 end
  if a.link ~= b.link then return (a.link or '') < (b.link or '') and -1 or 1 end
  return 0
end

local function desiredOrder(items)
  sort(items, function(a, b) return compareItems(a, b) < 0 end)
  return items
end

local function reverseList(list)
  local flipped = {}
  for i = #list, 1, -1 do flipped[#flipped + 1] = list[i] end
  return flipped
end

-- ---------------------------------------------------------------- виртуальная доска
-- Ключ слота: bag * 1000 + slot. Для банка bag = -1, поэтому ключи отрицательные —
-- это нормально, таблица с ними работает.
local function slotKey(bag, slot) return bag * 1000 + slot end
local function slotBag(key) return math.floor(key / 1000) end
local function slotNum(key) return key % 1000 end

local function newBoard(bags, list)
  local board, items = {}, {}
  for _, bag in ipairs(list) do
    local info = bags[bag]
    for _, item in ipairs(info.items) do
      board[slotKey(bag, item.slot)] = item
      items[#items + 1] = item
    end
  end
  return board, items
end

-- Обмен на доске: предмет moving встаёт в toKey, вытесненный уезжает в fromKey.
-- Слоты в самих предметах обновляем — иначе следующие ходы ссылаются на старые места.
local function swapOnBoard(board, fromKey, toKey, moving)
  local displaced = board[toKey]
  board[toKey] = moving
  moving.bag, moving.slot = slotBag(toKey), slotNum(toKey)
  board[fromKey] = displaced
  if displaced then displaced.bag, displaced.slot = slotBag(fromKey), slotNum(fromKey) end
end

-- Поставить want в слот targetKey и записать ход (если он нужен).
-- Учитывает поведение клиента: одинаковые стопки он СЛИВАЕТ, а не меняет местами,
-- поэтому доска обновляется слиянием, а не обменом. Эквивалентные стопки (тот же
-- предмет и то же количество) просто меняем местами на доске: ход не нужен, но
-- ссылки на объекты должны остаться согласованными — иначе план теряет слот.
local function placeOnBoard(board, moves, want, targetKey, why)
  -- Занятый (locked) предмет не трогаем: клиент его не отдаст, а план встанет.
  -- Это нормальное «в полёте» (только что взяли/сбросили) — следующий проход доберёт.
  if want.locked then return false end

  local targetItem = board[targetKey]
  if targetItem == want then return false end
  if targetItem and targetItem.locked then return false end

  local fromKey = slotKey(want.bag, want.slot)
  if board[fromKey] ~= want then
    for key, item in pairs(board) do
      if item == want then fromKey = key break end
    end
  end
  if board[fromKey] ~= want then return false end

  -- Same itemID: never emit a client move just to reorder by stack size (churn).
  -- Equal counts → board-only identity swap. Unequal → leave physical stacks as-is
  -- (atDest treats same id as satisfied). Hole-filling is empty-phase / repairPacking,
  -- not a same-id swap (L-74: soft-swap + later empty move desynced the board).
  if targetItem and targetItem.itemID and targetItem.itemID == want.itemID then
    if targetItem.count == want.count then
      board[targetKey], board[fromKey] = want, targetItem
      want.bag, want.slot = slotBag(targetKey), slotNum(targetKey)
      targetItem.bag, targetItem.slot = slotBag(fromKey), slotNum(fromKey)
    end
    return false
  end

  moves[#moves + 1] = { fromBag = want.bag, fromSlot = want.slot,
                        toBag = slotBag(targetKey), toSlot = slotNum(targetKey),
                        link = want.link, why = why, empty = (targetItem == nil) }
  swapOnBoard(board, fromKey, targetKey, want)
  return true
end

-- ---------------------------------------------------------------- планировщик
-- 0. Состакивание. Клиент при переносе стопки на такую же сливает её до максимума,
-- остаток остаётся в источнике. Моделируем именно слияние, а не обмен: иначе доска
-- не меняется и цикл вечный (это и вешало игру раньше).
local function planMerges(bags, list, board, items, moves)
  local byItem = {}
  for _, item in ipairs(items) do
    if board[slotKey(item.bag, item.slot)] == item and item.itemID then
      local group = byItem[item.itemID]
      if not group then group = {}; byItem[item.itemID] = group end
      group[#group + 1] = item
    end
  end

  for _, group in pairs(byItem) do
    if #group > 1 then
      while true do
        local target, source
        for _, item in ipairs(group) do
          if not item.locked and board[slotKey(item.bag, item.slot)] == item and item.count > 0
             and item.count < item.maxStack and (not target or item.count > target.count) then
            target = item
          end
        end
        if target then
          for _, item in ipairs(group) do
            if item ~= target and not item.locked and board[slotKey(item.bag, item.slot)] == item
               and item.count > 0 and item.count < item.maxStack
               and (not source or item.count < source.count) then
              source = item
            end
          end
        end
        if not target or not source then break end

        local room = target.maxStack - target.count
        local moved = min(source.count, room)
        if moved <= 0 then break end

        moves[#moves + 1] = { fromBag = source.bag, fromSlot = source.slot,
                              toBag = target.bag, toSlot = target.slot,
                              link = source.link, why = 'состакать' }
        target.count = target.count + moved
        source.count = source.count - moved
        if source.count <= 0 then board[slotKey(source.bag, source.slot)] = nil end
      end
    end
  end
end

-- 1. Специализированные сумки: занять пустые слоты подходящими предметами.
local function planSpecialty(bags, list, board, items, moves)
  for _, bag in ipairs(list) do
    local info = bags[bag]
    if info.mask ~= 0 then
      for _, slot in ipairs(info.free) do
        local toKey = slotKey(bag, slot)
        local found
        if not board[toKey] then
          for _, item in ipairs(items) do
            if board[slotKey(item.bag, item.slot)] == item and item.bag ~= bag
               and not item.locked and canGoIn(item, info.mask) then
              found = item
              break
            end
          end
        end
        if not found then break end

        moves[#moves + 1] = { fromBag = found.bag, fromSlot = found.slot,
                              toBag = bag, toSlot = slot, link = found.link,
                              why = 'в спец-сумку' }
        swapOnBoard(board, slotKey(found.bag, found.slot), toKey, found)
      end
    end
  end
end

-- Ключ предмета на доске (после обменов bag/slot в объекте может отставать).
local function findOnBoard(board, item)
  local key = slotKey(item.bag, item.slot)
  if board[key] == item then return key end
  for k, v in pairs(board) do
    if v == item then return k end
  end
  return nil
end

-- Ход только в пустой слот (сброс в буфер / возврат на место).
local function moveToEmpty(board, moves, item, toKey, why)
  if not item or item.locked or board[toKey] then return false end
  local fromKey = findOnBoard(board, item)
  if not fromKey or board[fromKey] ~= item then return false end
  moves[#moves + 1] = { fromBag = item.bag, fromSlot = item.slot,
                        toBag = slotBag(toKey), toSlot = slotNum(toKey),
                        link = item.link, why = why, empty = true }
  board[toKey] = item
  board[fromKey] = nil
  item.bag, item.slot = slotBag(toKey), slotNum(toKey)
  return true
end

-- After layout: force items into slots[1..#items] with no gaps (safety net).
local function repairPacking(board, moves, items, slots, why)
  if #items == 0 or #slots == 0 then return end
  for i = 1, #items do
    local want = items[i]
    local target = slots[i]
    if want and target and board[target] ~= want and not want.locked then
      placeOnBoard(board, moves, want, target, why)
    end
  end
  for i = 1, #items do
    local target = slots[i]
    if target and not board[target] then
      for j = #slots, i + 1, -1 do
        local key = slots[j]
        local it = key and board[key]
        if it and not it.locked then
          moveToEmpty(board, moves, it, target, 'уплотнить')
          break
        end
      end
    end
  end
end

-- Прямая раскладка: каждый слот получает свой предмет (обмен / ход в пустой).
local function planLayoutDirect(board, moves, items, slots, whyPlace)
  for i = 1, #items do
    placeOnBoard(board, moves, items[i], slots[i], whyPlace)
  end
  repairPacking(board, moves, items, slots, whyPlace)
end

local function layoutDestMaps(items, slots)
  local destKey, bufferKeys, isBuffer = {}, {}, {}
  for i = 1, #items do destKey[items[i]] = slots[i] end
  for i = #items + 1, #slots do
    bufferKeys[#bufferKeys + 1] = slots[i]
    isBuffer[slots[i]] = true
  end
  return destKey, bufferKeys, isBuffer
end

local function atDestKey(board, destKey, item)
  local target = destKey[item]
  if not target then return true end
  if findOnBoard(board, item) == target then return true end
  local occ = board[target]
  -- Same itemID already occupies the slot → good enough (no count reshuffle).
  return occ and item.itemID and occ.itemID == item.itemID
end

local function settleEquivalentCounts(board, destKey)
  for item, target in pairs(destKey) do
    local occ = board[target]
    if occ and occ ~= item and item.itemID and occ.itemID == item.itemID
       and occ.count == item.count then
      local fromKey = findOnBoard(board, item)
      if fromKey and fromKey ~= target then
        board[target], board[fromKey] = item, occ
        item.bag, item.slot = slotBag(target), slotNum(target)
        occ.bag, occ.slot = slotBag(fromKey), slotNum(fromKey)
      end
    end
  end
end

-- Phase B: only empty destinations (+ dump blockers into free tail slots).
local function planLayoutEmptyOnly(board, moves, items, slots, whyPlace, whyBuf)
  local destKey, bufferKeys, isBuffer = layoutDestMaps(items, slots)
  for _ = 1, (#slots + 1) * 4 do
    settleEquivalentCounts(board, destKey)
    local progressed = false

    for item, target in pairs(destKey) do
      if not item.locked and not atDestKey(board, destKey, item) and not board[target] then
        if moveToEmpty(board, moves, item, target, whyPlace) then progressed = true end
      end
    end

    local freeBuf = {}
    for _, bk in ipairs(bufferKeys) do
      if not board[bk] then freeBuf[#freeBuf + 1] = bk end
    end
    local fi = 1
    for item, target in pairs(destKey) do
      local occ = board[target]
      if occ and occ ~= item and not occ.locked and destKey[occ] ~= target
         and not atDestKey(board, destKey, occ) and freeBuf[fi] then
        if moveToEmpty(board, moves, occ, freeBuf[fi], whyBuf) then
          fi = fi + 1
          progressed = true
        end
      end
    end

    -- Also dump misplaced field items into buffers to free their slots for later empties.
    if fi <= #freeBuf then
      for item in pairs(destKey) do
        if fi > #freeBuf then break end
        if not item.locked and not atDestKey(board, destKey, item) then
          local key = findOnBoard(board, item)
          if key and not isBuffer[key] and board[destKey[item]] then
            if moveToEmpty(board, moves, item, freeBuf[fi], whyBuf) then
              fi = fi + 1
              progressed = true
            end
          end
        end
      end
    end

    if not progressed then break end
  end
end

-- Phase D: swaps only, capped (Guda-style maxSwaps = floor(BATCH/2)).
-- Remaining disorder is left for the next rebuildQueue wave after this batch runs.
local function planLayoutSwapsCapped(board, moves, items, slots, whyPlace, maxSwaps)
  local destKey = layoutDestMaps(items, slots)
  local swaps = 0
  maxSwaps = maxSwaps or math.max(1, math.floor(BATCH / 2))
  for _ = 1, (#items + 1) * 2 do
    if swaps >= maxSwaps then break end
    settleEquivalentCounts(board, destKey)
    local progressed = false
    for i = 1, #items do
      if swaps >= maxSwaps then break end
      local want = items[i]
      if want and not want.locked and not atDestKey(board, destKey, want) then
        local nBefore = #moves
        if placeOnBoard(board, moves, want, slots[i], whyPlace) then
          local m = moves[#moves]
          if m and not m.empty then swaps = swaps + 1 end
          progressed = true
        elseif #moves == nBefore then
          -- soft noop or failed
        else
          progressed = true
        end
      end
    end
    if not progressed then break end
  end
end

-- Preferred layout: B empty-first, then D capped swaps, then pack holes with empties.
local function planLayoutPhased(board, moves, items, slots, whyPlace, whyBuf)
  planLayoutEmptyOnly(board, moves, items, slots, whyPlace, whyBuf)
  planLayoutSwapsCapped(board, moves, items, slots, whyPlace, math.max(1, math.floor(BATCH / 2)))
  -- Empty-only packing (no new uncapped swap storm).
  for i = 1, #items do
    local target = slots[i]
    if target and not board[target] then
      for j = #slots, i + 1, -1 do
        local it = board[slots[j]]
        if it and not it.locked then
          moveToEmpty(board, moves, it, target, 'уплотнить')
          break
        end
      end
    end
  end
end

-- Раскладка через хвост-буферы: сброс блока → возврат на финалы (legacy candidate).
local function planLayoutWithBuffers(board, moves, items, slots, whyPlace, whyBuf)
  local destKey, bufferKeys, isBuffer = layoutDestMaps(items, slots)

  for _ = 1, (#slots + 1) * 4 do
    settleEquivalentCounts(board, destKey)

    local pending = false
    for item in pairs(destKey) do
      if not atDestKey(board, destKey, item) then pending = true break end
    end
    if not pending then break end

    local field = {}
    for item in pairs(destKey) do
      if not item.locked and not atDestKey(board, destKey, item) then
        local key = findOnBoard(board, item)
        if key and not isBuffer[key] then field[#field + 1] = item end
      end
    end
    local freeBuf = {}
    for _, bk in ipairs(bufferKeys) do
      if not board[bk] then freeBuf[#freeBuf + 1] = bk end
    end

    local dumped = 0
    for i = 1, min(#field, #freeBuf) do
      if moveToEmpty(board, moves, field[i], freeBuf[i], whyBuf) then
        dumped = dumped + 1
      end
    end

    local placed = 0
    for item, target in pairs(destKey) do
      if not item.locked and not atDestKey(board, destKey, item) and not board[target] then
        if moveToEmpty(board, moves, item, target, whyPlace) then
          placed = placed + 1
        end
      end
    end

    if dumped == 0 and placed == 0 then
      local progressed = false
      for i = 1, #items do
        if placeOnBoard(board, moves, items[i], slots[i], whyPlace) then
          progressed = true
          break
        end
      end
      if not progressed then break end
    end
  end
  repairPacking(board, moves, items, slots, whyPlace)
end

-- Оценка числа раундов исполнения под правилом клиента: в одном раунде
-- нельзя класть в слот, освобождённый этим же раундом; пачка ≤ BATCH.
local function estimateRounds(planMoves)
  if #planMoves == 0 then return 0 end
  -- Замерено на 1.14.2: обмен асинхронный. После Pickup+Pickup источник в том же
  -- кадре ещё пуст — вытесненный появляется только в следующем. Поэтому нельзя
  -- ни брать из only-что опустевшего слота, ни класть в него. Раньше оценка
  -- считала цепочку обменов через один слот за 1 раунд → пачка сыпалась
  -- («источник пуст 3:5»), а буфер с 7 раундами проигрывал «фальшивой» прямой.
  local rounds, i = 0, 1
  while i <= #planMoves do
    rounds = rounds + 1
    local blocked, filled = {}, {}
    local n = 0
    while i <= #planMoves and n < BATCH do
      local m = planMoves[i]
      local to = slotKey(m.toBag, m.toSlot)
      local from = slotKey(m.fromBag, m.fromSlot)
      if blocked[to] or blocked[from] or filled[to] then break end
      filled[to] = true
      blocked[from] = true   -- источник пуст до следующего кадра (и empty, и swap)
      if not m.empty then blocked[to] = true end -- при обмене цель тоже в транзите
      i = i + 1
      n = n + 1
    end
    if n == 0 then i = i + 1 end
  end
  return rounds
end

-- Снимок/восстановление доски: два плана считаем на одной доске по очереди.
local function snapshotBoard(board, items)
  local keys = {}
  for key, item in pairs(board) do
    keys[key] = { item = item, bag = item.bag, slot = item.slot }
  end
  local itemPos = {}
  for _, item in ipairs(items) do
    itemPos[item] = { bag = item.bag, slot = item.slot }
  end
  return keys, itemPos
end

local function restoreBoard(board, snapKeys, snapItems, items)
  for key in pairs(board) do board[key] = nil end
  for key, s in pairs(snapKeys) do
    board[key] = s.item
    s.item.bag, s.item.slot = s.bag, s.slot
  end
  for _, item in ipairs(items) do
    local p = snapItems[item]
    if p then item.bag, item.slot = p.bag, p.slot end
  end
end

-- Выбираем более дешёвый план: меньше раундов, при равенстве — меньше ходов.
-- Кандидаты: phased (B empty → D capped swaps), буфер, прямая.
local function planLayoutBest(board, moves, items, slots, whyPlace, whyBuf)
  local snapKeys, snapItems = snapshotBoard(board, items)

  local phased = {}
  planLayoutPhased(board, phased, items, slots, whyPlace, whyBuf)
  local phasedRounds = estimateRounds(phased)
  restoreBoard(board, snapKeys, snapItems, items)

  local direct = {}
  planLayoutDirect(board, direct, items, slots, whyPlace)
  local directRounds = estimateRounds(direct)
  restoreBoard(board, snapKeys, snapItems, items)

  local buffered = {}
  planLayoutWithBuffers(board, buffered, items, slots, whyPlace, whyBuf)
  local bufRounds = estimateRounds(buffered)
  restoreBoard(board, snapKeys, snapItems, items)

  local bestName, bestMoves, bestRounds = 'phased', phased, phasedRounds
  local function consider(name, plan, rounds)
    if rounds < bestRounds or (rounds == bestRounds and #plan < #bestMoves) then
      bestName, bestMoves, bestRounds = name, plan, rounds
    end
  end
  consider('прямая', direct, directRounds)
  consider('буфер', buffered, bufRounds)

  if bestName == 'phased' then
    planLayoutPhased(board, moves, items, slots, whyPlace, whyBuf)
  elseif bestName == 'буфер' then
    planLayoutWithBuffers(board, moves, items, slots, whyPlace, whyBuf)
  else
    planLayoutDirect(board, moves, items, slots, whyPlace)
  end
  log(format('раскладка: %s (phased %d/%d, прямая %d/%d, буфер %d/%d)',
    bestName, #phased, phasedRounds, #direct, directRounds, #buffered, bufRounds))
end

-- 1.5. Порядок внутри специализированной сумки.
local function planSpecialtySort(bags, list, board, moves, inverted)
  for _, bag in ipairs(list) do
    local info = bags[bag]
    if info.mask ~= 0 then
      local bagItems, bagSlots = {}, {}
      for _, slot in ipairs(info.slots) do
        local key = slotKey(bag, slot)
        local item = board[key]
        -- Client-locked slot: keep as obstacle, not in layout ribbon.
        if item and item.locked then
          -- skip
        else
          bagSlots[#bagSlots + 1] = key
          if item then bagItems[#bagItems + 1] = item end
        end
      end
      desiredOrder(bagItems)
      if inverted then bagSlots = reverseList(bagSlots) end
      planLayoutBest(board, moves, bagItems, bagSlots, 'спец-раскладка', 'спец-буфер')
    end
  end
end

-- 2. Обычные контейнеры — дешёвый из прямой / буферной раскладки.
local function planNormalSort(bags, list, board, moves, inverted)
  local normal, slots = {}, {}
  for _, bag in ipairs(list) do
    local info = bags[bag]
    if info.mask == 0 then
      for _, slot in ipairs(info.slots) do
        local key = slotKey(bag, slot)
        local item = board[key]
        if item and item.locked then
          -- client-locked obstacle — not in ribbon
        else
          slots[#slots + 1] = key
          if item then normal[#normal + 1] = item end
        end
      end
    end
  end
  desiredOrder(normal)
  if inverted then slots = reverseList(slots) end
  planLayoutBest(board, moves, normal, slots, 'раскладка', 'буфер')
end

-- stage: 1 — состакать и разложить по спец-сумкам; 2 — плюс обычная раскладка;
--        3 — только состакать. preload — синтетическая доска для RavenSortTest.
local function buildPlan(containers, stage, preload)
  local bags, list
  if preload then
    bags, list = preload.bags, preload.list
  else
    bags, list = scan(containers)
  end

  local board, items = newBoard(bags, list)
  local moves = {}
  local inverted
  if preload and preload.inverted ~= nil then
    inverted = preload.inverted
  else
    inverted = B.db and B.db.sortInverted
  end

  planMerges(bags, list, board, items, moves)
  if stage == 3 then return moves, bags, list, board end

  planSpecialty(bags, list, board, items, moves)
  planSpecialtySort(bags, list, board, moves, inverted)
  if stage == 1 then return moves, bags, list, board end

  planNormalSort(bags, list, board, moves, inverted)
  return moves, bags, list, board
end

-- ---------------------------------------------------------------- стопки в цель
-- Shift+Stack: перелить неполные стопки источника в уже существующие неполные
-- стопки цели (новые стопки в цели не создаём — так же, как Stack в ElvUI).
local function buildStackTo(source, target, preload)
  local bags, list
  local sourceSet, targetSet = {}, {}
  for _, bag in ipairs(source) do sourceSet[bag] = true end
  for _, bag in ipairs(target) do targetSet[bag] = true end

  if preload then
    bags, list = preload.bags, preload.list
  else
    local containers, seen = {}, {}
    for _, bag in ipairs(source) do
      if not seen[bag] then seen[bag] = true; containers[#containers + 1] = bag end
    end
    for _, bag in ipairs(target) do
      if not seen[bag] then seen[bag] = true; containers[#containers + 1] = bag end
    end
    bags, list = scan(containers)
  end

  local moves = {}
  local targetsByItem = {}
  for _, bag in ipairs(list) do
    if targetSet[bag] then
      for _, item in ipairs(bags[bag].items) do
        if not item.locked and item.itemID and item.count > 0 and item.count < item.maxStack then
          local group = targetsByItem[item.itemID]
          if not group then group = {}; targetsByItem[item.itemID] = group end
          group[#group + 1] = item
        end
      end
    end
  end

  for _, bag in ipairs(list) do
    if sourceSet[bag] then
      for _, item in ipairs(bags[bag].items) do
        local group = item.itemID and targetsByItem[item.itemID]
        if group and not item.locked and item.count > 0 then
          for _, targetItem in ipairs(group) do
            local room = targetItem.maxStack - targetItem.count
            if room > 0 and item.count > 0 then
              local moved = min(room, item.count)
              moves[#moves + 1] = { fromBag = item.bag, fromSlot = item.slot,
                                    toBag = targetItem.bag, toSlot = targetItem.slot,
                                    link = item.link, why = 'стопка в цель' }
              targetItem.count = targetItem.count + moved
              item.count = item.count - moved
            end
            if item.count <= 0 then break end
          end
        end
      end
    end
  end

  return moves
end

-- ---------------------------------------------------------------- исполнение
local job = nil

-- Залипшие предметы: клиент держит их в locked и не отдаёт по PickupContainerItem.
local function lockedItems(containers)
  local list = {}
  for _, bag in ipairs(containers) do
    local count = GetContainerNumSlots(bag) or 0
    for slot = 1, count do
      local link = GetContainerItemLink(bag, slot)
      if link then
        local _, stack, locked = GetContainerItemInfo(bag, slot)
        if locked then
          list[#list + 1] = format('%d:%d %s x%s', bag, slot,
            tostring(link:match('%[(.-)%]')), tostring(stack))
        end
      end
    end
  end
  return list
end

local function reportStuck(where, list)
  local text = table.concat(list, ', ')
  E:Print('ЗАВИСЛО (' .. where .. '): ' .. text)
  E:Print('Сортировка остановлена, нужен /reload. Дальше двигать нельзя — испорчу ещё больше.')
  log('зависло (' .. where .. '): ' .. text)
end

-- Вернуть предмет с курсора в первый свободный слот области, куда он влезает.
-- Спец-сумки проверяем по маске: иначе предмет «вернётся» в колчан и зависнет.
local function clearCursor(containers)
  if GetCursorInfo() ~= 'item' then return true end

  local _, _, link = GetCursorInfo()
  local family = itemFamily(link)

  for _, bag in ipairs(containers) do
    local mask = bagFamily(bag)
    if mask == 0 or fits(family, mask) then
      local count = GetContainerNumSlots(bag) or 0
      for slot = 1, count do
        if not GetContainerItemLink(bag, slot) then
          PickupContainerItem(bag, slot)
          if GetCursorInfo() ~= 'item' then return true end
        end
      end
    end
  end
  return GetCursorInfo() ~= 'item'
end

local function reportLockedLeft(containers)
  local stuck = lockedItems(containers)
  if #stuck > 0 then
    E:Print(format('Не тронул занятых предметов: %d. Повторите сортировку, когда клиент их отпустит.',
      #stuck))
  end
end

local function finish()
  if not job then return end
  local elapsed = GetTime() - job.started
  local onFinish, quiet = job.onFinish, job.quiet
  local containers = job.containers
  local text
  if job.mode == 'sort' and job.specialtyOnly then
    text = format('Спец-сумки: ходов %d за %.1f с.', job.done, elapsed)
  elseif job.mode == 'sort' then
    text = format('Сортировка готова: выполнено %d ходов за %.1f с.', job.done, elapsed)
  elseif job.mode == 'stack' then
    text = format('Стопки собраны: ходов %d за %.1f с.', job.done, elapsed)
  else
    text = format('Стопки разложены: ходов %d за %.1f с.', job.done, elapsed)
  end
  if not quiet then
    E:Print(text)
  end
  log(format('итог: режим=%s область=%s цель=%s ходов=%d время=%.1f с specialtyOnly=%s',
    job.mode, tostring(job.scope), tostring(job.targetScope), job.done, elapsed,
    tostring(job.specialtyOnly)))
  job = nil

  -- Последний ход часто ещё locked у клиента: ждём отпускания, иначе «зависает».
  local waited = 0
  local function settle()
    if GetCursorInfo() == 'item' then
      clearCursor(containers)
    end
    local stuck = lockedItems(containers)
    if #stuck == 0 then
      if type(onFinish) == 'function' then
        local ok, err = pcall(onFinish)
        if not ok then
          log('onFinish: ' .. tostring(err))
        end
      end
      return
    end
    if waited >= UNLOCK_WAIT then
      if not quiet then
        reportLockedLeft(containers)
      end
      if type(onFinish) == 'function' then
        local ok, err = pcall(onFinish)
        if not ok then
          log('onFinish: ' .. tostring(err))
        end
      end
      return
    end
    waited = waited + UNLOCK_POLL
    C_Timer.After(UNLOCK_POLL, settle)
  end
  C_Timer.After(UNLOCK_POLL, settle)
end

local function rebuildQueue()
  if not job then return {} end
  if job.mode == 'stackTo' then
    return buildStackTo(job.source, job.targetList)
  end
  return buildPlan(job.containers, job.mode == 'sort' and job.stage or 3)
end

local runBatch, verifyBatch

-- Проверка пачки. Цель хода может быть источником следующего хода в той же пачке —
-- такие ходы не проверяем: их содержимое по плану должно уехать дальше. Но пропускаем,
-- только если следующий ход ДЕЙСТВИТЕЛЬНО выполнился, иначе провал потеряется.
verifyBatch = function(batch, executedSet)
  if not job then return end

  local laterSource, failed = {}, 0
  local failedList = {}
  for i = #batch, 1, -1 do
    local move = batch[i]
    local toKey = slotKey(move.toBag, move.toSlot)
    if not laterSource[toKey] then
      if GetContainerItemLink(move.toBag, move.toSlot) ~= move.link then
        failed = failed + 1
        if #failedList < 5 then
          failedList[#failedList + 1] = format('%d:%d->%d:%d', move.fromBag, move.fromSlot,
            move.toBag, move.toSlot)
        end
      end
    end
    if executedSet[i] then
      laterSource[slotKey(move.fromBag, move.fromSlot)] = true
    end
  end

  local executed = 0
  for _ in pairs(executedSet) do executed = executed + 1 end
  job.done = job.done + executed

  if failed > 0 then
    log(format('пачка: не легло %d из %d, выполнено %d: %s', failed, #batch, executed,
      table.concat(failedList, ' ')))
  end

  if failed > 0 then
    job.stalls = job.stalls + 1
    if job.stalls > MAX_STALLS then
      E:Print('Сортировка остановлена: ходы не выполняются (сделано ' .. job.done .. ').')
      log(format('остановка: не легло ходов=%d, попыток подряд=%d', failed, job.stalls))
      job = nil
      return
    end
  else
    job.stalls = 0
  end

  -- План считался по виртуальной доске. Если ход не лёг, доска разошлась с реальностью,
  -- и остаток плана уже неверен — пересчитываем по свежему обзору, а не дожимаем старый.
  -- Пересчитываем и на последней пачке: иначе неудавшийся ход терялся бы вместе с очередью.
  if failed > 0 or (#job.queue > 0 and GetCursorInfo() == 'item') then
    job.queue = rebuildQueue()
  end

  -- Пустую очередь не завершаем здесь: runBatch сам решит — это конец фазы 1
  -- (тогда строится раскладка) или конец работы.
  -- Wait for client unlock before next Pickup wave (L-75: rapid pick while locked → hard-lock).
  -- First check is immediate: no tax when nothing is locked (was +0.05s every batch).
  local waited = 0
  local function waitUnlockThenContinue()
    if not job then return end
    if GetCursorInfo() == 'item' then
      clearCursor(job.containers)
    end
    local stuck = lockedItems(job.containers)
    if #stuck == 0 then
      C_Timer.After(0.02, runBatch)
      return
    end
    if waited >= UNLOCK_WAIT then
      reportStuck('после пачки', stuck)
      job = nil
      return
    end
    waited = waited + UNLOCK_POLL
    C_Timer.After(UNLOCK_POLL, waitUnlockThenContinue)
  end
  waitUnlockThenContinue()
end

runBatch = function()
  if not job then return end

  if #job.queue == 0 then
    if job.mode == 'sort' and job.stage == 1 and not job.specialtyOnly then
      -- Фаза A+C закончена: раскладка B→D по свежему обзору.
      job.stage = 2
      job.layoutWaves = 0
      job.queue = buildPlan(job.containers, 2)
      if #job.queue > 0 then
        if not job.quiet then
          E:Print(format('Раскладка: %d ходов…', #job.queue))
        end
        C_Timer.After(0.08, runBatch)
        return
      end
    end
    -- Phased layout caps swaps per wave; keep rebuilding until stable or wave limit.
    if job.mode == 'sort' and job.stage == 2 and not job.specialtyOnly then
      job.layoutWaves = (job.layoutWaves or 0) + 1
      if job.layoutWaves < 8 then
        local more = buildPlan(job.containers, 2)
        if #more > 0 then
          job.queue = more
          log(format('раскладка: волна %d, ещё ходов %d', job.layoutWaves, #more))
          C_Timer.After(0.05, runBatch)
          return
        end
      end
    end
    finish()
    return
  end

  if GetCursorInfo() == 'item' and not clearCursor(job.containers) then
    E:Print('На курсоре предмет, свободных слотов нет — уберите его и повторите.')
    job = nil
    return
  end

  -- SortBags (кнопка pfUI): за один кадр все пары, чьи слоты ещё не заняты
  -- этим кадром; конфликтующие остаются на следующий тик. Префиксный break
  -- оставлял 1 ход на цепочку (170 ходов / 18 с при 5 пустых).
  local batch, blockedRound, filledRound = {}, {}, {}
  local i = 1
  while i <= #job.queue and #batch < BATCH do
    local m = job.queue[i]
    local to = slotKey(m.toBag, m.toSlot)
    local from = slotKey(m.fromBag, m.fromSlot)
    if blockedRound[to] or blockedRound[from] or filledRound[to] then
      i = i + 1
    else
      table.remove(job.queue, i)
      batch[#batch + 1] = m
      filledRound[to] = true
      blockedRound[from] = true
      if not m.empty then blockedRound[to] = true end
    end
  end

  local executedSet = {}

  -- Опрос готовности: короткий POLL, потолок WAIT.
  local function waitForBatch()
    local waited = 0
    local function waitLanded()
      if not job then return end
      local pending = 0
      for _, move in ipairs(batch) do
        if GetContainerItemLink(move.toBag, move.toSlot) ~= move.link then
          pending = pending + 1
        end
      end
      if pending == 0 or waited >= WAIT then
        verifyBatch(batch, executedSet)
        return
      end
      waited = waited + POLL
      C_Timer.After(POLL, waitLanded)
    end
    C_Timer.After(0.01, waitLanded)
  end

  local hasBank = false
  for _, move in ipairs(batch) do
    if isBankContainer(move.fromBag) or isBankContainer(move.toBag) then
      hasBank = true
      break
    end
  end

  if hasBank then
    -- Банк: ходы по одному, между взятием и броском — пауза (в одном кадре клиент
    -- отменяет ход и возвращает предмет). Проверка курсора — на каждом шаге.
    local function step(index)
      if not job then return end
      if index > #batch then waitForBatch() return end

      local move = batch[index]
      if GetCursorInfo() == 'item' then waitForBatch() return end

      PickupContainerItem(move.fromBag, move.fromSlot)
      local kind, _, link = GetCursorInfo()
      if kind ~= 'item' then waitForBatch() return end
      if move.link and link ~= move.link then
        PickupContainerItem(move.fromBag, move.fromSlot)
        waitForBatch()
        return
      end

      C_Timer.After(BANK_DROP_DELAY, function()
        if not job then return end
        PickupContainerItem(move.toBag, move.toSlot)
        if GetCursorInfo() == 'item' then
          PickupContainerItem(move.fromBag, move.fromSlot)
          if GetCursorInfo() == 'item' then clearCursor(job.containers) end
          waitForBatch()
          return
        end
        executedSet[index] = true
        step(index + 1)
      end)
    end
    step(1)
    return
  end

  -- Сумки. Независимые ходы — одной пачкой. Бросок в слот, освобождённый
  -- ПРЕДЫДУЩИМ ходом в этом же кадре, клиент отменяет — поэтому цепочку сдвига
  -- рвём буферами: кусок цепочки переносим в свободные слоты (кадр A), затем разом
  -- ставим на конечные места (кадр B). Каждый буферный предмет едет дважды, зато
  -- кадров в цепочке становится в разы меньше, а не по одному на предмет.
  -- 0.05: tighter 0.02 after specialty fills correlated with hard-locks (L-75).
  local CHAIN_DELAY = 0.05

  local function moveItem(fromBag, fromSlot, toBag, toSlot, link)
    if GetCursorInfo() == 'item' then return false end

    PickupContainerItem(fromBag, fromSlot)
    local kind, _, cursorLink = GetCursorInfo()
    if kind ~= 'item' then
      log(format('обрыв: источник пуст %d:%d', fromBag, fromSlot))
      return false
    end
    if link and cursorLink ~= link then
      log(format('обрыв: на курсоре %s, ждали %s (%d:%d)', tostring(cursorLink),
        tostring(link), fromBag, fromSlot))
      PickupContainerItem(fromBag, fromSlot)
      return false
    end

    PickupContainerItem(toBag, toSlot)
    if GetCursorInfo() == 'item' then
      log(format('обрыв: бросок не прошёл %d:%d -> %d:%d', fromBag, fromSlot, toBag, toSlot))
      -- Спец-сумка не приняла предмет: запоминаем пару и больше туда его не планируем.
      local mask = bagFamily(toBag)
      if mask ~= 0 and link then
        local id = itemID(link)
        if id then
          familyReject[id .. ':' .. mask] = true
          log(format('запомнил: предмет %d не лезет в маску %d', id, mask))
        end
      end
      PickupContainerItem(fromBag, fromSlot)
      if GetCursorInfo() == 'item' then clearCursor(job.containers) end
      return false
    end
    return true
  end

  -- Свободные слоты обычных сумок, кроме зарезервированных целей цепочки.
  local function freeNormalSlots(exclude)
    local bags, list = scan(job.containers)
    local out = {}
    for _, bag in ipairs(list) do
      if bags[bag].mask == 0 then
        for _, slot in ipairs(bags[bag].free) do
          if not exclude[bag .. ':' .. slot] then
            out[#out + 1] = { bag = bag, slot = slot }
          end
        end
      end
    end
    return out
  end

  local index = 1
  local frame, chainChunk

  frame = function()
    if not job then return end

    -- blocked: слот нельзя брать/класть до следующего кадра (обмен на клиенте асинхронный).
    local blocked = {}
    while index <= #batch do
      local move = batch[index]
      local toKey = slotKey(move.toBag, move.toSlot)
      local fromKey = slotKey(move.fromBag, move.fromSlot)
      if blocked[toKey] or blocked[fromKey] then
        -- Зависимость от хода в этом кадре. Пустая цепочка — через буферы;
        -- обмен / прочее — следующий кадр.
        if move.empty and blocked[toKey] and not blocked[fromKey] then
          C_Timer.After(CHAIN_DELAY, function() chainChunk(index) end)
        else
          C_Timer.After(CHAIN_DELAY, frame)
        end
        return
      end

      if not moveItem(move.fromBag, move.fromSlot, move.toBag, move.toSlot, move.link) then
        waitForBatch()
        return
      end

      executedSet[index] = true
      blocked[fromKey] = true
      if not move.empty then blocked[toKey] = true end
      index = index + 1
    end

    waitForBatch()
  end

  chainChunk = function(startIndex)
    if not job then return end

    -- Длина цепочки: у следующего хода цель = источник предыдущего, и обе цели пустые.
    local last = startIndex
    while last + 1 <= #batch
      and batch[last].empty and batch[last + 1].empty
      and batch[last + 1].toBag == batch[last].fromBag
      and batch[last + 1].toSlot == batch[last].fromSlot do
      last = last + 1
    end

    local exclude = {}
    for j = startIndex, last do
      exclude[batch[j].toBag .. ':' .. batch[j].toSlot] = true
    end

    local buffers = freeNormalSlots(exclude)
    local count = min(last - startIndex + 1, #buffers)

    if count <= 0 then
      -- Буферов нет — по одному ходу на кадр (медленно, но верно).
      local move = batch[startIndex]
      if moveItem(move.fromBag, move.fromSlot, move.toBag, move.toSlot, move.link) then
        executedSet[startIndex] = true
        index = startIndex + 1
      end
      if index <= #batch then
        C_Timer.After(CHAIN_DELAY, frame)
      else
        waitForBatch()
      end
      return
    end

    -- Кадр A: источники цепочки — в свободные слоты. Ходы независимы.
    local used = {}
    for i = 0, count - 1 do
      local j = startIndex + i
      local move = batch[j]
      local buf = buffers[i + 1]
      if GetContainerItemLink(buf.bag, buf.slot) ~= nil then
        waitForBatch()
        return
      end
      if not moveItem(move.fromBag, move.fromSlot, buf.bag, buf.slot, move.link) then
        waitForBatch()
        return
      end
      used[j] = buf
    end

    -- Кадр B: из буферов — на конечные места. Цели освобождены в кадре A;
    -- если какая-то всё же занята — не бросаем вслепую, а пересчитываем план.
    C_Timer.After(CHAIN_DELAY, function()
      if not job then return end
      for i = 0, count - 1 do
        local j = startIndex + i
        local move = batch[j]
        local buf = used[j]
        if GetContainerItemLink(move.toBag, move.toSlot) ~= nil then
          PickupContainerItem(buf.bag, buf.slot)   -- вернуть предмет в буфер
          waitForBatch()
          return
        end
        if not moveItem(buf.bag, buf.slot, move.toBag, move.toSlot, move.link) then
          waitForBatch()
          return
        end
        executedSet[j] = true
      end
      index = startIndex + count
      C_Timer.After(CHAIN_DELAY, frame)
    end)
  end

  frame()
end

local function startText(spec)
  local where = spec.scope == 'bank' and 'банк' or 'сумки'
  if spec.mode == 'sort' and spec.specialtyOnly then
    return format('Доливаю спец-сумки (%s): ходов %d.', where, #job.queue)
  elseif spec.mode == 'sort' then
    -- Stage 1 queue only (merge+specialty). Layout is planned after that on a fresh
    -- scan — so the first number is NOT the final move count (was confusing: 22→33).
    if job.stage == 1 then
      return format('Сортирую %s… (сейчас стек/спец: %d; раскладка — следующим шагом)',
        where, #job.queue)
    end
    return format('Сортирую %s: раскладка %d ходов…', where, #job.queue)
  elseif spec.mode == 'stack' then
    return format('Состакиваю %s: ходов %d.', where, #job.queue)
  end
  local from = spec.scope == 'bank' and 'банка' or 'сумок'
  local to = spec.targetScope == 'bank' and 'банк' or 'сумки'
  return format('Сливаю стопки из %s в %s: ходов %d.', from, to, #job.queue)
end

local function startJob(spec)
  if job then
    if not spec.quiet then
      E:Print('Сортировка уже идёт — дождитесь окончания.')
    end
    return false
  end

  if (spec.scope == 'bank' or spec.targetScope == 'bank') and not bankOpen() then
    if not spec.quiet then
      E:Print('Банк закрыт: откройте банк и повторите.')
    end
    return false
  end

  -- Перед стартом даём клиенту до секунды отпустить предметы: locked бывает и
  -- нормальным «в полёте» (только что открыли банк, идёт добыча). Если не отпустил —
  -- не отказываемся: планировщик обходит занятые предметы, а в конце скажем об этом.
  local stuck = lockedItems(spec.containers)
  if #stuck > 0 then
    spec.lockRetry = (spec.lockRetry or 0) + 1
    if spec.lockRetry <= 5 then
      C_Timer.After(0.2, function() startJob(spec) end)
      return true
    end
  end
  spec.lockRetry = nil

  if GetCursorInfo() == 'item' and not clearCursor(spec.containers) then
    if not spec.quiet then
      E:Print('На курсоре предмет, свободных слотов нет — уберите его и повторите.')
    end
    return false
  end

  job = { mode = spec.mode, scope = spec.scope, targetScope = spec.targetScope,
          containers = spec.containers, source = spec.source, targetList = spec.targetList,
          stage = 2, queue = {}, done = 0, stalls = 0, started = GetTime(),
          specialtyOnly = spec.specialtyOnly and true or false,
          quiet = spec.quiet and true or false,
          onFinish = spec.onFinish }

  if spec.mode == 'sort' then
    job.stage = 1
    job.queue = buildPlan(spec.containers, 1)
    if #job.queue == 0 and not job.specialtyOnly then
      job.stage = 2
      job.queue = buildPlan(spec.containers, 2)
    end
  elseif spec.mode == 'stackTo' then
    job.queue = buildStackTo(spec.source, spec.targetList)
  else
    job.queue = buildPlan(spec.containers, 3)
  end

  if #job.queue == 0 then
    local onFinish = job.onFinish
    job = nil
    if not spec.quiet then
      if spec.mode == 'sort' and spec.specialtyOnly then
        -- тихо: автодоливу нечего делать
      elseif spec.mode == 'sort' then
        E:Print(spec.scope == 'bank' and 'Банк в порядке.' or 'Сумки в порядке.')
      elseif spec.mode == 'stack' then
        E:Print('Стопки уже собраны.')
      else
        E:Print('Переносить нечего: неполных стопок нужных предметов в цели нет.')
      end
      reportLockedLeft(spec.containers)
    end
    if type(onFinish) == 'function' then pcall(onFinish) end
    return false
  end

  if not spec.quiet then
    E:Print(startText(spec))
  end
  log(format('старт: режим=%s область=%s цель=%s ходов=%d specialtyOnly=%s',
    spec.mode, tostring(spec.scope), tostring(spec.targetScope), #job.queue,
    tostring(spec.specialtyOnly)))
  runBatch()
  return true
end

-- ---------------------------------------------------------------- публичное API
-- Снимок контейнеров. containers — список id; для удобства принимает 'bags'/'bank'.
function B:RavenScan(containers)
  if type(containers) == 'string' then
    containers = containerList(containers == 'bank' and 'bank' or 'bags')
  end
  return scan(containers or containerList('bags'))
end

-- Слить неполные стопки. scope — где состакивать; target — куда перелить
-- (Shift+Stack на кнопках). Без target — только внутри scope.
function B:RavenStack(scope, target)
  scope = (scope == 'bank') and 'bank' or 'bags'
  if target then
    target = (target == 'bank') and 'bank' or 'bags'
    if target == scope then target = nil end
  end

  local onFinish
  if B.RavenVirtualRefresh then
    onFinish = function()
      B:RavenVirtualRefresh(scope)
      if target then B:RavenVirtualRefresh(target) end
    end
  end

  if not target then
    startJob({ mode = 'stack', scope = scope, containers = containerList(scope),
               onFinish = onFinish })
    return
  end

  local source = containerList(scope)
  local targetList = containerList(target)
  local containers, seen = {}, {}
  for _, bag in ipairs(source) do
    if not seen[bag] then seen[bag] = true; containers[#containers + 1] = bag end
  end
  for _, bag in ipairs(targetList) do
    if not seen[bag] then seen[bag] = true; containers[#containers + 1] = bag end
  end

  startJob({ mode = 'stackTo', scope = scope, targetScope = target, source = source,
             targetList = targetList, containers = containers, onFinish = onFinish })
end

-- Полная раскладка. scope = 'bags' (по умолчанию) или 'bank'.
-- В вирт-режиме физически сортируем, UI держит замороженную карту (без визуальной тряски).
function B:RavenSortBags(scope)
  scope = (scope == 'bank') and 'bank' or 'bags'
  local virt = B.RavenVirtualActive and B:RavenVirtualActive(scope)
  if virt then
    E:Print('Сортировка начата.')
  end
  local onFinish = function()
    if virt then
      E:Print('Сортировка закончена.')
    end
    if B.RavenVirtualOnSortFinished then
      B:RavenVirtualOnSortFinished(scope)
    end
  end
  startJob({ mode = 'sort', scope = scope, containers = containerList(scope),
             quiet = virt and true or false, onFinish = onFinish })
end

-- Только состак + наполнение спец-сумок (без раскладки обычных).
-- quiet — без чата (для автодолива).
function B:RavenSpecialtyFill(scope, quiet)
  scope = (scope == 'bank') and 'bank' or 'bags'
  local onFinish
  if B.RavenVirtualRefresh then
    onFinish = function() B:RavenVirtualRefresh(scope) end
  end
  return startJob({ mode = 'sort', specialtyOnly = true, quiet = quiet and true or false,
                    scope = scope, containers = containerList(scope), onFinish = onFinish })
end

-- Есть ли свободный спецслот и подходящий предмет вне этой сумки.
function B:RavenNeedsSpecialtyFill(scope)
  scope = (scope == 'bank') and 'bank' or 'bags'
  local bags, list = scan(containerList(scope))
  for _, bag in ipairs(list) do
    local info = bags[bag]
    if info.mask ~= 0 and #info.free > 0 then
      for _, other in ipairs(list) do
        if other ~= bag then
          for _, item in ipairs(bags[other].items) do
            if canGoIn(item, info.mask) then return true end
          end
        end
      end
    end
  end
  return false
end

function B:RavenOrderItems(items)
  return desiredOrder(items)
end

function B:RavenIsBusy()
  return job ~= nil
end

-- Диагностика: что видит scan и что планируется.
function B:RavenSortDebug(scope)
  scope = (scope == 'bank') and 'bank' or 'bags'
  local bags, list = scan(containerList(scope))

  local slots, items, locked = 0, 0, 0
  for _, bag in ipairs(list) do
    slots = slots + #bags[bag].slots
    for _, item in ipairs(bags[bag].items) do
      items = items + 1
      if item.locked then locked = locked + 1 end
    end
  end

  local head = format('%s: контейнеров %d, слотов %d, предметов %d, заблокировано %d',
    scope == 'bank' and 'банк' or 'сумки', #list, slots, items, locked)
  if scope == 'bank' and not bankOpen() then
    head = head .. ' (банк закрыт: данные банка не читаются)'
  end
  E:Print(head)

  local moves = buildPlan(containerList(scope), 2)
  E:Print('в плане ходов: ' .. #moves)
  for i = 1, min(10, #moves) do
    local move = moves[i]
    E:Print(format('%d. %d:%d -> %d:%d %s (%s)', i, move.fromBag, move.fromSlot,
      move.toBag, move.toSlot,
      tostring(move.link and move.link:match('%[(.-)%]') or '?'), tostring(move.why)))
  end
  return head
end

-- ---------------------------------------------------------------- проверка планировщика
-- Синтетические доски: проверяем сам план, реальные сумки не трогаем.
local function fakeItem(slot, id, name, count, maxStack, family, class, subclass, quality)
  return {
    slot = slot,
    link = format('|cffffffff|Hitem:%d::::::::36:::::::::|h[%s]|h|r', id, name),
    itemID = id, name = name, count = count or 1, maxStack = maxStack or 1,
    locked = false, quality = quality or 1,
    class = class or 'Miscellaneous', subclass = subclass or '',
    quest = (class == 'Quest'), family = family or 0,
  }
end

local function fakeBag(bag, mask, slots, items)
  local info = { bag = bag, mask = mask, slots = {}, free = {}, items = items }
  local used = {}
  for _, item in ipairs(items) do
    item.bag = bag
    used[item.slot] = true
  end
  for slot = 1, slots do
    info.slots[slot] = slot
    if not used[slot] then info.free[#info.free + 1] = slot end
  end
  return info
end

local function cloneItems(bags, list)
  local copy = {}
  for _, bag in ipairs(list) do
    local info = bags[bag]
    local items = {}
    for _, item in ipairs(info.items) do
      local t = {}
      for key, value in pairs(item) do t[key] = value end
      items[#items + 1] = t
    end
    copy[bag] = { bag = bag, mask = info.mask, slots = info.slots, free = info.free, items = items }
  end
  return copy
end

-- Проигрываем план так, как его исполняет клиент: обмен, а для одинаковых стопок — слияние.
local function simulate(bags, list, moves)
  local board = {}
  for _, bag in ipairs(list) do
    for _, item in ipairs(bags[bag].items) do
      board[slotKey(bag, item.slot)] = { link = item.link, itemID = item.itemID,
        count = item.count, maxStack = item.maxStack }
    end
  end
  for _, move in ipairs(moves) do
    local fromKey = slotKey(move.fromBag, move.fromSlot)
    local toKey = slotKey(move.toBag, move.toSlot)
    local a, b = board[fromKey], board[toKey]
    if not a then
      return nil, 'источник пуст: ' .. fromKey
    end
    if b and b.itemID == a.itemID and b.count < b.maxStack then
      local moved = min(a.count, b.maxStack - b.count)
      b.count = b.count + moved
      a.count = a.count - moved
      if a.count <= 0 then board[fromKey] = nil end
    else
      board[fromKey], board[toKey] = b, a
    end
  end
  return board
end

function B:RavenSortTest()
  local out = {}
  local function check(name, ok, detail)
    out[#out + 1] = format('%s: %s%s', name, ok and 'OK' or 'ПРОВАЛ',
      (not ok and detail) and (': ' .. tostring(detail)) or '')
  end

  -- 1. Обычная раскладка по двум сумкам
  do
    local bags = {
      [0] = fakeBag(0, 0, 3, { fakeItem(1, 10, 'B'), fakeItem(2, 20, 'A'),
                               fakeItem(3, 30, 'C') }),
      [1] = fakeBag(1, 0, 2, {}),
    }
    local list = { 0, 1 }
    local baseline = cloneItems(bags, list)
    local moves = buildPlan(nil, 2, { bags = bags, list = list })
    local board, err = simulate(baseline, list, moves)
    check('раскладка', board and board[slotKey(0, 1)].itemID == 20
      and board[slotKey(0, 2)].itemID == 10 and board[slotKey(0, 3)].itemID == 30
      and board[slotKey(1, 1)] == nil, err)
  end

  -- 2. Слияние стопок с моделированием остатка
  do
    local bags = { [0] = fakeBag(0, 0, 2, { fakeItem(1, 77, 'X', 3, 10),
                                             fakeItem(2, 77, 'X', 4, 10) }) }
    local list = { 0 }
    local baseline = cloneItems(bags, list)
    local moves = buildPlan(nil, 2, { bags = bags, list = list })
    local board, err = simulate(baseline, list, moves)
    local top = board and board[slotKey(0, 1)]
    check('слияние стопок', top and top.count == 7 and board[slotKey(0, 2)] == nil, err)
  end

  -- 3. Спец-сумка: стрела уезжает в колчан, зелье остаётся и подтягивается к началу
  do
    local bags = {
      [0] = fakeBag(0, 0, 2, {
        fakeItem(1, 1, 'Arrow', 1, 200, F.ARROWS, 'Projectile', 'Arrow'),
        fakeItem(2, 2, 'Potion', 1, 10, 0, 'Consumable'),
      }),
      [1] = fakeBag(1, F.ARROWS, 2, {}),
    }
    local list = { 0, 1 }
    local baseline = cloneItems(bags, list)
    local moves = buildPlan(nil, 2, { bags = bags, list = list })
    local board, err = simulate(baseline, list, moves)
    check('спец-сумка', board and board[slotKey(1, 1)] and board[slotKey(1, 1)].itemID == 1
      and board[slotKey(0, 1)] and board[slotKey(0, 1)].itemID == 2
      and board[slotKey(0, 2)] == nil, err)
  end

  -- 4. Банк: отрицательный id контейнера не ломает ключи доски
  do
    local bags = { [-1] = fakeBag(-1, 0, 3, { fakeItem(1, 30, 'C'),
                                               fakeItem(2, 10, 'A'),
                                               fakeItem(3, 20, 'B') }) }
    local list = { -1 }
    local baseline = cloneItems(bags, list)
    local moves = buildPlan(nil, 2, { bags = bags, list = list })
    local board, err = simulate(baseline, list, moves)
    check('банк', board and board[slotKey(-1, 1)].itemID == 10
      and board[slotKey(-1, 2)].itemID == 20 and board[slotKey(-1, 3)].itemID == 30, err)
  end

  -- 5. Shift+Stack: остаток из сумок переливается в неполную стопку банка
  do
    local bags = {
      [0] = fakeBag(0, 0, 2, { fakeItem(1, 55, 'Herb', 5, 20, F.HERBS, 'Trade Goods') }),
      [-1] = fakeBag(-1, 0, 3, { fakeItem(1, 55, 'Herb', 3, 20, F.HERBS, 'Trade Goods') }),
    }
    local list = { 0, -1 }
    local baseline = cloneItems(bags, list)
    local moves = buildStackTo({ 0 }, { -1 }, { bags = bags, list = list })
    local board, err = simulate(baseline, list, moves)
    check('стопка в банк', board and board[slotKey(-1, 1)].count == 8
      and board[slotKey(0, 1)] == nil, err)
  end

  -- 6. Одинаковые стопки не должны тусоваться: порядок по размеру стопки между
  -- одинаковыми предметами не нужен — это лишние перемещения без результата.
  do
    local bags = {
      [0] = fakeBag(0, 0, 3, { fakeItem(1, 88, 'Y', 6, 10, 0),
                               fakeItem(2, 88, 'Y', 10, 10, 0),
                               fakeItem(3, 99, 'Z', 1, 1, 0) }),
    }
    local list = { 0 }
    local baseline = cloneItems(bags, list)
    local moves = buildPlan(nil, 2, { bags = bags, list = list })
    check('одинаковые стопки не тусуются', #moves == 0, 'ходов ' .. #moves)

    local board, err = simulate(baseline, list, moves)
    local a, b = board and board[slotKey(0, 1)], board and board[slotKey(0, 2)]
    check('одинаковые стопки на месте', a and b and a.itemID == 88 and b.itemID == 88
      and ((a.count == 6 and b.count == 10) or (a.count == 10 and b.count == 6))
      and board[slotKey(0, 3)] and board[slotKey(0, 3)].itemID == 99, err)
  end

  -- 7. Вставка в середину: выбираем более дешёвый план (часто прямые обмены,
  -- а не двойной проезд через буфер). Итог — правильный порядок.
  do
    local bags = {
      [0] = fakeBag(0, 0, 8, {
        fakeItem(1, 10, 'A'), fakeItem(2, 20, 'B'), fakeItem(3, 30, 'C'),
        fakeItem(4, 40, 'D'), fakeItem(5, 50, 'E'),
        fakeItem(6, 25, 'B2'), -- должен встать между B и C
      }),
    }
    local list = { 0 }
    local baseline = cloneItems(bags, list)
    local moves = buildPlan(nil, 2, { bags = bags, list = list })
    -- 6 предметов, буфер дал бы ~10+ ходов; прямая — меньше.
    check('сдвиг дешёвый план', #moves > 0 and #moves <= 8, 'ходов ' .. #moves)
    local board, err = simulate(baseline, list, moves)
    check('сдвиг итог', board
      and board[slotKey(0, 1)] and board[slotKey(0, 1)].itemID == 10
      and board[slotKey(0, 2)] and board[slotKey(0, 2)].itemID == 20
      and board[slotKey(0, 3)] and board[slotKey(0, 3)].itemID == 25
      and board[slotKey(0, 4)] and board[slotKey(0, 4)].itemID == 30
      and board[slotKey(0, 5)] and board[slotKey(0, 5)].itemID == 40
      and board[slotKey(0, 6)] and board[slotKey(0, 6)].itemID == 50
      and board[slotKey(0, 7)] == nil, err)
  end

  local text = table.concat(out, '\n')
  E:Print('Raven: проверка планировщика')
  for _, line in ipairs(out) do E:Print(line) end
  log('проверка планировщика: ' .. text:gsub('\n', '; '))
  return text
end

-- ---------------------------------------------------------------- команды и кнопки
local function trim(msg)
  return type(msg) == 'string' and msg:match('^%s*(.-)%s*$') or ''
end

SLASH_RAVSORT1 = '/ravsort'
SlashCmdList['RAVSORT'] = function(msg)
  local arg = trim(msg)
  B:RavenSortBags(arg == 'bank' and 'bank' or 'bags')
end

SLASH_RAVSTACK1 = '/ravstack'
SlashCmdList['RAVSTACK'] = function(msg)
  local words = {}
  for word in trim(msg):gmatch('%S+') do words[#words + 1] = word end
  local scope = words[1] == 'bank' and 'bank' or 'bags'
  local target = words[2] == 'bank' and 'bank' or (words[2] == 'bags' and 'bags' or nil)
  B:RavenStack(scope, target)
end

SLASH_RAVSORTDEBUG1 = '/ravsortdebug'
SlashCmdList['RAVSORTDEBUG'] = function(msg)
  local arg = trim(msg)
  B:RavenSortDebug(arg == 'bank' and 'bank' or 'bags')
end

SLASH_RAVSORTTEST1 = '/ravsorttest'
SlashCmdList['RAVSORTTEST'] = function() B:RavenSortTest() end

-- Прячем две опции, которые на 1.14.2 ничего не делают:
--   "Собирать добычу в самую левую сумку" — SetInsertItemsLeftToRight меняет значение,
--       но клиент его не запоминает (GetInsertItemsLeftToRight остаётся false);
--   "Сортировка Blizzard" — вызывается только при E.Retail, а функции SortBags в клиенте нет.
local function hideOption(root, key)
  local seen = {}
  local function walk(node, depth)
    if type(node) ~= 'table' or seen[node] or depth > 7 then return false end
    seen[node] = true
    local target = node[key]
    if type(target) == 'table' and target.type then
      target.hidden = true
      return true
    end
    for _, value in pairs(node) do
      if walk(value, depth + 1) then return true end
    end
    return false
  end
  walk(root, 0)
end

local hook = CreateFrame('Frame')
hook:RegisterEvent('PLAYER_LOGIN')
hook:SetScript('OnEvent', function()
  local bags = E:GetModule('Bags', true)
  if not bags then return end

  local function bind(button, handler)
    if button then button:SetScript('OnClick', handler) end
  end

  if bags.BagFrame then
    bind(bags.BagFrame.sortButton, function() B:RavenSortBags('bags') end)
    bind(bags.BagFrame.stackButton, function()
      if IsShiftKeyDown() then
        B:RavenStack('bags', 'bank')
      else
        B:RavenStack('bags')
      end
    end)
  end

  if bags.BankFrame then
    bind(bags.BankFrame.sortButton, function() B:RavenSortBags('bank') end)
    bind(bags.BankFrame.stackButton, function()
      if IsShiftKeyDown() then
        B:RavenStack('bank', 'bags')
      else
        B:RavenStack('bank')
      end
    end)
  end

  if E.Options and E.Options.args then
    hideOption(E.Options.args, 'reverseLoot')
    hideOption(E.Options.args, 'useBlizzardCleanup')
  end

  if bags.BagFrame and bags.BagFrame.sortButton then
    E:Print('Raven: сортировка сумок подключена.')
  end
end)
