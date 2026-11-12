-- RavenStat :: окно статов.
--
-- Вёрстка по эталону StatCompare: шапка с заголовком и крестиком, под ней ряд из трёх
-- переключателей блоков, дальше прокручиваемый список строк с золотыми подзаголовками.
--
-- Прокрутка колесом: без неё список снаряжения на девятнадцать слотов и двенадцать бафов
-- не помещается и окно пришлось бы делать огромным.
--
-- Кнопка «Статы» вешается и на окно персонажа, и на окно осмотра. InspectFrame создаётся
-- клиентом не сразу, поэтому привязка ленивая: при инициализации, затем на события
-- INSPECT_READY и PLAYER_TARGET_CHANGED, пока окно не появится.

local E = unpack(ElvUI)
local R = E.Raven
local M = E:GetModule('RavenStat')

local _G = _G
local format = format
local CreateFrame, UIParent = CreateFrame, UIParent

local WIDTH, HEIGHT = 330, 420
local HEADER_HEIGHT = 22
local ROW_HEIGHT = 13
local BUTTON_HEIGHT = 18
local GAP = 4

local COLOR_HEADER = { 0.95, 0.75, 0.20 }
local COLOR_GOOD = { 0.30, 0.80, 0.30 }
local COLOR_TEXT = { 0.85, 0.85, 0.85 }
local COLOR_TITLE = { 1.00, 0.82, 0.30 }

M.unit = 'player'

local function newFontString(parent)
  local fs = parent:CreateFontString(nil, 'OVERLAY', 'GameFontHighlightSmall')
  fs:SetJustifyH('LEFT')
  fs:SetJustifyV('TOP')
  fs:SetFontObject('GameFontHighlightSmall')
  return fs
end

local function skinButton(button)
  local skin = E:GetModule('Skins')
  if skin and skin.HandleButton then skin:HandleButton(button) end
  button:SetNormalFontObject('GameFontNormalSmall')
  button:SetHighlightFontObject('GameFontHighlightSmall')
  local fs = button:GetFontString()
  if fs then fs:SetTextColor(COLOR_TITLE[1], COLOR_TITLE[2], COLOR_TITLE[3]) end
end

function M:SavePosition()
  if not (E.db and E.db.ravenStat and self.window) then return end
  local point, _, relativePoint, x, y = self.window:GetPoint()
  E.db.ravenStat.pos = { point = point, relativePoint = relativePoint, x = x, y = y }
end

function M:CreateWindow()
  if self.window then return self.window end

  local frame = CreateFrame('Frame', 'RavenStatWindow', UIParent)
  frame:SetSize(WIDTH, HEIGHT)
  frame:SetFrameStrata('DIALOG')
  frame:SetClampedToScreen(true)
  frame:EnableMouse(true)
  frame:SetMovable(true)
  frame:RegisterForDrag('LeftButton')
  frame:SetScript('OnDragStart', frame.StartMoving)
  frame:SetScript('OnDragStop', function(self) self:StopMovingOrSizing() M:SavePosition() end)
  frame:Hide()

  local skin = E:GetModule('Skins')
  if skin and skin.HandleFrame then skin:HandleFrame(frame, true) end

  -- шапка
  local header = CreateFrame('Frame', nil, frame)
  header:SetPoint('TOPLEFT', frame, 'TOPLEFT', 1, -1)
  header:SetPoint('TOPRIGHT', frame, 'TOPRIGHT', -1, -1)
  header:SetHeight(HEADER_HEIGHT)

  local title = newFontString(header)
  title:SetPoint('CENTER', header, 'CENTER', 0, 0)
  title:SetFontObject('GameFontNormal')
  title:SetTextColor(COLOR_TITLE[1], COLOR_TITLE[2], COLOR_TITLE[3])
  title:SetText('RavenStat')
  frame.title = title

  local divider = header:CreateTexture(nil, 'ARTWORK')
  divider:SetColorTexture(1, 1, 1, 0.15)
  divider:SetPoint('BOTTOMLEFT', header, 'BOTTOMLEFT', 2, 0)
  divider:SetPoint('BOTTOMRIGHT', header, 'BOTTOMRIGHT', -2, 0)
  divider:SetHeight(1)

  local close = CreateFrame('Button', nil, header)
  close:SetSize(16, 16)
  close:SetPoint('RIGHT', header, 'RIGHT', -3, 0)
  skinButton(close)
  close:SetText('X')
  close:SetScript('OnClick', function()
    -- закрыли вручную: пока не нажмут «Статы», окно само не появится
    M.userClosed = true
    frame:Hide()
  end)

  -- три переключателя блоков, равной ширины
  local specs = {
    { key = 'gear', label = 'Снаряжение' },
    { key = 'buffs', label = 'Бафы' },
    { key = 'spells', label = 'Заклинания' },
  }
  local buttonWidth = (WIDTH - 16 - GAP * 2) / 3
  local toggles = {}
  local previous

  for i = 1, #specs do
    local spec = specs[i]
    local button = CreateFrame('Button', nil, frame)
    button:SetSize(buttonWidth, BUTTON_HEIGHT)
    if previous then
      button:SetPoint('TOPLEFT', previous, 'TOPRIGHT', GAP, 0)
    else
      button:SetPoint('TOPLEFT', frame, 'TOPLEFT', 8, -(HEADER_HEIGHT + 6))
    end
    skinButton(button)
    button:SetText(spec.label)
    button.key = spec.key
    button:SetScript('OnClick', function()
      local db = E.db.ravenStat
      db.groups[spec.key] = not db.groups[spec.key]
      M:RefreshWindow()
    end)
    toggles[i] = button
    previous = button
  end
  frame.toggles = toggles

  -- тело: прокручиваемая область
  local scroll = CreateFrame('ScrollFrame', nil, frame)
  scroll:SetPoint('TOPLEFT', frame, 'TOPLEFT', 8, -(HEADER_HEIGHT + 6 + BUTTON_HEIGHT + 6))
  scroll:SetPoint('BOTTOMRIGHT', frame, 'BOTTOMRIGHT', -8, 8)
  scroll:EnableMouseWheel(true)
  frame.scroll = scroll

  local content = CreateFrame('Frame', nil, scroll)
  content:SetSize(WIDTH - 32, 1)
  scroll:SetScrollChild(content)
  frame.content = content

  scroll:SetScript('OnMouseWheel', function(self, delta)
    local current = self:GetVerticalScroll() or 0
    local maxScroll = math.max(0, (content:GetHeight() or 0) - self:GetHeight())
    local nextScroll = current - delta * 24
    if nextScroll < 0 then nextScroll = 0 end
    if nextScroll > maxScroll then nextScroll = maxScroll end
    self:SetVerticalScroll(nextScroll)
  end)

  frame.lines = {}

  local db = E.db and E.db.ravenStat
  local pos = db and db.pos
  if pos and pos.point then
    frame:SetPoint(pos.point, UIParent, pos.relativePoint or pos.point, pos.x or 0, pos.y or 0)
  else
    frame:SetPoint('CENTER', UIParent, 'CENTER', -330, 0)
  end

  self.window = frame
  return frame
end

-- Защита от повторного входа: перерисовка зовёт сканер подсказок, а он может породить
-- события, которые снова просят перерисовку. Без флага это зацикливает клиент.
function M:RefreshWindow()
  if M.refreshing then return end
  M.refreshing = true
  local ok, err = pcall(M.RefreshWindowInner, M)
  M.refreshing = false
  if not ok and R then R.Log('error', 'RefreshWindow: %s', tostring(err)) end
end

function M:RefreshWindowInner()
  local frame = self.window
  if not frame or not frame:IsShown() then return end
  if not (E.db and E.db.ravenStat) then return end

  local db = E.db.ravenStat
  db.groups = db.groups or {}
  local groups = db.groups
  if groups.gear == nil then groups.gear = true end
  if groups.buffs == nil then groups.buffs = true end
  if groups.spells == nil then groups.spells = true end
  if db.showOnCharacter == nil then db.showOnCharacter = true end

  local unitForButtons = self.unit or 'player'

  for i = 1, #frame.toggles do
    local button = frame.toggles[i]
    -- «Заклинания» считается только по игроку: GetSpellCritChance, GetSpellBonusHealing и
    -- GetSpellBonusDamage не принимают юнита. В режиме цели кнопка неактивна, иначе она
    -- выглядит рабочей, но ничего не меняет.
    local usable = (button.key ~= 'spells') or unitForButtons == 'player'
    button:SetEnabled(usable)
    if not usable then
      button:SetAlpha(0.25)
    else
      button:SetAlpha(groups[button.key] and 1 or 0.45)
    end
  end

  local unit = self.unit or 'player'
  -- цель могла пропасть, смениться или оказаться самим игроком: тогда честнее показать
  -- себя, чем нули по кривому юниту
  if unit ~= 'player' then
    if not (UnitExists('target') and UnitIsPlayer('target')) or UnitIsUnit('target', 'player') then
      unit = 'player'
      self.unit = 'player'
    end
  end
  local lines = M:BuildLines(groups, unit)
  if R then
    local rawStat = { UnitStat(unit, 1) }
    local tabInfo = { GetTalentTabInfo(1) }
    R.Log('stat', 'окно %s, цель есть %s, имя %s, слотов %d, UnitStat[1]=%s/%s, таланты[5]=%s',
      tostring(unit), tostring(UnitExists('target')), tostring(UnitName(unit)),
      (function() local n = 0 for slot = 1, 19 do if GetInventoryItemLink(unit, slot) then n = n + 1 end end return n end)(),
      tostring(rawStat[1]), tostring(rawStat[2]), tostring(tabInfo[5]))
  end
  local who = UnitName(unit) or ''
  if unit == 'player' then
    frame.title:SetText('RavenStat — ' .. who)
  else
    frame.title:SetText(format('RavenStat — цель: %s', who))
  end

  local used, y = 0, 0
  for i = 1, #lines do
    local entry = lines[i]

    used = used + 1
    local fs = frame.lines[used]
    if not fs then
      fs = newFontString(frame.content)
      frame.lines[used] = fs
    end
    fs:ClearAllPoints()
    fs:SetPoint('TOPLEFT', frame.content, 'TOPLEFT', 0, -y)
    fs:SetWidth(frame.content:GetWidth())
    local color = entry.color
    if not color then
      if entry.header then color = COLOR_HEADER
      elseif entry.good then color = COLOR_GOOD
      else color = COLOR_TEXT end
    end
    fs:SetTextColor(color[1], color[2], color[3])
    fs:SetText(entry.text)
    if fs.SetWordWrap then pcall(fs.SetWordWrap, fs, false) end
    fs:Show()
    -- высоту не measured: GetStringHeight до отрисовки возвращает 0, и строки наезжают
    y = y + ROW_HEIGHT + (entry.header and 4 or 0)
  end

  for i = used + 1, #frame.lines do frame.lines[i]:Hide() end

  frame.content:SetHeight(math.max(y, 1))
  frame.scroll:SetVerticalScroll(0)

  -- Осмотр запрашивается один раз при открытии окна. Повторные NotifyInspect сбивают
  -- незавершённый запрос, поэтому здесь ничего не просим: только ждём INSPECT_READY.
end

function M:ToggleWindow(unit)
  local frame = self:CreateWindow()
  if unit then self.unit = unit end
  self.unit = self.unit or 'player'

  if frame:IsShown() and self.shownUnit == self.unit then
    -- нажатие по кнопке закрывает окно и тоже считается ручным закрытием
    self.userClosed = true
    frame:Hide()
    return
  end

  self.userClosed = false
  self.shownUnit = self.unit
  frame:Show()
  if self.unit ~= 'player' then
    self:RequestInspect(self.inspectUnit or self.unit)
  end
  self:RefreshWindow()
  self:ScheduleRefresh()
  if self.unit ~= 'player' then
    self.lastSlotCount = nil
    self:PollInspect(0)
  end
end

-- Данные осмотра приходят не сразу, а INSPECT_READY при повторном открытии окна может
-- не прийти вовсе (данные уже в кэше). Поэтому несколько отложенных перерисовок.
function M:ScheduleRefresh()
  if not C_Timer or not C_Timer.After then return end
  local delays = { 0.4, 1.2 }
  for i = 1, #delays do
    C_Timer.After(delays[i], function()
      if M.window and M.window:IsShown() then M:RefreshWindow() end
    end)
  end
end

-- ---------------------------------------------------------------- запрос осмотра
-- NotifyInspect сбрасывает уже полученные данные осмотра. Поэтому запрашиваем только когда
-- слотов нет: иначе мы сами стираем то, что клиент уже отдал.
function M:HasInspectData(unit)
  unit = unit or self.inspectUnit or 'target'
  for slot = 1, 19 do
    if GetInventoryItemLink(unit, slot) then return true end
  end
  return false
end

function M:RequestInspect(unit)
  unit = unit or self.inspectUnit or 'target'
  if self:HasInspectData(unit) then
    self.inspectReady = true
    return false
  end
  if NotifyInspect and CanInspect and CanInspect(unit) then
    NotifyInspect(unit)
    if R then R.Log('stat', 'запрос осмотра (%s)', tostring(unit)) end
    return true
  end
  return false
end

-- ---------------------------------------------------------------- ожидание осмотра
-- Событие INSPECT_READY на этом клиенте приходит не всегда: если данные уже в кэше
-- (клиент сам открывал окно осмотра), событие не срабатывает вовсе. Поэтому вместо
-- ожидания события опрашиваем слоты: как только они появились, перерисовываем окно.
function M:PollInspect(tries)
  tries = tries or 0
  if tries > 15 then return end
  if not (self.window and self.window:IsShown()) or self.unit == 'player' then return end

  local unit = self.inspectUnit or self.unit
  local slots = 0
  for slot = 1, 19 do
    if GetInventoryItemLink(unit, slot) then slots = slots + 1 end
  end

  -- Перерисовываем при любом изменении: данные осмотра приходят частями, и ждать
  -- «все 18 слотов» бессмысленно — у цели может быть надето меньше.
  if slots ~= self.lastSlotCount then
    self.lastSlotCount = slots
    self.inspectReady = slots > 0
    if R then R.Log('stat', 'осмотр: слотов %d (%s)', slots, tostring(unit)) end
    self:RefreshWindow()
  end

  -- дальше опрашиваем только пока совсем пусто
  if slots > 0 then return end
  if tries == 2 or tries == 8 then M:RequestInspect(unit) end

  if C_Timer and C_Timer.After then
    C_Timer.After(1, function() M:PollInspect(tries + 1) end)
  end
end

-- ---------------------------------------------------------------- привязка к окнам
-- Состояние держим в своей таблице, а не в полях чужих фреймов: запись в таблицу
-- Blizzard-фрейма помечает его как изменённый аддоном, и дальше любой защищённый вызов
-- из его обработчиков блокируется (в логе это ADDON_ACTION_BLOCKED).
local attached = setmetatable({}, { __mode = 'k' })

local function addOpenButton(blizzardFrame, unit)
  if not blizzardFrame then return end
  local state = attached[blizzardFrame]
  if state and state.button then return end
  local button = CreateFrame('Button', nil, blizzardFrame)
  button:SetSize(50, 16)
  -- Привязываемся к самому крестику, а не к краю окна: у окон ElvUI видимая панель уже
  -- рамки, и кнопка по TOPRIGHT съезжала за границу. Если крестик недоступен, ставим по
  -- прежнему в угол.
  -- Крестик у окон называется по-разному, поэтому ищем по имени среди детей, а не по
  -- угаданному полю. Иначе срабатывает запасная привязка к краю рамки, а панель ElvUI уже
  -- рамки — кнопка уезжает наружу.
  local close
  local candidates = { blizzardFrame.CloseButton, blizzardFrame.closebutton }
  for i = 1, #candidates do
    if candidates[i] then close = candidates[i] break end
  end
  if not close then
    local name = blizzardFrame:GetName()
    if name then close = _G[name .. 'CloseButton'] or _G[name .. 'closebutton'] end
  end
  if not close then
    local children = { blizzardFrame:GetChildren() }
    for i = 1, #children do
      local child = children[i]
      local childName = child.GetName and child:GetName()
      if childName and childName:lower():find('close') and child.GetObjectType and child:GetObjectType() == 'Button' then
        close = child
        break
      end
    end
  end

  if close then
    -- правый край кнопки выравниваем по левому краю крестика: так она остаётся внутри панели
    button:SetPoint('TOPRIGHT', close, 'TOPLEFT', -2, 0)
    M.closeSource = close:GetName() or 'поиск'
  else
    -- крайний случай: левый верхний угол панели, он всегда накрыт фоном
    button:SetPoint('TOPLEFT', blizzardFrame, 'TOPLEFT', 8, -6)
    M.closeSource = 'нет крестика'
  end
  if R then R.Log('stat', 'кнопка Статы: привязка к %s', tostring(M.closeSource)) end
  button:SetFrameLevel((blizzardFrame:GetFrameLevel() or 1) + 5)
  skinButton(button)
  button:SetText('Статы')
  button:SetScript('OnClick', function() M:ToggleWindow(unit) end)
  state = state or {}
  state.button = button
  attached[blizzardFrame] = state
end

local function hookFrame(blizzardFrame, unit)
  if not blizzardFrame then return end
  addOpenButton(blizzardFrame, unit)

  local state = attached[blizzardFrame] or {}
  attached[blizzardFrame] = state
  if state.hooked then return end
  state.hooked = true

  blizzardFrame:HookScript('OnShow', function()
    if not (E.db and E.db.ravenStat and E.db.ravenStat.showOnCharacter) then return end
    local frame = M:CreateWindow()
    frame:ClearAllPoints()
    frame:SetPoint('TOPLEFT', blizzardFrame, 'TOPRIGHT', 6, 0)
    if M.userClosed then
      -- пользователь закрыл окно крестиком: сами не показываем, только по кнопке
      frame:Hide()
    else
      frame:Show()
    end
    M.unit = unit
    M.shownUnit = unit
    if unit == 'target' then
      -- юнит осмотра берём у самого окна: оно знает, кого показывает
      local inspectUnit = blizzardFrame.unit or 'target'
      M.inspectUnit = inspectUnit
      M.inspectReady = M:HasInspectData(inspectUnit)
      M:RequestInspect(inspectUnit)
      M.lastSlotCount = -1
      M:PollInspect(0)
    end
    M:RefreshWindow()
    M:ScheduleRefresh()
  end)

  blizzardFrame:HookScript('OnHide', function()
    if M.window then M.window:Hide() end
  end)
end

-- InspectFrame создаётся клиентом позже модуля, поэтому привязку повторяем на событиях
function M:EnsureFrameHooks()
  hookFrame(_G.CharacterFrame, 'player')
  hookFrame(_G.InspectFrame, 'target')
  hookFrame(_G.InspectPaperDollFrame and _G.InspectPaperDollFrame:GetParent(), 'target')
end

function M:SetupHooks()
  self:EnsureFrameHooks()
  self:RegisterEvent('PLAYER_TARGET_CHANGED')
  self:RegisterEvent('UNIT_INVENTORY_CHANGED')
  -- смена надетого: броня и сопротивления из DLL перечитываются
  pcall(self.RegisterEvent, self, 'PLAYER_EQUIPMENT_CHANGED')
end

function M:PLAYER_EQUIPMENT_CHANGED()
  self.inspectReady = self:HasInspectData(self.inspectUnit or 'target')
  self:RefreshWindow()
end

function M:UNIT_INVENTORY_CHANGED(event, unit)
  if M.window and M.window:IsShown() and M.unit ~= 'player' and unit == M.unit then
    M:RefreshWindow()
  end
end

-- регистрация последней: Initialize вызывает функции окна, определённые выше
E:RegisterModule(M:GetName())
