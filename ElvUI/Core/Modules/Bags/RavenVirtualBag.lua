-- ElvUI :: виртуальный рюкзак / банк (Raven 1.14.2)
--
-- Тот же BagFrame / BankFrame ElvUI (размеры, скины, квестовая подсветка…).
-- При флаге обычные контейнеры — в порядке RavenSort; клик → реальный (bag,slot).
-- Спецсумки — отдельный блок, без ремапа.
-- Sort в вирте — физическая раскладка, UI на замороженной карте.
--
-- МОДЕЛЬ ПЕРЕНОСОВ (layout ≠ content):
--   layout-freeze  — не делать rebuildMap/пересортировку сетки, пока идут ходы;
--                    сбрасывается по idle (тишина LAYOUT_IDLE_SEC), не «таймер от первого клика».
--   content-sync   — всегда: снять пустые реалы с карты, absorb в dest, paint;
--                    тикер 0.1 с пока layout-freeze активен (иначе призрак до thaw).
--   pickupScope    — кто источник; freeze только его layout; dest обновляется сразу.
--
-- Клик/drag: ТОЛЬКО ravenReal (или map[vis] на момент клика).
-- Шаблон ContainerFrameItemButton_OnClick берёт parent:GetID()+GetID → визуальная
-- сумка + реальный слот = чужой предмет (ткань 6:1→5:14 кликалась как 6:14).
-- GetBagID-override шаблон часто игнорирует. BankItemButton — вообще BANK_CONTAINER.
-- Toggle Bags (ContainerHolder) — физика, пока меню открыто.

local E, L = unpack(ElvUI)
local B = E:GetModule('Bags')

local CreateFrame = CreateFrame
local GetContainerNumSlots = GetContainerNumSlots
local GetContainerItemLink = GetContainerItemLink
local GetContainerItemInfo = GetContainerItemInfo
local CursorHasItem = CursorHasItem
local GetCursorInfo = GetCursorInfo
local PickupContainerItem = PickupContainerItem
local UseContainerItem = UseContainerItem or (C_Container and C_Container.UseContainerItem)
local SpellIsTargeting = SpellIsTargeting
local SpellTargetItem = SpellTargetItem
local SpellCanTargetItemID = SpellCanTargetItemID
local PutItemInBackpack = PutItemInBackpack
local PutItemInBag = PutItemInBag
local IsLoggedIn = IsLoggedIn
local IsModifiedClick = IsModifiedClick
local HandleModifiedItemClick = HandleModifiedItemClick
local ItemLocation = ItemLocation
local GameTooltip = GameTooltip
local GetTime = GetTime
local SplitContainerItem = SplitContainerItem or (C_Container and C_Container.SplitContainerItem)
local OpenStackSplitFrame = OpenStackSplitFrame
local BANK_CONTAINER = BANK_CONTAINER or -1
local NUM_BAG_SLOTS = NUM_BAG_SLOTS or 4
local C_Timer = C_Timer
local wipe = wipe
local ipairs = ipairs
local pairs = pairs
local hooksecurefunc = hooksecurefunc
local tonumber = tonumber
local table_sort = table.sort
local pcall = pcall
local error = error
local type = type
local tostring = tostring

local autoPending = false
local built = false
local updating = false
local hookBags -- forward

-- scope → map visualKey → { bag, slot, pinned } | false
local maps = { bags = {}, bank = {} }
local visualIndexOf = { bags = {}, bank = {} }
local reverseMaps = { bags = {}, bank = {} } -- realKey → { bag, slot } visual
local physOverride = { bags = false, bank = false }
-- Keep maps across Hide; rebuild only when inventory changed while closed.
local mapDirty = { bags = true, bank = true }

local function markMapDirty(scope)
  if scope == 'bags' or scope == 'bank' then
    mapDirty[scope] = true
  else
    mapDirty.bags = true
    mapDirty.bank = true
  end
end

-- Layout-freeze только источника; content всегда синхронизируется (см. шапку файла).
-- Idle: каждый ход отодвигает thaw; без ходов LAYOUT_IDLE_SEC → rebuildMap.
local LAYOUT_IDLE_SEC = 10
local CONTENT_TICK = 0.1
local freezeUntil = { bags = 0, bank = 0 }
local pickupScope = nil -- откуда взяли предмет (bags/bank)
-- Предмет на курсоре: слот-источник остаётся как был (не пустой, не серый).
-- held нужен только чтобы снять isLocked-десатурацию на время драга.
local held = nil -- { scope, bag, slot }
-- StackSplit OK often leaks a click into the slot under the dialog and merges
-- the split stack back. Ignore clicks for a short window after SplitContainerItem.
local splitClickGuardUntil = 0
-- После UseContainerItem в контексте переноса (банк/vendor/mail/trade) прячем слот
-- до подтверждения пустоты/отката. Обычный ПКМ без окон = Use/каст — не прячем.
local optimistic = {} -- realKey → expire GetTime()

local function isItemTransferContext()
  if (B.BankFrame and B.BankFrame:IsShown()) then return true end
  if _G.MerchantFrame and _G.MerchantFrame:IsShown() then return true end
  if _G.MailFrame and _G.MailFrame:IsShown() then return true end
  if _G.TradeFrame and _G.TradeFrame:IsShown() then return true end
  if _G.AuctionFrame and _G.AuctionFrame:IsShown() then return true end
  return false
end

local emptyInfo = {
  iconFileID = nil, stackCount = 0, isLocked = false, quality = nil,
  isReadable = false, hasLoot = false, hyperlink = nil, isFiltered = false,
  hasNoValue = true, itemID = nil, isBound = false,
}

local function conf()
  local c = E.db and E.db.bags and E.db.bags.ravenVirtual
  if not c then return nil end
  if type(c.pins) ~= 'table' then c.pins = {} end
  if type(c.pinsBank) ~= 'table' then c.pinsBank = {} end
  return c
end

local function enabled(scope)
  local c = conf()
  scope = scope or 'bags'
  return c and c.enable and not physOverride[scope]
end

function B:RavenVirtualActive(scope)
  return enabled(scope or 'bags') and true or false
end

local function isFrozen(scope)
  -- У вендора сетку не пересобираем: продажа/покупка не должны двигать предметы.
  if scope == 'bags' and _G.MerchantFrame and _G.MerchantFrame:IsShown() then
    return true
  end
  -- Почту НЕ держим в session-freeze: thawFrame иначе каждые 0.1с
  -- syncContent→UpdateAllSlots → fps~12 пока SendMail открыт (ASINV-3083).
  return GetTime() < (freezeUntil[scope] or 0)
end

local frameFor
local ensureSlotHooks
local paintSlots
local noteTransfer
local rebuildMap

local function scopeOf(frame)
  if not frame then return nil end
  if frame == B.BankFrame or frame.isBank then return 'bank' end
  if frame == B.BagFrame then return 'bags' end
  return nil
end

local function isBankBagID(bagID)
  if bagID == BANK_CONTAINER then return true end
  return type(bagID) == 'number' and bagID >= 5 and bagID <= 10
end

local function splitClickGuarded()
  return GetTime() < (splitClickGuardUntil or 0)
end

local function vkey(bag, slot)
  return bag * 1000 + slot
end

local function clearPins(scope)
  local c = conf()
  if not c then return end
  if scope == 'bank' then wipe(c.pinsBank) else wipe(c.pins) end
end

local function pinsFor(scope)
  local c = conf()
  if not c then return {} end
  return (scope == 'bank') and c.pinsBank or c.pins
end

local function findItemForPin(pin, items, used)
  if not pin or not pin.itemID then return nil end
  for i, item in ipairs(items) do
    if not used[i] and item.itemID == pin.itemID then
      if not pin.link or item.link == pin.link then return i, item end
    end
  end
  for i, item in ipairs(items) do
    if not used[i] and item.itemID == pin.itemID then return i, item end
  end
  return nil
end

frameFor = function(scope)
  return (scope == 'bank') and B.BankFrame or B.BagFrame
end

paintSlots = function(scope)
  local frame = frameFor(scope)
  if frame and frame:IsShown() then
    ensureSlotHooks(frame)
    B:UpdateAllSlots(frame)
  end
end

local function isHiddenReal(bag, slot)
  -- held больше не прячем: иначе «серый/пустой» слот при драге внутри окна.
  local exp = optimistic[vkey(bag, slot)]
  if not exp then return false end
  if GetTime() > exp then
    optimistic[vkey(bag, slot)] = nil
    return false
  end
  -- уже пусто — прятать нечего, снять маркер
  if not GetContainerItemLink(bag, slot) then
    optimistic[vkey(bag, slot)] = nil
    return false
  end
  return true
end

local function markHeld(scope, bag, slot)
  held = { scope = scope, bag = bag, slot = slot }
end

-- isLocked → ElvUI серит иконку. Не серим: (1) held на курсоре, (2) залипший lock
-- без курсора (баг двойного Pickup / оборванный drag).
local function displayInfo(info, bag, slot)
  if not info or not info.iconFileID or not info.isLocked then return info end
  local heldHere = held and held.bag == bag and held.slot == slot and CursorHasItem()
  local stuck = not CursorHasItem()
  if not (heldHere or stuck) then return info end
  local copy = {}
  for k, v in pairs(info) do copy[k] = v end
  copy.isLocked = false
  return copy
end

local function offerDestroyCursor()
  if not CursorHasItem() then return end
  local typ, _, link = GetCursorInfo()
  if typ ~= 'item' then return end
  if not StaticPopup_Show then return end
  local name = link and link:match('%[(.-)%]') or ''
  local quality = link and select(3, GetItemInfo(link))
  -- как Blizzard: «хорошие» вещи — DELETE_GOOD_ITEM (ввод DELETE)
  if quality and quality >= 3 and StaticPopupDialogs and StaticPopupDialogs.DELETE_GOOD_ITEM then
    StaticPopup_Show('DELETE_GOOD_ITEM', name)
  elseif StaticPopupDialogs and StaticPopupDialogs.DELETE_ITEM then
    StaticPopup_Show('DELETE_ITEM', name)
  end
end

local function isVirtItemSlot(frame)
  return frame and (frame._ravenClickHook or frame.SlotID ~= nil) and frame.bagFrame
end

local function markOptimistic(bag, slot)
  optimistic[vkey(bag, slot)] = GetTime() + 3
end

-- Убрать «призраков»: вирт-ячейка ещё мапится на реальный слот, который уже пуст.
local function syncFrozenEmpties(scope)
  local map = maps[scope]
  local rev = reverseMaps[scope]
  if not map then return false end
  local changed = false
  for k, v in pairs(map) do
    if type(v) == 'table' then
      if not GetContainerItemLink(v.bag, v.slot) then
        map[k] = false
        if rev then rev[vkey(v.bag, v.slot)] = nil end
        changed = true
      end
    end
  end
  return changed
end

-- Новые предметы в назначении — в пустые вирт-ячейки, БЕЗ пересортировки (не сдвигает сетку).
local function absorbNewItems(scope)
  local map = maps[scope]
  local rev = reverseMaps[scope]
  if not map then return end
  if not next(map) then
    -- карты ещё нет — обычная полная сборка
    rebuildMap(scope)
    return
  end
  syncFrozenEmpties(scope)
  local bags, bagList = B:RavenScan(scope)
  local used = {}
  for _, v in pairs(map) do
    if type(v) == 'table' then
      used[vkey(v.bag, v.slot)] = true
    end
  end
  local newcomers = {}
  for _, bag in ipairs(bagList) do
    local info = bags[bag]
    if info and info.mask == 0 then
      for _, item in ipairs(info.items) do
        local rk = vkey(item.bag, item.slot)
        if not used[rk] then
          newcomers[#newcomers + 1] = item
        end
      end
    end
  end
  if #newcomers == 0 then return 0 end
  local ni = 1
  local keys = {}
  for k in pairs(map) do keys[#keys + 1] = k end
  table_sort(keys)
  for _, k in ipairs(keys) do
    if map[k] == false and ni <= #newcomers then
      local item = newcomers[ni]
      ni = ni + 1
      local visBag, visSlot
      if k < 0 then
        visBag = BANK_CONTAINER
        visSlot = k - BANK_CONTAINER * 1000
      else
        visBag = math.floor(k / 1000)
        visSlot = k % 1000
      end
      map[k] = { bag = item.bag, slot = item.slot, pinned = false }
      if rev then rev[vkey(item.bag, item.slot)] = { bag = visBag, slot = visSlot } end
    end
  end
  return #newcomers - ni + 1 -- сколько не влезло в дырки
end

local function otherOpen(scope)
  local other = (scope == 'bags') and 'bank' or 'bags'
  if enabled(other) and frameFor(other) and frameFor(other):IsShown() then
    return other
  end
  return nil
end

local function clearTransient(scope)
  if held and (not scope or held.scope == scope) then
    held = nil
  end
  if scope then
    -- снять optimistic только по реалам этого scope сложно; чистим все — маркеры короткоживущие
    wipe(optimistic)
  else
    wipe(optimistic)
  end
end

-- Content-sync: убрать призраков + перерисовать. Не трогает порядок сетки.
local function syncContent(scope, forcePaint)
  if not scope or not enabled(scope) then return end
  local changed = syncFrozenEmpties(scope)
  if forcePaint or changed or held or next(optimistic) then
    paintSlots(scope)
  end
end

-- Отложить rebuildMap на LAYOUT_IDLE_SEC тишины (только источник).
local function touchLayoutIdle(scope)
  if not enabled(scope) then return end
  freezeUntil[scope] = GetTime() + LAYOUT_IDLE_SEC
end

local function freezeLayout(scope)
  touchLayoutIdle(scope)
  syncContent(scope, true)
end

-- Content dest: absorb в дырки + paint. freezeUntil не трогает.
local function paintDest(scope)
  if not enabled(scope) then return end
  if not maps[scope] or not next(maps[scope]) then
    B:RavenVirtualRefresh(scope, true)
    return
  end
  local left = absorbNewItems(scope)
  if left and left > 0 then
    B:RavenVirtualRefresh(scope, true)
  else
    syncContent(scope, true)
  end
end

-- Назначение после подтверждённого хода: сразу content и снять layout-freeze с dest
-- (ошибочный freeze от старых багов). НЕ clearTransient — иначе снесёт held/optimistic источника.
local function updateDest(scope)
  if not enabled(scope) then return end
  freezeUntil[scope] = 0
  if held and held.scope == scope then held = nil end
  paintDest(scope)
end

-- Поздний absorb: предмет часто появляется в банке ПОСЛЕ первого updateDest (RTT).
-- Один shot 0.15с мало — ткань x13 оставалась unmapped при живой дырке в map.
local function deferredPaintDest(scope)
  if not scope then return end
  local function shot()
    if not enabled(scope) then return end
    if isFrozen(scope) then
      syncContent(scope, true)
    else
      paintDest(scope)
    end
  end
  C_Timer.After(0.1, shot)
  C_Timer.After(0.35, shot)
  C_Timer.After(0.9, shot)
end

-- Только ITEM_LOCK / явный ход. BAG_UPDATE сюда не звать — он продлевал idle вечно.
-- Freeze layout ТОЛЬКО у источника; dest всегда updateDest без freeze.
noteTransfer = function(changedScope)
  if not changedScope or not enabled(changedScope) then return end
  local other = otherOpen(changedScope)

  if pickupScope and pickupScope == changedScope then
    freezeLayout(changedScope)
    if other and not CursorHasItem() then
      updateDest(other)
      deferredPaintDest(other)
    end
  elseif pickupScope and pickupScope ~= changedScope then
    updateDest(changedScope)
    deferredPaintDest(changedScope)
    freezeLayout(pickupScope)
  else
    -- нет трека клика: absorb в изменившийся scope если он не layout-freeze
    -- (иначе ткань/новые стаки в банке физически есть, а вирт-дырка пустая).
    if isFrozen(changedScope) then
      syncContent(changedScope, true)
    else
      paintDest(changedScope)
    end
    if other then
      if isFrozen(other) then
        syncContent(other, true)
      else
        paintDest(other)
      end
    end
  end
end

-- При открытии/смене вида — не тащить held/optimistic/старый layout-freeze.
local function resetScopeView(scope)
  scope = scope or 'bags'
  freezeUntil[scope] = 0
  clearTransient(scope)
  if enabled(scope) then
    B:RavenVirtualRefresh(scope, true)
  end
end

-- Тикер: (1) content-sync пока layout-freeze, (2) idle-thaw → rebuildMap,
-- (3) снять held, когда курсор пуст, (4) добрать unmapped в незамороженный dest.
local thawFrame = CreateFrame('Frame')
thawFrame:SetScript('OnUpdate', function(self, elapsed)
  self.acc = (self.acc or 0) + elapsed
  if self.acc < CONTENT_TICK then return end
  local dt = self.acc
  self.acc = 0
  local now = GetTime()

  if held and not CursorHasItem() then
    local sc = held.scope
    held = nil
    if sc then syncContent(sc, true) end
  end

  self.absorbAcc = (self.absorbAcc or 0) + dt
  local doAbsorb = self.absorbAcc >= 0.45
  if doAbsorb then self.absorbAcc = 0 end

  for _, scope in ipairs({ 'bags', 'bank' }) do
    local untilT = freezeUntil[scope] or 0
    local vendorFrozen = scope == 'bags' and _G.MerchantFrame and _G.MerchantFrame:IsShown()
    if untilT > 0 or vendorFrozen then
      if vendorFrozen or now < untilT then
        if enabled(scope) then syncContent(scope) end
      else
        freezeUntil[scope] = 0
        if enabled(scope) then
          B:RavenVirtualRefresh(scope, true)
        end
      end
    else
      if enabled(scope) and frameFor(scope) and frameFor(scope):IsShown() then
        if doAbsorb then
          -- подхватить опоздавшие стаки (ткань в банке после bags→bank)
          paintDest(scope)
        elseif next(optimistic) then
          syncContent(scope)
        end
      end
    end
  end
  -- pickupScope держим, пока курсор/короткий idle после дропа (банк 2-й клик)
  if pickupScope and not CursorHasItem() then
    self.idle = (self.idle or 0) + dt
    if self.idle >= 2.0 then
      pickupScope = nil
      self.idle = 0
    end
  else
    self.idle = 0
  end
end)

-- Визуальные слоты обычных (mask==0) контейнеров в порядке BagIDs.
local function normalVisualSlots(scope)
  local list = {}
  local frame = frameFor(scope)
  if not frame or not frame.BagIDs then return list end
  local bags = B:RavenScan(scope)
  for _, bagID in ipairs(frame.BagIDs) do
    if bagID ~= (KEYRING_CONTAINER or -2) and bagID ~= (REAGENTBANK_CONTAINER or -3) then
      local info = bags[bagID]
      if info and info.mask == 0 then
        local n = GetContainerNumSlots(bagID) or 0
        for slot = 1, n do
          list[#list + 1] = { bag = bagID, slot = slot }
        end
      end
    end
  end
  return list
end

rebuildMap = function(scope)
  scope = scope or 'bags'
  local map = maps[scope]
  local visIdx = visualIndexOf[scope]
  local rev = reverseMaps[scope]
  wipe(map)
  wipe(visIdx)
  wipe(rev)
  if not enabled(scope) then return end
  if scope == 'bank' then
    local bf = B.BankFrame
    if not (bf and bf:IsShown()) then return end
  end

  local bags, bagList = B:RavenScan(scope)
  local items = {}
  for _, bag in ipairs(bagList) do
    local info = bags[bag]
    if info and info.mask == 0 then
      for _, item in ipairs(info.items) do
        items[#items + 1] = item
      end
    end
  end

  local visuals = normalVisualSlots(scope)
  local capacity = #visuals
  if capacity == 0 then return end

  --[[ ПИНЫ ВРЕМЕННО ВЫКЛЮЧЕНЫ
  local pins = pinsFor(scope)
  local used = {}
  local pinnedAt = {}

  for key, pin in pairs(pins) do
    local cell = tonumber(key)
    if cell and cell >= 1 and cell <= capacity then
      local idx = findItemForPin(pin, items, used)
      if idx then
        pinnedAt[cell] = items[idx]
        used[idx] = true
      else
        pins[key] = nil
      end
    end
  end
  --]]

  local free = {}
  for i, item in ipairs(items) do
    free[#free + 1] = item
  end
  B:RavenOrderItems(free)

  local fi = 1
  for i = 1, capacity do
    local vis = visuals[i]
    visIdx[vkey(vis.bag, vis.slot)] = i
    local item
    --[[ ПИНЫ ВРЕМЕННО ВЫКЛЮЧЕНЫ
    item = pinnedAt[i]
    --]]
    if not item and fi <= #free then
      item = free[fi]
      fi = fi + 1
    end
    if item then
      map[vkey(vis.bag, vis.slot)] = { bag = item.bag, slot = item.slot, pinned = false }
      rev[vkey(item.bag, item.slot)] = { bag = vis.bag, slot = vis.slot }
    else
      map[vkey(vis.bag, vis.slot)] = false
    end
  end
end

function B:RavenVirtualRebuildMap(scope)
  if scope == 'bank' or scope == 'bags' then
    rebuildMap(scope)
  else
    rebuildMap('bags')
    rebuildMap('bank')
  end
end

local function realFor(scope, bagID, slotID)
  local m = maps[scope][vkey(bagID, slotID)]
  if m == nil then return bagID, slotID, false end
  if m == false then return nil, nil, true end
  return m.bag, m.slot, true
end

local function lookupMapped(bagID, slotID)
  local scope = isBankBagID(bagID) and 'bank' or 'bags'
  if not enabled(scope) then return nil end
  return maps[scope][vkey(bagID, slotID)], scope
end

-- ----- подмена UpdateSlot / GetContainerItemInfo -----
local origUpdateSlot
local origGetContainerItemInfo
local remapBag, remapSlot

-- SetID on bag slots can ADDON_ACTION_BLOCKED in combat. Always keep SlotID;
-- try SetID via pcall (never defer — deferred IDs desync icons/tooltips).
local function safeSetID(slot, slotID)
  if not slot then return end
  slot.SlotID = slotID
  slot._ravenSetIDPending = nil
  if InCombatLockdown and InCombatLockdown() then
    -- Skip the protected call; GetID hook / SlotID still work for remaps.
    return
  end
  pcall(slot.SetID, slot, slotID)
end

local function clearSlotRemapState(slot, bagID, slotID)
  if not slot then return end
  slot.ravenReal = nil
  slot.ravenPinned = nil
  if slot.GetBagID == slot._ravenGetBagID then
    slot.GetBagID = slot._ravenOrigGetBagID
  end
  if slot.GetID == slot._ravenGetID then
    slot.GetID = slot._ravenOrigGetID
  end
  if slot.itemLocation and slot.itemLocation.SetBagAndSlot then
    slot.itemLocation:SetBagAndSlot(bagID, slotID)
  end
  safeSetID(slot, slotID)
  slot.BagID = bagID
  -- выключить secure-use оверлей
  local s = slot._ravenUseSecure
  if s and not (InCombatLockdown and InCombatLockdown()) then
    s._ravenUseBag, s._ravenUseSlot = nil, nil
    s:SetAttribute('type1', nil)
    s:SetAttribute('macrotext1', nil)
    s:SetAttribute('type2', nil)
    s:SetAttribute('macrotext2', nil)
    s:EnableMouse(false)
  end
end

-- UseContainerItem защищён: из addon OnClick на Raven часто no-op.
-- ПКМ → SecureActionButton /use bag slot. Parent MUST NOT be BagFrame/slot:
-- SecureActionButton under ElvUI_ContainerFrame → BagFrame:Show() ADDON_ACTION_BLOCKED in combat.
local secureUseHost
local function getSecureUseHost()
  if not secureUseHost then
    secureUseHost = CreateFrame('Frame', 'ElvUI_RavenBagSecureHost', UIParent)
    secureUseHost:SetFrameStrata('HIGH')
    -- Always created shown; we Hide the host when bags close so leftover
    -- SecureActionButtons cannot steal clicks (child Hide is blocked in combat).
    secureUseHost:Show()
  end
  return secureUseHost
end

-- Host Show/Hide: OOC from Lua; in combat only via SecureHandler snippets.
local function setSecureHostShown(shown)
  local host = getSecureUseHost()
  if InCombatLockdown and InCombatLockdown() then
    B._ravenHostShownPending = shown and true or false
    return
  end
  B._ravenHostShownPending = nil
  if shown then
    if not host:IsShown() then host:Show() end
  else
    if host:IsShown() then host:Hide() end
  end
end

local function slotOfSecure(self)
  return self and self._ravenSlot
end

local function updateUseSecure(slot, realBag, realSlot, active)
  if not slot then return end
  if InCombatLockdown and InCombatLockdown() then
    slot._ravenUseSecurePending = { realBag, realSlot, active }
    return
  end
  slot._ravenUseSecurePending = nil

  local host = getSecureUseHost()
  local s = slot._ravenUseSecure
  if s and s:GetParent() ~= host then
    -- migrate old slot-parented overlays (they poisoned BagFrame:Show in combat)
    s:SetParent(host)
  end
  if not s then
    s = CreateFrame('Button', nil, host, 'SecureActionButtonTemplate')
    s:RegisterForClicks('LeftButtonUp', 'RightButtonUp')
    s:RegisterForDrag('LeftButton')
    s:SetScript('OnEnter', function(self)
      local p = slotOfSecure(self)
      local fn = p and p:GetScript('OnEnter')
      if fn then fn(p) end
    end)
    s:SetScript('OnLeave', function(self)
      local p = slotOfSecure(self)
      local fn = p and p:GetScript('OnLeave')
      if fn then fn(p) end
    end)
    -- Feed Pet / SpellIsTargeting: ЛКМ должен /use bag slot, не Pickup.
    s:SetScript('PreClick', function(self, button)
      if button ~= 'LeftButton' then return end
      if InCombatLockdown and InCombatLockdown() then return end
      self:SetAttribute('type1', nil)
      self:SetAttribute('macrotext1', nil)
      self._ravenSpellTargetClick = nil
      if not (SpellIsTargeting and SpellIsTargeting()) then return end
      local rb, rs = self._ravenUseBag, self._ravenUseSlot
      if rb == nil or rs == nil then return end
      self:SetAttribute('type1', 'macro')
      self:SetAttribute('macrotext1', string.format('/use %d %d', rb, rs))
      self._ravenSpellTargetClick = true
    end)
    s:HookScript('OnClick', function(self, button, ...)
      if button ~= 'LeftButton' then return end
      local p = slotOfSecure(self)
      if not p then return end
      if self._ravenSpellTargetClick then
        self._ravenSpellTargetClick = nil
        if not (InCombatLockdown and InCombatLockdown()) then
          self:SetAttribute('type1', nil)
          self:SetAttribute('macrotext1', nil)
        end
        return
      end
      if p._ravenSkipClick then
        p._ravenSkipClick = nil
        if CursorHasItem() and held then
          PickupContainerItem(held.bag, held.slot)
          held = nil
        end
        return
      end
      local fn = p:GetScript('OnClick')
      if fn then fn(p, button, ...) end
    end)
    s:SetScript('OnDragStart', function(self, ...)
      if SpellIsTargeting and SpellIsTargeting() then return end
      local p = slotOfSecure(self)
      if p then p._ravenSkipClick = true end
      local fn = p and p:GetScript('OnDragStart')
      if fn then fn(p, ...) end
    end)
    s:SetScript('OnReceiveDrag', function(self, ...)
      local p = slotOfSecure(self)
      local fn = p and p:GetScript('OnReceiveDrag')
      if fn then fn(p, ...) end
    end)
    slot._ravenUseSecure = s
  end

  if s._ravenSlot ~= slot then
    s._ravenSlot = slot
    s:ClearAllPoints()
    s:SetAllPoints(slot)
    s:SetFrameStrata(slot:GetFrameStrata() or 'HIGH')
    s:SetFrameLevel((slot:GetFrameLevel() or 0) + 5)
  end

  -- Secure оверлей нужен всегда: UseContainerItem из addon OnClick на Raven =
  -- ADDON_ACTION_FORBIDDEN (см. bag-debug / RavenGuildBank). Отключение у почты
  -- оставляло сумки «некликабельными» после Send/закрытия Mail.

  if active and realBag ~= nil and realSlot ~= nil and slot:IsVisible() then
    -- Skip SetAttribute/Show when already wired to the same bag/slot (open/close hitch).
    if s._ravenUseBag == realBag and s._ravenUseSlot == realSlot and s:IsShown() and s:IsMouseEnabled() then
      return
    end
    s._ravenUseBag, s._ravenUseSlot = realBag, realSlot
    local macro = string.format('/use %d %d', realBag, realSlot)
    if s:GetAttribute('type2') ~= 'macro' or s:GetAttribute('macrotext2') ~= macro then
      s:SetAttribute('type2', 'macro')
      s:SetAttribute('macrotext2', macro)
    end
    setSecureHostShown(true)
    s:EnableMouse(true)
    s:Show()
  else
    if not s:IsShown() and not s:IsMouseEnabled() and not s._ravenUseBag then
      return
    end
    s._ravenUseBag, s._ravenUseSlot = nil, nil
    if s:GetAttribute('type2') or s:GetAttribute('type1') then
      s:SetAttribute('type1', nil)
      s:SetAttribute('macrotext1', nil)
      s:SetAttribute('type2', nil)
      s:SetAttribute('macrotext2', nil)
    end
    s:EnableMouse(false)
    s:Hide()
  end
end

local function hookUpdate()
  if origUpdateSlot then return end
  origUpdateSlot = B.UpdateSlot
  origGetContainerItemInfo = B.GetContainerItemInfo

  -- Cooldown must use ravenReal (visual BagID/SlotID is remapped layout).
  if B.UpdateCooldown and not B._ravenUpdateCooldownHooked then
    B._ravenUpdateCooldownHooked = true
    local origCD = B.UpdateCooldown
    function B:UpdateCooldown(slot)
      if slot and slot.ravenReal then
        local savedBag, savedSlot = slot.BagID, slot.SlotID
        slot.BagID, slot.SlotID = slot.ravenReal.bag, slot.ravenReal.slot
        local ok, err = pcall(origCD, self, slot)
        slot.BagID, slot.SlotID = savedBag, savedSlot
        if not ok then error(err) end
        return
      end
      return origCD(self, slot)
    end
  end

  function B:GetContainerItemInfo(containerIndex, slotIndex)
    if remapBag ~= nil then
      if remapBag == false then return emptyInfo end
      if isHiddenReal(remapBag, remapSlot) then return emptyInfo end
      return displayInfo(origGetContainerItemInfo(self, remapBag, remapSlot), remapBag, remapSlot)
    end
    -- Во время Sort оставляем вирт-карту (физические ходы идут мимо UI).
    local m = lookupMapped(containerIndex, slotIndex)
    if m == false then return emptyInfo end
    if m then
      if isHiddenReal(m.bag, m.slot) then return emptyInfo end
      return displayInfo(origGetContainerItemInfo(self, m.bag, m.slot), m.bag, m.slot)
    end
    if isHiddenReal(containerIndex, slotIndex) then return emptyInfo end
    return displayInfo(origGetContainerItemInfo(self, containerIndex, slotIndex), containerIndex, slotIndex)
  end

  function B:UpdateSlot(frame, bagID, slotID)
    if updating then
      return origUpdateSlot(self, frame, bagID, slotID)
    end

    local scope = scopeOf(frame)
    if not (scope and enabled(scope)) then
      local bag = frame and frame.Bags and frame.Bags[bagID]
      local slot = bag and bag[slotID]
      clearSlotRemapState(slot, bagID, slotID)
      return origUpdateSlot(self, frame, bagID, slotID)
    end

    -- bagID/slotID здесь всегда визуальные (см. OnEvent ITEM_LOCK → полный refresh)
    local bag = frame.Bags[bagID]
    local slot = bag and bag[slotID]
    if not slot then return end

    local realBag, realSlot, remapped = realFor(scope, bagID, slotID)

    -- GetBagID/GetID всегда → ravenReal (иначе шаблонный OnClick бьёт мимо ремапа).
    -- clearSlotRemapState снимает GetBagID, но оставляет _ravenGetBagID — всегда rebind.
    if not slot._ravenGetBagID then
      slot._ravenOrigGetBagID = slot.GetBagID
      slot._ravenGetBagID = function(s)
        if s.ravenReal then return s.ravenReal.bag end
        if s._ravenOrigGetBagID then return s:_ravenOrigGetBagID() end
        return s.BagID
      end
    end
    slot.GetBagID = slot._ravenGetBagID
    if not slot._ravenGetID then
      slot._ravenOrigGetID = slot.GetID
      slot._ravenGetID = function(s)
        if s.ravenReal then return s.ravenReal.slot end
        if s._ravenOrigGetID then return s:_ravenOrigGetID() end
        return s.SlotID
      end
    end
    slot.GetID = slot._ravenGetID

    if not remapped then
      slot.ravenReal = { bag = bagID, slot = slotID }
      slot.ravenPinned = nil
      slot.BagID = bagID
      safeSetID(slot, slotID)
      if slot.itemLocation and slot.itemLocation.SetBagAndSlot then
        slot.itemLocation:SetBagAndSlot(bagID, slotID)
      end
      updateUseSecure(slot, bagID, slotID, enabled(scope))
      return origUpdateSlot(self, frame, bagID, slotID)
    end

    if realBag then
      slot.ravenReal = { bag = realBag, slot = realSlot }
      local m = maps[scope][vkey(bagID, slotID)]
      slot.ravenPinned = m and m.pinned
      remapBag, remapSlot = realBag, realSlot
      if slot.itemLocation and slot.itemLocation.SetBagAndSlot then
        slot.itemLocation:SetBagAndSlot(realBag, realSlot)
      elseif ItemLocation and ItemLocation.CreateFromBagAndSlot then
        slot.itemLocation = ItemLocation:CreateFromBagAndSlot(realBag, realSlot)
      end
      updateUseSecure(slot, realBag, realSlot, true)
    else
      slot.ravenReal = nil
      slot.ravenPinned = nil
      remapBag, remapSlot = false, false
      if slot.itemLocation and slot.itemLocation.SetBagAndSlot then
        slot.itemLocation:SetBagAndSlot(bagID, slotID)
      end
      updateUseSecure(slot, nil, nil, false)
    end

    -- BagID/SlotID/SetID — визуальные (Layout/ElvUI). Клики — GetBagID/GetID/ravenReal.
    -- BankItemButtonGeneric_OnClick берёт BANK_CONTAINER+GetID → на ремапе в bag 5+
    -- это чужой слот; банк поэтому в OnClick идёт через ravenReal явно.
    slot.BagID = bagID
    safeSetID(slot, slotID)

    updating = true
    local ok, err = pcall(origUpdateSlot, self, frame, bagID, slotID)
    updating = false
    remapBag, remapSlot = nil, nil
    if not ok then error(err) end

    slot.BagID = bagID
    safeSetID(slot, slotID)
  end
end

-- ----- клики: пустая ячейка → пин -----
-- ensureSlotHooks уже forward-declare выше; повторный local оставлял paintSlots с nil.
local function findVisualCoords(frame, slotBtn)
  if not frame or not frame.Bags then return nil end
  for vb, bagFrame in pairs(frame.Bags) do
    if type(vb) == 'number' and type(bagFrame) == 'table' then
      for vs, s in pairs(bagFrame) do
        if s == slotBtn and type(vs) == 'number' then
          return vb, vs
        end
      end
    end
  end
  return nil
end

local function putCursorAnywhere(scope)
  if scope == 'bank' then
    local frame = B.BankFrame
    if frame and frame.BagIDs then
      for _, bagID in ipairs(frame.BagIDs) do
        if PutItemInBag then PutItemInBag(bagID) end
        if not CursorHasItem() then return end
      end
    end
    return
  end
  if PutItemInBackpack then PutItemInBackpack() end
  if CursorHasItem() then
    for b = 1, NUM_BAG_SLOTS do
      if PutItemInBag then PutItemInBag(b) end
      if not CursorHasItem() then break end
    end
  end
end

-- Перенос сумки (PickupBagFromSlot): слот экипировки locked, курсор с сумкой.
-- Вирт-ячейки НЕ должны звать PickupContainerItem — иначе сумка «снимается» визуально,
-- а lock банка остаётся навсегда (до /reload).
local function isBagEquipMove()
  if not IsInventoryItemLocked then return false end
  for i = 1, NUM_BAG_SLOTS do
    local inv = ContainerIDToInventoryID and ContainerIDToInventoryID(i)
    if inv and IsInventoryItemLocked(inv) then return true end
  end
  local numBank = NUM_BANKBAGSLOTS or 6
  if BankButtonIDToInvSlotID then
    for i = 1, numBank do
      local inv = BankButtonIDToInvSlotID(i)
      if inv and IsInventoryItemLocked(inv) then return true end
    end
  end
  -- ElvUI holder: GetInventorySlot() (на 1.14 bank bags ≈ 76+)
  for _, scope in ipairs({ 'bags', 'bank' }) do
    local frame = frameFor(scope)
    local holder = frame and frame.ContainerHolder
    if holder then
      for _, child in ipairs({ holder:GetChildren() }) do
        local inv = child.GetInventorySlot and child:GetInventorySlot()
        if inv and IsInventoryItemLocked(inv) then return true end
      end
    end
  end
  return false
end

ensureSlotHooks = function(frame)
  if not frame or not frame.BagIDs then return end
  local scope = scopeOf(frame)
  if not scope then return end
  for _, bagID in ipairs(frame.BagIDs) do
    local bag = frame.Bags[bagID]
    if bag then
      local n = B:GetContainerNumSlots(bagID) or 0
      for slotID = 1, n do
        local slot = bag[slotID]
        if slot and not slot._ravenClickHook then
          slot._ravenClickHook = true
          slot._ravenVisBag = bagID
          slot._ravenVisSlot = slotID
          slot._ravenScope = scope

          -- Реал на момент клика/тултипа: из актуальной map[vis], не stale ravenReal.
          local function resolveReal(self)
            local sc = self._ravenScope or scopeOf(self.bagFrame)
            local vb, vs = self._ravenVisBag, self._ravenVisSlot
            if sc and vb and vs and maps[sc] then
              local m = maps[sc][vkey(vb, vs)]
              if type(m) == 'table' then
                return m.bag, m.slot, sc
              end
              if m == false then
                return nil, nil, sc
              end
            end
            if self.ravenReal then
              return self.ravenReal.bag, self.ravenReal.slot, sc
            end
            return nil, nil, sc
          end

          -- Тултип: шаблон Cont/Bank бьёт parent:GetID()+GetID → пустой/чужой бокс.
          -- UpdateTooltip + хук OnEnter переписывают на resolveReal; без Show — серый пустой фрейм.
          slot._ravenOrigUpdateTooltip = slot.UpdateTooltip
          slot.UpdateTooltip = function(self)
            local sc = self._ravenScope or scopeOf(self.bagFrame)
            if not (sc and enabled(sc)) then
              if self._ravenOrigUpdateTooltip then
                return self:_ravenOrigUpdateTooltip()
              end
              return
            end
            if not GameTooltip or GameTooltip:IsForbidden() then return end
            local rb, rs = resolveReal(self)
            if not rb then
              GameTooltip:Hide()
              return
            end
            local link = GetContainerItemLink(rb, rs)
            if not link then
              GameTooltip:Hide()
              return
            end
            -- На 1.14 SetBagItem возвращает false/0 даже при успехе (не «ошибка»).
            -- if not SetBagItem() → всегда SetHyperlink и тултип пустой/пропадает.
            GameTooltip:SetOwner(self, 'ANCHOR_RIGHT')
            GameTooltip:SetBagItem(rb, rs)
            if (GameTooltip:NumLines() or 0) == 0 then
              GameTooltip:SetHyperlink(link)
            end
            GameTooltip:Show()
          end
          slot:HookScript('OnEnter', function(self)
            local sc = self._ravenScope or scopeOf(self.bagFrame)
            if sc and enabled(sc) then
              self:UpdateTooltip()
            end
          end)
          slot:HookScript('OnLeave', function(self)
            local sc = self._ravenScope or scopeOf(self.bagFrame)
            if sc and enabled(sc) and GameTooltip and not GameTooltip:IsForbidden() then
              if GameTooltip:IsOwned(self) then
                GameTooltip:Hide()
              end
            end
          end)

          local function ravenPickup(self)
            local rb, rs = resolveReal(self)
            if not rb then return end
            PickupContainerItem(rb, rs)
          end

          -- Клики всегда через resolveReal. Шаблонный OnClick — нельзя (parent:GetID).
          -- IsModifiedClick() без аргумента на 1.14 — нельзя.
          slot._ravenOrigOnClick = slot:GetScript('OnClick')
          slot:RegisterForClicks('LeftButtonUp', 'RightButtonUp')
          slot:SetScript('OnClick', function(self, button, ...)
            local sc = self._ravenScope or scopeOf(self.bagFrame)
            if not (sc and enabled(sc)) then
              if self._ravenOrigOnClick then
                return self._ravenOrigOnClick(self, button, ...)
              end
              return
            end

            -- tail click from StackSplit OK: do not Pickup/merge the split stack
            if splitClickGuarded() then return end

            -- меню сумок банка/персонажа: не перехватывать экипировку сумки
            if isBagEquipMove() then
              if self._ravenOrigOnClick then
                return self._ravenOrigOnClick(self, button, ...)
              end
              return
            end

            local rb, rs = resolveReal(self)
            if not CursorHasItem() then
              pickupScope = sc
            end

            -- Пустая вирт-ячейка: не «новый» слот — вернуть в исходный held.
            -- putCursorAnywhere только если held нет (чужой курсор / банк и т.п.).
            if not rb then
              if CursorHasItem() then
                if held and held.scope == sc then
                  PickupContainerItem(held.bag, held.slot)
                  held = nil
                elseif isItemTransferContext() then
                  putCursorAnywhere(sc)
                elseif held then
                  PickupContainerItem(held.bag, held.slot)
                  held = nil
                else
                  putCursorAnywhere(sc)
                end
              end
              return
            end

            local link = GetContainerItemLink(rb, rs)
            -- Shift is both CHATLINK and SPLITSTACK. Swallow only if the link
            -- was actually inserted into chat; otherwise fall through to split.
            if link and IsModifiedClick and (IsModifiedClick('CHATLINK') or IsModifiedClick('DRESSUP')) then
              if HandleModifiedItemClick and HandleModifiedItemClick(link) then
                return
              end
            end
            if button == 'LeftButton' then
              if self._ravenSkipClick then
                self._ravenSkipClick = nil
                if CursorHasItem() and held then
                  PickupContainerItem(held.bag, held.slot)
                  held = nil
                end
                return
              end
              -- Feed Pet и др.: синий курсор → цель заклинания, не взять в курсор.
              -- Secure type1=/use обычно уже отработал; здесь fallback без оверлея.
              if SpellIsTargeting and SpellIsTargeting() then
                local itemID = select(10, GetContainerItemInfo(rb, rs))
                if SpellTargetItem and itemID and (not SpellCanTargetItemID or SpellCanTargetItemID(itemID)) then
                  SpellTargetItem(itemID)
                elseif UseContainerItem then
                  UseContainerItem(rb, rs)
                end
                return
              end
              if IsModifiedClick and IsModifiedClick('SPLITSTACK') then
                local count = select(2, GetContainerItemInfo(rb, rs))
                count = tonumber(count) or 0
                if count > 1 and OpenStackSplitFrame then
                  OpenStackSplitFrame(count, self, 'BOTTOMLEFT', 'TOPLEFT')
                  self.SplitStack = function(_, split)
                    splitClickGuardUntil = GetTime() + 0.25
                    if SplitContainerItem then SplitContainerItem(rb, rs, split) end
                  end
                  return
                end
              end
              local had = CursorHasItem()
              PickupContainerItem(rb, rs)
              if not had and CursorHasItem() then
                markHeld(sc, rb, rs)
                -- не syncContent: слот должен остаться «как был», без серого/пустого
              elseif had and not CursorHasItem() then
                held = nil
                optimistic[vkey(rb, rs)] = nil
                syncContent(sc, true)
              end
            elseif button == 'RightButton' then
              -- Use/каст: SecureActionButton оверлей (`/use bag slot`). Сюда ПКМ
              -- почти не доходит. Fallback + optimistic только при переносе.
              if UseContainerItem then
                UseContainerItem(rb, rs)
              end
              if isItemTransferContext() then
                -- Почта: предмет остаётся в сумке (lock) — optimistic даёт чёрную
                -- иконку на ~3 с. Прячем только когда слот реально опустеет (банк/vendor).
                local mailOpen = _G.MailFrame and _G.MailFrame:IsShown()
                if not mailOpen then
                  markOptimistic(rb, rs)
                end
                local other = otherOpen(sc)
                if other then
                  freezeLayout(sc)
                  updateDest(other)
                  deferredPaintDest(other)
                else
                  syncContent(sc, true)
                end
              end
            end
          end)

          slot._ravenOrigDrag = slot:GetScript('OnDragStart')
          slot:SetScript('OnDragStart', function(self, ...)
            if SpellIsTargeting and SpellIsTargeting() then return end
            local sc = self._ravenScope or scopeOf(self.bagFrame)
            if sc and enabled(sc) then
              self._ravenSkipClick = true -- не дублировать Pickup в OnClick после drag
              if not CursorHasItem() then pickupScope = sc end
              local rb, rs = resolveReal(self)
              ravenPickup(self)
              if rb and CursorHasItem() then
                markHeld(sc, rb, rs)
              end
              return
            end
            if self._ravenOrigDrag then return self._ravenOrigDrag(self, ...) end
          end)

          slot._ravenOrigReceive = slot:GetScript('OnReceiveDrag')
          slot:SetScript('OnReceiveDrag', function(self, ...)
            local sc = self._ravenScope or scopeOf(self.bagFrame)
            if sc and enabled(sc) then
              if isBagEquipMove() then
                if self._ravenOrigReceive then return self._ravenOrigReceive(self, ...) end
                return
              end
              local rb, rs = resolveReal(self)
              if rb then
                -- занятая ячейка: обмен; если это тот же held — просто положить обратно
                if held and held.bag == rb and held.slot == rs then
                  PickupContainerItem(rb, rs)
                  held = nil
                else
                  PickupContainerItem(rb, rs)
                  if not CursorHasItem() then held = nil end
                end
              elseif CursorHasItem() then
                -- пустая вирт-ячейка внутри сумок = отмена, назад в исходный слот
                if held then
                  PickupContainerItem(held.bag, held.slot)
                  held = nil
                elseif isItemTransferContext() then
                  putCursorAnywhere(sc)
                end
              end
              return
            end
            if self._ravenOrigReceive then return self._ravenOrigReceive(self, ...) end
          end)

          --[[ ПИНЫ ВРЕМЕННО ВЫКЛЮЧЕНЫ: drop на пустую ячейку → закрепление
          slot:HookScript('PreClick', function(self)
            ...
          end)
          --]]
        end
      end
    end
  end
end

-- force=true — игнорировать freeze (открытие сумок / конец Sort / смена режима).
function B:RavenVirtualRefresh(scope, force)
  local function refreshOne(sc)
    local frame = frameFor(sc)
    if not (frame and frame:IsShown()) then
      if enabled(sc) then rebuildMap(sc) end
      return
    end
    if not enabled(sc) then
      wipe(maps[sc])
      wipe(reverseMaps[sc])
      B:UpdateAllSlots(frame)
      return
    end
    if not force and isFrozen(sc) then
      paintSlots(sc)
      return
    end
    rebuildMap(sc)
    mapDirty[sc] = false
    ensureSlotHooks(frame)
    B:UpdateAllSlots(frame)
  end

  if scope == 'bags' or scope == 'bank' then
    refreshOne(scope)
  else
    refreshOne('bags')
    refreshOne('bank')
  end
end

function B:RavenVirtualOnSortFinished(scope)
  scope = scope or 'bags'
  clearPins(scope)
  freezeUntil[scope] = 0
  B:RavenVirtualRefresh(scope, true)
end

function B:RavenVirtualClearPins(scope)
  clearPins(scope or 'bags')
end

function B:RavenVirtualIsShown(scope)
  scope = scope or 'bags'
  local frame = frameFor(scope)
  return enabled(scope) and frame and frame:IsShown()
end

function B:RavenVirtualOpen()
  physOverride.bags = false
  if B.BagFrame and not B.BagFrame:IsShown() then
    if B.BagFrame.firstOpen and not (InCombatLockdown and InCombatLockdown()) then
      B:UpdateAllSlots(B.BagFrame)
      B.BagFrame.firstOpen = nil
    end
    B.BagFrame:Show()
  end
  if InCombatLockdown and InCombatLockdown() then
    B._ravenViewPending = 'bags'
    return
  end
  B:RavenVirtualRefresh('bags')
end

function B:RavenVirtualClose() end

function B:RavenVirtualIsPhysicalOverride(scope)
  return physOverride[scope or 'bags']
end

function B:RavenVirtualClearPhysicalOverride(scope)
  if scope == 'bags' or scope == 'bank' then
    physOverride[scope] = false
  else
    physOverride.bags = false
    physOverride.bank = false
  end
end

function B:RavenVirtualApplyMode()
  hookBags()
  hookUpdate()
  physOverride.bags = false
  physOverride.bank = false
  if conf() and conf().enable then
    if B.BagFrame and B.BagFrame:IsShown() then B:RavenVirtualRefresh('bags') end
    if B.BankFrame and B.BankFrame:IsShown() then B:RavenVirtualRefresh('bank') end
    E:Print('Raven: виртуальный режим — сумки и банк (тот же ElvUI-кадр, порядок виртуальный).')
  else
    wipe(maps.bags)
    wipe(maps.bank)
    if B.BagFrame and B.BagFrame:IsShown() then B:UpdateAllSlots(B.BagFrame) end
    if B.BankFrame and B.BankFrame:IsShown() then B:UpdateAllSlots(B.BankFrame) end
    E:Print('Raven: виртуальный режим выключен.')
  end
end

function B:RavenVirtualBuildLayout(scope)
  scope = scope or 'bags'
  rebuildMap(scope)
  local sections = {}
  local bags = B:RavenScan(scope)
  local bagList = {}
  for bag in pairs(bags) do bagList[#bagList + 1] = bag end
  table_sort(bagList)
  local byMask = {}
  for _, bag in ipairs(bagList) do
    local info = bags[bag]
    if info.mask ~= 0 then
      byMask[info.mask] = byMask[info.mask] or { title = 'Спец', mask = info.mask, cells = {} }
      for _, item in ipairs(info.items) do
        byMask[info.mask].cells[#byMask[info.mask].cells + 1] = { bag = item.bag, slot = item.slot, item = item }
      end
    end
  end
  for _, sec in pairs(byMask) do sections[#sections + 1] = sec end
  local cells = {}
  local visuals = normalVisualSlots(scope)
  for _, vis in ipairs(visuals) do
    local m = maps[scope][vkey(vis.bag, vis.slot)]
    if m and m ~= false then
      cells[#cells + 1] = { bag = m.bag, slot = m.slot, pinned = m.pinned }
    else
      cells[#cells + 1] = { empty = true }
    end
  end
  sections[#sections + 1] = { title = (scope == 'bank') and 'Банк' or 'Рюкзак', mask = 0, cells = cells }
  return sections, #visuals
end

-- ----- автодолив -----
local function tryAutoSpecialty()
  autoPending = false
  local c = conf()
  if not c or not c.enable or c.autoSpecialty == false then return end
  if B.RavenIsBusy and B:RavenIsBusy() then return end
  if isFrozen('bags') then return end
  if CursorHasItem() then return end
  if B:RavenNeedsSpecialtyFill('bags') then
    B:RavenSpecialtyFill('bags', true)
  end
end

local function scheduleAutoSpecialty()
  local c = conf()
  if not c or not c.enable or c.autoSpecialty == false then return end
  if autoPending then return end
  if isFrozen('bags') then return end
  autoPending = true
  C_Timer.After(0.4, tryAutoSpecialty)
end

local function holderWantsPhysical(scope)
  local frame = frameFor(scope)
  local holder = frame and frame.ContainerHolder
  return holder and holder:IsShown()
end

-- Slot textures survive Hide/Show. Full UpdateAllSlots (~17–27ms) freezes the 3D world
-- (portal spin, etc.); reopen with a warm remap only restores secure overlays.
local function restoreSecureOverlays(scope)
  local frame = frameFor(scope)
  if not (frame and frame.Bags and frame.BagIDs) then return end
  local virtOn = enabled(scope)
  for _, bagID in ipairs(frame.BagIDs) do
    local bag = frame.Bags[bagID]
    if bag then
      local n = B:GetContainerNumSlots(bagID) or 0
      for slotID = 1, n do
        local slot = bag[slotID]
        if slot then
          if virtOn and slot.ravenReal then
            updateUseSecure(slot, slot.ravenReal.bag, slot.ravenReal.slot, true)
          else
            updateUseSecure(slot, bagID, slotID, virtOn)
          end
        end
      end
    end
  end
end

-- Spread UpdateBagSlots across frames (~3ms budget) so open/close doesn't hitch.
local staggerUpdater = CreateFrame('Frame')
local function staggerUpdateAllSlots(frame, onDone)
  if not frame then
    if onDone then onDone() end
    return
  end
  local bagIDs = {}
  for _, bagID in next, frame.BagIDs do
    bagIDs[#bagIDs + 1] = bagID
  end
  local i = 1
  staggerUpdater:SetScript('OnUpdate', function(self)
    if not frame:IsShown() then
      self:SetScript('OnUpdate', nil)
      return
    end
    local deadline = (debugprofilestop and debugprofilestop() or 0) + 3
    while i <= #bagIDs do
      B:UpdateBagSlots(frame, bagIDs[i])
      i = i + 1
      if debugprofilestop and debugprofilestop() >= deadline then
        return
      end
    end
    self:SetScript('OnUpdate', nil)
    if onDone then onDone() end
  end)
end

local function applyViewMode(scope)
  scope = scope or 'bags'
  if not (conf() and conf().enable) then return end
  local frame = frameFor(scope)
  if not (frame and frame:IsShown()) then return end
  -- CreateFrame(SecureActionButton) / SetAttribute → ADDON_ACTION_BLOCKED in combat.
  if InCombatLockdown and InCombatLockdown() then
    B._ravenViewPending = scope
    return
  end
  if holderWantsPhysical(scope) then
    physOverride[scope] = true
    freezeUntil[scope] = 0
    clearTransient(scope)
    wipe(maps[scope])
    wipe(reverseMaps[scope])
    markMapDirty(scope)
    staggerUpdateAllSlots(frame)
  else
    physOverride[scope] = false
    freezeUntil[scope] = 0
    clearTransient(scope)
    local needRebuild = mapDirty[scope] or not next(maps[scope])
    if needRebuild then
      mapDirty[scope] = false
      rebuildMap(scope)
      ensureSlotHooks(frame)
      staggerUpdateAllSlots(frame)
    else
      -- Warm cache: icons already on slots from last open.
      ensureSlotHooks(frame)
      restoreSecureOverlays(scope)
    end
  end
end

-- Спецконтейнеры — отдельный блок слотов через временный split.
local function layoutWithSpecialtySplit(origLayout, isBank)
  local scope = isBank and 'bank' or 'bags'
  if not enabled(scope) then
    return origLayout(B, isBank)
  end
  local split = B.db.split
  local flagKey = isBank and 'bank' or 'player'
  local savedFlag = split[flagKey]
  local saved = {}
  split[flagKey] = true
  local bags = B:RavenScan(scope)
  local frame = frameFor(scope)
  if frame and frame.BagIDs then
    for _, bagID in ipairs(frame.BagIDs) do
      local key = 'bag' .. bagID
      saved[key] = split[key]
      local info = bags[bagID]
      split[key] = info and info.mask ~= 0 or false
    end
  end
  origLayout(B, isBank)
  split[flagKey] = savedFlag
  for key, val in pairs(saved) do
    split[key] = val
  end
end

local function hookContainerHolder(scope)
  local frame = frameFor(scope)
  local holder = frame and frame.ContainerHolder
  if not holder or holder._ravenPhysHook then return end
  holder._ravenPhysHook = true
  holder:HookScript('OnShow', function()
    if not (conf() and conf().enable) then return end
    physOverride[scope] = true
    wipe(maps[scope])
    wipe(reverseMaps[scope])
    if frame:IsShown() then
      B:Layout(scope == 'bank')
      B:UpdateAllSlots(frame)
    end
  end)
  holder:HookScript('OnHide', function()
    if not (conf() and conf().enable) then return end
    physOverride[scope] = false
    if frame:IsShown() then
      B:Layout(scope == 'bank')
      resetScopeView(scope)
    end
  end)
end

-- ----- хуки Open/Close / OnEvent -----
hookBags = function()
  if built then return end
  built = true
  hookUpdate()

  local origOpen = B.OpenBags
  local origClose = B.CloseBags
  local origToggleBackpack = B.ToggleBackpack
  local origToggleBags = B.ToggleBags
  local origOpenAll = B.OpenAllBags
  local origOpenBank = B.OpenBank
  local origCloseBank = B.CloseBank
  local origLayout = B.Layout
  local origOnEvent = B.OnEvent

  function B:Layout(isBank)
    -- Layout does SetWidth/SetShown on bag slots → blocked in combat.
    if InCombatLockdown and InCombatLockdown() then
      B._ravenLayoutPending = isBank and true or false
      return
    end
    layoutWithSpecialtySplit(origLayout, isBank)
    local scope = isBank and 'bank' or 'bags'
    if enabled(scope) and frameFor(scope) and frameFor(scope):IsShown() then
      C_Timer.After(0, function()
        if enabled(scope) and frameFor(scope) and frameFor(scope):IsShown() then
          ensureSlotHooks(frameFor(scope))
          if isFrozen(scope) then
            paintSlots(scope)
          else
            B:RavenVirtualRefresh(scope, true)
          end
        end
      end)
    end
  end

  -- Во время Sort + вирт: глушим обновления UI (карта заморожена, ходы физические).
  -- Иначе ITEM_LOCK шлёт реальные coords и ломает ремап.
  function B:OnEvent(event, ...)
    local scope = scopeOf(self)
    if B.RavenIsBusy and B:RavenIsBusy() and scope and enabled(scope) then
      return
    end
    if scope and enabled(scope) and self:IsShown() then
      if event == 'ITEM_LOCK_CHANGED' then
        local bagID = ...
        local sc = scope
        if type(bagID) == 'number' then
          if isBankBagID(bagID) then
            sc = 'bank'
          elseif bagID >= 0 and bagID <= NUM_BAG_SLOTS then
            sc = 'bags'
          end
        end
        -- layout-правила + немедленный content (не ждать idle-thaw)
        if _G.MerchantFrame and _G.MerchantFrame:IsShown() then
          -- Вендор: freeze + paint, иначе предметы сползают.
          freezeLayout(sc)
          syncContent(sc, true)
          local o = otherOpen(sc)
          if o then syncContent(o, true) end
        elseif _G.SendMailFrame and _G.SendMailFrame:IsShown() then
          -- Почта: не noteTransfer и не paint — только снять пустые с карты.
          -- Иначе после Send UpdateAllSlots × N (ASINV-3083).
          syncFrozenEmpties(sc)
        else
          noteTransfer(sc)
        end
        C_Timer.After(0, function()
          if _G.SendMailFrame and _G.SendMailFrame:IsShown() then
            syncFrozenEmpties(sc)
            return
          end
          syncContent(sc)
          local src = pickupScope
          if src and src ~= sc then syncContent(src) end
        end)
        scheduleAutoSpecialty()
        return
      end
      if event == 'BAG_UPDATE' then
        local bagID = ...
        local sc = scope
        if type(bagID) == 'number' then
          if isBankBagID(bagID) then sc = 'bank'
          elseif bagID >= 0 and bagID <= NUM_BAG_SLOTS then sc = 'bags' end
        end
        origOnEvent(self, event, ...)
        C_Timer.After(0, function()
          if not enabled(sc) then return end
          if _G.MerchantFrame and _G.MerchantFrame:IsShown() then
            freezeLayout(sc)
            absorbNewItems(sc)
            syncContent(sc, true)
            local o = otherOpen(sc)
            if o then syncContent(o, true) end
            return
          end
          if _G.SendMailFrame and _G.SendMailFrame:IsShown() then
            -- Без paintSlots/UpdateAllSlots на каждый BAG_UPDATE.
            syncFrozenEmpties(sc)
            return
          end
          -- НЕ noteTransfer (idle). Но absorb обязателен: иначе новые стаки
          -- (ткань в банке) остаются вне map и не рисуются.
          local src = pickupScope
          local function touch(scope, asDest)
            if not scope then return end
            if isFrozen(scope) then
              syncContent(scope, true)
            elseif asDest then
              updateDest(scope)
            else
              paintDest(scope)
            end
          end
          if src and src ~= sc then
            touch(sc, true)
            touch(src, false)
          elseif src and src == sc then
            touch(sc, false)
            touch(otherOpen(sc), true)
          else
            touch(sc, false)
            local o = otherOpen(sc)
            if o then touch(o, false) end
          end
        end)
        return
      end
      if event == 'QUEST_ACCEPTED' or event == 'QUEST_REMOVED' then
        paintSlots(scope)
        return
      end
    end
    return origOnEvent(self, event, ...)
  end

  local function hideSecureOverlaysForFrame(frame)
    if not (frame and frame.Bags) then return end
    -- Individual SecureActionButton Hide/EnableMouse is blocked in combat.
    -- Always drop the host (OOC) so overlays cannot steal world/UI clicks.
    setSecureHostShown(false)
    if InCombatLockdown and InCombatLockdown() then
      B._ravenHideSecurePending = true
      return
    end
    for _, bag in pairs(frame.Bags) do
      if type(bag) == 'table' then
        for _, slot in pairs(bag) do
          if type(slot) == 'table' and slot._ravenUseSecure then
            local s = slot._ravenUseSecure
            s:EnableMouse(false)
            s:Hide()
          end
        end
      end
    end
  end
  B._ravenHideSecureOverlays = hideSecureOverlaysForFrame

  if B.BagFrame and not B.BagFrame._ravenSecureHideHook then
    B.BagFrame._ravenSecureHideHook = true
    B.BagFrame:HookScript('OnHide', function(frame)
      hideSecureOverlaysForFrame(frame)
    end)
    -- Secure keybind Show skips OpenBags(); still need virt remap / slot paint.
    B.BagFrame:HookScript('OnShow', function()
      setSecureHostShown(true)
      if InCombatLockdown and InCombatLockdown() then
        B._ravenViewPending = 'bags'
        return
      end
      C_Timer.After(0, function()
        if B.BagFrame and B.BagFrame:IsShown() then
          applyViewMode('bags')
        end
      end)
    end)
  end

  -- Bag slots are protected on Raven → insecure BagFrame:Show()/Hide() fails in combat.
  -- SecureHandlerClickTemplate Show/Hide + OverrideBindingClick on bag keys while in combat.
  local combatBagOpen, combatBagClose, combatBagToggle
  local function bindCombatBagRefs()
    if not B.BagFrame then return end
    local host = getSecureUseHost()
    for _, btn in ipairs({ combatBagOpen, combatBagClose, combatBagToggle }) do
      if btn then
        btn:SetFrameRef('bags', B.BagFrame)
        btn:SetFrameRef('host', host)
      end
    end
  end
  local OPEN_SNIP = [[
      local f = self:GetFrameRef('bags')
      local h = self:GetFrameRef('host')
      if f and not f:IsShown() then f:Show() end
      if h then h:Show() end
  ]]
  local CLOSE_SNIP = [[
      local f = self:GetFrameRef('bags')
      local h = self:GetFrameRef('host')
      if f and f:IsShown() then f:Hide() end
      if h then h:Hide() end
  ]]
  local TOGGLE_SNIP = [[
      local f = self:GetFrameRef('bags')
      local h = self:GetFrameRef('host')
      if not f then return end
      if f:IsShown() then
        f:Hide()
        if h then h:Hide() end
      else
        f:Show()
        if h then h:Show() end
      end
  ]]
  local function ensureCombatBagHandlers()
    if InCombatLockdown and InCombatLockdown() then
      return combatBagOpen ~= nil
    end
    if not B.BagFrame then return false end
    -- Reuse global buttons across /reload of this file without full UI reload.
    combatBagOpen = combatBagOpen or _G.ElvUI_RavenCombatBagOpen
      or CreateFrame('Button', 'ElvUI_RavenCombatBagOpen', UIParent, 'SecureHandlerClickTemplate')
    combatBagClose = combatBagClose or _G.ElvUI_RavenCombatBagClose
      or CreateFrame('Button', 'ElvUI_RavenCombatBagClose', UIParent, 'SecureHandlerClickTemplate')
    combatBagToggle = combatBagToggle or _G.ElvUI_RavenCombatBagToggle
      or CreateFrame('Button', 'ElvUI_RavenCombatBagToggle', UIParent, 'SecureHandlerClickTemplate')
    combatBagOpen:RegisterForClicks('AnyUp')
    combatBagClose:RegisterForClicks('AnyUp')
    combatBagToggle:RegisterForClicks('AnyUp')
    combatBagOpen:SetAttribute('_onclick', OPEN_SNIP)
    combatBagClose:SetAttribute('_onclick', CLOSE_SNIP)
    combatBagToggle:SetAttribute('_onclick', TOGGLE_SNIP)
    bindCombatBagRefs()
    return true
  end
  ensureCombatBagHandlers()

  local BAG_BINDING_COMMANDS = {
    'TOGGLEBACKPACK',
    'OPENALLBAGS',
    'TOGGLEBAG1',
    'TOGGLEBAG2',
    'TOGGLEBAG3',
    'TOGGLEBAG4',
  }

  local function clearCombatBagBindings()
    if combatBagToggle then
      ClearOverrideBindings(combatBagToggle)
    end
  end

  -- SetOverrideBindingClick is restricted: from combat/event handlers it silently
  -- does nothing (PROTECTED.md). Apply ONLY out of combat and keep overrides always —
  -- keybind → secure Show/Hide of BagFrame (works; insecure BagFrame:Show does not).
  local function applyCombatBagBindings()
    if InCombatLockdown and InCombatLockdown() then return end
    if not ensureCombatBagHandlers() or not combatBagToggle then return end
    clearCombatBagBindings()
    local name = combatBagToggle:GetName()
    for _, cmd in ipairs(BAG_BINDING_COMMANDS) do
      local k1, k2 = GetBindingKey(cmd)
      if k1 then SetOverrideBindingClick(combatBagToggle, true, k1, name) end
      if k2 then SetOverrideBindingClick(combatBagToggle, true, k2, name) end
    end
  end
  B._ravenApplyCombatBagBindings = applyCombatBagBindings
  B._ravenClearCombatBagBindings = clearCombatBagBindings

  local function openBagsCombatSafe()
    if not B.BagFrame or B.BagFrame:IsShown() then return end
    if B.BagFrame.firstOpen then
      B._ravenFirstOpenPending = true
    end
    -- Do NOT combatBagOpen:Click() from insecure Lua in combat → Invalid frame handle.
    -- Opening in combat is via OverrideBindingClick → secure _onclick only.
    B._ravenOpenBagsPending = true
    B._ravenViewPending = 'bags'
  end

  local function closeBagsCombatSafe()
    if not (B.BagFrame and B.BagFrame:IsShown()) then return end
    wipe(maps.bags)
    wipe(reverseMaps.bags)
    -- Same as open: only secure keybind path can Hide in combat.
    B._ravenCloseBagsPending = true
  end

  function B:OpenBags()
    physOverride.bags = false
    freezeUntil.bags = 0
    clearTransient('bags')
    if InCombatLockdown and InCombatLockdown() then
      openBagsCombatSafe()
      return
    end
    ensureCombatBagHandlers()
    -- Bags.lua firstOpen → sync UpdateAllSlots (~25ms world hitch). Defer it.
    local wasFirst = B.BagFrame and B.BagFrame.firstOpen
    if wasFirst then
      B.BagFrame.firstOpen = nil
    end
    local r = origOpen(self)
    -- Defer virt remap / first fill so Show returns without freezing portal/3D.
    C_Timer.After(0, function()
      if not (B.BagFrame and B.BagFrame:IsShown()) then return end
      if wasFirst then
        markMapDirty('bags')
      end
      applyViewMode('bags')
    end)
    return r
  end

  function B:CloseBags()
    physOverride.bags = false
    freezeUntil.bags = 0
    clearTransient('bags')
    -- Keep maps.bags for fast reopen; BAG_UPDATE while hidden sets mapDirty.
    if InCombatLockdown and InCombatLockdown() then
      closeBagsCombatSafe()
      return
    end
    return origClose(self)
  end

  function B:ToggleBackpack()
    physOverride.bags = false
    freezeUntil.bags = 0
    clearTransient('bags')
    if InCombatLockdown and InCombatLockdown() then
      if B.BagFrame and B.BagFrame:IsShown() then
        closeBagsCombatSafe()
      else
        openBagsCombatSafe()
      end
      return
    end
    ensureCombatBagHandlers()
    local r = origToggleBackpack(self)
    if B.BagFrame and B.BagFrame:IsShown() then
      C_Timer.After(0, function()
        if B.BagFrame and B.BagFrame:IsShown() then
          applyViewMode('bags')
        end
      end)
    end
    return r
  end

  function B:ToggleBags(bagID)
    local wantPhys = conf() and conf().enable
    if wantPhys then
      physOverride.bags = true
      freezeUntil.bags = 0
      clearTransient('bags')
      wipe(maps.bags)
    end
    if InCombatLockdown and InCombatLockdown() then
      if B.BagFrame and B.BagFrame:IsShown() then
        closeBagsCombatSafe()
      else
        openBagsCombatSafe()
      end
      return
    end
    local r = origToggleBags(self, bagID)
    if wantPhys and B.BagFrame and B.BagFrame:IsShown() then
      physOverride.bags = true
      wipe(maps.bags)
      B:UpdateAllSlots(B.BagFrame)
    end
    return r
  end

  function B:OpenAllBags(frame)
    physOverride.bags = false
    freezeUntil.bags = 0
    clearTransient('bags')
    if InCombatLockdown and InCombatLockdown() then
      openBagsCombatSafe()
      return
    end
    ensureCombatBagHandlers()
    local r = origOpenAll(self, frame)
    C_Timer.After(0, function()
      if B.BagFrame and B.BagFrame:IsShown() then
        applyViewMode('bags')
      end
    end)
    return r
  end

  function B:OpenBank()
    physOverride.bank = false
    freezeUntil.bank = 0
    clearTransient('bank')
    local r = origOpenBank(self)
    C_Timer.After(0, function()
      if B.BankFrame and B.BankFrame:IsShown() then
        applyViewMode('bank')
      end
    end)
    return r
  end

  function B:CloseBank()
    physOverride.bank = false
    freezeUntil.bank = 0
    clearTransient('bank')
    -- Keep maps.bank for fast reopen.
    return origCloseBank(self)
  end

  hooksecurefunc(B, 'UpdateAllSlots', function(frame)
    local scope = scopeOf(frame)
    if scope and enabled(scope) and not updating then
      ensureSlotHooks(frame)
    end
  end)

  hookContainerHolder('bags')
  hookContainerHolder('bank')

  -- Клик/дроп мимо слотов (фон окна или «за» сеткой): окно уничтожения, не серый залипший слот.
  local function hookDestroyOnFrame(frame)
    if not frame or frame._ravenDestroyHook then return end
    frame._ravenDestroyHook = true
    frame:EnableMouse(true)
    local function maybeDestroy(from)
      if not CursorHasItem() then return end
      local sc = scopeOf(from) or scopeOf(frame)
      if not (sc and enabled(sc)) then return end
      local focus = GetMouseFocus and GetMouseFocus()
      if isVirtItemSlot(focus) then return end
      if focus and focus.GetParent then
        local p = focus
        for _ = 1, 6 do
          if not p then break end
          if isVirtItemSlot(p) then return end
          if p._ravenUseSecure then return end
          p = p:GetParent()
        end
      end
      offerDestroyCursor()
    end
    frame:HookScript('OnMouseUp', function(self, button)
      if button == 'LeftButton' then maybeDestroy(self) end
    end)
    frame:HookScript('OnReceiveDrag', function(self)
      maybeDestroy(self)
    end)
  end
  hookDestroyOnFrame(B.BagFrame)
  hookDestroyOnFrame(B.BankFrame)
end

local function flushUseSecurePending()
  if InCombatLockdown and InCombatLockdown() then return end
  if B._ravenHostShownPending ~= nil then
    setSecureHostShown(B._ravenHostShownPending)
  elseif B.BagFrame and B.BagFrame:IsShown() then
    setSecureHostShown(true)
  else
    setSecureHostShown(false)
  end
  for _, scope in ipairs({ 'bags', 'bank' }) do
    local frame = frameFor(scope)
    local frameOpen = frame and frame:IsShown()
    if frame and frame.BagIDs then
      for _, bagID in ipairs(frame.BagIDs) do
        local bag = frame.Bags[bagID]
        if bag then
          local n = B:GetContainerNumSlots(bagID) or 0
          for slotID = 1, n do
            local slot = bag[slotID]
            if slot and slot._ravenSetIDPending ~= nil then
              safeSetID(slot, slot._ravenSetIDPending)
            end
            local p = slot and slot._ravenUseSecurePending
            local active = frameOpen and slot and slot:IsVisible() and enabled(scope)
            if p then
              updateUseSecure(slot, p[1], p[2], p[3] and active)
            elseif slot and slot.ravenReal and active then
              updateUseSecure(slot, slot.ravenReal.bag, slot.ravenReal.slot, true)
            elseif slot and slot._ravenUseSecure then
              updateUseSecure(slot, nil, nil, false)
            end
          end
        end
      end
    end
  end
end

-- Прогрев сумок при входе: firstOpen/UpdateAllSlots + SecureActionButton /use
-- только вне боя. Без прогрева Show сумок в бою пустой/без кликов.
local warmBagsAttempts = 0
local function warmBagsForCombatOpen()
  if B._ravenBagsWarmed then return end
  local bagsDb = E.db and E.db.bags
  if bagsDb and bagsDb.ravenWarmOnLogin == false then
    B._ravenWarmBagsPending = nil
    return
  end
  if InCombatLockdown and InCombatLockdown() then
    B._ravenWarmBagsPending = true
    return
  end
  if not (B.BagFrame and B.Initialized) then
    B._ravenWarmBagsPending = true
    warmBagsAttempts = warmBagsAttempts + 1
    if warmBagsAttempts <= 20 then
      C_Timer.After(0.25, warmBagsForCombatOpen)
    end
    return
  end

  B._ravenBagsWarmed = true
  B._ravenWarmBagsPending = nil
  warmBagsAttempts = 0
  hookBags()
  if B._ravenApplyCombatBagBindings then B._ravenApplyCombatBagBindings() end

  local frame = B.BagFrame
  local wasShown = frame:IsShown()
  local alpha = frame:GetAlpha()
  B._ravenWarmingBags = true

  if frame.firstOpen then
    B:UpdateAllSlots(frame)
    frame.firstOpen = nil
  end

  -- applyViewMode требует IsShown; альфа 0 — без мигания и без PlaySound.
  if not wasShown then
    frame:SetAlpha(0)
    frame:Show()
  end
  applyViewMode('bags')
  flushUseSecurePending()

  if not wasShown then
    frame:Hide()
    frame:SetAlpha((alpha and alpha > 0) and alpha or 1)
  end
  B._ravenWarmingBags = false
end

local watcher = CreateFrame('Frame')
watcher:RegisterEvent('PLAYER_LOGIN')
watcher:RegisterEvent('PLAYER_ENTERING_WORLD')
watcher:RegisterEvent('BAG_UPDATE')
watcher:RegisterEvent('ITEM_LOCK_CHANGED')
watcher:RegisterEvent('PLAYER_REGEN_ENABLED')
watcher:RegisterEvent('PLAYER_REGEN_DISABLED')
watcher:RegisterEvent('MERCHANT_CLOSED')
watcher:RegisterEvent('MERCHANT_SHOW')
watcher:RegisterEvent('MAIL_SEND_SUCCESS')
watcher:RegisterEvent('MAIL_CLOSED')
watcher:RegisterEvent('UPDATE_BINDINGS')
watcher:SetScript('OnEvent', function(_, event, bagID)
  if event == 'PLAYER_LOGIN' or event == 'PLAYER_ENTERING_WORLD' or event == 'UPDATE_BINDINGS' then
    conf()
    hookBags()
    -- Overrides must be set OOC; keep for combat (cannot SetOverrideBindingClick in combat).
    if B._ravenApplyCombatBagBindings then B._ravenApplyCombatBagBindings() end
    if event == 'PLAYER_ENTERING_WORLD' and not B._ravenBagsWarmed then
      C_Timer.After(0, warmBagsForCombatOpen)
    end
    return
  end
  if event == 'PLAYER_REGEN_DISABLED' then
    hookBags()
    -- Do not SetOverrideBindingClick here — restricted, silent no-op / errors in combat.
    return
  end
  if event == 'PLAYER_REGEN_ENABLED' then
    -- Re-assert overrides OOC (do not clear — combat needs them already in place).
    if B._ravenApplyCombatBagBindings then B._ravenApplyCombatBagBindings() end
    if B._ravenWarmBagsPending then
      warmBagsForCombatOpen()
    end
    flushUseSecurePending()
    if B._ravenHideSecurePending then
      B._ravenHideSecurePending = nil
      if B.BagFrame and not B.BagFrame:IsShown() then
        setSecureHostShown(false)
        local hide = B._ravenHideSecureOverlays
        if hide then hide(B.BagFrame) end
      end
      if B.BankFrame and not B.BankFrame:IsShown() then
        local hide = B._ravenHideSecureOverlays
        if hide then hide(B.BankFrame) end
      end
    end
    -- Reparent any leftover slot-child secure overlays out of BagFrame.
    if B.BagFrame and B.BagFrame.Bags then
      local host = getSecureUseHost()
      for _, bag in pairs(B.BagFrame.Bags) do
        if type(bag) == 'table' then
          for _, slot in pairs(bag) do
            local s = type(slot) == 'table' and slot._ravenUseSecure
            if s and s:GetParent() ~= host then
              s:SetParent(host)
              if slot.IsShown and slot:IsShown() then
                s:ClearAllPoints()
                s:SetAllPoints(slot)
              end
            end
          end
        end
      end
    end
    if B._ravenFirstOpenPending and B.BagFrame then
      B._ravenFirstOpenPending = nil
      if B.BagFrame.firstOpen then
        B:UpdateAllSlots(B.BagFrame)
        B.BagFrame.firstOpen = nil
      end
    end
    if B._ravenLayoutPending ~= nil then
      local isBank = B._ravenLayoutPending
      B._ravenLayoutPending = nil
      if B.Layout then B:Layout(isBank) end
    end
    if B._ravenOpenBagsPending then
      B._ravenOpenBagsPending = nil
      if B.OpenBags then B:OpenBags() end
    end
    if B._ravenViewPending then
      local sc = B._ravenViewPending
      B._ravenViewPending = nil
      applyViewMode(sc)
    end
    return
  end
  if event == 'MERCHANT_SHOW' then
    -- Вендор открыт: сразу фиксируем сетку, чтобы первая продажа не пересобрала её.
    if conf() and conf().enable then
      freezeLayout('bags')
      syncContent('bags', true)
    end
    return
  end
  if event == 'MERCHANT_CLOSED' then
    -- Ушли от вендора: снять заморозку сетки и разложить предметы заново.
    freezeUntil.bags = 0
    freezeUntil.bank = 0
    B:RavenVirtualRefresh(nil, true)
    return
  end
  if event == 'MAIL_SEND_SUCCESS' or event == 'MAIL_CLOSED' then
    -- Один force-rebuild: предметы ушли + заново поднять secure-оверлеи.
    freezeUntil.bags = 0
    freezeUntil.bank = 0
    pickupScope = nil
    held = nil
    wipe(optimistic)
    if conf() and conf().enable then
      C_Timer.After(0.05, function()
        if not (conf() and conf().enable) then return end
        B:RavenVirtualRefresh('bags', true)
        flushUseSecurePending()
        if B.BagFrame and B.BagFrame:IsShown() then
          setSecureHostShown(true)
        end
      end)
    end
    return
  end
  if not (conf() and conf().enable) then return end
  if B.RavenIsBusy and B:RavenIsBusy() then return end
  -- Inventory changed while bags/bank closed → remap stale; rebuild on next open.
  if event == 'BAG_UPDATE' then
    local id = bagID
    local sc = (type(id) == 'number' and isBankBagID(id)) and 'bank' or 'bags'
    local fr = frameFor(sc)
    if not (fr and fr:IsShown()) then
      markMapDirty(sc)
    end
  end
  -- noteTransfer только из B:OnEvent открытого Bag/BankFrame.
  -- Здесь дубль сбрасывал freezeUntil банка через updateDest и продлевал idle дважды.
  scheduleAutoSpecialty()
end)

if IsLoggedIn and IsLoggedIn() then
  C_Timer.After(0, function()
    conf()
    hookBags()
  end)
end

B.RavenVirtual_TestHooks = {
  rebuild = function(scope) B:RavenVirtualRebuildMap(scope) return maps[scope or 'bags'] end,
  clearPins = clearPins,
  conf = conf,
  slotMap = function(scope) return maps[scope or 'bags'] end,
  maps = function() return maps end,
  freezeUntil = function() return freezeUntil end,
  pickupScope = function() return pickupScope end,
  -- тест: имитация freeze источника / update dest / force thaw
  freezeLayout = function(scope) freezeLayout(scope) end,
  updateDest = function(scope) updateDest(scope) end,
  forceThaw = function(scope)
    freezeUntil[scope] = 0
    clearTransient(scope)
    B:RavenVirtualRefresh(scope, true)
  end,
  setFreezeIn = function(scope, sec)
    freezeUntil[scope] = GetTime() + (sec or 0)
  end,
  setPickupScope = function(scope) pickupScope = scope end,
  noteTransfer = function(scope) noteTransfer(scope) end,
}
